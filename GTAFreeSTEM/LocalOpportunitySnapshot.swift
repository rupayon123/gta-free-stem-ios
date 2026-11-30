import Foundation

/// App-authored, source-linked facts reviewed for this build. These listings
/// complement the catalogue after validation and never enter the publisher payload.
enum ReviewedOpportunitySupplement {
    static let unverifiedAgeTag = "age eligibility by provider"

    static let bundled: [Opportunity] = {
        guard let url = AppResources.url(forResource: "reviewed-stem-events", withExtension: "json"),
              let payload = try? Data(contentsOf: url),
              let rows = try? JSONDecoder().decode([Opportunity].self, from: payload),
              rows.allSatisfy({ row in
                  row.id.hasPrefix("reviewed-") && row.isExplicitlyFree && row.status == "active"
                      && row.startDate != nil && row.endDate != nil
                      && row.sourceUrl == row.registrationUrl
                      && OpportunityProgramSource.beyondLibraries.includes(sourceURL: row.sourceUrl)
              }),
              Set(rows.map(\.id)).count == rows.count else { return [] }
        return rows
    }()

    static func additions(_ reviewed: [Opportunity], to feed: OpportunityListResponse) -> [Opportunity] {
        guard !reviewed.isEmpty else { return [] }
        let excludedIDs = Set(feed.data.map(\.id)).union(feed.contentRights?.restrictedOpportunityIDs ?? [])
        let publishedPages = Set(feed.data.map(\.sourceUrl))
        return reviewed.filter { !excludedIDs.contains($0.id) && !publishedPages.contains($0.sourceUrl) }
    }
}

enum LocalOpportunitySnapshot {
    /// Decodes the retained feed without applying a hunt. Keeping this separate
    /// lets the store do disk I/O and JSON decoding off the main actor, then
    /// instantly re-filter the same complete set when a user edits a search.
    static func loadFull(now: Date = .now) throws -> OpportunityListResponse {
        guard let url = AppResources.url(forResource: "opportunities", withExtension: "json") else {
            throw APIError.invalidResponse
        }

        let data = try Data(contentsOf: url)
        let response = try JSONDecoder().decode(OpportunityListResponse.self, from: data)
        guard !response.data.isEmpty,
              response.hasValidUniqueIDs,
              response.hasHealthyDeclaredSources,
              response.hasValidPublicationRevision(now: now)
        else {
            throw APIError.invalidResponse
        }
        return OpportunityListResponse(data: response.data, meta: response.meta, sourceHealth: response.sourceHealth,
                                       contentRights: response.contentRights, publicationRevision: response.publicationRevision,
                                       sourceFeedBytes: data)
    }

    static func load(query: String, mode: SearchMode, filters: OpportunityFilters, displayLanguage: AppLanguage = preferredLanguage) throws -> OpportunityListResponse {
        let response = try loadFull()
        let filtered = filter(response.data, query: query, mode: mode, filters: filters, displayLanguage: displayLanguage)
        return OpportunityListResponse(
            data: filtered,
            meta: OpportunityListResponse.Metadata(
                activeCount: filtered.count,
                lastUpdated: response.meta?.lastUpdated
            ),
            publicationRevision: response.publicationRevision
        )
    }

    static func filter(
        _ opportunities: [Opportunity],
        query: String,
        mode: SearchMode,
        filters: OpportunityFilters,
        displayLanguage: AppLanguage = preferredLanguage,
        now: Date = .now,
        preparedSearchIndex: [String: String]? = nil,
        preparedOverlay: PreparedListingOverlay? = nil,
        currentFeedSHA256: String? = nil
    ) -> [Opportunity] {
        let normalizedTerms = normalizedSearchTerms(query)
        let selectedAge = filters.age.trimmingCharacters(in: .whitespacesAndNewlines)
        let isAdultAgeRange = selectedAge == "18+"
        let normalizedAge = Int(selectedAge)

        let filtered = opportunities.filter { opportunity in
            guard !Task.isCancelled else { return false }
            guard opportunity.isExplicitlyFree else { return false }
            guard isCurrentlyAvailable(opportunity, on: now) else { return false }
            guard filters.programSource.includes(sourceURL: opportunity.sourceUrl) else { return false }
            guard filters.region == "All" || opportunity.region == filters.region else { return false }
            guard filters.city.isEmpty || opportunity.city == filters.city else { return false }
            guard filters.category == "All" || opportunity.category == filters.category else { return false }
            if !filters.requiredSupport.isEmpty {
                guard !opportunity.accessibilitySupportUnavailable,
                      opportunity.accessibilitySupport?.matches(filters.requiredSupport,
                        includeOnRequest: filters.includeSupportOnRequest, now: now,
                        venueID: ReviewedAccessibilityVenue.id(for: opportunity)) == true else { return false }
            }
            if !filters.includeNewFinds {
                guard opportunity.isNewFind != true else { return false }
            }
            if isAdultAgeRange || normalizedAge != nil {
                // Published grade or audience rules do not establish ages.
                guard !opportunity.tags.contains(ReviewedOpportunitySupplement.unverifiedAgeTag) else { return false }
            }
            if isAdultAgeRange {
                // "18+" is an adult-program bucket, not the exact age 18.
                // Exclude youth-only listings capped at 18 while retaining
                // open-ended and explicitly adult-compatible ranges.
                guard opportunity.ageMax == nil || opportunity.ageMax! > 18 else { return false }
            } else if let normalizedAge {
                let maxAge = opportunity.ageMax ?? 99
                guard opportunity.ageMin <= normalizedAge, normalizedAge <= maxAge else { return false }
            }
            // Feed language defaults do not establish program delivery language.
            // Ignore legacy selections in all search, hunt and alert matching.
            if filters.hasLocation,
               let latitude = filters.latitude,
               let longitude = filters.longitude {
                guard OpportunityCoordinate.isValid(
                    latitude: opportunity.latitude,
                    longitude: opportunity.longitude
                ), let opportunityLatitude = opportunity.latitude,
                   let opportunityLongitude = opportunity.longitude
                else {
                    return false
                }
                guard distanceKm(fromLatitude: latitude, longitude: longitude, toLatitude: opportunityLatitude, longitude: opportunityLongitude) <= filters.distanceKm else { return false }
            }
            if !normalizedTerms.isEmpty {
                let searchable = preparedSearchIndex?[opportunity.id] ?? searchableText(for: opportunity, language: displayLanguage, overlay: preparedOverlay, feedSHA256: currentFeedSHA256, now: now)
                guard normalizedTerms.allSatisfy({ searchable.contains($0) }) else { return false }
            }
            if filters.blackFocused {
                guard containsAny(opportunity, ["black", "african", "caribbean"], language: displayLanguage) else { return false }
            }
            if filters.girlsFocused {
                guard containsAny(opportunity, ["girl", "girls", "women", "woman", "female"], language: displayLanguage) else { return false }
            }
            if filters.indigenousFocused {
                guard containsAny(opportunity, ["indigenous", "first nations", "metis", "inuit"], language: displayLanguage) else { return false }
            }
            if filters.leadership {
                guard containsAny(opportunity, ["leadership", "leader", "youth council"], language: displayLanguage) else { return false }
            }
            if filters.volunteerHours {
                guard matchesVolunteerHours(opportunity, language: displayLanguage) else { return false }
            }
            if filters.coop {
                guard matchesCoop(opportunity, language: displayLanguage) else { return false }
            }
            if filters.mentorship {
                guard matchesMentorship(opportunity, language: displayLanguage) else { return false }
            }
            if filters.scholarships {
                guard matchesScholarship(opportunity, language: displayLanguage) else { return false }
            }

            // Every non-"All" mode is a high-school pathway surface. Keep its
            // inventory honest by excluding adult-only and younger-child-only
            // listings before applying the mode's existing pathway matcher.
            // Explicit age filters above keep their exact behavior, and the
            // general .all directory remains available to every age range.
            if mode != .all {
                guard isHighSchoolPathwayEligible(opportunity) else { return false }
            }

            switch mode {
            case .all:
                return true
            case .highSchool:
                let tags = searchableTags(for: opportunity, language: displayLanguage)
                return matchesVolunteerHours(opportunity, language: displayLanguage) ||
                    matchesCoop(opportunity, language: displayLanguage) ||
                    matchesMentorship(opportunity, language: displayLanguage) ||
                    matchesScholarship(opportunity, language: displayLanguage) ||
                    tags.contains { tag in
                        Self.isHighSchoolTag(tag)
                    }
            case .volunteer:
                return matchesVolunteerHours(opportunity, language: displayLanguage)
            case .coop:
                return matchesCoop(opportunity, language: displayLanguage)
            case .mentorship:
                return matchesMentorship(opportunity, language: displayLanguage)
            }
        }

        guard !Task.isCancelled else { return [] }
        return sort(
            filtered,
            queryTerms: normalizedTerms,
            filters: filters,
            displayLanguage: displayLanguage,
            overlay: preparedOverlay,
            feedSHA256: currentFeedSHA256,
            now: now
        )
    }

    /// A conservative high-school overlap shared by the High School surface,
    /// its pathway modes, and Home promotion inventory. Programs may start
    /// younger or remain open-ended, but an adult-only 18+ listing is not a
    /// high-school pathway promotion.
    static func isHighSchoolPathwayEligible(_ opportunity: Opportunity) -> Bool {
        guard opportunity.ageMin <= 17 else { return false }
        return opportunity.ageMax.map { $0 >= 14 } ?? true
    }

    private static var preferredLanguage: AppLanguage {
        AppLanguage.preferred()
    }

    static func isCurrentlyAvailable(_ opportunity: Opportunity, on now: Date = .now) -> Bool {
        guard opportunity.status.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "active" else {
            return false
        }

        if let archiveBoundary = archiveBoundary(for: opportunity) {
            return archiveBoundary >= now
        }

        return true
    }

    /// The paired Watch receives this exact boundary with a saved event so the
    /// two surfaces do not disagree about whether an event has become archival.
    static func archiveBoundary(for opportunity: Opportunity) -> Date? {
        guard opportunity.status.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "active" else {
            return .distantPast
        }
        let end = expiryDate(from: opportunity.endDate)
        let deadline = registrationDeadline(for: opportunity)
        switch (deadline, end) {
        case let (.some(deadline), .some(end)):
            return min(deadline, end)
        case let (.some(deadline), .none):
            return deadline
        case let (.none, .some(end)):
            return end
        case (.none, .none):
            return expiryDate(from: opportunity.startDate)
        }
    }

    static func hasDistinctRegistrationDeadline(_ opportunity: Opportunity) -> Bool {
        registrationDeadline(for: opportunity) != nil
    }

    static func isArchived(_ opportunity: Opportunity, on now: Date = .now) -> Bool {
        !isCurrentlyAvailable(opportunity, on: now)
    }

    static func hasPassed(_ value: String?, on now: Date = .now) -> Bool {
        guard let date = expiryDate(from: value) else { return false }
        return date < now
    }

    private static func containsAny(_ opportunity: Opportunity, _ needles: [String], language: AppLanguage) -> Bool {
        let haystack = searchableText(for: opportunity, language: language)
        return needles.map(normalizedText).contains { haystack.contains($0) }
    }

    private static func matchesVolunteerHours(_ opportunity: Opportunity, language: AppLanguage) -> Bool {
        opportunity.volunteerHoursEligible ||
            containsAny(opportunity, ["volunteer hours", "community service", "student volunteer"], language: language)
    }

    private static func matchesCoop(_ opportunity: Opportunity, language: AppLanguage) -> Bool {
        opportunity.coopEligible ||
            containsAny(opportunity, ["co-op", "coop", "shsm", "specialist high skills major", "placement"], language: language)
    }

    private static func matchesMentorship(_ opportunity: Opportunity, language: AppLanguage) -> Bool {
        containsAny(opportunity, ["mentor", "mentorship", "career mentor", "role model"], language: language)
    }

    private static func matchesScholarship(_ opportunity: Opportunity, language: AppLanguage) -> Bool {
        containsAny(opportunity, ["scholarship", "bursary", "grant", "award", "financial aid"], language: language)
    }

    private static func sort(
        _ opportunities: [Opportunity],
        queryTerms: [String],
        filters: OpportunityFilters,
        displayLanguage: AppLanguage,
        overlay: PreparedListingOverlay?,
        feedSHA256: String?,
        now: Date
    ) -> [Opportunity] {
        switch filters.sort {
        case .date:
            return sortedByDate(opportunities, now: now)
        case .distance:
            guard filters.hasLocation,
                  let latitude = filters.latitude,
                  let longitude = filters.longitude
            else {
                return sortedByDate(opportunities, now: now)
            }
            return opportunities.map {
                (opportunity: $0, distance: distanceValue($0, latitude: latitude, longitude: longitude))
            }.sorted { $0.distance < $1.distance }.map(\.opportunity)
        case .relevance:
            guard !queryTerms.isEmpty else {
                return sortedByDate(opportunities, now: now)
            }
            let ranked: [(opportunity: Opportunity, score: Int, date: Date)] = opportunities.map { opportunity in
                let score = relevance(opportunity, queryTerms: queryTerms, language: displayLanguage, overlay: overlay, feedSHA256: feedSHA256, now: now)
                let date = dateValue(opportunity, now: now)
                return (opportunity: opportunity, score: score, date: date)
            }
            let ordered = ranked.sorted { lhs, rhs in
                lhs.score == rhs.score ? lhs.date < rhs.date : lhs.score > rhs.score
            }
            return ordered.map { $0.opportunity }
        }
    }

    /// Parse each record's key once, rather than repeatedly inside O(n log n)
    /// comparisons. Swift's stable sort preserves the source order for ties.
    private static func sortedByDate(_ opportunities: [Opportunity], now: Date) -> [Opportunity] {
        opportunities.map {
            (opportunity: $0, date: dateValue($0, now: now))
        }.sorted { $0.date < $1.date }.map(\.opportunity)
    }

    private static func normalizedSearchTerms(_ query: String) -> [String] {
        normalizedText(query)
            .split(whereSeparator: \.isWhitespace)
            .map(String.init)
    }

    /// The retained feed has validated unique IDs. Build this immutable index
    /// once per feed and display language, off the UI actor, then reuse it.
    static func prepareSearchIndex(_ opportunities: [Opportunity], displayLanguage: AppLanguage, overlay: PreparedListingOverlay? = nil, feedSHA256: String? = nil, now: Date = .now) -> [String: String] {
        var index: [String: String] = [:]
        for opportunity in opportunities {
            guard !Task.isCancelled else { return [:] }
            if index[opportunity.id] == nil {
                index[opportunity.id] = searchableText(for: opportunity, language: displayLanguage, overlay: overlay, feedSHA256: feedSHA256, now: now)
            }
        }
        return index
    }

    private static func searchableText(for opportunity: Opportunity, language: AppLanguage, overlay: PreparedListingOverlay? = nil, feedSHA256: String? = nil, now: Date = .now) -> String {
        let prepared = feedSHA256.flatMap { _ in overlay?.locale == language ? overlay?.resolve(opportunity, now: now) : nil }
        return normalizedText((searchableFields(for: opportunity, language: language) + [prepared?.title, prepared?.description].compactMap { $0 }).joined(separator: " "))
    }

    private static func searchableFields(for opportunity: Opportunity, language: AppLanguage) -> [String] {
        uniqueValues([
            opportunity.localizedTitle(language: language),
            opportunity.title,
            opportunity.localizedOrganization(language: language),
            opportunity.organization,
            opportunity.localizedDescription(language: language),
            opportunity.description,
            searchableSummary(for: opportunity, language: language),
            opportunity.summary ?? "",
            opportunity.localizedCategory(language: language),
            opportunity.category,
            opportunity.localizedCity(language: language),
            opportunity.city,
            opportunity.localizedRegion(language: language),
            opportunity.region
        ] + opportunity.localizedTags(language: language) + opportunity.tags)
    }

    private static func searchableTags(for opportunity: Opportunity, language: AppLanguage) -> [String] {
        uniqueValues(opportunity.localizedTags(language: language) + opportunity.tags)
            .map(normalizedText)
    }

    private static func isHighSchoolTag(_ tag: String) -> Bool {
        let normalized = searchableTagValue(tag)
        let aliases = [
            "teen",
            "high school",
            "shsm",
            "mentor",
            "mentorship",
            "leadership",
            "volunteer",
            "volunteer hours",
            "co op",
            "co-op",
            "coop"
        ]
        return aliases.contains(where: normalized.contains)
    }

    private static func searchableTagValue(_ value: String) -> String {
        normalizedText(
            value
                .replacingOccurrences(of: "-", with: " ")
                .replacingOccurrences(of: "_", with: " ")
                .replacingOccurrences(of: "/", with: " ")
                .replacingOccurrences(of: "&", with: " ")
                .replacingOccurrences(of: ".", with: " ")
        )
    }

    private static func normalizedText(_ value: String) -> String {
        value
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
    }

    private static func dateValue(_ opportunity: Opportunity, now: Date) -> Date {
        let dates = [opportunity.startDate, opportunity.deadline, opportunity.endDate]
            .compactMap(date(from:))
        return dates.first(where: { $0 >= now }) ?? dates.max() ?? .distantFuture
    }

    private static func expiryDate(from value: String?) -> Date? {
        guard let value, let date = date(from: value) else { return nil }
        guard value.count == 10 else { return date }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = gtaTimeZone
        let nextDay = calendar.date(byAdding: .day, value: 1, to: date) ?? date
        return nextDay.addingTimeInterval(-1)
    }

    private static func registrationDeadline(for opportunity: Opportunity) -> Date? {
        guard let deadline = expiryDate(from: opportunity.deadline) else { return nil }
        guard let start = expiryDate(from: opportunity.startDate) else { return deadline }
        return deadline == start ? nil : deadline
    }

    private static func date(from value: String?) -> Date? {
        guard let value, !value.isEmpty else { return nil }
        return dateParser.date(from: value)
    }

    private static let dateParser = OpportunityDateParser()
    private static let gtaTimeZone = TimeZone(identifier: "America/Toronto") ?? TimeZone(secondsFromGMT: -18_000)!

    private static func distanceValue(_ opportunity: Opportunity, latitude: Double, longitude: Double) -> Double {
        guard let opportunityLatitude = opportunity.latitude, let opportunityLongitude = opportunity.longitude else { return .greatestFiniteMagnitude }
        return distanceKm(fromLatitude: latitude, longitude: longitude, toLatitude: opportunityLatitude, longitude: opportunityLongitude)
    }

    private static func distanceKm(fromLatitude latitude: Double, longitude: Double, toLatitude otherLatitude: Double, longitude otherLongitude: Double) -> Double {
        let earthRadiusKm = 6371.0
        let dLat = (otherLatitude - latitude) * .pi / 180
        let dLon = (otherLongitude - longitude) * .pi / 180
        let lat1 = latitude * .pi / 180
        let lat2 = otherLatitude * .pi / 180
        let a = sin(dLat / 2) * sin(dLat / 2) + sin(dLon / 2) * sin(dLon / 2) * cos(lat1) * cos(lat2)
        return earthRadiusKm * 2 * atan2(sqrt(a), sqrt(1 - a))
    }

    private static func relevance(_ opportunity: Opportunity, queryTerms: [String], language: AppLanguage, overlay: PreparedListingOverlay?, feedSHA256: String?, now: Date) -> Int {
        let prepared = feedSHA256.flatMap { _ in overlay?.locale == language ? overlay?.resolve(opportunity, now: now) : nil }
        let preparedFields = [(prepared?.title, 8), (prepared?.description, 2)].compactMap { text, weight in text.map { ($0, weight) } }
        let weightedFields = uniqueWeightedFields([
            (opportunity.localizedTitle(language: language), 8),
            (opportunity.title, 8),
            (opportunity.localizedOrganization(language: language), 5),
            (opportunity.organization, 5),
            (opportunity.localizedCategory(language: language), 4),
            (opportunity.category, 4),
            (opportunity.localizedCity(language: language), 3),
            (opportunity.city, 3),
            (searchableSummary(for: opportunity, language: language), 3),
            (opportunity.summary ?? "", 3),
            (opportunity.localizedDescription(language: language), 2),
            (opportunity.description, 2),
            (opportunity.localizedRegion(language: language), 1),
            (opportunity.region, 1)
        ] + preparedFields + opportunity.localizedTags(language: language).map { ($0, 3) } + opportunity.tags.map { ($0, 3) })

        return weightedFields.reduce(0) { score, field in
            let normalizedField = normalizedText(field.0)
            let fieldScore = queryTerms.reduce(0) { termScore, term in
                normalizedField.contains(term) ? termScore + field.1 : termScore
            }
            return score + fieldScore
        }
    }

    private static func uniqueValues(_ values: [String]) -> [String] {
        var seen = Set<String>()
        return values.compactMap { value in
            let normalized = normalizedText(value)
            guard !normalized.isEmpty, seen.insert(normalized).inserted else { return nil }
            return value
        }
    }

    private static func uniqueWeightedFields(_ fields: [(String, Int)]) -> [(String, Int)] {
        var seen = Set<String>()
        return fields.compactMap { field in
            let normalized = normalizedText(field.0)
            guard !normalized.isEmpty, seen.insert(normalized).inserted else { return nil }
            return field
        }
    }

    private static func searchableSummary(for opportunity: Opportunity, language: AppLanguage) -> String {
        guard language == .en || opportunity.translation(for: language) != nil else {
            return Self.localizedValue([opportunity.summary, opportunity.description], fallback: opportunity.description)
        }
        return opportunity.localizedSummary(language: language)
    }

    private static func localizedValue(_ values: [String?], fallback: String) -> String {
        values.lazy.compactMap { value in
            let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines)
            return (trimmed?.isEmpty == false) ? trimmed : nil
        }.first ?? fallback
    }
}

private final class OpportunityDateParser: @unchecked Sendable {
    private let lock = NSLock()
    private let fractionalISO8601: ISO8601DateFormatter
    private let standardISO8601: ISO8601DateFormatter
    private let dateOnly: DateFormatter
    private struct CachedDate { let value: Date? }
    private var parsedDates: [String: CachedDate] = [:]
    private let maximumCachedDates = 4_096

    init() {
        let fractionalISO8601 = ISO8601DateFormatter()
        fractionalISO8601.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        self.fractionalISO8601 = fractionalISO8601

        let standardISO8601 = ISO8601DateFormatter()
        standardISO8601.formatOptions = [.withInternetDateTime]
        self.standardISO8601 = standardISO8601

        let dateOnly = DateFormatter()
        dateOnly.locale = Locale(identifier: "en_US_POSIX")
        // Date-only opportunity values describe a GTA calendar day, not UTC.
        // Parse them at Toronto midnight so the archive boundary reaches the
        // declared day's local 23:59:59, including daylight-saving changes.
        dateOnly.timeZone = TimeZone(identifier: "America/Toronto")
        dateOnly.dateFormat = "yyyy-MM-dd"
        self.dateOnly = dateOnly
    }

    func date(from value: String) -> Date? {
        lock.lock()
        defer { lock.unlock() }
        if let cached = parsedDates[value] { return cached.value }
        let parsed = fractionalISO8601.date(from: value) ??
            standardISO8601.date(from: value) ??
            dateOnly.date(from: value)
        // Only the deterministic parse is cached, never time-dependent event
        // eligibility. Bound both entry count and key bytes across feed updates.
        if value.utf8.count <= 64 {
            if parsedDates.count >= maximumCachedDates { parsedDates.removeAll(keepingCapacity: true) }
            parsedDates[value] = CachedDate(value: parsed)
        }
        return parsed
    }
}
