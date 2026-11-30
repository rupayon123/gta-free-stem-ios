import XCTest
import Combine
import CoreLocation
import MapKit
import UserNotifications
import SwiftUI
@testable import GTAFreeSTEM
import SwiftData

private func makeAppTestModelContainer() throws -> ModelContainer {
    let configuration = ModelConfiguration(isStoredInMemoryOnly: true)
    let schema = Schema([
        OpportunityCacheRecord.self,
        SavedHuntRecord.self,
        SeenOpportunityRecord.self,
        SavedOpportunityRecord.self
    ])
    return try ModelContainer(for: schema, configurations: configuration)
}

private func bundledSnapshotTestNow() throws -> Date {
    let bundled = try LocalOpportunitySnapshot.loadFull()
    let dataTime = try XCTUnwrap(FeedFreshness.date(from: bundled.meta?.lastUpdated)).addingTimeInterval(3_600)
    let publicationTime = FeedPublicationRevision.date(from: bundled.publicationRevision)?.addingTimeInterval(60) ?? dataTime
    return max(dataTime, publicationTime)
}

final class APIClientTests: XCTestCase {
    @MainActor
    func testNotificationTapRetainsLatestSummaryUntilHandled() throws {
        let router = OpportunityAlertRouter()
        XCTAssertTrue(OpportunityAlertRouter.handles("new-opportunities-20261129"))
        XCTAssertTrue(OpportunityAlertRouter.handles(SystemOpportunityNotificationScheduler.dailyIdentifier))
        XCTAssertFalse(OpportunityAlertRouter.handles("other-notification"))
        router.open()
        let settings = try XCTUnwrap(router.pendingRequest)
        XCTAssertFalse(settings.opensLatestSummary)
        router.open(latestSummary: true)
        let notification = try XCTUnwrap(router.pendingRequest)
        router.consume(settings)
        XCTAssertEqual(router.pendingRequest, notification)
        XCTAssertTrue(notification.opensLatestSummary)
        router.consume(notification)
        XCTAssertNil(router.pendingRequest)
    }

    private func supportProof(category: String = "sensory-friendly", status: String = "provided",
                              scope: String = "activity", checkedAt: String = "2026-11-10T06:33:20.000Z",
                              reviewStatus: String = "approved") -> [String: Any] {
        ["category": category, "status": status, "scope": scope,
         "sourceUrl": "https://example.com/provider-support", "evidenceText": "App-owned sample: provider statement.",
         "checkedAt": checkedAt, "reviewStatus": reviewStatus,
         "conditions": ["Sample: advance booking and provider confirmation required."],
         "requestUrl": "https://example.com/request"]
    }

    private func supportMetadata(_ rows: [[String: Any]]) throws -> AccessibilitySupport {
        try JSONDecoder().decode(AccessibilitySupport.self, from: JSONSerialization.data(withJSONObject: ["schemaVersion": 1, "evidence": rows]))
    }

    func testSupportEvidenceCheckedDateUsesLocaleWithoutChangingStoredInstant() throws {
        let evidence = try XCTUnwrap(supportMetadata([supportProof()]).evidence.first)
        let zone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let english = SupportEvidenceDateDisplay.string(for: evidence.checkedInstant, locale: Locale(identifier: "en_CA"), timeZone: zone)
        let french = SupportEvidenceDateDisplay.string(for: evidence.checkedInstant, locale: Locale(identifier: "fr_CA"), timeZone: zone)
        XCTAssertNotEqual(english, french)
        XCTAssertTrue(english.contains("2026"))
        XCTAssertTrue(french.contains("2026"))
        XCTAssertFalse(english.contains("T06:33:20"))
        XCTAssertEqual(evidence.checkedAt, "2026-11-10T06:33:20.000Z")
    }

    @MainActor
    func testStructuredSupportV1AndUnavailableMarkerSurviveFeedCacheArchiveAndCopies() throws {
        let original = opportunity(id: "support", title: "App-owned sample")
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(original)) as? [String: Any])
        let legacy = try JSONDecoder().decode(Opportunity.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertNil(legacy.accessibilitySupport)
        XCTAssertFalse(legacy.accessibilitySupportUnavailable)
        let metadata = try supportMetadata([supportProof()])
        json["accessibilitySupport"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(metadata))
        let decoded = try JSONDecoder().decode(Opportunity.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertEqual(decoded.accessibilitySupport, metadata)
        let cached = try JSONDecoder().decode(Opportunity.self, from: JSONEncoder().encode(decoded))
        XCTAssertEqual(cached.accessibilitySupport, metadata)
        XCTAssertEqual(cached.replacingStatus(with: "archived").accessibilitySupport, metadata)
        XCTAssertEqual(try SavedOpportunityRecord(opportunity: cached).opportunity?.accessibilitySupport, metadata)
        XCTAssertEqual(APIClient.mergingBundledTranslations([:], into: cached).accessibilitySupport, metadata)
        let malformedValues: [Any] = [["wheelchair"], ["schemaVersion": 2, "evidence": []], NSNull()]
        for malformed in malformedValues {
            json["accessibilitySupport"] = malformed
            let fallback = try JSONDecoder().decode(Opportunity.self, from: JSONSerialization.data(withJSONObject: json))
            XCTAssertEqual(fallback.id, original.id, "Optional bad proof must not discard the base listing")
            XCTAssertNil(fallback.accessibilitySupport)
            XCTAssertTrue(fallback.accessibilitySupportUnavailable)
            let restored = try JSONDecoder().decode(Opportunity.self, from: JSONEncoder().encode(fallback))
            XCTAssertTrue(restored.accessibilitySupportUnavailable)
            XCTAssertTrue(fallback.replacingStatus(with: "archived").accessibilitySupportUnavailable)
            XCTAssertTrue(try SavedOpportunityRecord(opportunity: fallback).opportunity!.accessibilitySupportUnavailable)
            XCTAssertTrue(APIClient.mergingBundledTranslations([:], into: fallback).accessibilitySupportUnavailable)
        }
    }

    func testSupportV1RejectsMalformedUnknownAndUnsafeShape() throws {
        _ = try supportMetadata([supportProof()])
        let invalidFields: [(String, Any)] = [
            ("category", "autism"), ("status", "confirmed"), ("scope", "everything"),
            ("reviewStatus", "auto-approved"), ("sourceUrl", "http://example.com/source"),
            ("sourceUrl", "https://person@example.com/source"), ("sourceUrl", "https://127.0.0.1/source"),
            ("sourceUrl", "https://my.internal/source"), ("evidenceText", "  "),
            ("evidenceText", String(repeating: "x", count: 601)), ("conditions", NSNull()),
            ("conditions", [String(repeating: "x", count: 501)]), ("requestUrl", "file:///tmp/request"),
            ("checkedAt", "2026-02-30T12:00:00.000Z"), ("checkedAt", "2026-11-10"),
            ("checkedAt", "2026-11-10T06:33:20Z"), ("extraSensitiveField", "not allowed")
        ]
        for (key, bad) in invalidFields {
            var row = supportProof(); row[key] = bad
            XCTAssertThrowsError(try supportMetadata([row]), key)
        }
        var venue = supportProof(category: "mobility-wheelchair", scope: "venue")
        XCTAssertThrowsError(try supportMetadata([venue]))
        venue["venue"] = ["id": "sample-exact-venue", "name": "App-owned sample venue"]
        _ = try supportMetadata([venue])
        venue["scope"] = "activity"
        XCTAssertThrowsError(try supportMetadata([venue]), "Venue binding belongs only to venue scope")
    }

    func testSupportDecisionsKeepScopeReviewFreshnessConflictAndRequestsDistinct() throws {
        let now = try XCTUnwrap(AccessibilitySupportEvidence.parseInstant("2026-11-10T06:33:20.000Z"))
        func decision(_ rows: [[String: Any]]) throws -> AccessibilitySupport.Decision {
            try supportMetadata(rows).decision(.sensoryFriendly, scope: "activity", now: now, venueID: nil)
        }
        XCTAssertEqual(try decision([supportProof()]).status, "provided")
        XCTAssertEqual(try decision([supportProof(checkedAt: "2026-10-11T06:33:20.000Z")]).status, "provided")
        XCTAssertEqual(try decision([supportProof(checkedAt: "2026-10-11T06:33:19.999Z")]).reason, "out-of-date")
        XCTAssertEqual(try decision([supportProof(checkedAt: "2026-11-10T06:33:20.001Z")]).reason, "out-of-date")
        XCTAssertEqual(try decision([supportProof(reviewStatus: "hold")]).reason, "unreviewed")
        let mixed = try supportMetadata([supportProof(), supportProof(reviewStatus: "hold")])
        XCTAssertEqual(mixed.displayDecision(for: mixed.evidence[0], now: now, venueID: nil).status, "provided")
        XCTAssertEqual(mixed.displayDecision(for: mixed.evidence[1], now: now, venueID: nil).status, "unknown")
        XCTAssertEqual(try decision([supportProof(), supportProof(status: "not-available")]).reason, "conflicting")
        XCTAssertEqual(try decision([supportProof(), supportProof(checkedAt: "2026-09-01T00:00:00.000Z")]).reason, "out-of-date")
        let request = try supportMetadata([supportProof(status: "on-request", scope: "provider-policy")])
        XCTAssertFalse(request.matches(["sensory-friendly"], includeOnRequest: false, now: now, venueID: nil))
        XCTAssertTrue(request.matches(["sensory-friendly"], includeOnRequest: true, now: now, venueID: nil))
        let negative = try supportMetadata([supportProof(status: "not-available"), supportProof(status: "on-request", scope: "provider-policy")])
        XCTAssertFalse(negative.matches(["sensory-friendly"], includeOnRequest: true, now: now, venueID: nil))
        var venue = supportProof(category: "mobility-wheelchair", scope: "venue")
        venue["venue"] = ["id": "sample-exact-venue", "name": "App-owned sample venue"]
        let scoped = try supportMetadata([venue])
        XCTAssertEqual(scoped.decision(.wheelchair, scope: "venue", now: now, venueID: nil).reason, "venue-unmatched")
        XCTAssertEqual(scoped.decision(.wheelchair, scope: "venue", now: now, venueID: "another-venue").status, "unknown")
        XCTAssertTrue(scoped.matches(["mobility-wheelchair"], includeOnRequest: false, now: now, venueID: "sample-exact-venue"))
        var otherVenue = venue; otherVenue["venue"] = ["id": "another-venue", "name": "Different sample venue"]
        let mixedVenues = try supportMetadata([venue, otherVenue])
        XCTAssertEqual(mixedVenues.displayDecision(for: mixedVenues.evidence[1], now: now, venueID: "sample-exact-venue").status, "unknown")
    }

    func testSupportFilterRequiresAllSelectedEvidenceAndNeverInfersGenericNotes() throws {
        let now = try XCTUnwrap(AccessibilitySupportEvidence.parseInstant("2026-11-10T06:33:20.000Z"))
        func row(_ id: String, proofs: [[String: Any]]) throws -> Opportunity {
            let original = opportunity(id: id, title: "App-owned sample")
            var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(original)) as? [String: Any])
            json["accessibility"] = ["Contact the provider; sensory play; support person."]
            json["accessibilitySupport"] = ["schemaVersion": 1, "evidence": proofs]
            return try JSONDecoder().decode(Opportunity.self, from: JSONSerialization.data(withJSONObject: json))
        }
        let rows = try [row("unknown", proofs: []), row("sensory", proofs: [supportProof()]),
                        row("both", proofs: [supportProof(), supportProof(category: "adapted-inclusive-programme")]),
                        row("request", proofs: [supportProof(status: "on-request", scope: "provider-policy")])]
        var filters = OpportunityFilters()
        func matches() -> Set<String> {
            Set(LocalOpportunitySnapshot.filter(rows, query: "", mode: .all, filters: filters, displayLanguage: .en, now: now).map(\.id))
        }
        XCTAssertEqual(matches(), ["unknown", "sensory", "both", "request"])
        filters.requiredSupport = ["sensory-friendly"]
        XCTAssertTrue(filters.hasActiveFilters)
        XCTAssertEqual(matches(), ["sensory", "both"])
        filters.includeSupportOnRequest = true
        XCTAssertEqual(matches(), ["sensory", "both", "request"])
        filters.requiredSupport.insert("adapted-inclusive-programme")
        XCTAssertEqual(matches(), ["both"])
        filters.requiredSupport.insert("unsupported-future-kind")
        XCTAssertTrue(matches().isEmpty)
    }

    @MainActor
    func testSupportCriteriaMigrateOldFiltersAndPersistWithoutBroadening() async throws {
        var filter = OpportunityFilters()
        filter.city = "Toronto"; filter.age = "10"; filter.blackFocused = true
        var old = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(filter)) as? [String: Any])
        old.removeValue(forKey: "requiredSupport"); old.removeValue(forKey: "includeSupportOnRequest")
        XCTAssertEqual(try JSONDecoder().decode(OpportunityFilters.self, from: JSONSerialization.data(withJSONObject: old)), filter)
        old["requiredSupport"] = "mobility-wheelchair"
        XCTAssertThrowsError(try JSONDecoder().decode(OpportunityFilters.self, from: JSONSerialization.data(withJSONObject: old)))
        filter.requiredSupport = ["sensory-friendly", "support-person"]; filter.includeSupportOnRequest = true
        let saved = NamedSavedSearch(id: UUID(), name: "Support choices", criteria: NamedSearchCriteria(query: "", mode: .all, filters: filter))
        XCTAssertEqual(try JSONDecoder().decode(NamedSearchArchive.self, from: JSONEncoder().encode(NamedSearchArchive(searches: [saved]))).searches, [saved])
        let container = try makeAppTestModelContainer(); let context = ModelContext(container)
        let record = SavedHuntRecord(cacheKey: "last-hunt", query: "", mode: .all, filters: filter)
        context.insert(record); try context.save()
        let fetched = try XCTUnwrap(context.fetch(FetchDescriptor<SavedHuntRecord>()).first)
        XCTAssertEqual(fetched.requiredSupportSelection, filter.requiredSupport)
        XCTAssertEqual(fetched.includeSupportOnRequestRawValue, true)
        fetched.requiredSupportRawValue = nil; fetched.includeSupportOnRequestRawValue = nil
        XCTAssertTrue(fetched.requiredSupportSelection.isEmpty)
        fetched.requiredSupportRawValue = "corrupt"
        XCTAssertEqual(fetched.requiredSupportSelection, ["unreadable-saved-support"])
        let suite = "SupportFilterMigration.\(UUID())"; let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = OpportunityStore(api: APIClient(), defaults: defaults)
        await store.restoreLastHuntIfNeeded(in: context)
        XCTAssertEqual(store.filters.requiredSupport, ["unreadable-saved-support"])
        XCTAssertFalse(store.filters.includeSupportOnRequest)
    }

    @MainActor
    func testOnDeviceListingCacheBindsExactSourceAndBoundsMemory() {
        let cache = ListingTranslationCache(limit: 2, byteLimit: 12)
        func key(_ source: String, _ language: String = "fr", _ id: String = "event") -> ListingTranslationKey {
            ListingTranslationKey(listingID: id, source: source, targetLocale: language)
        }
        let original = key("café")
        cache.insert("bonjour", for: original)
        XCTAssertEqual(cache.value(for: original), "bonjour")
        XCTAssertNil(cache.value(for: key("cafe\u{301}")), "Canonical equivalence must not hide changed source bytes")
        XCTAssertNil(cache.value(for: key("café ")))
        XCTAssertNil(cache.value(for: key("café", "yue-Hant")))
        XCTAssertNil(cache.value(for: key("café", "fr", "different")))
        cache.insert("salut", for: key("another"))
        cache.insert("oui", for: key("third"))
        XCTAssertNil(cache.value(for: original))
        XCTAssertEqual(cache.value(for: key("third")), "oui")
        cache.insert(String(repeating: "x", count: 13), for: original)
        XCTAssertNil(cache.value(for: original))
    }

    @MainActor
    func testSourceAccessibilityNotesSurviveFeedCacheArchiveAndTranslationMerge() throws {
        let original = opportunity(id: "notes", title: "Community workshop")
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(original)) as? [String: Any])
        json.removeValue(forKey: "accessibility")
        let legacy = try JSONDecoder().decode(Opportunity.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertEqual(legacy.accessibility, [], "Older feeds and saved records remain readable")

        let notes = ["Step-free entrance; contact the provider.", "  Spaces may be limited.  ", ""]
        json["accessibility"] = notes
        let decoded = try JSONDecoder().decode(Opportunity.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertEqual(decoded.accessibility, notes)
        let cached = try JSONDecoder().decode(Opportunity.self, from: JSONEncoder().encode(decoded))
        XCTAssertEqual(cached.accessibility, notes)
        XCTAssertEqual(cached.replacingStatus(with: "archived").accessibility, notes)
        XCTAssertEqual(try SavedOpportunityRecord(opportunity: cached).opportunity?.accessibility, notes)
        XCTAssertEqual(APIClient.mergingBundledTranslations([:], into: cached).accessibility, notes)

        json["accessibility"] = ["Valid note", 42] as [Any]
        XCTAssertThrowsError(try JSONDecoder().decode(Opportunity.self, from: JSONSerialization.data(withJSONObject: json)))
    }

    func testFullDescriptionBindingRequiresExactIdentityLocaleAndSourceBytes() throws {
        let title = "Science café"
        let description = "First line.\nSecond line. "
        let titleHash = FullDescriptionBinding.hash(title)
        let descriptionHash = FullDescriptionBinding.hash(description)
        let record = FullDescriptionBinding.SourceRecord(
            id: "event-1", organization: "Toronto Public Library",
            sourceURL: "https://tpl.bibliocommons.com/events/123",
            titleSHA256: titleHash, descriptionSHA256: descriptionHash
        )
        let titleEntry = FullDescriptionBinding.Entry(text: "Café scientifique", sourceSegmentCount: 1, translatedSegmentCount: 1, endedNormally: true)
        let descriptionEntry = FullDescriptionBinding.Entry(text: "Première ligne. Deuxième ligne.", sourceSegmentCount: 2, translatedSegmentCount: 2, endedNormally: true)
        let entries = [titleHash: titleEntry, descriptionHash: descriptionEntry]
        func resolve(_ currentDescription: String = description, _ language: AppLanguage = .fr,
                     _ pack: String = "fr", _ url: String = "https://tpl.bibliocommons.com/events/123") -> FullDescriptionBinding.Result? {
            FullDescriptionBinding.resolve(id: "event-1", organization: "Toronto Public Library", sourceURL: url,
                                           title: title, description: currentDescription, requestedLanguage: language,
                                           packLanguage: pack, record: record, entries: entries)
        }
        let matched = try XCTUnwrap(resolve())
        XCTAssertEqual(matched.title, titleEntry.text)
        XCTAssertEqual(matched.description, descriptionEntry.text)
        let edited = try XCTUnwrap(resolve(description + "Updated."))
        XCTAssertEqual(edited.title, titleEntry.text)
        XCTAssertNil(edited.description, "A source edit invalidates only its own field")
        XCTAssertNil(resolve(description.trimmingCharacters(in: .whitespacesAndNewlines))?.description)
        XCTAssertNil(resolve(description, .yue, "zh"), "Cantonese must never use a Mandarin pack")
        XCTAssertNil(resolve(description, .fr, "fr", "https://tpl.bibliocommons.com/events/other"))
        XCTAssertNotEqual(FullDescriptionBinding.hash("é"), FullDescriptionBinding.hash("e\u{301}"))
        let incomplete = [titleHash: titleEntry, descriptionHash: FullDescriptionBinding.Entry(
            text: "Truncated", sourceSegmentCount: 2, translatedSegmentCount: 1, endedNormally: false)]
        XCTAssertNil(FullDescriptionBinding.resolve(id: "event-1", organization: "Toronto Public Library",
                                                     sourceURL: record.sourceURL, title: title, description: description,
                                                     requestedLanguage: .fr, packLanguage: "fr", record: record,
                                                     entries: incomplete)?.description)
    }

    func testWindowRootFactoryCanBeCalledOffMainThread() async {
        let wasMainThread = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                _ = makeAppWindowRoot()
                continuation.resume(returning: Thread.isMainThread)
            }
        }
        XCTAssertFalse(wasMainThread)
    }

    @MainActor
    func testWindowRootBodyCanBeConstructedOnMainActor() {
        MainActor.preconditionIsolated()
        _ = makeAppWindowRoot().body
    }

    func testWindowSceneUsesStatelessFactoryAndSharedStores() throws {
        let path = testRepositoryRoot.appendingPathComponent("GTAFreeSTEM/GTAFreeSTEMApp.swift")
        let source = String(decoding: try Data(contentsOf: path), as: UTF8.self)
        XCTAssertTrue(source.contains("WindowGroup(makeContent: makeAppWindowRoot)"))
        XCTAssertTrue(source.contains(".environmentObject(session)"))
        XCTAssertTrue(source.contains(".environmentObject(opportunities)"))
        let start = try XCTUnwrap(source.range(of: "struct AppWindowRoot: View"))
        let end = try XCTUnwrap(source.range(of: "private struct AppWindowContent: View", range: start.upperBound..<source.endIndex))
        let factoryView = String(source[start.lowerBound..<end.lowerBound])
        XCTAssertFalse(factoryView.contains("@State"))
        XCTAssertFalse(factoryView.contains("@Environment"))
        XCTAssertTrue(factoryView.contains("nonisolated init()"))
    }

    @MainActor
    func testRealCatalogueResponsivenessDiagnostic() throws {
        let clock = { ProcessInfo.processInfo.systemUptime }
        let start = clock()
        let feed = try LocalOpportunitySnapshot.loadFull()
        print("GTA_PERF decode_validate_ms=\((clock()-start)*1000) records=\(feed.data.count)")
        XCTAssertGreaterThan(feed.data.count, 1000)
        let now = max(try XCTUnwrap(FeedFreshness.date(from: feed.meta?.lastUpdated)), FeedPublicationRevision.date(from: feed.publicationRevision) ?? .distantPast).addingTimeInterval(60)
        for pass in 0..<3 {
            for query in ["", "robotics", "library", "volunteer", "science"] {
                let begin = clock()
                let result = LocalOpportunitySnapshot.filter(feed.data, query: query, mode: .all, filters: OpportunityFilters(), now: now)
                print("GTA_PERF pass=\(pass) query=\(query.isEmpty ? "ALL" : query) filter_ms=\((clock()-begin)*1000) results=\(result.count)")
            }
            let begin = clock()
            let modes = HomePathwayInventory.availableModes(in: feed.data, now: now)
            print("GTA_PERF pass=\(pass) home_inventory_ms=\((clock()-begin)*1000) modes=\(modes.count)")
        }
        let indexStart = clock()
        let index = LocalOpportunitySnapshot.prepareSearchIndex(feed.data, displayLanguage: .en)
        print("GTA_PERF prepared_index_build_ms=\((clock()-indexStart)*1000) entries=\(index.count)")
        for query in ["robotics", "library", "volunteer", "science"] {
            let begin = clock()
            let indexed = LocalOpportunitySnapshot.filter(feed.data, query: query, mode: .all, filters: OpportunityFilters(), displayLanguage: .en, now: now, preparedSearchIndex: index)
            print("GTA_PERF indexed_query=\(query) filter_ms=\((clock()-begin)*1000) results=\(indexed.count)")
            let original = LocalOpportunitySnapshot.filter(feed.data, query: query, mode: .all, filters: OpportunityFilters(), displayLanguage: .en, now: now)
            XCTAssertEqual(indexed.map(\.id), original.map(\.id), "Indexing must preserve complete source matches and sort order")
        }
        let begin = clock()
        let bytes = try JSONEncoder().encode(feed)
        print("GTA_PERF cache_encode_ms=\((clock()-begin)*1000) bytes=\(bytes.count)")
    }

    @MainActor
    func testLargeCatalogueCacheEncodingKeepsUIResponsiveAndHonorsCancellation() async throws {
        let feed = try await Task.detached { try LocalOpportunitySnapshot.loadFull() }.value
        XCTAssertGreaterThan(feed.data.count, 1_000)
        var beats = 0
        var maximumGap = 0.0
        let heartbeat = Task { @MainActor in
            var previous = ProcessInfo.processInfo.systemUptime
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 10_000_000)
                let current = ProcessInfo.processInfo.systemUptime
                maximumGap = max(maximumGap, current - previous)
                previous = current
                beats += 1
            }
        }
        defer { heartbeat.cancel() }
        await Task.yield()
        let encoded = await OpportunityStore.encodeCachePayload(feed, limit: 10_000_000)
        let payload = try XCTUnwrap(encoded)
        let restored = try await Task.detached { try JSONDecoder().decode(OpportunityListResponse.self, from: payload) }.value
        print("GTA_PERF cache_heartbeat_max_gap_ms=\(maximumGap * 1_000) heartbeat_count=\(beats) encoded_bytes=\(payload.count)")
        XCTAssertEqual(restored.data.map(\.id), feed.data.map(\.id))
        XCTAssertEqual(payload, feed.sourceFeedBytes, "The cached payload must preserve exact accepted feed bytes")
        // An already retained immutable payload can return before the first
        // heartbeat; when work lasts longer, the gap still bounds UI stalls.
        XCTAssertLessThan(maximumGap, 0.75, "Cache encoding must not stall the UI actor")
        let cancelled = Task { await OpportunityStore.encodeCachePayload(feed, limit: 10_000_000) }
        cancelled.cancel()
        let cancelledPayload = await cancelled.value
        XCTAssertNil(cancelledPayload)
        let tooSmall = await OpportunityStore.encodeCachePayload(feed, limit: 1)
        XCTAssertNil(tooSmall)
    }

    @MainActor
    func testRealCataloguePreparationKeepsTheMainActorResponsiveAndLatestQueryWins() async throws {
        let now = try bundledSnapshotTestNow()
        let suite = "GTAFreeSTEMTests.Responsiveness.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = OpportunityStore(api: APIClient(), defaults: defaults, now: { now })
        var beats = 0
        var maximumGap = 0.0
        let heartbeat = Task { @MainActor in
            var last = ProcessInfo.processInfo.systemUptime
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 10_000_000)
                let current = ProcessInfo.processInfo.systemUptime
                maximumGap = max(maximumGap, current - last)
                last = current
                beats += 1
            }
        }
        defer { heartbeat.cancel() }
        await Task.yield()
        let ready = await store.prepareInitialSnapshot(cache: nil)
        XCTAssertTrue(ready)
        try await Task.sleep(nanoseconds: 20_000_000)
        print("GTA_PERF actual_store_main_actor_max_gap_ms=\(maximumGap*1000) heartbeat_count=\(beats)")
        XCTAssertGreaterThan(beats, 5, "The UI actor must run during catalogue preparation")
        XCTAssertLessThan(maximumGap, 0.75, "Catalogue work must not block UI interactions for a second")
        store.query = "robotics"
        let earlierSearch = Task { @MainActor in await store.prepareInitialSnapshot(cache: nil) }
        await Task.yield()
        store.query = "volunteer"
        let latestSearch = Task { @MainActor in await store.prepareInitialSnapshot(cache: nil) }
        _ = await earlierSearch.value
        _ = await latestSearch.value
        let expected = try await Task.detached(priority: .userInitiated) {
            try LocalOpportunitySnapshot.loadFull().data
        }.value
        let expectedIDs = await Task.detached(priority: .userInitiated) {
            LocalOpportunitySnapshot.filter(expected, query: "volunteer", mode: .all, filters: OpportunityFilters(), now: now).map(\.id)
        }.value
        let expectedCities = Set(expected.filter {
            $0.isExplicitlyFree && LocalOpportunitySnapshot.isCurrentlyAvailable($0, on: now)
        }.map(\.city)).sorted()
        XCTAssertEqual(store.availableFilterCities, expectedCities)
        let expectedCategories = Set(expected.filter {
            $0.isExplicitlyFree && LocalOpportunitySnapshot.isCurrentlyAvailable($0, on: now)
        }.map(\.category)).sorted()
        XCTAssertEqual(store.availableFilterCategories, expectedCategories,
                       "Home must show categories from the retained full feed even after a narrow search.")
        XCTAssertEqual(store.query, "volunteer")
        XCTAssertEqual(store.opportunities.map(\.id), expectedIDs, "A slower earlier search cannot replace the latest results")
        store.useCurrentLocation(CLLocationCoordinate2D(latitude: 43.6532, longitude: -79.3832))
        store.filters.region = "York"
        store.filters.age = "12"
        store.useCity("Toronto")
        XCTAssertEqual(store.filters.city, "Toronto")
        XCTAssertEqual(store.filters.region, "All")
        XCTAssertNil(store.filters.latitude)
        XCTAssertNil(store.filters.longitude)
        XCTAssertEqual(store.filters.sort, .date)
        XCTAssertEqual(store.filters.age, "12", "Choosing a city preserves the chosen age")
        XCTAssertEqual(store.query, "volunteer")
    }

    private var testRepositoryRoot: URL {
        let fixtureRoot = Bundle(for: APIClientTests.self)
            .resourceURL?
            .appendingPathComponent("SourceFixtures", isDirectory: true)
        guard
            let fixtureRoot,
            FileManager.default.fileExists(
                atPath: fixtureRoot.appendingPathComponent(".complete").path
            )
        else {
            preconditionFailure("The current-source contract fixtures were not staged into the test bundle.")
        }
        return fixtureRoot
    }

    @MainActor
    func testLocalProfilePersistsAcrossLaunchesAndDeletesCleanly() throws {
        let suiteName = "GTAFreeSTEMTests.LocalProfile.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let initial = SessionStore(defaults: defaults, preferredLanguages: ["en"])
        XCTAssertFalse(initial.hasLocalProfile)

        initial.saveLocalProfile(named: "  STEM Explorer  ")
        XCTAssertTrue(initial.hasLocalProfile)
        XCTAssertEqual(initial.displayName, "STEM Explorer")

        let restored = SessionStore(defaults: defaults, preferredLanguages: ["en"])
        XCTAssertTrue(restored.hasLocalProfile)
        XCTAssertEqual(restored.displayName, "STEM Explorer")

        restored.clearLocalProfile()
        XCTAssertFalse(restored.hasLocalProfile)
        XCTAssertEqual(restored.displayName, restored.text("guest"))

        let relaunchedAfterDeletion = SessionStore(defaults: defaults, preferredLanguages: ["en"])
        XCTAssertFalse(relaunchedAfterDeletion.hasLocalProfile)
        XCTAssertEqual(relaunchedAfterDeletion.displayName, relaunchedAfterDeletion.text("guest"))
    }

    @MainActor
    func testBlankLocalProfileNameIsNotSaved() throws {
        let suiteName = "GTAFreeSTEMTests.BlankLocalProfile.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let session = SessionStore(defaults: defaults, preferredLanguages: ["en"])
        session.saveLocalProfile(named: "   \n  ")

        XCTAssertFalse(session.hasLocalProfile)
        XCTAssertEqual(session.displayName, session.text("guest"))
    }

    func testClearProfileActionDoesNotUseTheDestructiveSavedDataPath() throws {
        let repoRoot = testRepositoryRoot
        let source = try String(contentsOf: repoRoot.appendingPathComponent("GTAFreeSTEM/SettingsView.swift"))
        let buttonStart = try XCTUnwrap(source.range(of: "private var signOutButton"))
        let buttonEnd = try XCTUnwrap(source.range(of: "private var deleteAccountButton", range: buttonStart.lowerBound..<source.endIndex))
        let clearButtonSource = String(source[buttonStart.lowerBound..<buttonEnd.lowerBound])

        XCTAssertTrue(clearButtonSource.contains("clearLocalProfileOnly()"))
        XCTAssertFalse(clearButtonSource.contains("clearLocalProfileAndSaves()"))
    }

    func testGuestSettingsExposeBulkPersonalDataDeletion() throws {
        let repoRoot = testRepositoryRoot
        let source = try String(contentsOf: repoRoot.appendingPathComponent("GTAFreeSTEM/SettingsView.swift"))
        let accountCardStart = try XCTUnwrap(source.range(of: "private var accountCard"))
        let accountCardEnd = try XCTUnwrap(
            source.range(of: "private var signOutButton", range: accountCardStart.lowerBound..<source.endIndex)
        )
        let accountCardSource = String(source[accountCardStart.lowerBound..<accountCardEnd.lowerBound])

        XCTAssertTrue(
            accountCardSource.contains("guestDataDeletionButton"),
            "Guests can save opportunities and hunt history, so Settings must expose their bulk deletion action without requiring a profile."
        )
        XCTAssertTrue(source.contains("private var guestDataDeletionButton"))
        XCTAssertTrue(source.contains("session.text(\"deleteLocalData\")"))
        XCTAssertTrue(source.contains("\"localDataDeleted\""))
    }

    func testProfileDeletionCopyDisclosesHuntHistoryInEveryLanguage() throws {
        let historyTermsByLanguage = [
            "en": "hunt history",
            "fr": "historique de recherche",
            "zh": "搜索记录",
            "yue": "搜尋記錄",
            "pa": "ਖੋਜ ਇਤਿਹਾਸ",
            "ur": "تلاش کی سرگزشت",
            "ta": "தேடல் வரலா",
            "tl": "kasaysayan ng paghahanap",
            "es": "historial de busqueda",
            "ar": "سجل البحث",
            "fa": "سابقه جستجو",
            "hi": "खोज इतिहास",
            "pt": "historico de pesquisa",
            "gu": "શોધ ઇતિહાસ",
            "bn": "অনুসন্ধানের ইতিহাস",
            "ja": "検索履歴",
            "ko": "검색 기록",
            "hu": "keresési előzmények"
        ]

        let url = try XCTUnwrap(AppResources.url(forResource: "app_strings", withExtension: "json"))
        let data = try Data(contentsOf: url)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])

        for language in AppLanguage.allCases {
            let strings = try XCTUnwrap(json[language.rawValue] as? [String: String])
            let historyTerm = try XCTUnwrap(historyTermsByLanguage[language.rawValue])
            for key in ["deleteAccountConfirmation", "accountDeleted"] {
                let value = try XCTUnwrap(strings[key])
                XCTAssertTrue(
                    value.lowercased().contains(historyTerm.lowercased()),
                    "\(language.rawValue).\(key) must disclose that hunt/search history is deleted."
                )
            }
        }

        let repoRoot = testRepositoryRoot
        let source = try String(contentsOf: repoRoot.appendingPathComponent("GTAFreeSTEM/SettingsView.swift"))
        XCTAssertTrue(source.contains("session.hasLocalProfile ? \"deleteAccountConfirmation\" : \"deleteLocalData\""))
        XCTAssertTrue(source.contains("session.hasLocalProfile ? \"deleteAccount\" : \"deleteLocalData\""))
    }

    func testOpportunityDecodesFromRailsPayload() throws {
        let json = """
        {
          "data": [{
            "id": "tpl-1",
            "title": "Robotics Club",
            "organization": "Public Library",
            "description": "Build robots.",
            "summary": "Build robots.",
            "category": "Coding & Robotics",
            "city": "Toronto",
            "region": "Toronto",
            "address": "100 Queen St W",
            "latitude": 43.65,
            "longitude": -79.38,
            "startDate": "2026-06-20T12:00:00Z",
            "endDate": null,
            "deadline": null,
            "ageMin": 12,
            "ageMax": 18,
            "language": ["en"],
            "cost": "Free to join",
            "sourceUrl": "https://example.com",
            "registrationUrl": "https://example.com/register",
            "status": "active",
            "volunteerHoursEligible": true,
            "coopEligible": false,
            "tags": ["robotics"]
          }],
          "meta": { "activeCount": 1, "lastUpdated": "2026-06-12T00:00:00Z" }
        }
        """.data(using: .utf8)!

        let payload = try JSONDecoder().decode(OpportunityListResponse.self, from: json)
        XCTAssertEqual(payload.data.first?.title, "Robotics Club")
        XCTAssertEqual(payload.meta?.activeCount, 1)
    }

    func testOpportunityDecodesFromSharedPublicFeed() throws {
        let json = """
        {
          "name": "GTA FREE STEM Opportunities public feed",
          "schemaVersion": 1,
          "count": 1,
          "lastDataChange": "2026-06-12",
          "opportunities": [{
            "id": "feed-1",
            "title": "Library Coding Lab",
            "organization": "Public Library",
            "description": "Free coding workshop.",
            "category": "Coding & Robotics",
            "city": "Markham",
            "region": "York",
            "ageMin": 8,
            "ageMax": 12,
            "language": ["en"],
            "cost": "Free",
            "sourceUrl": "https://example.com",
            "status": "active",
            "tags": ["coding"],
            "volunteerHoursEligible": false,
            "coopEligible": false
          }]
        }
        """.data(using: .utf8)!

        let payload = try JSONDecoder().decode(OpportunityListResponse.self, from: json)
        XCTAssertEqual(payload.data.first?.title, "Library Coding Lab")
        XCTAssertEqual(payload.meta?.activeCount, 1)
        XCTAssertEqual(payload.meta?.lastUpdated, "2026-06-12")
    }

    func testLaunchUsesBrandedStoryboardInsteadOfBlankGeneratedScreen() throws {
        let repoRoot = testRepositoryRoot
        let project = try String(contentsOf: repoRoot.appendingPathComponent("project.yml"))
        let info = try String(contentsOf: repoRoot.appendingPathComponent("GTAFreeSTEM/Info.plist"))

        XCTAssertTrue(project.contains("UILaunchStoryboardName: LaunchScreen"))
        XCTAssertTrue(info.contains("<key>UILaunchStoryboardName</key>"))
        XCTAssertFalse(info.contains("<key>UILaunchScreen</key>"))
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: repoRoot.appendingPathComponent("GTAFreeSTEM/LaunchScreen.storyboard").path)
        )
    }

    func testLaunchStoryboardAvoidsDuplicateAnimatedContentDuringHandoff() throws {
        let repoRoot = testRepositoryRoot
        let launchStoryboard = try String(contentsOf: repoRoot.appendingPathComponent("GTAFreeSTEM/LaunchScreen.storyboard"))
        let appSource = try String(contentsOf: repoRoot.appendingPathComponent("GTAFreeSTEM/GTAFreeSTEMApp.swift"))

        XCTAssertTrue(launchStoryboard.contains("image=\"Logo\""))
        XCTAssertTrue(launchStoryboard.contains("constant=\"220\" id=\"launchLogoWidth\""))
        XCTAssertTrue(launchStoryboard.contains("constant=\"220\" id=\"launchLogoHeight\""))
        XCTAssertTrue(launchStoryboard.contains("constant=\"-38\" id=\"launchLogoCenterY\""))
        XCTAssertFalse(launchStoryboard.contains("launchTitle"))
        XCTAssertFalse(launchStoryboard.contains("launchSubtitle"))
        XCTAssertFalse(launchStoryboard.contains("launchProgress"))
        XCTAssertTrue(appSource.contains("private static let heroLogoSize: CGFloat = 220"))
        XCTAssertTrue(appSource.contains("LaunchScienceField("))
        XCTAssertTrue(appSource.contains("LaunchProgressPanel("))
        XCTAssertTrue(appSource.contains("TimelineView(.animation"))
        XCTAssertTrue(appSource.contains("real progress bar is a sibling"))
        XCTAssertTrue(appSource.contains("LaunchScanTrack(progress: progress"))
        XCTAssertTrue(appSource.contains("let usesHorizontalLayout = proxy.size.width > proxy.size.height"))
        XCTAssertTrue(appSource.contains("dynamicTypeSize.isAccessibilitySize"))
        XCTAssertTrue(appSource.contains(".lineLimit(dynamicTypeSize.isAccessibilitySize ? 3 : 2)"))
        XCTAssertTrue(appSource.contains("loadingText: session.text(\"preparingOpportunities\")"))
        XCTAssertFalse(appSource.contains("loadingText: session.text(\"checkingLiveSources\")"))
        XCTAssertTrue(appSource.contains("reduceMotion ? nil : .spring(response: 0.72, dampingFraction: 0.78)"))
        XCTAssertTrue(appSource.contains(".frame(maxWidth: .infinity)"))
        XCTAssertTrue(appSource.contains(".frame(height: 14)"))
        XCTAssertFalse(appSource.contains("Text(title)"))
        XCTAssertFalse(appSource.contains("detailsCenterY"))
        XCTAssertFalse(appSource.contains(".frame(width: 228, height: 12)"))
        XCTAssertFalse(appSource.contains(".animation(reduceMotion ? nil : .smooth(duration: 0.32), value: progress)"))
        XCTAssertFalse(appSource.contains("gearsPresented ?"))
        XCTAssertFalse(appSource.contains("scaleEffect(hasAppeared ? 1 : 0.84)"))
    }

    func testLaunchProgressCompletesAfterTheInitialSnapshotIsPrepared() throws {
        let repoRoot = testRepositoryRoot
        let appSource = try String(contentsOf: repoRoot.appendingPathComponent("GTAFreeSTEM/GTAFreeSTEMApp.swift"))
        let storeSource = try String(contentsOf: repoRoot.appendingPathComponent("GTAFreeSTEM/OpportunityStore.swift"))

        let snapshotOffset = try XCTUnwrap(
            appSource.range(of: "opportunities.prepareInitialSnapshot(cache: context)")
        ).lowerBound
        let completionOffset = try XCTUnwrap(
            appSource.range(of: "launchProgress = 1")
        ).lowerBound
        let handoffOffset = try XCTUnwrap(
            appSource.range(of: "isShowingLaunchExperience = false")
        ).lowerBound
        let launchTaskStart = try XCTUnwrap(
            appSource.range(of: "guard isShowingLaunchExperience else { return }")
        ).lowerBound
        let launchTask = String(appSource[launchTaskStart...handoffOffset])

        XCTAssertLessThan(
            appSource.distance(from: appSource.startIndex, to: snapshotOffset),
            appSource.distance(from: appSource.startIndex, to: completionOffset),
            "The launch bar must not complete until a usable local snapshot is prepared."
        )
        XCTAssertLessThan(
            appSource.distance(from: appSource.startIndex, to: completionOffset),
            appSource.distance(from: appSource.startIndex, to: handoffOffset),
            "The launch bar should finish immediately before interactive content is shown."
        )
        XCTAssertTrue(appSource.contains("progress: displayedProgress"))
        XCTAssertTrue(appSource.contains("LaunchScanTrack(progress: progress"))
        XCTAssertTrue(appSource.contains("max(displayedProgress, boundedProgress)"))
        XCTAssertTrue(appSource.contains("accessibilityIdentifier(\"launch-progress\")"))
        XCTAssertTrue(appSource.contains(".accessibilityValue(\"\\(Int((displayedProgress * 100).rounded()))%\")"))
        XCTAssertTrue(storeSource.contains("Task.detached(priority: .userInitiated)"))
        XCTAssertTrue(storeSource.contains("decodeCachedFullResponse"))
        XCTAssertTrue(storeSource.contains("guard let payload = cachedPayload(from: context)"))
        XCTAssertTrue(
            storeSource.contains("guard let cached = await Self.decodeCachedFullResponse(payload, now: self.now())"),
            "A repeat launch must copy the SwiftData payload on the main actor and decode it off-main so loader motion stays responsive."
        )
        XCTAssertFalse(appSource.contains("scanPosition"))
        XCTAssertFalse(appSource.contains("LaunchScanTrack(position:"))
        XCTAssertFalse(appSource.contains("launchExperienceDuration"))
        XCTAssertFalse(
            launchTask.contains("await opportunities.refresh"),
            "Launch must hand off to an interactive shell instead of waiting on a possibly unavailable network."
        )
        XCTAssertTrue(
            launchTask.contains("600_000_000"),
            "The completed loading state should remain visible for one short handoff beat."
        )
        XCTAssertFalse(
            launchTask.contains("360_000_000") || launchTask.contains("320_000_000"),
            "Launch progress should represent readiness instead of staged display delays."
        )
    }

    func testLaunchAndTabAnimationsHonorReduceMotionAndLaunchUsesStoredDirection() throws {
        let repoRoot = testRepositoryRoot
        let appSource = try String(contentsOf: repoRoot.appendingPathComponent("GTAFreeSTEM/GTAFreeSTEMApp.swift"))
        let contentSource = try String(contentsOf: repoRoot.appendingPathComponent("GTAFreeSTEM/ContentView.swift"))

        XCTAssertTrue(appSource.contains("withAnimation(reduceMotion ? nil : .easeOut(duration: 0.24))"))
        XCTAssertTrue(appSource.contains("withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.24))"))
        XCTAssertTrue(appSource.contains("withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.32))"))
        XCTAssertTrue(appSource.contains("withAnimation(reduceMotion ? nil : .easeOut(duration: 0.26))"))
        XCTAssertTrue(contentSource.contains(".animation(reduceMotion ? nil : .easeInOut(duration: 0.20), value: selectedTab)"))
        let designSource = try String(contentsOf: repoRoot.appendingPathComponent("GTAFreeSTEM/DesignSystem.swift"))
        XCTAssertTrue(contentSource.contains(".buttonStyle(SpringPressButtonStyle())"))
        let pressStyle = try XCTUnwrap(designSource.range(of: "struct SpringPressButtonStyle: ButtonStyle"))
        let pressSource = String(designSource[pressStyle.lowerBound...].prefix(800))
        XCTAssertTrue(pressSource.contains("@Environment(\\.accessibilityReduceMotion)"))
        XCTAssertTrue(pressSource.contains("configuration.isPressed && !reduceMotion"))
        XCTAssertTrue(pressSource.contains(".animation(reduceMotion ? nil : .spring("))

        let launchBranch = try XCTUnwrap(appSource.range(of: "if isShowingLaunchExperience"))
        let localeEnvironment = try XCTUnwrap(appSource.range(of: ".environment(\\.locale"))
        let layoutEnvironment = try XCTUnwrap(appSource.range(of: ".environment(\\.layoutDirection"))
        XCTAssertLessThan(launchBranch.lowerBound, localeEnvironment.lowerBound)
        XCTAssertLessThan(launchBranch.lowerBound, layoutEnvironment.lowerBound)
        XCTAssertTrue(appSource.contains("Locale(identifier: session.language.localeIdentifier)"))
        XCTAssertTrue(appSource.contains("session.language.layoutDirection"))
    }

    func testScreenshotQueryLaunchOptionIsExplicitAndSafe() {
        XCTAssertEqual(
            AppLaunchConfiguration.screenshotQuery(arguments: ["GTAFreeSTEM", "-start-opportunities", "-screenshot-query", "robotics"]),
            "robotics"
        )
        XCTAssertEqual(
            AppLaunchConfiguration.screenshotQuery(arguments: ["GTAFreeSTEM", "-SCREENSHOT-QUERY", " STEM clubs "]),
            "STEM clubs"
        )
        XCTAssertEqual(
            AppLaunchConfiguration.screenshotQuery(
                arguments: ["GTAFreeSTEM"],
                environment: [AppLaunchConfiguration.screenshotQueryEnvironmentKey: " robotics "]
            ),
            "robotics"
        )
        XCTAssertNil(AppLaunchConfiguration.screenshotQuery(arguments: ["GTAFreeSTEM", "-screenshot-query"]))
        XCTAssertNil(AppLaunchConfiguration.screenshotQuery(arguments: ["GTAFreeSTEM", "-screenshot-query", "   "]))
    }

    func testScreenshotCaptureModeRequiresAnExplicitEnvironmentFlag() {
        XCTAssertEqual(AppLaunchConfiguration.screenshotReadyNonceEnvironmentKey, "GTA_FREE_STEM_SCREENSHOT_READY_NONCE")
        XCTAssertEqual(AppLaunchConfiguration.screenshotReadyMarkerFilename, "gta-free-stem-screenshot-ready")
        XCTAssertEqual(AppLaunchConfiguration.screenshotModeArgument, "-screenshot-mode")
        XCTAssertEqual(AppLaunchConfiguration.screenshotReadyNonceArgument, "-screenshot-ready-nonce")
        XCTAssertTrue(
            AppLaunchConfiguration.isScreenshotCapture(
                environment: [AppLaunchConfiguration.screenshotModeEnvironmentKey: "1"]
            )
        )
        XCTAssertTrue(
            AppLaunchConfiguration.isScreenshotCapture(
                environment: [AppLaunchConfiguration.screenshotModeEnvironmentKey: " TRUE "]
            )
        )
        XCTAssertFalse(AppLaunchConfiguration.isScreenshotCapture(environment: [:]))
        XCTAssertTrue(
            AppLaunchConfiguration.isScreenshotCapture(arguments: ["GTAFreeSTEM", "-screenshot-mode"])
        )
        XCTAssertFalse(
            AppLaunchConfiguration.isScreenshotCapture(
                environment: [AppLaunchConfiguration.screenshotModeEnvironmentKey: "0"]
            )
        )
    }

    @MainActor
    func testScreenshotSnapshotUsesOnlyAppOwnedSampleListingsWithoutStartingNetwork() async {
        URLProtocolStub.reset()
        defer { URLProtocolStub.reset() }

        let feedURL = URL(string: "https://example.com/opportunities.json")!
        let client = APIClient(feedURL: feedURL, session: makeURLSessionForStub())
        let store = OpportunityStore(api: client)

        let isReady = await store.prepareScreenshotSnapshot()

        XCTAssertTrue(isReady)
        XCTAssertNotNil(store.lastUpdated)
        XCTAssertEqual(store.dataSourceLabel, .previewDatabase)
        XCTAssertEqual(store.huntPhase, .cached)
        XCTAssertFalse(store.isLoading)
        XCTAssertEqual(URLProtocolStub.requestCount, 0)
        XCTAssertEqual(store.opportunities.count, 4)
        XCTAssertTrue(store.opportunities.allSatisfy { $0.title.hasPrefix("Sample:") })
        XCTAssertTrue(store.opportunities.allSatisfy { $0.organization == "GTA FREE STEM Sample Studio" })
        XCTAssertTrue(store.opportunities.allSatisfy { $0.sourceUrl == "https://gta-free-stem.pages.dev/support/" })
        XCTAssertFalse(store.opportunities.contains { $0.organization.contains("Library") })
    }

    func testDefaultClientUsesTheCurrentPublicFeedSource() {
        let client = APIClient()

        XCTAssertEqual(client.feedURL, APIClient.primaryPublicFeedURL)
        XCTAssertEqual(client.feedURL.host, "raw.githubusercontent.com")
        XCTAssertEqual(APIClient.fallbackPublicFeedURL.host, "cdn.jsdelivr.net")
        XCTAssertTrue(client.feedURL.path.hasSuffix("/public/opportunities-v2.json"))
        XCTAssertTrue(APIClient.fallbackPublicFeedURL.path.hasSuffix("/public/opportunities-v2.json"))
    }

    func testAPIClientAcceptsAProductionSizedPublicFeed() async throws {
        URLProtocolStub.reset()
        defer { URLProtocolStub.reset() }

        let feedURL = URL(string: "https://example.com/opportunities.json")!
        let session = makeURLSessionForStub()
        let client = APIClient(feedURL: feedURL, session: session)
        let largeDescription = String(repeating: "fresh STEM opportunity ", count: 260_000)
        let rightsTimestamp = currentFeedTimestamp()
        let payload = try JSONEncoder().encode(
            OpportunityListResponse(
                data: [
                    approvedProviderOpportunity(
                        id: "production-sized",
                        title: "Production Feed",
                        description: largeDescription
                    )
                ],
                meta: OpportunityListResponse.Metadata(activeCount: 1, lastUpdated: currentFeedTimestamp()),
                sourceHealth: sourceHealth(publishedCount: 1),
                contentRights: OpportunityListResponse.ContentRights(
                    termsVerifiedAt: rightsTimestamp,
                    sources: [
                        approvedProviderRightsSource(
                            records: 1,
                            termsVerifiedAt: rightsTimestamp
                        )
                    ],
                    restrictedOpportunityIDs: []
                )
            )
        )

        XCTAssertGreaterThan(payload.count, 5_000_000)
        URLProtocolStub.register(responseFor: feedURL, statusCode: 200, body: payload)

        let response = try await client.opportunities(query: "", mode: .all, filters: OpportunityFilters())
        XCTAssertEqual(response.data.map(\.id), ["production-sized"])
    }

    func testFreshnessPolicyRejectsMissingMalformedFutureAndStaleMetadata() {
        let now = FeedFreshness.date(from: "2026-08-06T12:00:00Z")!
        let boundary = ISO8601DateFormatter().string(from: now.addingTimeInterval(-FeedFreshness.maximumRemoteFeedAge))
        let justOverBoundary = ISO8601DateFormatter().string(from: now.addingTimeInterval(-FeedFreshness.maximumRemoteFeedAge - 1))
        let future = ISO8601DateFormatter().string(from: now.addingTimeInterval(1))

        XCTAssertTrue(FeedFreshness.isCurrent(boundary, now: now))
        XCTAssertFalse(FeedFreshness.isCurrent(justOverBoundary, now: now))
        XCTAssertFalse(FeedFreshness.isCurrent(nil, now: now))
        XCTAssertFalse(FeedFreshness.isCurrent("not-a-date", now: now))
        XCTAssertFalse(FeedFreshness.isCurrent(future, now: now))
    }

    func testSourceHealthRejectsZeroSuccessAndInvalidThresholds() throws {
        let baseline = try encodedFeed(id: "health-validation", lastUpdated: "2026-08-20T12:00:00Z")
        let invalidReports: [(String, [String: Any])] = [
            ("library", ["successfulPages": 0, "pageSuccessRatio": 0, "minimumPageSuccessRatio": 0]),
            ("library", ["minimumPageSuccessRatio": -0.1]),
            ("library", ["minimumPageSuccessRatio": 1.1, "pageSuccessRatio": 1.1]),
            ("library", ["pageSuccessRatio": 1.1]),
            ("library", ["minimumAcceptedListings": 0]),
            ("library", ["minimumAcceptedListings": -1]),
            ("discovery", ["successfulSources": 0, "sourceSuccessRatio": 0, "minimumSourceSuccessRatio": 0]),
            ("discovery", ["minimumSourceSuccessRatio": -0.1]),
            ("discovery", ["minimumSourceSuccessRatio": 1.1, "sourceSuccessRatio": 1.1]),
            ("discovery", ["sourceSuccessRatio": 1.1])
        ]

        for (section, changes) in invalidReports {
            var envelope = try XCTUnwrap(JSONSerialization.jsonObject(with: baseline) as? [String: Any])
            var health = try XCTUnwrap(envelope["sourceHealth"] as? [String: Any])
            var report = try XCTUnwrap(health[section] as? [String: Any])
            report.merge(changes) { _, replacement in replacement }
            health[section] = report
            envelope["sourceHealth"] = health
            let response = try JSONDecoder().decode(
                OpportunityListResponse.self,
                from: JSONSerialization.data(withJSONObject: envelope)
            )

            XCTAssertFalse(response.hasHealthyDeclaredSources, "Invalid \(section) report: \(changes)")
            XCTAssertFalse(response.permitsDestructiveSavedReconciliation)
        }
        let valid = try JSONDecoder().decode(OpportunityListResponse.self, from: baseline)
        XCTAssertTrue(valid.hasHealthyDeclaredSources)
    }

    func testChunkedOversizedFeedCancelsBeforeEOFAndUsesFallback() async throws {
        URLProtocolStub.reset()
        defer { URLProtocolStub.reset() }
        let now = FeedFreshness.date(from: "2026-08-20T12:00:00Z")!
        let primary = URL(string: "https://primary.example/chunked.json")!
        let fallback = URL(string: "https://fallback.example/chunked.json")!
        let client = APIClient(feedURL: primary, fallbackFeedURLs: [fallback], session: makeURLSessionForStub(), now: { now })
        URLProtocolStub.register(
            responseFor: primary,
            chunks: Array(repeating: Data(repeating: 32, count: 2_000_000), count: 5) + [Data([32])],
            holdCompletion: true
        )
        URLProtocolStub.register(responseFor: fallback, statusCode: 200, body: try encodedFeed(id: "bounded-fallback", lastUpdated: "2026-08-20T12:00:00Z"))
        let finished = expectation(description: "Oversized input is rejected without waiting for EOF")
        let request = Task {
            defer { finished.fulfill() }
            return try await client.opportunityFeed()
        }

        await fulfillment(of: [finished], timeout: 10)
        let stoppedBeforeEOF = URLProtocolStub.stopCount(for: primary) > 0 && !URLProtocolStub.didFinish(for: primary)
        // Release even on failure so a buffering implementation cannot leak a task.
        URLProtocolStub.releaseCompletion(for: primary)
        let response = try await request.value

        XCTAssertTrue(stoppedBeforeEOF)
        XCTAssertEqual(response.data.map(\.id), ["bounded-fallback"])
        XCTAssertEqual(URLProtocolStub.requestCount(for: fallback), 1)
    }

    func testOversizedDeclaredLengthCancelsBeforeReadingBody() async throws {
        URLProtocolStub.reset()
        defer { URLProtocolStub.reset() }
        let now = FeedFreshness.date(from: "2026-08-20T12:00:00Z")!
        let primary = URL(string: "https://primary.example/declared-length.json")!
        let fallback = URL(string: "https://fallback.example/declared-length.json")!
        let client = APIClient(feedURL: primary, fallbackFeedURLs: [fallback], session: makeURLSessionForStub(), now: { now })
        URLProtocolStub.register(responseFor: primary, statusCode: 200, body: Data("unexpected body".utf8), headers: ["Content-Type": "application/json", "Content-Length": "10000001"], holdBody: true)
        URLProtocolStub.register(responseFor: fallback, statusCode: 200, body: try encodedFeed(id: "header-fallback", lastUpdated: "2026-08-20T12:00:00Z"))
        let finished = expectation(description: "Oversized declared length is rejected before the body")
        let request = Task {
            defer { finished.fulfill() }
            return try await client.opportunityFeed()
        }

        await fulfillment(of: [finished], timeout: 5)
        let stoppedBeforeBody = URLProtocolStub.stopCount(for: primary) > 0 && URLProtocolStub.deliveredBytes(for: primary) == 0
        URLProtocolStub.releaseBody(for: primary)
        let response = try await request.value

        XCTAssertTrue(stoppedBeforeBody)
        XCTAssertEqual(response.data.map(\.id), ["header-fallback"])
    }

    func testInsecureFinalResponseURLUsesSecureFallback() async throws {
        URLProtocolStub.reset()
        defer { URLProtocolStub.reset() }
        let now = FeedFreshness.date(from: "2026-08-20T12:00:00Z")!
        let primary = URL(string: "https://primary.example/final-url.json")!
        let fallback = URL(string: "https://fallback.example/final-url.json")!
        let client = APIClient(feedURL: primary, fallbackFeedURLs: [fallback], session: makeURLSessionForStub(), now: { now })
        URLProtocolStub.register(
            responseFor: primary,
            statusCode: 200,
            body: try encodedFeed(id: "insecure-response", lastUpdated: "2026-08-20T12:00:00Z"),
            finalResponseURL: URL(string: "http://primary.example/redirected.json")!
        )
        URLProtocolStub.register(responseFor: fallback, statusCode: 200, body: try encodedFeed(id: "secure-fallback", lastUpdated: "2026-08-20T12:00:00Z"))

        let response = try await client.opportunityFeed()

        XCTAssertEqual(response.data.map(\.id), ["secure-fallback"])
        XCTAssertEqual(URLProtocolStub.requestCount(for: fallback), 1)
    }

    func testCancelledPrimaryRequestDoesNotTryMirror() async throws {
        URLProtocolStub.reset()
        defer { URLProtocolStub.reset() }
        let primary = URL(string: "https://primary.example/cancelled.json")!
        let fallback = URL(string: "https://fallback.example/cancelled.json")!
        let client = APIClient(feedURL: primary, fallbackFeedURLs: [fallback], session: makeURLSessionForStub())
        URLProtocolStub.register(responseFor: primary, errorCode: .cancelled)
        URLProtocolStub.register(responseFor: fallback, statusCode: 200, body: try encodedFeed(id: "must-not-load", lastUpdated: currentFeedTimestamp()))

        do {
            _ = try await client.opportunityFeed()
            XCTFail("Cancellation must propagate without retrieving the mirror.")
        } catch {
            XCTAssertTrue(error is CancellationError || (error as? URLError)?.code == .cancelled)
        }
        XCTAssertEqual(URLProtocolStub.requestCount(for: primary), 1)
        XCTAssertEqual(URLProtocolStub.requestCount(for: fallback), 0)
    }

    func testCancellationBeforeStartingDoesNotCreateARequest() async throws {
        URLProtocolStub.reset()
        defer { URLProtocolStub.reset() }
        let primary = URL(string: "https://primary.example/pre-cancelled.json")!
        let fallback = URL(string: "https://fallback.example/pre-cancelled.json")!
        let client = APIClient(feedURL: primary, fallbackFeedURLs: [fallback], session: makeURLSessionForStub())
        let gate = APIRequestStartGate()
        let request = Task {
            await gate.wait()
            return try await client.opportunityFeed()
        }
        request.cancel()
        await gate.release()
        do {
            _ = try await request.value
            XCTFail("A pre-cancelled operation must not start transport.")
        } catch {
            XCTAssertTrue(error is CancellationError || (error as? URLError)?.code == .cancelled)
        }
        XCTAssertEqual(URLProtocolStub.requestCount, 0)
    }

    func testCancellationAndCompletionRaceFinishesOnceWithoutMirror() async throws {
        URLProtocolStub.reset()
        defer { URLProtocolStub.reset() }
        let now = FeedFreshness.date(from: "2026-08-20T12:00:00Z")!
        for index in 0..<18 {
            let primary = URL(string: "https://primary.example/race-\(index).json")!
            let fallback = URL(string: "https://fallback.example/race-\(index).json")!
            let expectedID = "race-\(index)"
            let client = APIClient(feedURL: primary, fallbackFeedURLs: [fallback], session: makeURLSessionForStub(), now: { now })
            URLProtocolStub.register(responseFor: primary, statusCode: 200, body: try encodedFeed(id: expectedID, lastUpdated: "2026-08-20T12:00:00Z"), holdResponse: true)
            URLProtocolStub.register(responseFor: fallback, statusCode: 200, body: try encodedFeed(id: "must-not-load", lastUpdated: "2026-08-20T12:00:00Z"))
            let finished = expectation(description: "Race \(index) finishes exactly once")
            finished.assertForOverFulfill = true
            let request = Task {
                defer { finished.fulfill() }
                return try await client.opportunityFeed()
            }
            let clock = ContinuousClock()
            let deadline = clock.now.advanced(by: .seconds(3))
            while URLProtocolStub.requestCount(for: primary) == 0 && clock.now < deadline { await Task.yield() }
            XCTAssertEqual(URLProtocolStub.requestCount(for: primary), 1)
            if index % 3 == 0 {
                request.cancel()
                // Keep headers held until cancellation finishes; only the third
                // control intentionally races cancellation with response delivery.
                await fulfillment(of: [finished], timeout: 5)
                URLProtocolStub.releaseResponse(for: primary)
            } else if index % 3 == 1 {
                URLProtocolStub.releaseResponse(for: primary)
                await fulfillment(of: [finished], timeout: 5)
                request.cancel()
            } else {
                await withTaskGroup(of: Void.self) { group in
                    group.addTask { request.cancel() }
                    group.addTask { URLProtocolStub.releaseResponse(for: primary) }
                    await group.waitForAll()
                }
            }
            if index % 3 == 2 { await fulfillment(of: [finished], timeout: 5) }
            do {
                let response = try await request.value
                XCTAssertEqual(response.data.map(\.id), [expectedID])
                XCTAssertNotEqual(index % 3, 0, "Cancellation-first control must not succeed.")
            } catch {
                XCTAssertTrue(error is CancellationError || (error as? URLError)?.code == .cancelled)
                XCTAssertNotEqual(index % 3, 1, "Completion-first control must succeed.")
            }
            XCTAssertEqual(URLProtocolStub.requestCount(for: fallback), 0)
        }
    }

    func testMalformedSuppliedScheduleAndStatusFieldsRejectTheFeed() throws {
        let baseline = try encodedFeed(id: "schedule-validation", lastUpdated: "2026-08-20T12:00:00Z")
        let malformedValues: [(String, Any)] = [
            ("startDate", 123), ("endDate", false), ("deadline", ["date": "2026-08-20"]),
            ("startDate", ""), ("endDate", "not-a-date"), ("deadline", "2026-02-30"),
            ("endDate", "2026-02-30T12:00:00Z"), ("endDate", "2026-08-20T25:00:00Z"),
            ("status", 123), ("status", NSNull()), ("status", "   ")
        ]

        for (field, value) in malformedValues {
            var envelope = try XCTUnwrap(JSONSerialization.jsonObject(with: baseline) as? [String: Any])
            var rows = try XCTUnwrap(envelope["data"] as? [[String: Any]])
            rows[0][field] = value
            envelope["data"] = rows
            let malformed = try JSONSerialization.data(withJSONObject: envelope)

            XCTAssertThrowsError(
                try JSONDecoder().decode(OpportunityListResponse.self, from: malformed),
                "Malformed supplied \(field) must not become an active undated record."
            )
        }
    }

    func testAbsentSchedulesAndValidExpiryValuesRemainSupported() throws {
        let baseline = try encodedFeed(id: "valid-schedule", lastUpdated: "2026-08-20T12:00:00Z")
        var envelope = try XCTUnwrap(JSONSerialization.jsonObject(with: baseline) as? [String: Any])
        var rows = try XCTUnwrap(envelope["data"] as? [[String: Any]])
        for field in ["startDate", "endDate", "deadline", "status"] {
            rows[0].removeValue(forKey: field)
        }
        envelope["data"] = rows
        let absent = try JSONDecoder().decode(
            OpportunityListResponse.self,
            from: JSONSerialization.data(withJSONObject: envelope)
        )
        XCTAssertNil(absent.data.first?.endDate)
        XCTAssertEqual(absent.data.first?.status, "active")

        rows[0]["startDate"] = NSNull()
        rows[0]["deadline"] = NSNull()
        rows[0]["endDate"] = "2026-11-01"
        envelope["data"] = rows
        let dateOnly = try JSONDecoder().decode(
            OpportunityListResponse.self,
            from: JSONSerialization.data(withJSONObject: envelope)
        )
        let event = try XCTUnwrap(dateOnly.data.first)
        XCTAssertNil(event.startDate)
        XCTAssertNil(event.deadline)
        XCTAssertTrue(LocalOpportunitySnapshot.isCurrentlyAvailable(event, on: FeedFreshness.date(from: "2026-11-02T04:59:59Z")!))
        XCTAssertFalse(LocalOpportunitySnapshot.isCurrentlyAvailable(event, on: FeedFreshness.date(from: "2026-11-02T05:00:00Z")!))

        rows[0]["endDate"] = "2026-11-01T01:30:00-04:00"
        envelope["data"] = rows
        let timestamp = try JSONDecoder().decode(
            OpportunityListResponse.self,
            from: JSONSerialization.data(withJSONObject: envelope)
        )
        XCTAssertEqual(timestamp.data.first?.endDate, "2026-11-01T01:30:00-04:00")
        XCTAssertFalse(LocalOpportunitySnapshot.isCurrentlyAvailable(
            try XCTUnwrap(timestamp.data.first), on: FeedFreshness.date(from: "2026-11-01T05:30:01Z")!
        ))

        rows[0]["startDate"] = "2026-11-01T05:30:00.123Z"
        rows[0]["deadline"] = "2026-11-01T05:30:00.123Z"
        rows[0]["endDate"] = "2026-11-03T05:30:00.123Z"
        envelope["data"] = rows
        let ongoing = try JSONDecoder().decode(
            OpportunityListResponse.self,
            from: JSONSerialization.data(withJSONObject: envelope)
        )
        let ongoingEvent = try XCTUnwrap(ongoing.data.first)
        XCTAssertEqual(ongoingEvent.startDate, "2026-11-01T05:30:00.123Z")
        XCTAssertFalse(LocalOpportunitySnapshot.hasDistinctRegistrationDeadline(ongoingEvent))
        XCTAssertTrue(LocalOpportunitySnapshot.isCurrentlyAvailable(ongoingEvent, on: FeedFreshness.date(from: "2026-11-02T12:00:00Z")!))

        rows[0]["status"] = "unknown-future-status"
        envelope["data"] = rows
        let unavailable = try JSONDecoder().decode(
            OpportunityListResponse.self,
            from: JSONSerialization.data(withJSONObject: envelope)
        )
        XCTAssertFalse(LocalOpportunitySnapshot.isCurrentlyAvailable(try XCTUnwrap(unavailable.data.first)))
    }

    func testStalePrimaryFeedUsesFreshFallback() async throws {
        URLProtocolStub.reset()
        defer { URLProtocolStub.reset() }

        let now = FeedFreshness.date(from: "2026-08-06T12:00:00Z")!
        let primary = URL(string: "https://primary.example/opportunities.json")!
        let fallback = URL(string: "https://fallback.example/opportunities.json")!
        let session = makeURLSessionForStub()
        let client = APIClient(feedURL: primary, fallbackFeedURLs: [fallback], session: session, now: { now })
        let stalePayload = try encodedFeed(id: "stale", lastUpdated: "2026-07-01T12:00:00Z")
        let freshPayload = try encodedFeed(id: "fresh", lastUpdated: "2026-08-06T12:00:00Z")

        URLProtocolStub.register(responseFor: primary, statusCode: 200, body: stalePayload)
        URLProtocolStub.register(responseFor: fallback, statusCode: 200, body: freshPayload)

        let response = try await client.opportunityFeed()

        XCTAssertEqual(response.data.map(\.id), ["fresh"])
        XCTAssertEqual(response.sourceFeedBytes, freshPayload, "The accepted fallback must retain its exact original bytes")
        XCTAssertEqual(URLProtocolStub.requestCount, 2)
    }

    func testDuplicatePrimaryFeedIDsUseFreshFallback() async throws {
        URLProtocolStub.reset()
        defer { URLProtocolStub.reset() }

        let now = FeedFreshness.date(from: "2026-08-06T12:00:00Z")!
        let primary = URL(string: "https://primary.example/duplicate-opportunities.json")!
        let fallback = URL(string: "https://fallback.example/duplicate-opportunities.json")!
        let client = APIClient(
            feedURL: primary,
            fallbackFeedURLs: [fallback],
            session: makeURLSessionForStub(),
            now: { now }
        )

        URLProtocolStub.register(
            responseFor: primary,
            statusCode: 200,
            body: try encodedFeed(ids: ["duplicate", "duplicate"], lastUpdated: "2026-08-06T12:00:00Z")
        )
        URLProtocolStub.register(
            responseFor: fallback,
            statusCode: 200,
            body: try encodedFeed(id: "valid-fallback", lastUpdated: "2026-08-06T12:00:00Z")
        )

        let response = try await client.opportunityFeed()

        XCTAssertEqual(response.data.map(\.id), ["valid-fallback"])
        XCTAssertEqual(URLProtocolStub.requestCount, 2)
    }

    func testBlankPrimaryFeedIDUsesFreshFallback() async throws {
        URLProtocolStub.reset()
        defer { URLProtocolStub.reset() }

        let now = FeedFreshness.date(from: "2026-08-06T12:00:00Z")!
        let primary = URL(string: "https://primary.example/blank-id-opportunities.json")!
        let fallback = URL(string: "https://fallback.example/blank-id-opportunities.json")!
        let client = APIClient(
            feedURL: primary,
            fallbackFeedURLs: [fallback],
            session: makeURLSessionForStub(),
            now: { now }
        )

        URLProtocolStub.register(
            responseFor: primary,
            statusCode: 200,
            body: try encodedFeed(ids: ["   "], lastUpdated: "2026-08-06T12:00:00Z")
        )
        URLProtocolStub.register(
            responseFor: fallback,
            statusCode: 200,
            body: try encodedFeed(id: "valid-fallback", lastUpdated: "2026-08-06T12:00:00Z")
        )

        let response = try await client.opportunityFeed()

        XCTAssertEqual(response.data.map(\.id), ["valid-fallback"])
        XCTAssertEqual(URLProtocolStub.requestCount, 2)
    }

    func testUnhealthyDeclaredPrimaryFeedUsesFreshFallback() async throws {
        URLProtocolStub.reset()
        defer { URLProtocolStub.reset() }

        let now = FeedFreshness.date(from: "2026-08-06T12:00:00Z")!
        let primary = URL(string: "https://primary.example/unhealthy-opportunities.json")!
        let fallback = URL(string: "https://fallback.example/unhealthy-opportunities.json")!
        let client = APIClient(
            feedURL: primary,
            fallbackFeedURLs: [fallback],
            session: makeURLSessionForStub(),
            now: { now }
        )

        URLProtocolStub.register(
            responseFor: primary,
            statusCode: 200,
            body: try encodedFeed(
                ids: ["publisher-incident"],
                lastUpdated: "2026-08-06T12:00:00Z",
                sourceHealthStatus: "unhealthy"
            )
        )
        URLProtocolStub.register(
            responseFor: fallback,
            statusCode: 200,
            body: try encodedFeed(id: "valid-fallback", lastUpdated: "2026-08-06T12:00:00Z")
        )

        let response = try await client.opportunityFeed()

        XCTAssertEqual(response.data.map(\.id), ["valid-fallback"])
        XCTAssertEqual(URLProtocolStub.requestCount, 2)
    }

    func testDeclaredHealthyButMateriallyPartialPrimaryFeedUsesFreshFallback() async throws {
        URLProtocolStub.reset()
        defer { URLProtocolStub.reset() }

        let now = FeedFreshness.date(from: "2026-08-06T12:00:00Z")!
        let primary = URL(string: "https://primary.example/partial-opportunities.json")!
        let fallback = URL(string: "https://fallback.example/partial-opportunities.json")!
        let client = APIClient(
            feedURL: primary,
            fallbackFeedURLs: [fallback],
            session: makeURLSessionForStub(),
            now: { now }
        )

        URLProtocolStub.register(
            responseFor: primary,
            statusCode: 200,
            body: try encodedFeed(
                ids: ["only-one-record"],
                lastUpdated: "2026-08-06T12:00:00Z",
                sourceHealthStatus: "healthy",
                minimumAcceptedListings: 10
            )
        )
        URLProtocolStub.register(
            responseFor: fallback,
            statusCode: 200,
            body: try encodedFeed(id: "valid-fallback", lastUpdated: "2026-08-06T12:00:00Z")
        )

        let response = try await client.opportunityFeed()

        XCTAssertEqual(response.data.map(\.id), ["valid-fallback"])
        XCTAssertEqual(URLProtocolStub.requestCount, 2)
    }

    func testPrimaryFeedMissingSourceHealthUsesFreshFallback() async throws {
        URLProtocolStub.reset()
        defer { URLProtocolStub.reset() }

        let now = FeedFreshness.date(from: "2026-08-06T12:00:00Z")!
        let primary = URL(string: "https://primary.example/missing-health-opportunities.json")!
        let fallback = URL(string: "https://fallback.example/missing-health-opportunities.json")!
        let client = APIClient(
            feedURL: primary,
            fallbackFeedURLs: [fallback],
            session: makeURLSessionForStub(),
            now: { now }
        )
        let missingHealth = try JSONEncoder().encode(
            OpportunityListResponse(
                data: [opportunity(id: "partial-without-health", title: "Partial")],
                meta: OpportunityListResponse.Metadata(activeCount: 1, lastUpdated: "2026-08-06T12:00:00Z")
            )
        )

        URLProtocolStub.register(responseFor: primary, statusCode: 200, body: missingHealth)
        URLProtocolStub.register(
            responseFor: fallback,
            statusCode: 200,
            body: try encodedFeed(id: "valid-fallback", lastUpdated: "2026-08-06T12:00:00Z")
        )

        let response = try await client.opportunityFeed()

        XCTAssertEqual(response.data.map(\.id), ["valid-fallback"])
        XCTAssertEqual(URLProtocolStub.requestCount, 2)
    }

    func testPrimaryFeedMissingContentRightsUsesFreshFallback() async throws {
        URLProtocolStub.reset()
        defer { URLProtocolStub.reset() }

        let now = FeedFreshness.date(from: "2026-08-06T12:00:00Z")!
        let primary = URL(string: "https://primary.example/missing-rights-opportunities.json")!
        let fallback = URL(string: "https://fallback.example/missing-rights-opportunities.json")!
        let client = APIClient(
            feedURL: primary,
            fallbackFeedURLs: [fallback],
            session: makeURLSessionForStub(),
            now: { now }
        )
        let missingRights = try JSONEncoder().encode(
            OpportunityListResponse(
                data: [opportunity(id: "without-rights", title: "Missing Rights")],
                meta: OpportunityListResponse.Metadata(activeCount: 1, lastUpdated: "2026-08-06T12:00:00Z"),
                sourceHealth: sourceHealth(publishedCount: 1)
            )
        )

        URLProtocolStub.register(responseFor: primary, statusCode: 200, body: missingRights)
        URLProtocolStub.register(
            responseFor: fallback,
            statusCode: 200,
            body: try encodedFeed(id: "valid-fallback", lastUpdated: "2026-08-06T12:00:00Z")
        )

        let response = try await client.opportunityFeed()

        XCTAssertEqual(response.data.map(\.id), ["valid-fallback"])
        XCTAssertEqual(URLProtocolStub.requestCount, 2)
    }

    func testMissingFreshnessMetadataDoesNotCountAsALivePrimaryFeed() async throws {
        URLProtocolStub.reset()
        defer { URLProtocolStub.reset() }

        let now = FeedFreshness.date(from: "2026-08-06T12:00:00Z")!
        let primary = URL(string: "https://primary.example/opportunities.json")!
        let session = makeURLSessionForStub()
        let client = APIClient(feedURL: primary, session: session, now: { now })

        URLProtocolStub.register(responseFor: primary, statusCode: 200, body: try encodedFeed(id: "missing-date", lastUpdated: nil))

        do {
            _ = try await client.opportunityFeed()
            XCTFail("A remote feed without declared freshness must not replace an on-device cache.")
        } catch {
            XCTAssertEqual(URLProtocolStub.requestCount, 1)
        }
    }

    func testUnknownPublicFeedEnvelopeIsRejected() async throws {
        URLProtocolStub.reset()
        defer { URLProtocolStub.reset() }

        let feedURL = URL(string: "https://example.com/opportunities.json")!
        let session = makeURLSessionForStub()
        let client = APIClient(feedURL: feedURL, session: session)
        URLProtocolStub.register(
            responseFor: feedURL,
            statusCode: 200,
            body: #"{"schemaVersion": 1, "notOpportunities": []}"#.data(using: .utf8)!
        )

        do {
            _ = try await client.opportunities(query: "", mode: .all, filters: OpportunityFilters())
            XCTFail("A malformed public-feed envelope must not replace the last known-good cache with an empty result.")
        } catch {
            XCTAssertTrue(true)
        }
    }

    func testDeclaredFeedCountMustMatchDecodedPayload() throws {
        let response = OpportunityListResponse(
            data: [opportunity(id: "one", title: "One")],
            meta: OpportunityListResponse.Metadata(activeCount: 1, lastUpdated: currentFeedTimestamp())
        )
        let encoded = try JSONEncoder().encode(response)
        var envelope = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        envelope["opportunities"] = envelope.removeValue(forKey: "data")
        envelope.removeValue(forKey: "meta")
        envelope["count"] = 2
        envelope["lastDataChange"] = currentFeedTimestamp()
        let mismatched = try JSONSerialization.data(withJSONObject: envelope)

        XCTAssertThrowsError(try JSONDecoder().decode(OpportunityListResponse.self, from: mismatched)) { error in
            guard case DecodingError.dataCorrupted = error else {
                return XCTFail("A mismatched declared count must be rejected as corrupt data, got \(error).")
            }
        }
    }

    func testFreshEmptyFeedIsRejectedInsteadOfReplacingAUsableSnapshot() async throws {
        URLProtocolStub.reset()
        defer { URLProtocolStub.reset() }

        let feedURL = URL(string: "https://example.com/opportunities.json")!
        let client = APIClient(feedURL: feedURL, session: makeURLSessionForStub())
        let payload = """
        {"count":0,"lastDataChange":"\(currentFeedTimestamp())","opportunities":[]}
        """.data(using: .utf8)!
        URLProtocolStub.register(responseFor: feedURL, statusCode: 200, body: payload)

        do {
            _ = try await client.opportunityFeed()
            XCTFail("A fresh but empty public feed must not replace a usable local snapshot.")
        } catch {
            XCTAssertEqual(URLProtocolStub.requestCount, 1)
        }
    }

    func testOpportunityDecodesTranslatedDynamicFields() throws {
        let json = """
        {
          "opportunities": [{
            "id": "translated-1",
            "title": "Robotics Club",
            "organization": "Public Library",
            "description": "Build robots.",
            "summary": "Build robots.",
            "category": "Coding & Robotics",
            "city": "Toronto",
            "region": "Toronto",
            "ageMin": 12,
            "ageMax": 18,
            "language": ["en"],
            "cost": "Free",
            "sourceUrl": "https://example.com",
            "status": "active",
            "tags": ["robotics"],
            "translations": {
              "es": {
                "title": "Club de robótica",
                "provider": "Biblioteca pública",
                "description": "Construye robots.",
                "summary": "Construye robots.",
                "category": "Programación y robótica",
                "city": "Toronto",
                "region": "Toronto",
                "cost": "Gratis",
                "tags": ["robótica"]
              },
              "zh-Hans": {
                "title": "机器人俱乐部"
              }
            }
          }]
        }
        """.data(using: .utf8)!

        let opportunity = try XCTUnwrap(JSONDecoder().decode(OpportunityListResponse.self, from: json).data.first)

        XCTAssertEqual(opportunity.localizedTitle(language: .es), "Club de robótica")
        XCTAssertEqual(opportunity.localizedOrganization(language: .es), "Biblioteca pública")
        XCTAssertEqual(opportunity.localizedSummary(language: .es), "Construye robots.")
        XCTAssertEqual(opportunity.localizedCategory(language: .es), "Programación y robótica")
        XCTAssertEqual(opportunity.localizedCost(language: .es), "Gratis")
        XCTAssertEqual(opportunity.localizedTags(language: .es), ["robótica"])
        XCTAssertEqual(opportunity.localizedTitle(language: .zh), "机器人俱乐部")
        XCTAssertEqual(opportunity.localizedTitle(language: .fr), "Robotics Club")
    }

    func testAppTextLoadsLaunchLanguages() {
        XCTAssertEqual(AppLanguage.allCases.count, 18)
        XCTAssertEqual(AppText.shared.string("browse", language: .ko), "둘러보기")
        XCTAssertEqual(AppText.shared.string("settings", language: .bn), "সেটিংস")
        XCTAssertEqual(AppText.shared.string("filters", language: .hu), "Szűrők")
        XCTAssertEqual(AppText.shared.string("openDetailsHint", language: .es), "Abre los detalles de la oportunidad.")
    }

    func testMissionClaimMatchesExactRightsClearedBundledInventoryScope() throws {
        let catalogURL = try XCTUnwrap(
            AppResources.url(forResource: "app_strings", withExtension: "json")
        )
        let catalogData = try Data(contentsOf: catalogURL)
        let catalog = try XCTUnwrap(
            JSONSerialization.jsonObject(with: catalogData) as? [String: Any]
        )
        let english = try XCTUnwrap(catalog["en"] as? [String: String])
        let mission = try XCTUnwrap(english["mission"])

        XCTAssertEqual(
            mission,
            "Find free STEM programs, library events and family activities in Toronto, Markham and nearby GTA communities."
        )

        let feedURL = try XCTUnwrap(
            AppResources.url(forResource: "opportunities", withExtension: "json")
        )
        let feed = try JSONDecoder().decode(
            OpportunityListResponse.self,
            from: Data(contentsOf: feedURL)
        )
        let feedUpdated = try XCTUnwrap(feed.meta?.lastUpdated)
        let feedDate = try XCTUnwrap(FeedFreshness.date(from: feedUpdated))
        let exactCities: Set<String> = ["Toronto", "Markham", "Newmarket"]
        let exactSources: Set<String> = [
            "Markham Public Library\u{001F}markham.bibliocommons.com",
            "Toronto Public Library\u{001F}tpl.bibliocommons.com",
            "Ontario Science Centre\u{001F}www.ontariosciencecentre.ca",
            "Autism Ontario\u{001F}www.autismontario.com"
        ]
        let observedSources = Set(feed.data.compactMap { opportunity -> String? in
            guard let host = URL(string: opportunity.sourceUrl)?.host?.lowercased() else {
                return nil
            }
            return "\(opportunity.organization)\u{001F}\(host)"
        })

        // These three exact branches are listed by Markham Public Library:
        // https://markhampubliclibrary.ca/locations/TV/ (10 Colborne Street)
        // https://markhampubliclibrary.ca/locations/TC/ (7755 Bayview Avenue)
        // https://markhampubliclibrary.ca/locations/UL/ (15 Library Lane)
        // Retain their district labels while checking municipal mission scope.
        let markhamDistrictBranches: [String: Set<String>] = [
            "Thornhill": ["Thornhill Comm. Ctr. Branch, 7755 Bayview Avenue, Thornhill, Ontario, L3T 4P1", "Thornhill Village Branch, 10 Colborne Street, Thornhill, Ontario, L3T 1Z6"],
            "Unionville": ["Unionville Branch, 15 Library Lane, Unionville, Ontario, L3R 5C4"]
        ]
        let municipalities = feed.data.map { opportunity -> String in
            guard let addresses = markhamDistrictBranches[opportunity.city] else { return opportunity.city }
            XCTAssertEqual(opportunity.organization, "Markham Public Library")
            XCTAssertEqual(URL(string: opportunity.sourceUrl)?.host, "markham.bibliocommons.com")
            XCTAssertTrue(addresses.contains(opportunity.address ?? ""))
            return "Markham"
        }
        XCTAssertEqual(Set(feed.data.map(\.city)), ["Toronto", "Markham", "Thornhill", "Unionville", "Newmarket"])
        XCTAssertEqual(Set(municipalities), exactCities)
        XCTAssertEqual(observedSources, exactSources)
        XCTAssertEqual(feed.meta?.activeCount, feed.data.count)
        XCTAssertTrue(feed.hasReleaseReadyContentRights(now: feedDate))
        XCTAssertTrue(feed.data.allSatisfy(\.isExplicitlyFree))
        XCTAssertTrue(feed.data.allSatisfy {
            $0.registrationUrl == $0.sourceUrl && !$0.volunteerHoursEligible && !$0.coopEligible
        })
        for city in ["Toronto", "Markham"] {
            XCTAssertTrue(mission.contains(city), "The mission must name the published city \(city).")
        }
        XCTAssertTrue(mission.contains("nearby GTA communities"))
        XCTAssertTrue(feed.data.contains { $0.city == "Newmarket" && $0.region == "York" && $0.organization == "Autism Ontario" })

        let unavailableClaims = [
            "across the gta", "gta-wide", "volunteer", "co-op", "shsm", "mentorship", "scholarship"
        ]
        for claim in unavailableClaims {
            XCTAssertFalse(
                mission.lowercased().contains(claim),
                "The English mission must not promise unavailable \(claim) inventory."
            )
        }
    }

    func testEnglishBrowseClaimsDoNotPromiseUniversalEligibilityOrGTAWideCoverage() throws {
        let catalogURL = try XCTUnwrap(
            AppResources.url(forResource: "app_strings", withExtension: "json")
        )
        let catalogData = try Data(contentsOf: catalogURL)
        let catalog = try XCTUnwrap(
            JSONSerialization.jsonObject(with: catalogData) as? [String: Any]
        )
        let english = try XCTUnwrap(catalog["en"] as? [String: String])
        let freeOnly = try XCTUnwrap(english["freeOnly"])
        let freeShort = try XCTUnwrap(english["freeShort"])
        let allRegions = try XCTUnwrap(english["allGta"])
        let availableRegions = try XCTUnwrap(english["acrossGTA"])

        XCTAssertEqual(freeOnly, "Every listing is verified free of charge.")
        XCTAssertTrue(freeOnly.lowercased().contains("verified"))
        XCTAssertTrue(freeOnly.lowercased().contains("free of charge"))
        XCTAssertFalse(freeOnly.lowercased().contains("for everyone"))

        XCTAssertEqual(freeShort, "Verified free")
        XCTAssertFalse(freeShort.lowercased().contains("everyone"))
        XCTAssertEqual(allRegions, "All regions")
        XCTAssertEqual(availableRegions, "across available regions")
        XCTAssertFalse(allRegions.lowercased().contains("gta"))
        XCTAssertFalse(availableRegions.lowercased().contains("gta"))
    }

    func testInterfaceCatalogDoesNotPromiseUnimplementedCalendarAction() throws {
        let url = try XCTUnwrap(AppResources.url(forResource: "app_strings", withExtension: "json"))
        let data = try Data(contentsOf: url)
        let catalog = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let english = try XCTUnwrap(catalog["en"] as? [String: String])

        XCTAssertNil(english["calendar"])
    }

    func testPreferredLanguageUsesStoredLanguageBeforeSystemLanguage() {
        let defaults = makeIsolatedDefaults()
        defaults.set("es", forKey: AppLanguage.preferredLanguageDefaultsKey)

        XCTAssertEqual(
            AppLanguage.preferred(defaults: defaults, preferredLanguages: ["ar-CA", "fr-CA"]),
            .es
        )
    }

    func testPreferredLanguageFallsBackToSystemLanguageOnFirstLaunch() {
        let defaults = makeIsolatedDefaults()

        XCTAssertEqual(
            AppLanguage.preferred(defaults: defaults, preferredLanguages: ["de-CA", "ar-CA", "fr-CA"]),
            .ar
        )
        XCTAssertEqual(AppLanguage.preferredSystemLanguage(from: ["pt-BR"]), .pt)
        XCTAssertEqual(AppLanguage.preferredSystemLanguage(from: ["fil-PH"]), .tl)
    }

    func testTraditionalChineseDoesNotSilentlySelectSimplifiedMandarin() {
        XCTAssertEqual(AppLanguage.preferredSystemLanguage(from: ["zh-Hans-CN"]), .zh)
        XCTAssertEqual(AppLanguage.preferredSystemLanguage(from: ["zh-Hant-TW", "en-CA"]), .en)
        XCTAssertEqual(AppLanguage.preferredSystemLanguage(from: ["zh-TW", "fr-CA"]), .fr)
        XCTAssertEqual(AppLanguage.preferredSystemLanguage(from: ["zh-TW-u-nu-hanidec", "en-CA"]), .en)
        XCTAssertEqual(AppLanguage.preferredSystemLanguage(from: ["yue-Hant-HK"]), .yue)
        XCTAssertEqual(AppLanguage.preferredSystemLanguage(from: ["zh-yue-Hant"]), .yue)
        XCTAssertEqual(AppLanguage.normalized("zh-Hant-TW"), .en)
        XCTAssertNil(AppLanguage.supportedLanguage(for: "zh-Hant-TW"))
        XCTAssertNil(AppLanguage.supportedLanguage(for: "zh-TW-u-nu-hanidec"))
        XCTAssertEqual(AppLanguage.supportedLanguage(for: "zh-yue-Hant"), .yue)
        XCTAssertEqual(AppText.shared.languageName(.zh), "简体中文 - Mandarin (Simplified)")
        XCTAssertEqual(AppText.shared.languageName(.es), "Español - Spanish")
        XCTAssertEqual(AppText.shared.languageName(.pt), "Português - Portuguese")
    }

    func testUnsupportedTranslationKeyNeverAliasesToEnglish() {
        let opportunity = opportunity(
            id: "traditional-key",
            title: "English base title",
            translations: [
                "zh-Hant-TW": OpportunityTranslation(title: "繁體中文標題")
            ]
        )

        XCTAssertEqual(opportunity.localizedTitle(language: .en), "English base title")
        XCTAssertEqual(opportunity.translations["zh-Hant-TW"]?.title, "繁體中文標題")
        XCTAssertNil(opportunity.translations[AppLanguage.en.rawValue])
    }

    func testResultCountAnnouncementsUseLocalizedSingularAndPluralTemplates() {
        XCTAssertEqual(OpportunityResultCountText.string(1, language: .en), "1 result")
        XCTAssertEqual(OpportunityResultCountText.string(2, language: .en), "2 results")
        XCTAssertEqual(OpportunityResultCountText.string(1, language: .fr), "1 résultat")
        XCTAssertTrue(OpportunityResultCountText.string(12, language: .ja).hasSuffix("件"))
    }

    func testModelContainerResolutionUsesPersistentContainerWhenAvailable() throws {
        let persistent = try makeAppTestModelContainer()
        var fallbackWasRequested = false

        let resolution = try AppModelContainerResolution.resolve(
            persistent: { persistent },
            ephemeralFallback: {
                fallbackWasRequested = true
                return try makeAppTestModelContainer()
            }
        )

        XCTAssertTrue(resolution.container === persistent)
        XCTAssertFalse(resolution.usesEphemeralFallback)
        XCTAssertTrue(resolution.storageAccess.allowsPersistentChanges)
        XCTAssertNil(resolution.persistentInitializationErrorDescription)
        XCTAssertFalse(fallbackWasRequested)
    }

    func testModelContainerResolutionPreservesLaunchWithEphemeralFallback() throws {
        struct PersistentStoreFailure: Error {}
        let fallback = try makeAppTestModelContainer()

        let resolution = try AppModelContainerResolution.resolve(
            persistent: { throw PersistentStoreFailure() },
            ephemeralFallback: { fallback }
        )

        XCTAssertTrue(resolution.container === fallback)
        XCTAssertTrue(resolution.usesEphemeralFallback)
        XCTAssertFalse(resolution.storageAccess.allowsPersistentChanges)
        XCTAssertNotNil(resolution.persistentInitializationErrorDescription)
    }

    func testReadOnlyRecoveryModeBlocksPersistentUIAndWatchPublishing() throws {
        let repoRoot = testRepositoryRoot
        let app = try String(contentsOf: repoRoot.appendingPathComponent("GTAFreeSTEM/GTAFreeSTEMApp.swift"))
        let content = try String(contentsOf: repoRoot.appendingPathComponent("GTAFreeSTEM/ContentView.swift"))
        let details = try String(contentsOf: repoRoot.appendingPathComponent("GTAFreeSTEM/OpportunityDetailView.swift"))
        let models = try String(contentsOf: repoRoot.appendingPathComponent("GTAFreeSTEM/Models.swift"))
        let saved = try String(contentsOf: repoRoot.appendingPathComponent("GTAFreeSTEM/SavedView.swift"))
        let settings = try String(contentsOf: repoRoot.appendingPathComponent("GTAFreeSTEM/SettingsView.swift"))

        XCTAssertTrue(app.contains(".environment(\\.appStorageAccess"))
        XCTAssertTrue(app.contains("storageAccess.allowsPersistentChanges"))
        XCTAssertTrue(content.contains("storageAccess.allowsPersistentChanges ? modelContext : nil"))
        XCTAssertTrue(content.contains("StorageRecoveryBanner()"))
        XCTAssertTrue(content.contains(".foregroundStyle(Brand.ink)"))
        XCTAssertTrue(content.contains(".background(Brand.cream)"))
        XCTAssertTrue(details.contains(".disabled(!storageAccess.allowsPersistentChanges)"))
        XCTAssertTrue(models.contains("guard isConfigured else { return }"))
        XCTAssertTrue(saved.contains("if !storageAccess.allowsPersistentChanges"))
        XCTAssertTrue(settings.contains("guard storageAccess.allowsPersistentChanges else"))

        func relativeLuminance(_ color: [Double]) -> Double {
            let linear = color.map { channel in
                channel <= 0.04045
                    ? channel / 12.92
                    : pow((channel + 0.055) / 1.055, 2.4)
            }
            return (0.2126 * linear[0]) + (0.7152 * linear[1]) + (0.0722 * linear[2])
        }
        let inkLuminance = relativeLuminance([0.05, 0.09, 0.11])
        let creamLuminance = relativeLuminance([0.98, 0.97, 0.92])
        XCTAssertGreaterThanOrEqual((creamLuminance + 0.05) / (inkLuminance + 0.05), 4.5)
    }

    @MainActor
    func testSessionPersistsSystemLanguageOnFirstLaunch() {
        let defaults = makeIsolatedDefaults()
        let session = SessionStore(defaults: defaults, preferredLanguages: ["fr-CA"])

        XCTAssertEqual(session.preferredLanguageCode, AppLanguage.fr.rawValue)
        XCTAssertEqual(defaults.string(forKey: AppLanguage.preferredLanguageDefaultsKey), AppLanguage.fr.rawValue)
        XCTAssertEqual(session.displayName, AppText.shared.string("guest", language: .fr))
    }

    @MainActor
    func testSessionPersistsAndClearsAnOnDeviceProfile() {
        let defaults = makeIsolatedDefaults()
        let session = SessionStore(defaults: defaults, preferredLanguages: ["en-CA"])

        session.saveLocalProfile(named: "  Avery  ")

        XCTAssertTrue(session.hasLocalProfile)
        XCTAssertEqual(session.displayName, "Avery")

        session.preferredLanguageCode = AppLanguage.fr.rawValue
        XCTAssertEqual(session.displayName, "Avery", "Changing language must not erase the local profile name.")

        let restoredSession = SessionStore(defaults: defaults, preferredLanguages: ["en-CA"])
        XCTAssertTrue(restoredSession.hasLocalProfile)
        XCTAssertEqual(restoredSession.displayName, "Avery")

        restoredSession.clearLocalProfile()
        XCTAssertFalse(restoredSession.hasLocalProfile)
        XCTAssertEqual(restoredSession.displayName, restoredSession.text("guest"))
    }

    func testExternalOpportunityURLAllowsOnlyWebLinksAndUpgradesHTTP() {
        XCTAssertEqual(ExternalOpportunityURL.make(from: "http://example.com/register?session=1")?.absoluteString, "https://example.com/register?session=1")
        XCTAssertEqual(ExternalOpportunityURL.make(from: " https://example.com/program ")?.absoluteString, "https://example.com/program")
        XCTAssertNil(ExternalOpportunityURL.make(from: "javascript:alert(1)"))
        XCTAssertNil(ExternalOpportunityURL.make(from: "file:///private/data"))
        XCTAssertNil(ExternalOpportunityURL.make(from: ""))
    }

    func testWatchSourceUsesSavedEventSyncAndHonestTimestamps() throws {
        let repoRoot = testRepositoryRoot
        let watchSource = try String(contentsOf: repoRoot.appendingPathComponent("GTAFreeSTEMWatch/GTAFreeSTEMWatchApp.swift"))

        XCTAssertTrue(watchSource.contains("savedEventsPayload"))
        XCTAssertTrue(watchSource.contains("requestSavedEvents"))
        XCTAssertTrue(watchSource.contains("watch-saved-events-v1"))
        XCTAssertTrue(watchSource.contains("session.receivedApplicationContext"))
        XCTAssertTrue(watchSource.contains("lastSyncedAt = envelope.syncedAt"))
        XCTAssertTrue(watchSource.contains("Still showing the latest events saved on this watch."))
        XCTAssertTrue(watchSource.contains("let shouldRequestSync = self.isSyncing"))
        XCTAssertTrue(watchSource.contains("error == nil, shouldRequestSync"))
        XCTAssertTrue(watchSource.contains("let archiveBoundary: Date?"))
        XCTAssertTrue(watchSource.contains("if archived == true { return true }"))
        XCTAssertTrue(
            watchSource.contains("TimeZone(identifier: \"America/Toronto\")"),
            "Date-only GTA events must retain their declared calendar day on Watch."
        )
        XCTAssertFalse(watchSource.contains("expiryDate(from: startDate)"))
        XCTAssertFalse(watchSource.contains("URLSession"), "The Watch companion must use the paired iPhone's saved-event sync rather than its own public network feed.")
    }

    func testWatchControlsMeetTargetContrastAndReducedMotionRequirements() throws {
        let repoRoot = testRepositoryRoot
        let watchSource = try String(contentsOf: repoRoot.appendingPathComponent("GTAFreeSTEMWatch/GTAFreeSTEMWatchApp.swift"))

        XCTAssertTrue(watchSource.contains("frame(minWidth: 44, minHeight: 44)"))
        XCTAssertEqual(
            watchSource.components(separatedBy: ".watchAccessibleControl()").count - 1,
            9,
            "Every explicit Watch button, link, and navigation link should use the shared 44-point target."
        )
        XCTAssertTrue(watchSource.contains("@Environment(\\.accessibilityReduceMotion) private var reduceMotion"))
        XCTAssertTrue(watchSource.contains("if store.isSyncing, !reduceMotion"))
        XCTAssertFalse(watchSource.contains("repeatForever"))
        XCTAssertTrue(watchSource.contains("Text(localization.text(.savedEvents))\n                    .font(.title3.weight(.black))\n                    .lineLimit(2)"))

        let cardStart = try XCTUnwrap(watchSource.range(of: "private struct WatchNextEventCard"))
        let rowStart = try XCTUnwrap(
            watchSource.range(of: "private struct WatchEventRow", range: cardStart.lowerBound..<watchSource.endIndex)
        )
        let cardSource = String(watchSource[cardStart.lowerBound..<rowStart.lowerBound])
        XCTAssertFalse(cardSource.contains(".foregroundStyle(.white"))
        XCTAssertEqual(cardSource.components(separatedBy: ".foregroundStyle(WatchTheme.ink)").count - 1, 3)
        XCTAssertTrue(cardSource.contains("colors: [WatchTheme.coral, WatchTheme.orange]"))

        func relativeLuminance(_ color: [Double]) -> Double {
            let linear = color.map { channel in
                channel <= 0.04045
                    ? channel / 12.92
                    : pow((channel + 0.055) / 1.055, 2.4)
            }
            return (0.2126 * linear[0]) + (0.7152 * linear[1]) + (0.0722 * linear[2])
        }

        func contrastRatio(_ first: [Double], _ second: [Double]) -> Double {
            let firstLuminance = relativeLuminance(first)
            let secondLuminance = relativeLuminance(second)
            let lighter = max(firstLuminance, secondLuminance)
            let darker = min(firstLuminance, secondLuminance)
            return (lighter + 0.05) / (darker + 0.05)
        }

        let ink = [0.05, 0.07, 0.08]
        XCTAssertGreaterThanOrEqual(contrastRatio(ink, [0.95, 0.34, 0.22]), 4.5)
        XCTAssertGreaterThanOrEqual(contrastRatio(ink, [1.00, 0.49, 0.19]), 4.5)
    }

    func testWatchSavedTransferCarriesTheIPhoneArchivePolicy() {
        let now = Date()
        let formatter = ISO8601DateFormatter()
        let current = opportunity(
            id: "watch-current",
            title: "Watch Current",
            startDate: formatter.string(from: now.addingTimeInterval(-86_400)),
            deadline: formatter.string(from: now.addingTimeInterval(86_400))
        )
        let currentTransfer = WatchSavedEventTransfer(opportunity: current, savedAt: now, language: .en)

        XCTAssertFalse(LocalOpportunitySnapshot.isArchived(current, on: now))
        XCTAssertFalse(currentTransfer.archived)
        XCTAssertEqual(currentTransfer.archiveBoundary, LocalOpportunitySnapshot.archiveBoundary(for: current))

        let withheld = opportunity(
            id: "watch-withheld",
            title: "Watch Withheld",
            startDate: formatter.string(from: now.addingTimeInterval(86_400)),
            status: "needs_review"
        )
        let withheldTransfer = WatchSavedEventTransfer(opportunity: withheld, savedAt: now, language: .en)

        XCTAssertTrue(LocalOpportunitySnapshot.isArchived(withheld, on: now))
        XCTAssertTrue(withheldTransfer.archived)
        XCTAssertLessThan(withheldTransfer.archiveBoundary ?? .distantFuture, now)
    }

    func testWatchPayloadBuilderCapsBothEventCountAndEncodedBytes() throws {
        let normalEvents = (0..<60).map { index in
            WatchSavedEventTransfer(
                opportunity: opportunity(id: "normal-\(index)", title: "Saved STEM Event \(index)"),
                savedAt: Date(timeIntervalSince1970: TimeInterval(index))
            )
        }
        let normalPayload = try XCTUnwrap(
            WatchSavedEventsPayloadBuilder.makePayload(
                totalSavedCount: normalEvents.count,
                prioritizedEvents: normalEvents
            )
        )
        let normalEnvelope = try JSONDecoder().decode(WatchSavedEventsTransfer.self, from: normalPayload)
        XCTAssertEqual(normalEnvelope.totalSavedCount, 60)
        XCTAssertEqual(normalEnvelope.events.count, WatchSavedEventsPayloadBuilder.maximumTransferredEvents)
        XCTAssertLessThanOrEqual(normalPayload.count, WatchSavedEventsPayloadBuilder.maximumEncodedPayloadBytes)

        let multibyteText = String(repeating: "界🧪", count: 500)
        let oversizedEvents = (0..<48).map { index in
            WatchSavedEventTransfer(
                opportunity: opportunity(
                    id: "large-\(index)-\(multibyteText)",
                    title: multibyteText,
                    organization: multibyteText,
                    description: multibyteText,
                    summary: multibyteText,
                    category: multibyteText,
                    city: multibyteText,
                    region: multibyteText
                ),
                savedAt: Date(timeIntervalSince1970: TimeInterval(index))
            )
        }
        let boundedPayload = try XCTUnwrap(
            WatchSavedEventsPayloadBuilder.makePayload(
                totalSavedCount: oversizedEvents.count,
                prioritizedEvents: oversizedEvents
            )
        )
        let boundedEnvelope = try JSONDecoder().decode(WatchSavedEventsTransfer.self, from: boundedPayload)

        XCTAssertEqual(boundedEnvelope.totalSavedCount, 48)
        XCTAssertGreaterThan(boundedEnvelope.events.count, 0)
        XCTAssertLessThan(boundedEnvelope.events.count, 48)
        XCTAssertTrue(boundedEnvelope.events.allSatisfy { $0.id.count <= 200 })
        XCTAssertEqual(Set(boundedEnvelope.events.map(\.id)).count, boundedEnvelope.events.count)
        XCTAssertLessThanOrEqual(boundedPayload.count, WatchSavedEventsPayloadBuilder.maximumEncodedPayloadBytes)
    }

    func testWatchPayloadCarriesPreferredLanguageAndDecodesLegacyEnvelope() throws {
        let payload = try XCTUnwrap(
            WatchSavedEventsPayloadBuilder.makePayload(
                totalSavedCount: 0,
                prioritizedEvents: [],
                syncedAt: Date(timeIntervalSince1970: 123),
                preferredLanguageCode: AppLanguage.fr.rawValue
            )
        )
        let current = try JSONDecoder().decode(WatchSavedEventsTransfer.self, from: payload)
        XCTAssertEqual(current.preferredLanguageCode, AppLanguage.fr.rawValue)

        var legacyObject = try XCTUnwrap(
            JSONSerialization.jsonObject(with: payload) as? [String: Any]
        )
        legacyObject.removeValue(forKey: "preferredLanguageCode")
        let legacyPayload = try JSONSerialization.data(withJSONObject: legacyObject)
        let legacy = try JSONDecoder().decode(WatchSavedEventsTransfer.self, from: legacyPayload)

        XCTAssertNil(legacy.preferredLanguageCode)
        XCTAssertEqual(legacy.schemaVersion, WatchSavedEventsTransfer.currentSchemaVersion)
        XCTAssertEqual(legacy.totalSavedCount, 0)
    }

    func testWatchLocalizationCatalogCoversEveryKeyAndLanguageAndIsBundled() throws {
        let repoRoot = testRepositoryRoot
        let watchSource = try String(
            contentsOf: repoRoot.appendingPathComponent("GTAFreeSTEMWatch/GTAFreeSTEMWatchApp.swift")
        )
        let catalogData = try Data(
            contentsOf: repoRoot.appendingPathComponent("GTAFreeSTEMWatch/WatchStrings.json")
        )
        let catalog = try JSONDecoder().decode([String: [String: String]].self, from: catalogData)
        let expectedLanguages: Set<String> = [
            "en", "fr", "zh", "yue", "pa", "ur", "ta", "tl", "es",
            "ar", "fa", "hi", "pt", "gu", "bn", "ja", "ko", "hu"
        ]
        XCTAssertEqual(Set(catalog.keys), expectedLanguages)

        let keyPattern = try NSRegularExpression(pattern: #"=\s*\"(watch\.[A-Za-z0-9]+)\""#)
        let sourceRange = NSRange(watchSource.startIndex..<watchSource.endIndex, in: watchSource)
        let watchKeys: Set<String> = Set(keyPattern.matches(in: watchSource, range: sourceRange).compactMap { match -> String? in
            guard let range = Range(match.range(at: 1), in: watchSource) else { return nil }
            return String(watchSource[range])
        })
        let english = try XCTUnwrap(catalog["en"])
        XCTAssertEqual(Set(english.keys), watchKeys)
        let cantoneseResolution = try XCTUnwrap(watchSource.range(of: "normalized.hasPrefix(\"zh-yue-\")"))
        let traditionalMandarinGuard = try XCTUnwrap(watchSource.range(of: "if normalized.hasPrefix(\"zh-\")"))
        XCTAssertLessThan(cantoneseResolution.lowerBound, traditionalMandarinGuard.lowerBound)

        let tokenPattern = try NSRegularExpression(pattern: #"\{[A-Za-z0-9]+\}"#)
        func tokens(in value: String) -> Set<String> {
            let range = NSRange(value.startIndex..<value.endIndex, in: value)
            return Set(tokenPattern.matches(in: value, range: range).compactMap { match -> String? in
                guard let tokenRange = Range(match.range, in: value) else { return nil }
                return String(value[tokenRange])
            })
        }

        for language in expectedLanguages.sorted() {
            let strings = try XCTUnwrap(catalog[language], "Missing Watch catalog for \(language)")
            XCTAssertEqual(Set(strings.keys), watchKeys, "Watch key mismatch for \(language)")
            for key in watchKeys {
                let value = try XCTUnwrap(strings[key])
                XCTAssertFalse(value.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines).isEmpty)
                XCTAssertEqual(tokens(in: value), tokens(in: try XCTUnwrap(english[key])), "Token mismatch for \(language).\(key)")
            }
        }

        let project = try String(
            contentsOf: repoRoot.appendingPathComponent("GTAFreeSTEM.xcodeproj/project.pbxproj")
        )
        let projectDefinition = try String(contentsOf: repoRoot.appendingPathComponent("project.yml"))
        XCTAssertTrue(project.contains("WatchStrings.json in Resources"))
        XCTAssertTrue(projectDefinition.contains("- GTAFreeSTEMWatch/WatchStrings.json"))
    }

    func testCurrentSourceContractFixturesAlwaysRestageBeforeTests() throws {
        let repoRoot = testRepositoryRoot
        let projectDefinition = try String(
            contentsOf: repoRoot.appendingPathComponent("project.yml")
        )
        let generatedProject = try String(
            contentsOf: repoRoot.appendingPathComponent("GTAFreeSTEM.xcodeproj/project.pbxproj")
        )

        XCTAssertTrue(projectDefinition.contains("basedOnDependencyAnalysis: false"))
        XCTAssertTrue(generatedProject.contains("alwaysOutOfDate = 1;"))
    }

    func testReleaseSourceContainsNoDormantAccountOrLegacyWatchFeedState() throws {
        let repoRoot = testRepositoryRoot
        let sessionContents = try String(contentsOf: repoRoot.appendingPathComponent("GTAFreeSTEM/SessionStore.swift"))
        let storeContents = try String(contentsOf: repoRoot.appendingPathComponent("GTAFreeSTEM/OpportunityStore.swift"))
        let watchContents = try String(contentsOf: repoRoot.appendingPathComponent("GTAFreeSTEMWatch/GTAFreeSTEMWatchApp.swift"))
        let modelContents = try String(contentsOf: repoRoot.appendingPathComponent("GTAFreeSTEM/Models.swift"))

        XCTAssertFalse(sessionContents.contains("apiToken"))
        XCTAssertFalse(sessionContents.contains("authMessage"))
        XCTAssertFalse(storeContents.contains("railsAPI"))
        XCTAssertTrue(watchContents.contains("WatchExternalURL.make"))
        XCTAssertTrue(watchContents.contains("components.scheme = \"https\""))
        XCTAssertTrue(modelContents.contains("maximumTransferredEvents = 48"))
        XCTAssertTrue(modelContents.contains("maximumEncodedPayloadBytes = 48 * 1_024"))
        XCTAssertTrue(modelContents.contains("lastPublishErrorDescription = error.localizedDescription"))
        XCTAssertTrue(modelContents.contains("updateApplicationContext"))
        XCTAssertTrue(modelContents.contains("preferredLanguageKey = \"preferredLanguageCode\""))
        XCTAssertTrue(modelContents.contains("preferredLanguageCode: language.rawValue"))
        XCTAssertTrue(sessionContents.contains("preferredLanguageDidChange(to: normalized)"))
        XCTAssertFalse(watchContents.contains("URLSession"))
    }

    @MainActor
    func testCategoryNamesUseLocalizedStringsWhenAvailable() {
        let defaults = UserDefaults.standard
        let previousLanguage = defaults.string(forKey: "preferredLanguageCode")
        defer {
            if let previousLanguage {
                defaults.set(previousLanguage, forKey: "preferredLanguageCode")
            } else {
                defaults.removeObject(forKey: "preferredLanguageCode")
            }
        }

        let session = SessionStore()
        session.preferredLanguageCode = AppLanguage.es.rawValue

        XCTAssertEqual(
            session.categoryName("Coding & Robotics"),
            AppText.shared.string("categoryCodingAndRobotics", language: .es)
        )
        XCTAssertEqual(session.categoryName("Mystery Category"), "Mystery Category")
    }

    @MainActor
    func testSessionUsesTranslatedOpportunityFieldsWhenAvailable() {
        let defaults = UserDefaults.standard
        let previousLanguage = defaults.string(forKey: "preferredLanguageCode")
        defer {
            if let previousLanguage {
                defaults.set(previousLanguage, forKey: "preferredLanguageCode")
            } else {
                defaults.removeObject(forKey: "preferredLanguageCode")
            }
        }

        let session = SessionStore()
        session.preferredLanguageCode = AppLanguage.es.rawValue
        let translated = opportunity(
            id: "session-translated",
            title: "Robotics Club",
            organization: "Public Library",
            description: "Build robots.",
            summary: "Build robots.",
            translations: [
                "es": OpportunityTranslation(
                    title: "Club de robótica",
                    organization: "Biblioteca pública",
                    summary: "Construye robots.",
                    category: "Programación y robótica",
                    city: "Toronto",
                    region: "Ontario",
                    cost: "Gratis"
                )
            ]
        )

        XCTAssertEqual(session.title(for: translated), "Club de robótica")
        XCTAssertEqual(session.organization(for: translated), "Biblioteca pública")
        XCTAssertEqual(session.summary(for: translated), "Construye robots.")
        XCTAssertEqual(session.categoryName(for: translated), "Programación y robótica")
        XCTAssertEqual(session.city(for: translated), "Toronto")
        XCTAssertEqual(session.region(for: translated), "Ontario")
        XCTAssertEqual(session.cost(for: translated), "Gratis")
    }

    @MainActor
    func testSessionLocalizesKnownFreeCostWithoutChangingOtherCosts() {
        let session = SessionStore(defaults: UserDefaults(suiteName: "CostDisplayTests.\(UUID().uuidString)")!, preferredLanguages: ["zh-Hans"])
        session.preferredLanguageCode = AppLanguage.zh.rawValue
        let free = opportunity(id: "free-cost", title: "Program", cost: "Free to join")
        let other = opportunity(id: "other-cost", title: "Program", cost: "Free to join; $15 materials fee")
        XCTAssertEqual(session.cost(for: free), session.text("freeCost"))
        XCTAssertEqual(session.cost(for: other), "Free to join; $15 materials fee")
    }

    @MainActor
    func testTranslationDemandDeduplicatesAndDropsResultsAfterDisappearance() throws {
        let session = SessionStore(defaults: UserDefaults(suiteName: "TranslationDemand.\(UUID().uuidString)")!, preferredLanguages: ["en"])
        session.preferredLanguageCode = AppLanguage.zh.rawValue
        let input = ListingTranslationInput(listingID: "one", field: "title", source: "Robotics Club", sourceHint: "Join the public library for a hands on workshop exploring robotics and coding with your family.")
        let first = UUID(), second = UUID()
        session.setTranslationDemand(owner: first, inputs: [input])
        session.setTranslationDemand(owner: second, inputs: [input])
        let batch = try XCTUnwrap(session.nextTranslationBatch())
        XCTAssertEqual(batch.inputs, [input])
        session.removeTranslationDemand(owner: first)
        session.removeTranslationDemand(owner: second)
        session.finishTranslationBatch(batch, results: ["0": "机器人俱乐部"])
        XCTAssertEqual(session.translatedText(for: input), input.source)
        XCTAssertNotEqual(session.translationState(for: input), .translated)
    }

    @MainActor
    func testTranslationBatchRemainsDemandedUntilLastOwnerLeaves() throws {
        let session = SessionStore(defaults: UserDefaults(suiteName: "TranslationOwners.\(UUID().uuidString)")!, preferredLanguages: ["en"])
        session.preferredLanguageCode = AppLanguage.fr.rawValue
        let input = ListingTranslationInput(listingID: "one", field: "description", source: "Join the public library for a hands on workshop exploring robotics and coding with your family.")
        let first = UUID(), second = UUID()
        session.setTranslationDemand(owner: first, inputs: [input])
        session.setTranslationDemand(owner: second, inputs: [input])
        let batch = try XCTUnwrap(session.nextTranslationBatch())
        session.removeTranslationDemand(owner: first)
        XCTAssertTrue(session.isTranslationBatchDemanded(batch))
        session.removeTranslationDemand(owner: second)
        XCTAssertFalse(session.isTranslationBatchDemanded(batch))
    }

    @MainActor
    func testCancelledBatchCannotOverwriteReplacementBatch() throws {
        let session = SessionStore(defaults: UserDefaults(suiteName: "TranslationCancel.\(UUID().uuidString)")!, preferredLanguages: ["en"])
        session.preferredLanguageCode = AppLanguage.fr.rawValue
        let input = ListingTranslationInput(listingID: "one", field: "description", source: "Join the public library for a hands on workshop exploring robotics and coding with your family.")
        let owner = UUID()
        session.setTranslationDemand(owner: owner, inputs: [input])
        let old = try XCTUnwrap(session.nextTranslationBatch())
        session.removeTranslationDemand(owner: owner)
        XCTAssertFalse(session.isTranslationBatchDemanded(old))
        session.abandonTranslationBatch(old)
        session.setTranslationDemand(owner: owner, inputs: [input])
        let replacement = try XCTUnwrap(session.nextTranslationBatch())
        session.finishTranslationBatch(old, results: ["0": "stale"])
        XCTAssertTrue(session.isTranslationBatchDemanded(replacement))
        session.finishTranslationBatch(replacement, results: ["0": "texte récent"])
        XCTAssertEqual(session.translatedText(for: input), "texte récent")
    }

    @MainActor
    func testSmallSignedBundleMatchesOnlyExactPublicSourceAndLocale() async throws {
        let url = try XCTUnwrap(AppResources.url(forResource: "source-bound-small-translations", withExtension: "json"))
        let data = try Data(contentsOf: url)
        let digest = "d7a432e05c358bba848e05e00a2c1b9685641668e3fdc3f2fe7316580a97d0f8"
        let bundle = try XCTUnwrap(SourceBoundSmallTranslations.decode(data, expectedSHA256: digest))
        XCTAssertNil(SourceBoundSmallTranslations.decode(data + Data(" ".utf8), expectedSHA256: digest))
        let catalogueURL = try XCTUnwrap(Bundle.main.url(forResource: "youth-reviewed", withExtension: "json"))
        let listings = try YouthHub.decodeCatalogue(Data(contentsOf: catalogueURL))
        var count = 0
        for listing in listings {
            for input in YouthTranslation.detailInputs(listing) {
                for language in AppLanguage.allCases where language != .en {
                    XCTAssertNotNil(bundle.resolve(input, language: language), "Missing \(language.rawValue) for \(input.field)")
                }
                count += 1
            }
        }
        XCTAssertEqual(count, 50)
        let first = try XCTUnwrap(listings.first)
        let input = YouthTranslation.input(first, "audience", first.audience.original)
        XCTAssertNil(bundle.resolve(.init(listingID: input.listingID, field: input.field, source: input.source + "!"), language: .fr))
        XCTAssertNil(bundle.resolve(.init(listingID: "youth:other", field: input.field, source: input.source), language: .fr))
        XCTAssertNil(bundle.resolve(.init(listingID: input.listingID, field: "notebook", source: input.source), language: .fr))
        XCTAssertNil(bundle.resolve(input, language: .en))
        let note = ListingTranslationInput(listingID: "public-activity", field: "note-0", source: "ASL/LSQ/Deaf interpretation")
        XCTAssertNotNil(bundle.resolve(note, language: .fr))
        XCTAssertNil(bundle.resolve(.init(listingID: "private", field: "notebook-0", source: note.source), language: .fr))
        let session = SessionStore(defaults: UserDefaults(suiteName: "SmallSource.\(UUID().uuidString)")!, preferredLanguages: ["en"])
        session.preferredLanguageCode = AppLanguage.pa.rawValue
        await session.prepareSmallSourceTranslations()
        session.setTranslationDemand(owner: UUID(), inputs: [input])
        XCTAssertEqual(session.translationState(for: input), .translated)
        XCTAssertEqual(session.translatedText(for: input), bundle.resolve(input, language: .pa))
        XCTAssertNil(session.nextTranslationBatch(), "Bundled public fields must not be sent to Apple translation")
        session.preferredLanguageCode = AppLanguage.fr.rawValue
        XCTAssertEqual(session.translatedText(for: input), bundle.resolve(input, language: .fr))
    }

    @MainActor
    func testSchoolLocalizedFormatsAndDigitEntry() throws {
        let session = SessionStore(defaults: UserDefaults(suiteName: "SchoolFormat.\(UUID().uuidString)")!, preferredLanguages: ["en"])
        for language in AppLanguage.allCases {
            session.preferredLanguageCode = language.rawValue
            for (key, fields) in [
                ("hsGradeFormat", ["grade": "9"]),
                ("hsSourceCheckedFormat", ["date": "Nov 10, 2026"]),
                ("hsTotalFormat", ["hours": "2", "minutes": "30"]),
                ("hsEntryMinutesFormat", ["date": "Nov 10, 2026", "minutes": "30"]),
                ("hsOpensFormat", ["date": "Nov 10, 2026"])
            ] {
                let value = SchoolLocalized.format(session, key, fields)
                XCTAssertFalse(value.contains("{"), "Unresolved placeholder in \(language.rawValue): \(key)")
                for field in fields.values { XCTAssertTrue(value.contains(field)) }
                if language.layoutDirection == .rightToLeft { XCTAssertTrue(value.contains("\u{2068}")) }
            }
        }
        XCTAssertEqual(SchoolLocalized.enteredMinutes("٤٥"), 45)
        XCTAssertEqual(SchoolLocalized.enteredMinutes("45"), 45)
        XCTAssertNil(SchoolLocalized.enteredMinutes("4-5"))
        XCTAssertNil(SchoolLocalized.enteredMinutes(""))
    }

    @MainActor
    func testYouthTranslationUsesOnlySourceBoundPublicGuideFields() throws {
        let file = try XCTUnwrap(Bundle.main.url(forResource: "youth-reviewed", withExtension: "json"))
        let listings = try YouthHub.decodeCatalogue(Data(contentsOf: file))
        XCTAssertEqual(listings.count, 9)
        for listing in listings {
            let inputs = YouthTranslation.detailInputs(listing)
            XCTAssertLessThanOrEqual(inputs.count, 40)
            XCTAssertTrue(inputs.allSatisfy { $0.listingID == "youth:" + listing.id && $0.sourceHint == listing.audience.original })
            XCTAssertEqual(inputs.first(where: { $0.field == "title" })?.source, listing.title)
            XCTAssertEqual(inputs.first(where: { $0.field == "audience" })?.source, listing.audience.original)
            XCTAssertFalse(inputs.contains { $0.field == "provider" || $0.field.hasPrefix("notebook") })
            if let commitment = listing.commitmentOriginal {
                XCTAssertEqual(inputs.first(where: { $0.field == "commitment" })?.source, commitment)
            }
        }
        let listing = try XCTUnwrap(listings.first)
        let input = YouthTranslation.input(listing, "audience", listing.audience.original)
        let session = SessionStore(defaults: UserDefaults(suiteName: "YouthTranslation.\(UUID().uuidString)")!, preferredLanguages: ["en"])
        session.preferredLanguageCode = AppLanguage.fr.rawValue
        session.setTranslationDemand(owner: UUID(), inputs: [input])
        let batch = try XCTUnwrap(session.nextTranslationBatch())
        session.preferredLanguageCode = AppLanguage.zh.rawValue
        session.finishTranslationBatch(batch, results: ["0": "stale translation"])
        XCTAssertEqual(session.translatedText(for: input), input.source, "A previous language must not replace current source")
    }

    @MainActor
    func testTranslationRejectsLateResultAfterLanguageSwitch() throws {
        let session = SessionStore(defaults: UserDefaults(suiteName: "TranslationRace.\(UUID().uuidString)")!, preferredLanguages: ["en"])
        session.preferredLanguageCode = AppLanguage.zh.rawValue
        let input = ListingTranslationInput(listingID: "one", field: "description", source: "Join the public library for a hands on workshop exploring robotics and coding with your family.")
        session.setTranslationDemand(owner: UUID(), inputs: [input])
        let batch = try XCTUnwrap(session.nextTranslationBatch())
        session.preferredLanguageCode = AppLanguage.fr.rawValue
        session.finishTranslationBatch(batch, results: ["0": "过期翻译"])
        XCTAssertEqual(session.translatedText(for: input), input.source)
        XCTAssertNotEqual(session.translationState(for: input), .translated)
    }

    @MainActor
    func testTranslationCacheIdentityIncludesFieldAndSource() throws {
        let session = SessionStore(defaults: UserDefaults(suiteName: "TranslationIdentity.\(UUID().uuidString)")!, preferredLanguages: ["en"])
        session.preferredLanguageCode = AppLanguage.fr.rawValue
        let hint = "Join the public library for a hands on workshop exploring robotics and coding with your family."
        let title = ListingTranslationInput(listingID: "one", field: "title", source: "Robotics Club", sourceHint: hint)
        let changed = ListingTranslationInput(listingID: "one", field: "title", source: "Coding Club", sourceHint: hint)
        let otherField = ListingTranslationInput(listingID: "one", field: "city", source: "Robotics Club", sourceHint: hint)
        session.setTranslationDemand(owner: UUID(), inputs: [title])
        let batch = try XCTUnwrap(session.nextTranslationBatch())
        session.finishTranslationBatch(batch, results: ["0": "Club de robotique"])
        XCTAssertEqual(session.translatedText(for: title), "Club de robotique")
        XCTAssertEqual(session.translatedText(for: changed), changed.source)
        XCTAssertEqual(session.translatedText(for: otherField), otherField.source)
    }

    func testTranslationIdentityUsesExactBytesAndSourceHint() {
        let composed = ListingTranslationInput(listingID: "one", field: "title", source: "Café", sourceHint: "English context")
        let decomposed = ListingTranslationInput(listingID: "one", field: "title", source: "Cafe\u{301}", sourceHint: "English context")
        let changedHint = ListingTranslationInput(listingID: "one", field: "title", source: "Café", sourceHint: "Contexte français")
        XCTAssertNotEqual(composed, decomposed)
        XCTAssertNotEqual(composed.key(target: "fr"), decomposed.key(target: "fr"))
        XCTAssertNotEqual(composed.key(target: "fr"), changedHint.key(target: "fr"))
        let noHint = ListingTranslationInput(listingID: "one", field: "description", source: "Text")
        let selfHint = ListingTranslationInput(listingID: "one", field: "description", source: "Text", sourceHint: "Text")
        XCTAssertEqual(noHint, selfHint)
        XCTAssertEqual(noHint.key(target: "fr"), selfHint.key(target: "fr"))
    }

    func testDescriptionSegmentationPreservesExactBytesAndAtomicResponses() throws {
        let source = String(repeating: "Café e\u{301} مرحباً 👩🏽‍💻.  Second sentence preserves spaces.\n", count: 20)
        let input = ListingTranslationInput(listingID: "one", field: "description", source: source)
        let plan = try XCTUnwrap(ListingTranslationPlan.make([input]))
        XCTAssertGreaterThan(plan.requests.count, 1)
        XCTAssertTrue(plan.fields[0].map(\.source).joined().utf8.elementsEqual(source.utf8))
        let outputs = plan.requests.map { ListingTranslationPlan.Result(id: $0.id, source: $0.source, target: "traduction") }
        XCTAssertNotNil(plan.assemble(outputs.reversed().map { $0 })["0"], "Responses may arrive out of order when IDs match")
        XCTAssertNil(plan.assemble(Array(outputs.dropLast()))["0"], "A missing sentence must not publish a partial description")
        XCTAssertNil(plan.assemble(outputs + [outputs[0]])["0"], "A duplicate response must not publish a field")
        var wrong = outputs
        wrong[0] = .init(id: outputs[0].id, source: "different source", target: "traduction")
        XCTAssertNil(plan.assemble(wrong)["0"], "Responses must echo the exact source bytes")
    }

    func testReportedFullDescriptionIsSegmentedWithoutLosingBytes() throws {
        let url = try XCTUnwrap(AppResources.url(forResource: "opportunities", withExtension: "json"))
        let feed = try JSONDecoder().decode(OpportunityListResponse.self, from: Data(contentsOf: url))
        let item = try XCTUnwrap(feed.data.first { $0.id == "tpl-rss-6a2afd9cf56bd86e00b61de1" })
        let plan = try XCTUnwrap(ListingTranslationPlan.make([.init(listingID: item.id, field: "description", source: item.description)]))
        XCTAssertGreaterThan(plan.requests.count, 1)
        XCTAssertTrue(plan.fields[0].map(\.source).joined().utf8.elementsEqual(item.description.utf8))
        XCTAssertTrue(plan.fields[0].map(\.source).joined().contains("September 15 - December 8"))
    }

    func testPreparedOverlayBindsSourceRecordsAndRejectsTamperedSnapshot() throws {
        let item = opportunity(id: "pack-one", title: "Science café", organization: "Library", description: "A complete source description.")
        let encoded = try JSONEncoder().encode(item)
        let object = try JSONSerialization.jsonObject(with: encoded)
        let feed = try JSONSerialization.data(withJSONObject: ["count": 1, "opportunities": [object]], options: [.sortedKeys])
        let titleHash = FullDescriptionBinding.hash(item.title)
        let bodyHash = FullDescriptionBinding.hash(item.description)
        func entry(_ source: String, _ translated: String) -> [String: Any] {
            ["segments": [["ordinal": 0, "source": source, "target": translated,
                            "targetSHA256": FullDescriptionBinding.hash(translated), "endedNormally": true]]]
        }
        let packObject: [String: Any] = [
            "schemaVersion": 1, "locale": "fr", "generatedAt": "2026-11-10T00:00:00Z", "expiresAt": "2026-11-11T00:00:00Z",
            "sourceIndex": ["sourceFeedSHA256": FullDescriptionBinding.hashBytes(feed), "records": [["id": item.id, "provider": item.organization,
                "sourceURL": item.sourceUrl, "titleSHA256": titleHash, "descriptionSHA256": bodyHash]]],
            "entryCount": 2, "entries": [titleHash: entry(item.title, "Café scientifique"), bodyHash: entry(item.description, "Rassemblement éducatif.")]
        ]
        let pack = try JSONSerialization.data(withJSONObject: packObject, options: [.sortedKeys])
        let now = ISO8601DateFormatter().date(from: "2026-11-10T12:00:00Z")!
        let digest = FullDescriptionBinding.hashBytes(pack)
        let overlay = try PreparedListingOverlay.validate(data: pack, sourceFeedData: feed, locale: .fr, expectedPackSHA256: digest, now: now)
        let feedHash = FullDescriptionBinding.hashBytes(feed)
        XCTAssertEqual(overlay.resolve(item, now: now)?.title, "Café scientifique")
        XCTAssertEqual(overlay.resolve(item, now: now)?.description, "Rassemblement éducatif.")
        let searchIndex = LocalOpportunitySnapshot.prepareSearchIndex([item], displayLanguage: .fr, overlay: overlay, feedSHA256: feedHash, now: now)
        let results = LocalOpportunitySnapshot.filter([item], query: "rassemblement", mode: .all, filters: OpportunityFilters(), displayLanguage: .fr, now: now, preparedSearchIndex: searchIndex, preparedOverlay: overlay, currentFeedSHA256: feedHash)
        XCTAssertEqual(results.map(\.id), [item.id])
        let wrongFeed = FullDescriptionBinding.hashBytes(feed + Data(" ".utf8))
        let wrongIndex = LocalOpportunitySnapshot.prepareSearchIndex([item], displayLanguage: .fr, overlay: overlay, feedSHA256: wrongFeed, now: now)
        let wrongResults = LocalOpportunitySnapshot.filter([item], query: "rassemblement", mode: .all, filters: OpportunityFilters(), displayLanguage: .fr, now: now, preparedSearchIndex: wrongIndex, preparedOverlay: overlay, currentFeedSHA256: wrongFeed)
        XCTAssertEqual(wrongResults.map(\.id), [item.id], "Unrelated feed metadata must not hide a matching translated record")
        let changed = opportunity(id: item.id, title: item.title, organization: item.organization, description: "A changed source description.")
        XCTAssertNil(overlay.resolve(changed, now: now))
        XCTAssertNil(overlay.resolve(opportunity(id: item.id, title: "Changed title", organization: item.organization, description: item.description), now: now))
        XCTAssertNil(overlay.resolve(opportunity(id: item.id, title: item.title, organization: "Different provider", description: item.description), now: now))
        XCTAssertNil(overlay.resolve(opportunity(id: item.id, title: item.title, organization: item.organization, description: item.description, sourceURL: "https://example.com/changed"), now: now))
        XCTAssertNil(overlay.resolve(opportunity(id: "new-record", title: item.title, organization: item.organization, description: item.description), now: now))
        XCTAssertNil(overlay.resolve(item, now: now.addingTimeInterval(2 * 24 * 60 * 60)))
        XCTAssertThrowsError(try PreparedListingOverlay.validate(data: pack, sourceFeedData: feed, locale: .es, expectedPackSHA256: digest, now: now))
        XCTAssertThrowsError(try PreparedListingOverlay.validate(data: pack, sourceFeedData: feed + Data(" ".utf8), locale: .fr, expectedPackSHA256: digest, now: now))
        XCTAssertThrowsError(try PreparedListingOverlay.validate(data: pack + Data(" ".utf8), sourceFeedData: feed, locale: .fr, expectedPackSHA256: digest, now: now))
    }

    func testPreparedOverlayAllowsOnlyExactReviewedVerbatimIdentifiers() throws {
        let now = ISO8601DateFormatter().date(from: "2026-11-10T12:00:00Z")!
        func candidate(_ literal: String, target: String, kind: String, ended: Bool, modelEnded: Bool) throws -> (Data, Data) {
            let item = opportunity(id: "identifier-test", title: "Explore \(literal) today", organization: "Library", description: "Complete source.")
            let object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(item))
            let feed = try JSONSerialization.data(withJSONObject: ["count": 1, "opportunities": [object]], options: [.sortedKeys])
            let titleHash = FullDescriptionBinding.hash(item.title), bodyHash = FullDescriptionBinding.hash(item.description)
            func segment(_ ordinal: Int, _ source: String, _ value: String, _ normal: Bool, _ kind: String? = nil) -> [String: Any] {
                var row: [String: Any] = ["ordinal": ordinal, "source": source, "target": value, "targetSHA256": FullDescriptionBinding.hash(value), "endedNormally": normal]
                if let kind {
                    row["kind"] = kind
                    if kind == "verbatim-identifier" {
                        row["sourceTokenID"] = NSNull(); row["targetTokenID"] = NSNull(); row["responseLocale"] = NSNull()
                    }
                }
                return row
            }
            let title = [segment(0, "Explore ", "Explorer ", modelEnded), segment(1, literal, target, ended, kind), segment(2, " today", " aujourd’hui", true)]
            let body = [segment(0, item.description, "Source complète.", true)]
            let pack: [String: Any] = ["schemaVersion": 1, "locale": "fr", "generatedAt": "2026-11-10T00:00:00Z", "expiresAt": "2026-11-11T00:00:00Z",
                "sourceIndex": ["sourceFeedSHA256": FullDescriptionBinding.hashBytes(feed), "records": [["id": item.id, "provider": item.organization, "sourceURL": item.sourceUrl, "titleSHA256": titleHash, "descriptionSHA256": bodyHash]]],
                "entryCount": 2, "entries": [titleHash: ["segments": title], bodyHash: ["segments": body]]]
            return (try JSONSerialization.data(withJSONObject: pack, options: [.sortedKeys]), feed)
        }
        func validate(_ pair: (Data, Data)) throws -> PreparedListingOverlay {
            try PreparedListingOverlay.validate(data: pair.0, sourceFeedData: pair.1, locale: .fr, expectedPackSHA256: FullDescriptionBinding.hashBytes(pair.0), now: now)
        }
        for literal in ["AI", "API", "CSS", "HTML", "SQL", "STEAM", "STEM", " AI "] {
            XCTAssertNoThrow(try validate(candidate(literal, target: literal, kind: "verbatim-identifier", ended: false, modelEnded: true)))
        }
        XCTAssertThrowsError(try validate(candidate("AI", target: "NAI", kind: "verbatim-identifier", ended: false, modelEnded: true)))
        XCTAssertThrowsError(try validate(candidate("XYZ", target: "XYZ", kind: "verbatim-identifier", ended: false, modelEnded: true)))
        XCTAssertThrowsError(try validate(candidate("AI", target: "AI", kind: "verbatim-identifier", ended: true, modelEnded: true)))
        XCTAssertThrowsError(try validate(candidate("AI", target: "AI", kind: "unknown", ended: false, modelEnded: true)))
        let oversize = String(repeating: " ", count: 127) + "AI"
        XCTAssertThrowsError(try validate(candidate(oversize, target: oversize, kind: "verbatim-identifier", ended: false, modelEnded: true)))
        let validPair = try candidate("AI", target: "AI", kind: "verbatim-identifier", ended: false, modelEnded: true)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: validPair.0) as? [String: Any])
        var entries = try XCTUnwrap(object["entries"] as? [String: [String: Any]])
        let titleHash = FullDescriptionBinding.hash("Explore AI today")
        var entry = try XCTUnwrap(entries[titleHash])
        var segments = try XCTUnwrap(entry["segments"] as? [[String: Any]])
        segments[1]["sourceTokenID"] = 42
        entry["segments"] = segments; entries[titleHash] = entry; object["entries"] = entries
        let invalidIDs = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        XCTAssertThrowsError(try validate((invalidIDs, validPair.1)))
        segments[1]["sourceTokenID"] = NSNull(); segments[1].removeValue(forKey: "responseLocale")
        entry["segments"] = segments; entries[titleHash] = entry; object["entries"] = entries
        let missingEvidence = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        XCTAssertThrowsError(try validate((missingEvidence, validPair.1)))
        XCTAssertThrowsError(try validate(candidate("AI", target: "AI", kind: "verbatim-identifier", ended: false, modelEnded: false)))
    }

    @MainActor
    func testPreparedOverlayStoreRetainsMatchingRecordsAndExpires() async throws {
        let defaults = UserDefaults.standard
        let oldLanguage = defaults.string(forKey: AppLanguage.preferredLanguageDefaultsKey)
        defer {
            if let oldLanguage { defaults.set(oldLanguage, forKey: AppLanguage.preferredLanguageDefaultsKey) }
            else { defaults.removeObject(forKey: AppLanguage.preferredLanguageDefaultsKey) }
        }
        defaults.set("fr", forKey: AppLanguage.preferredLanguageDefaultsKey)
        var clock = ISO8601DateFormatter().date(from: "2026-11-10T12:00:00Z")!
        let item = opportunity(id: "store-pack", title: "Science café", organization: "Library", description: "A complete source description.")
        let itemObject = try JSONSerialization.jsonObject(with: JSONEncoder().encode(item))
        let feed = try JSONSerialization.data(withJSONObject: ["count": 1, "opportunities": [itemObject]], options: [.sortedKeys])
        let titleHash = FullDescriptionBinding.hash(item.title), bodyHash = FullDescriptionBinding.hash(item.description)
        func entry(_ source: String, _ translated: String) -> [String: Any] {
            ["segments": [["ordinal": 0, "source": source, "target": translated,
                            "targetSHA256": FullDescriptionBinding.hash(translated), "endedNormally": true]]]
        }
        let packObject: [String: Any] = ["schemaVersion": 1, "locale": "fr", "generatedAt": "2026-11-10T00:00:00Z", "expiresAt": "2026-11-11T00:00:00Z",
            "sourceIndex": ["sourceFeedSHA256": FullDescriptionBinding.hashBytes(feed), "records": [["id": item.id, "provider": item.organization,
                "sourceURL": item.sourceUrl, "titleSHA256": titleHash, "descriptionSHA256": bodyHash]]],
            "entryCount": 2, "entries": [titleHash: entry(item.title, "Café scientifique"), bodyHash: entry(item.description, "Rassemblement éducatif.")]]
        let pack = try JSONSerialization.data(withJSONObject: packObject, options: [.sortedKeys])
        let response = OpportunityListResponse(data: [item], meta: .init(activeCount: 1, lastUpdated: nil), sourceFeedBytes: feed)
        let store = OpportunityStore(api: APIClient(), defaults: UserDefaults(suiteName: "PreparedStore.\(UUID().uuidString)")!, now: { clock })
        await store.retainPreparedFeedForTesting(response)
        store.query = "rassemblement"
        let installed = try await store.installPreparedOverlay(data: pack, expectedPackSHA256: FullDescriptionBinding.hashBytes(pack), locale: .fr)
        XCTAssertTrue(installed)
        XCTAssertEqual(store.opportunities.map(\.id), [item.id])
        XCTAssertEqual(store.preparedText(for: item, locale: .fr)?.title, "Café scientifique")
        clock.addTimeInterval(24 * 60 * 60)
        await store.reconcilePreparedOverlay()
        XCTAssertNil(store.preparedText(for: item, locale: .fr))
        XCTAssertTrue(store.opportunities.isEmpty, "Expired translated search terms must not retain stale results")

        clock.addTimeInterval(-24 * 60 * 60)
        _ = try await store.installPreparedOverlay(data: pack, expectedPackSHA256: FullDescriptionBinding.hashBytes(pack), locale: .fr)
        let changedBytes = feed + Data(" ".utf8)
        await store.retainPreparedFeedForTesting(OpportunityListResponse(data: [item], meta: response.meta, sourceFeedBytes: changedBytes))
        XCTAssertEqual(store.preparedText(for: item, locale: .fr)?.title, "Café scientifique", "Unchanged record remains bound after metadata-only feed changes")
        let changedItem = opportunity(id: item.id, title: item.title, organization: item.organization, description: "Changed source.")
        XCTAssertNil(store.preparedText(for: changedItem, locale: .fr), "Changed content may not reuse an older translation")
        do {
            _ = try await store.installPreparedOverlay(data: pack, expectedPackSHA256: FullDescriptionBinding.hashBytes(pack), locale: .fr)
            XCTFail("Current feed bytes must not masquerade as the original pinned source snapshot")
        } catch { }
        let repinned = try await store.installPreparedOverlay(data: pack, expectedPackSHA256: FullDescriptionBinding.hashBytes(pack), locale: .fr, pinnedSourceFeed: feed)
        XCTAssertTrue(repinned)
        XCTAssertEqual(store.preparedText(for: item, locale: .fr)?.title, "Café scientifique")
    }

    func testBundledTranslationsRequireExactCurrentSourceIdentity() {
        let original = opportunity(id: "same-id", title: "Science café", organization: "Library", description: "Original source.")
        let same = opportunity(id: "same-id", title: "Science café", organization: "Library", description: "Original source.")
        let changedBody = opportunity(id: "same-id", title: "Science café", organization: "Library", description: "Changed source.")
        let changedBytes = opportunity(id: "same-id", title: "Science cafe\u{301}", organization: "Library", description: "Original source.")
        let changedProvider = opportunity(id: "same-id", title: "Science café", organization: "Other Library", description: "Original source.")
        XCTAssertTrue(APIClient.sameBundledSource(original, same))
        XCTAssertFalse(APIClient.sameBundledSource(original, changedBody))
        XCTAssertFalse(APIClient.sameBundledSource(original, changedBytes))
        XCTAssertFalse(APIClient.sameBundledSource(original, changedProvider))
    }

    @MainActor
    func testUpdatedSourceReplacesOwnerDemandAndRejectsOldBatch() throws {
        let session = SessionStore(defaults: UserDefaults(suiteName: "TranslationRefresh.\(UUID().uuidString)")!, preferredLanguages: ["en"])
        session.preferredLanguageCode = AppLanguage.fr.rawValue
        let original = ListingTranslationInput(listingID: "one", field: "description", source: "Join the public library for a hands on workshop exploring robotics and coding with your family.")
        let updated = ListingTranslationInput(listingID: "one", field: "description", source: "Join the public library for a different workshop exploring science and engineering with your family.")
        let owner = UUID()
        session.setTranslationDemand(owner: owner, inputs: [original])
        let oldBatch = try XCTUnwrap(session.nextTranslationBatch())
        session.setTranslationDemand(owner: owner, inputs: [updated])
        XCTAssertFalse(session.isTranslationBatchDemanded(oldBatch))
        session.abandonTranslationBatch(oldBatch)
        let newBatch = try XCTUnwrap(session.nextTranslationBatch())
        XCTAssertEqual(newBatch.inputs, [updated])
        session.finishTranslationBatch(oldBatch, results: ["0": "stale"])
        session.finishTranslationBatch(newBatch, results: ["0": "nouveau"])
        XCTAssertEqual(session.translatedText(for: updated), "nouveau")
        XCTAssertEqual(session.translatedText(for: original), original.source)
    }

    @MainActor
    func testTranslationSameLanguageKeepsOriginalWithoutRequest() {
        let session = SessionStore(defaults: UserDefaults(suiteName: "TranslationSame.\(UUID().uuidString)")!, preferredLanguages: ["en"])
        session.preferredLanguageCode = AppLanguage.en.rawValue
        let input = ListingTranslationInput(listingID: "one", field: "description", source: "Join the public library for a hands on workshop exploring robotics and coding with your family.")
        session.setTranslationDemand(owner: UUID(), inputs: [input])
        XCTAssertNil(session.nextTranslationBatch())
        XCTAssertEqual(session.translationState(for: input), .original)
        XCTAssertEqual(session.translatedText(for: input), input.source)
    }

    func testTranslationDetectsActualFrenchTextBeforeEnglishHint() {
        let input = ListingTranslationInput(listingID: "one", field: "title", source: "Découvrez les sciences et les technologies avec toute votre famille", sourceHint: "Join the public library for a hands on workshop exploring robotics and coding with your family.")
        XCTAssertEqual(SessionStore.detectTranslationSource(input), "fr")
    }

    @MainActor
    func testMarkhamMixedTitleAndBodyKeepEnglishAndRequestTraditionalChinese() async throws {
        let url = try XCTUnwrap(AppResources.url(forResource: "opportunities", withExtension: "json"))
        let feed = try JSONDecoder().decode(OpportunityListResponse.self, from: Data(contentsOf: url))
        let item = try XCTUnwrap(feed.data.first { $0.id == "markham-rss-6aeffe149d27a000455676ab" })
        let session = SessionStore(defaults: UserDefaults(suiteName: "MarkhamMixed.\(UUID().uuidString)")!, preferredLanguages: ["en"])
        let owner = UUID()
        for (field, source, marker) in [("title", item.title, "智能"), ("description", item.description, "想利用")] {
            let boundary = try XCTUnwrap(source.range(of: marker)?.lowerBound)
            let input = ListingTranslationInput(listingID: item.id, field: field, source: source, sourceHint: item.description)
            session.setTranslationDemand(owner: owner, inputs: [input])
            let ready = await session.prepareTranslationDetections()
            XCTAssertTrue(ready)
            let batch = try XCTUnwrap(session.nextTranslationBatch(allowSynchronousDetection: false))
            XCTAssertEqual(batch.target, "en")
            XCTAssertEqual(batch.sourceLanguage, "zh-Hant")
            XCTAssertEqual(batch.demandedInputs, [input])
            XCTAssertEqual(batch.inputs.map(\.source), [String(source[boundary...])])
            XCTAssertTrue(session.isTranslationBatchDemanded(batch))

            let plan = try XCTUnwrap(ListingTranslationPlan.make(batch.inputs))
            let responses = plan.requests.map { ListingTranslationPlan.Result(id: $0.id, source: $0.source, target: "Test translation") }
            let results = plan.assemble(Array(responses.reversed()))
            let translated = try XCTUnwrap(results["0"])
            session.finishTranslationBatch(batch, results: results)
            XCTAssertEqual(session.translationState(for: input), .translated)
            XCTAssertTrue(session.translatedText(for: input).utf8.elementsEqual((source[..<boundary] + translated).utf8))
        }
    }

    @MainActor
    func testMixedFieldPublishesOnlyAfterAllSourceLanguagesSucceed() throws {
        let session = SessionStore(defaults: UserDefaults(suiteName: "MixedAtomic.\(UUID().uuidString)")!, preferredLanguages: ["fr"])
        let input = ListingTranslationInput(listingID: "mixed", field: "title",
            source: "Learn to find places and use public transit. 學習使用智能手機地圖規劃交通路線。")
        let owner = UUID()
        session.setTranslationDemand(owner: owner, inputs: [input])
        let first = try XCTUnwrap(session.nextTranslationBatch())
        XCTAssertEqual(first.sourceLanguage, "en")
        session.finishTranslationBatch(first, results: ["0": "Première partie. "])
        XCTAssertEqual(session.translatedText(for: input), input.source)
        XCTAssertEqual(session.translationState(for: input), .waiting)
        let second = try XCTUnwrap(session.nextTranslationBatch())
        XCTAssertEqual(second.sourceLanguage, "zh-Hant")
        session.finishTranslationBatch(second, results: [:], failure: .unavailable)
        XCTAssertEqual(session.translationState(for: input), .unavailable)
        XCTAssertEqual(session.translatedText(for: input), input.source)

        session.retryTranslations()
        let retry = try XCTUnwrap(session.nextTranslationBatch())
        session.finishTranslationBatch(retry, results: ["0": "Première partie. "])
        let last = try XCTUnwrap(session.nextTranslationBatch())
        session.finishTranslationBatch(last, results: ["0": "Dernière partie."])
        XCTAssertEqual(session.translatedText(for: input), "Première partie. Dernière partie.")

        session.preferredLanguageCode = "es"
        let oldTarget = try XCTUnwrap(session.nextTranslationBatch())
        session.finishTranslationBatch(oldTarget, results: ["0": "Primero. "])
        let stale = try XCTUnwrap(session.nextTranslationBatch())
        session.removeTranslationDemand(owner: owner)
        XCTAssertFalse(session.isTranslationBatchDemanded(stale))
        session.abandonTranslationBatch(stale)
        session.setTranslationDemand(owner: owner, inputs: [input])
        let replacement = try XCTUnwrap(session.nextTranslationBatch())
        XCTAssertEqual(replacement.sourceLanguage, "en")
        session.preferredLanguageCode = "en"
        session.finishTranslationBatch(replacement, results: ["0": "stale"])
        XCTAssertEqual(session.translatedText(for: input), input.source)
    }

    @MainActor
    func testLongSingleLanguageDescriptionStillTranslatesAfterBoundedDetection() async throws {
        let session = SessionStore(defaults: UserDefaults(suiteName: "LongSingle.\(UUID().uuidString)")!, preferredLanguages: ["fr"])
        let owner = UUID()
        let source = (1...105).map { "Explore science with your family at library number \($0). " }.joined()
        let input = ListingTranslationInput(listingID: "long", field: "description", source: source)
        session.setTranslationDemand(owner: owner, inputs: [input])
        let prepared = await session.prepareTranslationDetections()
        XCTAssertTrue(prepared)
        let batch = try XCTUnwrap(session.nextTranslationBatch(allowSynchronousDetection: false))
        XCTAssertEqual(batch.inputs, [input])
        XCTAssertEqual(batch.sourceLanguage, "en")
        let plan = try XCTUnwrap(ListingTranslationPlan.make(batch.inputs))
        XCTAssertTrue(plan.requests.count <= 64)
        XCTAssertTrue(plan.requests.allSatisfy { $0.source.utf8.count <= 512 })
        XCTAssertTrue(plan.fields[0].map(\.source).joined().utf8.elementsEqual(source.utf8))
        session.finishTranslationBatch(batch, results: plan.assemble(plan.requests.map {
            .init(id: $0.id, source: $0.source, target: "Traduction")
        }))
        XCTAssertEqual(session.translationState(for: input), .translated)

        let mixed = ListingTranslationInput(listingID: "long", field: "description",
            source: "學習使用智能手機地圖規劃交通路線。 " + source)
        session.setTranslationDemand(owner: owner, inputs: [mixed])
        XCTAssertNil(session.nextTranslationBatch())
        XCTAssertEqual(session.translationState(for: mixed), .unavailable)
        XCTAssertEqual(session.translatedText(for: mixed), mixed.source)
    }

    func testTranslationResponseLanguageMustMatchRequestedTarget() {
        XCTAssertTrue(SessionStore.acceptsTranslationTarget(requested: "yue-Hant", returned: "zh-HK"))
        XCTAssertTrue(SessionStore.acceptsTranslationTarget(requested: "yue-Hant", returned: "yue"))
        XCTAssertFalse(SessionStore.acceptsTranslationTarget(requested: "yue-Hant", returned: "zh"))
        XCTAssertFalse(SessionStore.acceptsTranslationTarget(requested: "yue-Hant", returned: "zh-TW"))
        XCTAssertTrue(SessionStore.acceptsTranslationTarget(requested: "zh-Hans", returned: "zh"))
        XCTAssertFalse(SessionStore.acceptsTranslationTarget(requested: "zh-Hans", returned: "zh-HK"))
        XCTAssertFalse(SessionStore.acceptsTranslationTarget(requested: "zh-Hans", returned: "zh-Hant"))
        XCTAssertTrue(SessionStore.acceptsTranslationTarget(requested: "fr", returned: "fr-CA"))
        XCTAssertTrue(SessionStore.acceptsTranslationTarget(requested: "fil", returned: "tl"))
        XCTAssertFalse(SessionStore.acceptsTranslationTarget(requested: "fr", returned: "es"))
    }

    @MainActor
    func testTranslationDemandOverBudgetReportsUnavailableAndPublishes() {
        let session = SessionStore(defaults: UserDefaults(suiteName: "TranslationBudget.\(UUID().uuidString)")!, preferredLanguages: ["en"])
        session.preferredLanguageCode = AppLanguage.fr.rawValue
        let inputs = (0..<41).map { ListingTranslationInput(listingID: "one", field: "note-\($0)", source: "A public library activity for children and their families.") }
        let previousRevision = session.translationWorkRevision
        session.setTranslationDemand(owner: UUID(), inputs: inputs)
        XCTAssertGreaterThan(session.translationWorkRevision, previousRevision)
        XCTAssertEqual(session.translationState(for: inputs[40]), .unavailable)
        XCTAssertEqual(session.translatedText(for: inputs[40]), inputs[40].source)
    }

    @MainActor
    func testSameLanguageDemandContinuesBeyondClassificationLimit() {
        let session = SessionStore(defaults: UserDefaults(suiteName: "TranslationDrain.\(UUID().uuidString)")!, preferredLanguages: ["en"])
        session.preferredLanguageCode = AppLanguage.en.rawValue
        let inputs = (0..<300).map { ListingTranslationInput(listingID: "listing-\($0)", field: "description", source: "Join the public library for a hands on workshop exploring robotics and coding with your family.") }
        for start in stride(from: 0, to: inputs.count, by: 40) {
            session.setTranslationDemand(owner: UUID(), inputs: Array(inputs[start..<min(start + 40, inputs.count)]))
        }
        let revision = session.translationWorkRevision
        XCTAssertNil(session.nextTranslationBatch())
        XCTAssertGreaterThan(session.translationWorkRevision, revision)
        for _ in 0..<30 where inputs.contains(where: { session.translationState(for: $0) == .waiting }) {
            XCTAssertNil(session.nextTranslationBatch())
        }
        XCTAssertTrue(inputs.allSatisfy { session.translationState(for: $0) == .original })
    }

    @MainActor
    func testEvictedActiveTranslationDoesNotClaimTranslatedOrLoop() throws {
        let session = SessionStore(defaults: UserDefaults(suiteName: "TranslationEviction.\(UUID().uuidString)")!, preferredLanguages: ["en"])
        session.preferredLanguageCode = AppLanguage.fr.rawValue
        let inputs = (0..<257).map { ListingTranslationInput(listingID: "listing-\($0)", field: "description", source: "Join the public library for a hands on workshop exploring robotics and coding with your family.") }
        for start in stride(from: 0, to: inputs.count, by: 40) {
            session.setTranslationDemand(owner: UUID(), inputs: Array(inputs[start..<min(start + 40, inputs.count)]))
        }
        var batchCount = 0
        while let batch = session.nextTranslationBatch() {
            batchCount += 1
            XCTAssertLessThan(batchCount, 40, "Active cache eviction must not requeue forever")
            session.finishTranslationBatch(batch, results: Dictionary(uniqueKeysWithValues: batch.inputs.indices.map { (String($0), "texte traduit") }))
        }
        let evicted = inputs.filter { session.translationState(for: $0) == .failed }
        XCTAssertEqual(evicted.count, 1)
        XCTAssertEqual(session.translatedText(for: try XCTUnwrap(evicted.first)), inputs[0].source)
    }

    @MainActor
    func testLanguageDetectionAllowsMainActorHeartbeat() async {
        let session = SessionStore(defaults: UserDefaults(suiteName: "TranslationHeartbeat.\(UUID().uuidString)")!, preferredLanguages: ["en"])
        session.preferredLanguageCode = AppLanguage.fr.rawValue
        let body = String(repeating: "Join the public library for a workshop on science, robotics and engineering. ", count: 25)
        let inputs = (0..<12).map { ListingTranslationInput(listingID: "listing-\($0)", field: "description", source: body) }
        session.setTranslationDemand(owner: UUID(), inputs: inputs)
        let heartbeat = Task { @MainActor in
            let start = Date()
            try? await Task.sleep(nanoseconds: 20_000_000)
            return Date().timeIntervalSince(start)
        }
        await Task.yield()
        let prepared = await session.prepareTranslationDetections()
        let delay = await heartbeat.value
        XCTAssertTrue(prepared)
        XCTAssertLessThan(delay, 0.5, "Language detection must not block the main actor for half a second")
        XCTAssertNotNil(session.nextTranslationBatch(allowSynchronousDetection: false))
    }

    @MainActor
    func testIncompleteTranslationBatchDoesNotInventMissingText() throws {
        let session = SessionStore(defaults: UserDefaults(suiteName: "TranslationPartial.\(UUID().uuidString)")!, preferredLanguages: ["en"])
        session.preferredLanguageCode = AppLanguage.fr.rawValue
        let hint = "Join the public library for a hands on workshop exploring robotics and coding with your family."
        let a = ListingTranslationInput(listingID: "one", field: "title", source: "Robotics Club", sourceHint: hint)
        let b = ListingTranslationInput(listingID: "two", field: "title", source: "Coding Club", sourceHint: hint)
        session.setTranslationDemand(owner: UUID(), inputs: [a, b])
        let batch = try XCTUnwrap(session.nextTranslationBatch())
        XCTAssertEqual(batch.inputs, [a, b])
        session.finishTranslationBatch(batch, results: ["0": "Club de robotique"])
        XCTAssertEqual(session.translationState(for: a), .translated)
        XCTAssertEqual(session.translationState(for: b), .failed)
        XCTAssertEqual(session.translatedText(for: b), b.source)
    }

    @MainActor
    func testSessionSummaryFallsBackToEnglishOnceWhenTranslationIsMissing() {
        let defaults = UserDefaults.standard
        let previousLanguage = defaults.string(forKey: "preferredLanguageCode")
        defer {
            if let previousLanguage {
                defaults.set(previousLanguage, forKey: "preferredLanguageCode")
            } else {
                defaults.removeObject(forKey: "preferredLanguageCode")
            }
        }

        let session = SessionStore()
        session.preferredLanguageCode = AppLanguage.es.rawValue
        let englishOnly = opportunity(
            id: "session-fallback",
            title: "Robotics Club",
            organization: "Public Library",
            description: "Build robots.",
            summary: "Build robots."
        )

        let summary = session.summary(for: englishOnly)

        XCTAssertTrue(summary.contains("Build robots."))
        XCTAssertEqual(summary.components(separatedBy: "Build robots.").count - 1, 1)
        XCTAssertFalse(summary.contains(AppText.shared.string("summaryTemplate", language: .es)))
    }

    func testEveryLaunchLanguageHasEveryEnglishKey() throws {
        let url = try XCTUnwrap(AppResources.url(forResource: "app_strings", withExtension: "json"))
        let data = try Data(contentsOf: url)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let english = try XCTUnwrap(json["en"] as? [String: String])

        for language in AppLanguage.allCases {
            let strings = try XCTUnwrap(json[language.rawValue] as? [String: String])
            for key in english.keys {
                XCTAssertNotNil(strings[key], "\(language.rawValue) is missing \(key)")
            }
        }
    }

    func testEveryLaunchLanguageHasMetadataAndNonEmptyStrings() throws {
        let url = try XCTUnwrap(AppResources.url(forResource: "app_strings", withExtension: "json"))
        let data = try Data(contentsOf: url)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let meta = try XCTUnwrap(json["languageMeta"] as? [String: [String: String]])
        let english = try XCTUnwrap(json["en"] as? [String: String])

        for language in AppLanguage.allCases {
            let info = try XCTUnwrap(meta[language.rawValue], "\(language.rawValue) is missing language metadata")
            XCTAssertFalse((info["label"] ?? "").isEmpty, "\(language.rawValue) is missing a language label")
            XCTAssertFalse((info["native"] ?? "").isEmpty, "\(language.rawValue) is missing a native language label")
            XCTAssertEqual(info["dir"], [.ar, .fa, .ur].contains(language) ? "rtl" : "ltr")

            let strings = try XCTUnwrap(json[language.rawValue] as? [String: String])
            for key in english.keys {
                let value = try XCTUnwrap(strings[key], "\(language.rawValue) is missing \(key)")
                XCTAssertFalse(value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "\(language.rawValue).\(key) is empty")
            }
        }
    }

    func testReleaseStringsDoNotExposeBackendSetupInstructions() throws {
        let url = try XCTUnwrap(AppResources.url(forResource: "app_strings", withExtension: "json"))
        let data = try Data(contentsOf: url)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let forbiddenPhrases = ["connect rails", "oauth callback", "before testflight"]

        for language in AppLanguage.allCases {
            let strings = try XCTUnwrap(json[language.rawValue] as? [String: String])
            for (key, value) in strings {
                let lowercased = value.lowercased()
                for phrase in forbiddenPhrases {
                    XCTAssertFalse(
                        lowercased.contains(phrase),
                        "\(language.rawValue).\(key) exposes developer setup copy: \(value)"
                    )
                }
            }
        }
    }

    func testSettingsDoesNotExposeAppleSignInWithoutTokenExchange() throws {
        let repoRoot = testRepositoryRoot
        let settingsView = repoRoot.appendingPathComponent("GTAFreeSTEM/SettingsView.swift")
        let sessionStore = repoRoot.appendingPathComponent("GTAFreeSTEM/SessionStore.swift")

        XCTAssertFalse(
            try String(contentsOf: settingsView).contains("SignInWithAppleButton"),
            "Do not show Sign in with Apple until iOS exchanges Apple credentials for a backend API token."
        )
        XCTAssertFalse(
            try String(contentsOf: sessionStore).contains("ASAuthorization"),
            "SessionStore should not handle Apple authorization without a backend token exchange."
        )
    }

    func testLegalAndSupportLinksUseDistinctProductionHTTPSPages() {
        let expected: [(URL, String)] = [
            (AppLegalLinks.privacyPolicy, "https://gta-free-stem.pages.dev/privacy/"),
            (AppLegalLinks.termsOfUse, "https://gta-free-stem.pages.dev/terms/"),
            (AppLegalLinks.support, "https://gta-free-stem.pages.dev/support/")
        ]

        XCTAssertEqual(Set(expected.map(\.0)).count, expected.count)
        for (url, absoluteString) in expected {
            XCTAssertEqual(url.scheme, "https")
            XCTAssertEqual(url.host, "gta-free-stem.pages.dev")
            XCTAssertEqual(url.absoluteString, absoluteString)
        }
    }

    func testSupportViewDoesNotCollectOrPersistSubmissionPersonalData() throws {
        let repoRoot = testRepositoryRoot
        let submitView = repoRoot.appendingPathComponent("GTAFreeSTEM/SubmitView.swift")
        let contents = try String(contentsOf: submitView)

        XCTAssertFalse(contents.contains("TextField("), "Release support view should not collect name, email, feedback, or submission text while App Privacy says no collected user data.")
        XCTAssertFalse(contents.contains("previewSubmissions"), "Release support view must not store personal submission drafts in UserDefaults.")
        XCTAssertFalse(contents.contains("UserDefaults.standard.set"), "Release support view must not persist personal support data locally.")
        XCTAssertFalse(contents.contains("sendFeedback("), "Release support view should not transmit feedback until backend privacy handling is live.")
        XCTAssertFalse(contents.contains("submitMissingOpportunity("), "Release support view should not transmit missing-opportunity submissions until backend privacy handling is live.")
    }

    func testReleaseAPIClientContainsOnlyReadOnlyFeedRequests() throws {
        let repoRoot = testRepositoryRoot
        let apiClient = repoRoot.appendingPathComponent("GTAFreeSTEM/APIClient.swift")
        let contents = try String(contentsOf: apiClient)

        XCTAssertFalse(contents.contains("session.data(for:"), "The privacy-safe release client must not make mutating URLSession requests.")
        XCTAssertFalse(contents.contains("httpMethod"), "The privacy-safe release client must not set POST, PUT, PATCH, or DELETE request methods.")
        XCTAssertFalse(contents.contains("onrender.com"), "The retired account backend must not be compiled into the release client.")
        XCTAssertFalse(contents.contains("saved_opportunities"))
        XCTAssertFalse(contents.contains("missing_opportunity_submissions"))
        XCTAssertFalse(contents.contains("hunt_refresh"))
    }

    func testPermissionCopyIsLocalizedForLaunchLanguages() {
        for language in AppLanguage.allCases {
            XCTAssertNotNil(
                AppResources.path(
                    forResource: "InfoPlist",
                    ofType: "strings",
                    inDirectory: nil,
                    forLocalization: language.localeIdentifier
                ),
                "\(language.rawValue) is missing localized permission copy"
            )
        }
    }

    func testPrivacyManifestDeclaresLocalStorageAndConservativeFeedProviderDisclosure() throws {
        let url = try XCTUnwrap(AppResources.url(forResource: "PrivacyInfo", withExtension: "xcprivacy"))
        let data = try Data(contentsOf: url)
        let plist = try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])

        XCTAssertEqual(plist["NSPrivacyTracking"] as? Bool, false)
        XCTAssertTrue((plist["NSPrivacyTrackingDomains"] as? [String] ?? []).isEmpty)
        let collectedDataTypes = try XCTUnwrap(plist["NSPrivacyCollectedDataTypes"] as? [[String: Any]])
        XCTAssertEqual(collectedDataTypes.count, 2)
        for type in [
            "NSPrivacyCollectedDataTypeCoarseLocation",
            "NSPrivacyCollectedDataTypeOtherDiagnosticData"
        ] {
            let declaration = try XCTUnwrap(collectedDataTypes.first {
                $0["NSPrivacyCollectedDataType"] as? String == type
            })
            XCTAssertEqual(declaration["NSPrivacyCollectedDataTypeLinked"] as? Bool, true)
            XCTAssertEqual(declaration["NSPrivacyCollectedDataTypeTracking"] as? Bool, false)
            XCTAssertEqual(
                Set(declaration["NSPrivacyCollectedDataTypePurposes"] as? [String] ?? []),
                [
                    "NSPrivacyCollectedDataTypePurposeAnalytics",
                    "NSPrivacyCollectedDataTypePurposeAppFunctionality"
                ]
            )
        }

        let accessedAPITypes = try XCTUnwrap(plist["NSPrivacyAccessedAPITypes"] as? [[String: Any]])
        let userDefaultsEntry = accessedAPITypes.first {
            $0["NSPrivacyAccessedAPIType"] as? String == "NSPrivacyAccessedAPICategoryUserDefaults"
        }
        let reasons = try XCTUnwrap(userDefaultsEntry?["NSPrivacyAccessedAPITypeReasons"] as? [String])
        XCTAssertTrue(reasons.contains("CA92.1"))
    }

    func testWatchPrivacyManifestDeclaresAppOnlyUserDefaultsAccess() throws {
        let repoRoot = testRepositoryRoot
        let url = repoRoot.appendingPathComponent("GTAFreeSTEMWatch/PrivacyInfo.xcprivacy")
        let data = try Data(contentsOf: url)
        let plist = try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])

        XCTAssertEqual(plist["NSPrivacyTracking"] as? Bool, false)
        XCTAssertTrue((plist["NSPrivacyTrackingDomains"] as? [String] ?? []).isEmpty)
        XCTAssertTrue((plist["NSPrivacyCollectedDataTypes"] as? [Any] ?? []).isEmpty)

        let accessedAPITypes = try XCTUnwrap(plist["NSPrivacyAccessedAPITypes"] as? [[String: Any]])
        let userDefaultsEntry = accessedAPITypes.first {
            $0["NSPrivacyAccessedAPIType"] as? String == "NSPrivacyAccessedAPICategoryUserDefaults"
        }
        let reasons = try XCTUnwrap(userDefaultsEntry?["NSPrivacyAccessedAPITypeReasons"] as? [String])
        XCTAssertTrue(reasons.contains("CA92.1"))
    }

    func testMacCatalystReleaseConfigurationIsSandboxed() throws {
        let repoRoot = testRepositoryRoot
        let project = try String(contentsOf: repoRoot.appendingPathComponent("project.yml"))
        let generatedProject = try String(
            contentsOf: repoRoot.appendingPathComponent("GTAFreeSTEM.xcodeproj/project.pbxproj")
        )
        let entitlementsURL = repoRoot.appendingPathComponent("GTAFreeSTEM/MacCatalyst.entitlements")
        let infoURL = repoRoot.appendingPathComponent("GTAFreeSTEM/MacCatalyst-Info.plist")

        XCTAssertTrue(project.contains("\"CODE_SIGN_ENTITLEMENTS[sdk=macosx*]\": GTAFreeSTEM/MacCatalyst.entitlements"))
        XCTAssertTrue(project.contains("\"ENABLE_APP_SANDBOX[sdk=macosx*]\": \"YES\""))
        XCTAssertTrue(project.contains("\"ENABLE_HARDENED_RUNTIME[sdk=macosx*]\": \"YES\""))
        for signingConfiguration in [project, generatedProject] {
            XCTAssertFalse(
                signingConfiguration.contains("CODE_SIGN_IDENTITY"),
                "Automatic signing must choose the development identity for archives and the distribution identity at export time."
            )
        }

        let entitlementsData = try Data(contentsOf: entitlementsURL)
        let entitlements = try XCTUnwrap(
            PropertyListSerialization.propertyList(from: entitlementsData, options: [], format: nil) as? [String: Any]
        )
        XCTAssertEqual(entitlements["com.apple.security.app-sandbox"] as? Bool, true)
        XCTAssertEqual(entitlements["com.apple.security.network.client"] as? Bool, true)
        XCTAssertEqual(entitlements["com.apple.security.personal-information.location"] as? Bool, true)

        let infoData = try Data(contentsOf: infoURL)
        let info = try XCTUnwrap(
            PropertyListSerialization.propertyList(from: infoData, options: [], format: nil) as? [String: Any]
        )
        XCTAssertEqual(info["LSApplicationCategoryType"] as? String, "public.app-category.education")
        XCTAssertEqual(info["NSHumanReadableCopyright"] as? String, "© 2026 Rupayon Haldar")
    }

    func testWatchCompanionShowsSavedAndArchivedEvents() throws {
        let repoRoot = testRepositoryRoot
        let watchApp = repoRoot.appendingPathComponent("GTAFreeSTEMWatch/GTAFreeSTEMWatchApp.swift")
        let contents = try String(contentsOf: watchApp)

        XCTAssertTrue(contents.contains("Saved events"))
        XCTAssertTrue(contents.contains("Event archive"))
        XCTAssertTrue(contents.contains("Your past saved events are still available in the archive."))
        XCTAssertTrue(contents.contains(".showingSavedEvents"))
        XCTAssertTrue(contents.contains("store.events.count"))
        XCTAssertTrue(contents.contains("store.totalSavedCount"))
        XCTAssertTrue(contents.contains("Open GTA FREE STEM on your iPhone to refresh saved events."))
    }

    func testReleaseNavigationAndSupportSurfacesPresentAsFinished() throws {
        let repoRoot = testRepositoryRoot
        let designSystem = try String(contentsOf: repoRoot.appendingPathComponent("GTAFreeSTEM/DesignSystem.swift"))
        let contentView = try String(contentsOf: repoRoot.appendingPathComponent("GTAFreeSTEM/ContentView.swift"))
        let settingsView = try String(contentsOf: repoRoot.appendingPathComponent("GTAFreeSTEM/SettingsView.swift"))
        let supportView = try String(contentsOf: repoRoot.appendingPathComponent("GTAFreeSTEM/SubmitView.swift"))

        XCTAssertTrue(designSystem.contains("static let compactName = \"GTA FREE STEM\""))
        XCTAssertTrue(contentView.contains(".navigationTitle(Brand.compactName)"))
        XCTAssertFalse(contentView.contains(".navigationTitle(session.text(\"brand\"))"))
        XCTAssertFalse(settingsView.contains("session.text(\"localSubmissionSaved\")"))
        XCTAssertTrue(settingsView.contains("Text(session.text(\"termsBody\"))"))
        XCTAssertFalse(settingsView.contains("StorySectionTitle(text: session.text(\"termsTitle\"), systemImage: \"doc.text.fill\")\n            Text(session.text(\"profileOnDevice\"))"))
        XCTAssertFalse(supportView.contains("session.text(\"localSubmissionSaved\")"))
        XCTAssertTrue(supportView.contains("session.text(\"supportHeading\")"))
        XCTAssertTrue(supportView.contains("AppLegalLinks.support"))
        XCTAssertTrue(supportView.contains("AppLegalLinks.privacyPolicy"))
        XCTAssertTrue(supportView.contains("AppLegalLinks.termsOfUse"))
    }

    func testLanguageNamesDoNotRepeatIdenticalNativeAndEnglishLabels() {
        XCTAssertEqual(AppText.shared.languageName(.en), "English")
        XCTAssertEqual(AppText.shared.languageName(.fr), "Français - French")
    }

    func testStorefrontCriticalCompactLayoutsAvoidClippedControls() throws {
        let repoRoot = testRepositoryRoot
        let browseView = try String(contentsOf: repoRoot.appendingPathComponent("GTAFreeSTEM/BrowseView.swift"))
        let designSystem = try String(contentsOf: repoRoot.appendingPathComponent("GTAFreeSTEM/DesignSystem.swift"))
        let watchView = try String(contentsOf: repoRoot.appendingPathComponent("GTAFreeSTEMWatch/GTAFreeSTEMWatchApp.swift"))

        XCTAssertTrue(browseView.contains("WrappingHStack("))
        XCTAssertTrue(browseView.contains("layoutDirection: layoutDirection"))
        // Controls wrap or stack instead of shrinking large accessibility text.
        XCTAssertTrue(browseView.contains("ViewThatFits(in: .horizontal)"))
        XCTAssertTrue(browseView.contains(".fixedSize(horizontal: false, vertical: true)"))
        XCTAssertTrue(browseView.contains("if !dynamicTypeSize.isAccessibilitySize"))
        XCTAssertTrue(designSystem.contains("struct WrappingHStack: Layout"))
        XCTAssertTrue(designSystem.contains("layoutDirection == .rightToLeft"))
        XCTAssertFalse(watchView.contains("WatchSectionHeading(title: \"NEXT UP\""))
        XCTAssertTrue(watchView.contains("else if store.upcomingEvents.count > 1"))
        XCTAssertTrue(watchView.contains("Text(event.category.uppercased(with: localization.locale))"))
        XCTAssertTrue(watchView.contains(".minimumScaleFactor(0.72)"))
        XCTAssertTrue(watchView.contains(".lineLimit(2)"))
        XCTAssertTrue(watchView.contains("$0.trimmingCharacters(in: .whitespacesAndNewlines)"))
    }

    func testAPIClientRejectsPlainHTTP() async throws {
        let client = APIClient(feedURL: URL(string: "http://example.com/opportunities.json")!)

        do {
            let _: OpportunityListResponse = try await client.opportunities(query: "", mode: .all, filters: OpportunityFilters())
            XCTFail("Plain HTTP should not be accepted by the app API client.")
        } catch APIError.insecureConnection {
            return
        } catch {
            XCTFail("Expected insecureConnection, got \(error)")
        }
    }

    func testMissingFullTranslationKeepsOriginalSourceTextSearchable() async throws {
        let defaults = UserDefaults.standard
        let previousLanguage = defaults.string(forKey: "preferredLanguageCode")
        defaults.set("fr", forKey: "preferredLanguageCode")
        defer {
            if let previousLanguage {
                defaults.set(previousLanguage, forKey: "preferredLanguageCode")
            } else {
                defaults.removeObject(forKey: "preferredLanguageCode")
            }
            URLProtocolStub.reset()
        }

        let feedURL = URL(string: "https://gta-free-stem.vercel.app/opportunities.json")!
        let session = makeURLSessionForStub()
        let bundled = try LocalOpportunitySnapshot.loadFull()
        let now = try bundledSnapshotTestNow()
        let client = APIClient(feedURL: feedURL, session: session, now: { now })
        let target = try XCTUnwrap(bundled.data.first {
            LocalOpportunitySnapshot.isCurrentlyAvailable($0, on: now)
        })
        XCTAssertTrue(target.translations.isEmpty)
        let expectedDescription = target.description
        let bundleURL = try XCTUnwrap(AppResources.url(forResource: "opportunities", withExtension: "json"))
        var liveOnly = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: bundleURL)) as? [String: Any]
        )
        let bundledItems = try XCTUnwrap(liveOnly["opportunities"] as? [[String: Any]])
        var targetItem = try XCTUnwrap(bundledItems.first { $0["id"] as? String == target.id })
        targetItem["translations"] = [:]
        liveOnly["opportunities"] = [targetItem]
        liveOnly["count"] = 1
        var sourceHealth = try XCTUnwrap(liveOnly["sourceHealth"] as? [String: Any])
        var libraryHealth = try XCTUnwrap(sourceHealth["library"] as? [String: Any])
        libraryHealth["acceptedListings"] = 1
        libraryHealth["minimumAcceptedListings"] = 1
        sourceHealth["library"] = libraryHealth
        liveOnly["sourceHealth"] = sourceHealth
        var contentRights = try XCTUnwrap(liveOnly["contentRights"] as? [String: Any])
        let rightsSources = try XCTUnwrap(contentRights["sources"] as? [[String: Any]])
        var targetRights = try XCTUnwrap(
            rightsSources.first { $0["organization"] as? String == target.organization }
        )
        targetRights["records"] = 1
        contentRights["sources"] = [targetRights]
        liveOnly["contentRights"] = contentRights
        let liveOnlyData = try JSONSerialization.data(withJSONObject: liveOnly, options: [.sortedKeys])

        URLProtocolStub.register(
            responseFor: feedURL,
            statusCode: 200,
            body: liveOnlyData
        )

        let response = try await client.opportunities(query: target.title, mode: .all, filters: OpportunityFilters())

        XCTAssertEqual(response.data.count, 1)
        XCTAssertEqual(response.data.first?.id, target.id)
        XCTAssertEqual(response.data.first?.localizedDescription(language: .fr), expectedDescription)
    }

    func testLocalOpportunitySnapshotIgnoresUnprovenLegacyProgramLanguage() throws {
        let browseSource = try String(contentsOf: testRepositoryRoot.appendingPathComponent("GTAFreeSTEM/BrowseView.swift"))
        XCTAssertFalse(browseSource.contains("$filters.language"))
        var filters = OpportunityFilters()
        filters.language = "ja"

        let fullFeed = try LocalOpportunitySnapshot.loadFull()
        let response = LocalOpportunitySnapshot.filter(fullFeed.data, query: "", mode: .all, filters: filters, now: try bundledSnapshotTestNow())

        XCTAssertFalse(response.isEmpty)
        XCTAssertTrue(response.allSatisfy { $0.language.contains("en") })
        filters.language = "all"
        let neutral = LocalOpportunitySnapshot.filter(fullFeed.data, query: "", mode: .all, filters: filters, now: try bundledSnapshotTestNow())
        XCTAssertEqual(response.map(\.id), neutral.map(\.id))
    }

    func testBundledSnapshotCarriesReleaseReadyContentRightsManifest() throws {
        let response = try LocalOpportunitySnapshot.loadFull()
        let feedDate = try XCTUnwrap(FeedFreshness.date(from: response.meta?.lastUpdated))
        let restrictedIDs = try XCTUnwrap(response.contentRights?.restrictedOpportunityIDs)

        XCTAssertTrue(
            response.hasReleaseReadyContentRights(now: feedDate.addingTimeInterval(3_600)),
            "The exact bundled feed must decode with a complete, internally consistent content-rights manifest."
        )
        XCTAssertTrue(Set(restrictedIDs).isDisjoint(with: Set(response.data.map(\.id))))
    }

    func testReviewedFactualSourcesRequireExactRecordsAndNeverAssertPermission() throws {
        let scienceURL = "https://www.ontariosciencecentre.ca/whats-on/pop-ups-plus-events/pride-in-stem-2026"
        let autismURL = "https://www.autismontario.com/civicrm/event/info?id=13084"
        let science: [String: Any] = [
            "id": "ontario-science-centre-pride-in-stem-2026", "organization": "Ontario Science Centre",
            "title": "Pride in STEM 2026", "sourceUrl": scienceURL, "registrationUrl": scienceURL,
            "description": "Free, all-ages STEM activities and performances celebrating 2SLGBTQI+ people. November 21, 2026, 9 a.m.–3 p.m. at Evergreen Brick Works, 550 Bayview Avenue, Toronto. Registration is encouraged but not required. The venue is wheelchair accessible; a free shuttle runs from Broadview Station. On-site parking is paid.",
            "startDate": "2026-11-21T09:00:00-05:00", "endDate": "2026-11-21T15:00:00-05:00",
            "city": "Toronto", "region": "Toronto", "address": "Evergreen Brick Works, 550 Bayview Avenue, Toronto, ON M4W 3X8",
            "ageMin": 0, "cost": "Free to join", "virtual": false
        ]
        let autism: [String: Any] = [
            "id": "autism-ontario-newmarket-quiet-santa-2026-11-22", "organization": "Autism Ontario",
            "title": "Quiet Time with Santa — Newmarket", "sourceUrl": autismURL, "registrationUrl": autismURL,
            "description": "Free five-minute Quiet Time with Santa appointments for autistic children and adults, siblings and caregivers. November 22, 2026, 8:30–10:30 a.m. at Upper Canada Mall, 17600 Yonge Street, Newmarket. Registration and one time slot are required; a waitlist may be available if full. Optional photo packages cost extra. Parent or caregiver supervision is required. Registrants' names and email addresses are shared with the appointment vendor.",
            "startDate": "2026-11-22T08:30:00-05:00", "endDate": "2026-11-22T10:30:00-05:00",
            "city": "Newmarket", "region": "York", "address": "Upper Canada Mall, 17600 Yonge Street, Newmarket, ON L3Y 4Z1",
            "ageMin": 0, "cost": "Free to join", "virtual": false
        ]
        typealias RightsSource = OpportunityListResponse.ContentRights.Source
        let sources = [
            RightsSource(organization: "Ontario Science Centre", sourceHost: "www.ontariosciencecentre.ca", records: 1, status: "original-factual-summary"),
            RightsSource(organization: "Autism Ontario", sourceHost: "www.autismontario.com", records: 1, status: "original-factual-summary")
        ]
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-11-10T12:00:00Z"))
        func accepted(_ rows: [[String: Any]], _ manifest: [OpportunityListResponse.ContentRights.Source] = sources,
                      restricted: [String] = []) throws -> Bool {
            let data = try rows.map { try JSONDecoder().decode(Opportunity.self, from: JSONSerialization.data(withJSONObject: $0)) }
            let response = OpportunityListResponse(data: data,
                meta: .init(activeCount: data.count, lastUpdated: "2026-11-10T06:00:00Z"),
                contentRights: .init(termsVerifiedAt: "2026-11-10", sources: manifest, restrictedOpportunityIDs: restricted))
            return response.hasReleaseReadyContentRights(now: now)
        }
        XCTAssertTrue(try accepted([science, autism]))
        for (field, altered) in [
            ("id", "other"), ("description", (science["description"] as! String) + " "),
            ("title", "Different title"), ("startDate", "2026-11-21T10:00:00-05:00"),
            ("address", "A different address"), ("registrationUrl", "https://example.com/")
        ] {
            var changed = science; changed[field] = altered
            XCTAssertFalse(try accepted([changed, autism]), "Reject changed \(field)")
        }
        var alteredAutism = autism; alteredAutism["description"] = (autism["description"] as! String) + "."
        XCTAssertFalse(try accepted([science, alteredAutism]))
        var missingAge = science; missingAge.removeValue(forKey: "ageMin")
        XCTAssertThrowsError(try accepted([missingAge, autism]))
        var invalidAge = science; invalidAge["ageMin"] = false
        XCTAssertThrowsError(try accepted([invalidAge, autism]))
        var missingVenueMode = science; missingVenueMode.removeValue(forKey: "virtual")
        XCTAssertThrowsError(try accepted([missingVenueMode, autism]))
        XCTAssertFalse(try accepted([science, autism], restricted: [science["id"] as! String]))
        let inventedPermission = OpportunityListResponse.ContentRights.OwnerPermission(
            confirmationID: "invented", confirmedAt: "2026-11-10", scope: ["display-event-listings"])
        let falseClaim = RightsSource(organization: "Ontario Science Centre", sourceHost: "www.ontariosciencecentre.ca",
                                      records: 1, status: "original-factual-summary", ownerPermission: inventedPermission)
        XCTAssertFalse(try accepted([science, autism], [falseClaim, sources[1]]))
    }

    func testContentRightsRejectsSelfDeclaredProviderAndUnreviewedDigest() throws {
        let bundled = try LocalOpportunitySnapshot.loadFull()
        let rights = try legacyRights(for: bundled)
        let source = try XCTUnwrap(rights.sources.first)
        let feedDate = try XCTUnwrap(FeedFreshness.date(from: bundled.meta?.lastUpdated))

        func response(with changedSource: OpportunityListResponse.ContentRights.Source) -> OpportunityListResponse {
            OpportunityListResponse(
                data: bundled.data,
                meta: bundled.meta,
                sourceHealth: bundled.sourceHealth,
                contentRights: OpportunityListResponse.ContentRights(
                    termsVerifiedAt: rights.termsVerifiedAt,
                    sources: [changedSource] + Array(rights.sources.dropFirst()),
                    restrictedOpportunityIDs: rights.restrictedOpportunityIDs
                )
            )
        }

        XCTAssertTrue(response(with: source).hasReleaseReadyContentRights(now: feedDate.addingTimeInterval(3_600)))
        let unapprovedProvider = OpportunityListResponse.ContentRights.Source(
            organization: "Unapproved Library",
            sourceHost: source.sourceHost,
            records: source.records,
            status: source.status,
            basisUrl: source.basisUrl,
            conditions: source.conditions,
            termsVerifiedAt: source.termsVerifiedAt,
            termsVersion: source.termsVersion,
            termsDigestVersion: source.termsDigestVersion,
            termsSectionDigest: source.termsSectionDigest
        )
        let unreviewedDigest = OpportunityListResponse.ContentRights.Source(
            organization: source.organization,
            sourceHost: source.sourceHost,
            records: source.records,
            status: source.status,
            basisUrl: source.basisUrl,
            conditions: source.conditions,
            termsVerifiedAt: source.termsVerifiedAt,
            termsVersion: source.termsVersion,
            termsDigestVersion: source.termsDigestVersion,
            termsSectionDigest: "sha256:" + String(repeating: "0", count: 64)
        )

        // App-authored preview/support links do not authorize provider excerpts
        // hosted or self-declared on a first-party site.
        let firstPartyHostClaim = OpportunityListResponse.ContentRights.Source(
            organization: source.organization,
            sourceHost: "gta-free-stem.pages.dev",
            records: source.records,
            status: source.status,
            basisUrl: source.basisUrl,
            conditions: source.conditions,
            termsVerifiedAt: source.termsVerifiedAt,
            termsVersion: source.termsVersion,
            termsDigestVersion: source.termsDigestVersion,
            termsSectionDigest: source.termsSectionDigest
        )
        XCTAssertFalse(
            response(with: firstPartyHostClaim)
                .hasReleaseReadyContentRights(now: feedDate.addingTimeInterval(3_600))
        )

        XCTAssertFalse(
            response(with: unapprovedProvider)
                .hasReleaseReadyContentRights(now: feedDate.addingTimeInterval(3_600))
        )
        XCTAssertFalse(
            response(with: unreviewedDigest)
                .hasReleaseReadyContentRights(now: feedDate.addingTimeInterval(3_600))
        )
    }

    func testLocalOpportunitySnapshotIgnoresDeprecatedLocaleAwareLanguageFilter() {
        let results = LocalOpportunitySnapshot.filter(
            [
                opportunity(id: "enca", title: "Metro STEM Day", language: ["en-CA"]),
                opportunity(id: "es", title: "Día de STEM", language: ["es"])
            ],
            query: "",
            mode: .all,
            filters: { var filters = OpportunityFilters(); filters.language = "en"; return filters }()
        )

        XCTAssertEqual(Set(results.map(\.id)), Set(["enca", "es"]))
    }

    func testAdultAgeFilterExcludesYouthOnlyProgramsCappedAtEighteen() {
        var filters = OpportunityFilters()
        filters.age = "18+"

        let results = LocalOpportunitySnapshot.filter(
            [
                opportunity(id: "teen-only", title: "Teen Lab", ageMin: 14, ageMax: 18),
                opportunity(id: "adult-range", title: "Young Adult Lab", ageMin: 18, ageMax: 25),
                opportunity(id: "open-adult", title: "Adult Makerspace", ageMin: 21, ageMax: nil),
                opportunity(id: "mixed-six-plus", title: "All-Audience 3D Printing", ageMin: 6, ageMax: nil),
                opportunity(id: "mixed-thirteen-plus", title: "Teen and Adult Tinkercad", ageMin: 13, ageMax: nil)
            ],
            query: "",
            mode: .all,
            filters: filters
        )

        XCTAssertEqual(
            Set(results.map(\.id)),
            Set(["adult-range", "open-adult", "mixed-six-plus", "mixed-thirteen-plus"])
        )
    }

    func testSearchMatchesMultipleTermsAcrossFields() {
        let results = LocalOpportunitySnapshot.filter(
            [
                opportunity(id: "match", title: "Robotics Lab", organization: "Library", city: "Toronto", tags: ["makerspace"]),
                opportunity(id: "miss", title: "Robotics Lab", organization: "Library", city: "Markham", region: "York", tags: ["makerspace"])
            ],
            query: "robotics toronto",
            mode: .all,
            filters: OpportunityFilters()
        )

        XCTAssertEqual(results.map(\.id), ["match"])
    }

    func testSearchIsCaseAndDiacriticInsensitive() {
        let results = LocalOpportunitySnapshot.filter(
            [opportunity(id: "accented", title: "Cafe Coding Club", organization: "STEM Cafe", description: "Robotics and AI")],
            query: "café ROBOTICS",
            mode: .all,
            filters: OpportunityFilters()
        )

        XCTAssertEqual(results.map(\.id), ["accented"])
    }

    func testSearchMatchesTranslatedFieldsAndEnglishFallback() {
        let translated = opportunity(
            id: "spanish",
            title: "Library Lab",
            description: "Build machines.",
            category: "Makerspace & Fabrication",
            tags: ["makerspace"],
            translations: [
                "es": OpportunityTranslation(
                    title: "Club de robótica",
                    summary: "Aprende programación con robots.",
                    tags: ["robótica", "programación"]
                )
            ]
        )
        let englishFallback = opportunity(id: "english", title: "Robotics Workshop", tags: ["robotics"])

        let spanishResults = LocalOpportunitySnapshot.filter(
            [translated, englishFallback],
            query: "robótica",
            mode: .all,
            filters: OpportunityFilters(),
            displayLanguage: .es
        )
        let englishResults = LocalOpportunitySnapshot.filter(
            [translated, englishFallback],
            query: "robotics",
            mode: .all,
            filters: OpportunityFilters(),
            displayLanguage: .es
        )

        XCTAssertEqual(spanishResults.map(\.id), ["spanish"])
        XCTAssertEqual(englishResults.map(\.id), ["english"])
    }

    func testSearchFiltersModesAndNewFinds() {
        var filters = OpportunityFilters()
        filters.includeNewFinds = false

        let results = LocalOpportunitySnapshot.filter(
            [
                opportunity(id: "volunteer", title: "Teen Lab", volunteerHoursEligible: true, tags: ["teen"]),
                opportunity(id: "coop", title: "Co-op Lab", coopEligible: true, tags: ["shsm"]),
                opportunity(id: "review", title: "Needs Review Lab", status: "needs_review", tags: ["teen"], isNewFind: true)
            ],
            query: "lab",
            mode: .highSchool,
            filters: filters
        )

        XCTAssertEqual(Set(results.map { $0.id }), Set(["volunteer", "coop"]))
    }

    func testSearchNeverSurfacesNeedsReviewRecordsWhenNewFindsAreEnabled() {
        let results = LocalOpportunitySnapshot.filter(
            [
                opportunity(id: "active-new", title: "Verified New Lab", isNewFind: true),
                opportunity(id: "review", title: "Needs Review Lab", status: "needs_review", isNewFind: true)
            ],
            query: "lab",
            mode: .all,
            filters: OpportunityFilters()
        )

        XCTAssertEqual(results.map(\.id), ["active-new"])
    }

    func testSearchFiltersModesAndHighSchoolTagsWithSynonyms() {
        let results = LocalOpportunitySnapshot.filter(
            [
                opportunity(id: "co-op", title: "Co-op Program", tags: ["co-op"]),
                opportunity(id: "high-school", title: "High-school Mentorship Lab", tags: ["high-school"]),
                opportunity(id: "other", title: "Community Lab")
            ],
            query: "",
            mode: .highSchool,
            filters: OpportunityFilters()
        )

        XCTAssertEqual(Set(results.map { $0.id }), Set(["co-op", "high-school"]))
    }

    func testHighSchoolNavigationPreservesEachHomePathwayMode() {
        for pathwayMode in [SearchMode.volunteer, .coop, .mentorship] {
            XCTAssertEqual(
                AppNavigationModePolicy.mode(for: .highSchool, currentMode: pathwayMode),
                pathwayMode
            )
        }

        XCTAssertEqual(
            AppNavigationModePolicy.mode(for: .highSchool, currentMode: .all),
            .highSchool
        )
        XCTAssertEqual(
            AppNavigationModePolicy.mode(for: .opportunities, currentMode: .volunteer),
            .all
        )
    }

    func testSearchFiltersPathwayTogglesAndScholarships() {
        let opportunities = [
            opportunity(id: "volunteer", title: "Volunteer Lab", category: "Volunteer Hours", volunteerHoursEligible: true),
            opportunity(id: "coop", title: "Co-op Lab", category: "Co-op & SHSM", coopEligible: true),
            opportunity(id: "mentor", title: "Mentor Lab", category: "Career & Mentorship", tags: ["mentor"]),
            opportunity(id: "scholarship", title: "Scholarship Award", category: "Scholarships"),
            opportunity(id: "other", title: "General Lab")
        ]

        var filters = OpportunityFilters()
        filters.volunteerHours = true
        XCTAssertEqual(LocalOpportunitySnapshot.filter(opportunities, query: "", mode: .all, filters: filters).map(\.id), ["volunteer"])

        filters = OpportunityFilters()
        filters.coop = true
        XCTAssertEqual(LocalOpportunitySnapshot.filter(opportunities, query: "", mode: .all, filters: filters).map(\.id), ["coop"])

        filters = OpportunityFilters()
        filters.mentorship = true
        XCTAssertEqual(LocalOpportunitySnapshot.filter(opportunities, query: "", mode: .all, filters: filters).map(\.id), ["mentor"])

        filters = OpportunityFilters()
        filters.scholarships = true
        XCTAssertEqual(LocalOpportunitySnapshot.filter(opportunities, query: "", mode: .all, filters: filters).map(\.id), ["scholarship"])

        let highSchoolResults = LocalOpportunitySnapshot.filter(opportunities, query: "", mode: .highSchool, filters: OpportunityFilters())
        XCTAssertEqual(Set(highSchoolResults.map(\.id)), Set(["volunteer", "coop", "mentor", "scholarship"]))
    }

    func testHighSchoolPathwayEligibilityExcludesAdultOnlyMentorAndHonorsBoundaries() throws {
        // Eligibility boundaries are stable synthetic facts, independent of
        // whether an old August event remains in the current published feed.
        let adultOnlyMentorID = "synthetic-adult-only-arts-mentor"
        let adultOnlyMentor = opportunity(
            id: adultOnlyMentorID,
            title: "Adult Arts Mentor Program",
            description: "An adults-only arts mentoring program.",
            startDate: "2026-08-20T10:00:00Z",
            endDate: "2026-08-21T18:00:00Z",
            ageMin: 18,
            ageMax: nil,
            tags: ["mentor"]
        )
        let beforeItsArchiveBoundary = try XCTUnwrap(
            ISO8601DateFormatter().date(from: "2026-08-20T12:00:00Z")
        )

        XCTAssertEqual(adultOnlyMentor.ageMin, 18)
        XCTAssertNil(adultOnlyMentor.ageMax)
        XCTAssertTrue(
            LocalOpportunitySnapshot.filter(
                [adultOnlyMentor],
                query: "",
                mode: .all,
                filters: OpportunityFilters(),
                now: beforeItsArchiveBoundary
            ).contains { $0.id == adultOnlyMentorID },
            "The general Browse directory must retain a current adult-only listing."
        )
        var adultAgeFilter = OpportunityFilters()
        adultAgeFilter.age = "18+"
        XCTAssertEqual(
            LocalOpportunitySnapshot.filter(
                [adultOnlyMentor],
                query: "",
                mode: .all,
                filters: adultAgeFilter,
                now: beforeItsArchiveBoundary
            ).map(\.id),
            [adultOnlyMentorID],
            "The pathway gate must not alter explicit adult searches in the general directory."
        )
        XCTAssertTrue(
            LocalOpportunitySnapshot.filter(
                [adultOnlyMentor],
                query: "",
                mode: .mentorship,
                filters: OpportunityFilters(),
                now: beforeItsArchiveBoundary
            ).isEmpty,
            "An adult-only arts mentor listing must not advertise a high-school mentorship pathway."
        )

        let boundaryRecords = [
            opportunity(id: "open-at-seventeen", title: "Mentor Program", ageMin: 17, ageMax: nil, tags: ["mentor"]),
            opportunity(id: "ends-at-fourteen", title: "Mentor Program", ageMin: 10, ageMax: 14, tags: ["mentor"]),
            opportunity(id: "starts-at-eighteen", title: "Mentor Program", ageMin: 18, ageMax: nil, tags: ["mentor"]),
            opportunity(id: "ends-at-thirteen", title: "Mentor Program", ageMin: 10, ageMax: 13, tags: ["mentor"])
        ]
        let pathwayResults = LocalOpportunitySnapshot.filter(
            boundaryRecords,
            query: "",
            mode: .mentorship,
            filters: OpportunityFilters(),
            now: beforeItsArchiveBoundary
        )

        XCTAssertEqual(Set(pathwayResults.map(\.id)), Set(["open-at-seventeen", "ends-at-fourteen"]))
        XCTAssertTrue(LocalOpportunitySnapshot.isHighSchoolPathwayEligible(boundaryRecords[0]))
        XCTAssertTrue(LocalOpportunitySnapshot.isHighSchoolPathwayEligible(boundaryRecords[1]))
        XCTAssertFalse(LocalOpportunitySnapshot.isHighSchoolPathwayEligible(boundaryRecords[2]))
        XCTAssertFalse(LocalOpportunitySnapshot.isHighSchoolPathwayEligible(boundaryRecords[3]))
    }

    @MainActor
    func testReviewedSupplementIsSearchableOfflineWithoutReplacingLibraryRows() async throws {
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-11-26T18:00:00Z"))
        let original = try LocalOpportunitySnapshot.loadFull(now: now)
        let reviewed = ReviewedOpportunitySupplement.bundled
        XCTAssertEqual(reviewed.count, 16)
        let defaults = makeIsolatedDefaults()
        let store = OpportunityStore(api: APIClient(), defaults: defaults, reviewedSupplement: reviewed, now: { now })
        let ready = await store.prepareInitialSnapshot(cache: nil)
        XCTAssertTrue(ready)
        XCTAssertEqual(Set(store.reviewedOrganizations), Set(reviewed.map(\.organization)))
        let expected = LocalOpportunitySnapshot.filter(original.data, query: "", mode: .all,
                                                       filters: OpportunityFilters(), now: now).map(\.id)
        let newIDs = Set(reviewed.map(\.id))
        XCTAssertEqual(store.opportunities.count, expected.count + 16)
        XCTAssertEqual(store.opportunities.map(\.id).filter { !newIDs.contains($0) }, expected)

        store.query = "Royal Ontario Museum"
        await store.previewCurrentFilters()
        XCTAssertTrue(store.opportunities.contains { $0.id == "reviewed-rom-third-tuesday-2026-12-15" })

        store.query = "UHN"
        store.mode = .highSchool
        await store.previewCurrentFilters()
        XCTAssertEqual(Set(store.opportunities.filter { newIDs.contains($0.id) }.map(\.organization)), ["University Health Network STEM Pathways"])
        XCTAssertEqual(store.opportunities.filter { newIDs.contains($0.id) }.count, 3)
        XCTAssertTrue(store.opportunities.filter { newIDs.contains($0.id) }.allSatisfy(\.virtual))
        store.mode = .all
        store.filters.age = "4"
        await store.previewCurrentFilters()
        XCTAssertFalse(store.opportunities.contains { newIDs.contains($0.id) })

        store.beginNewSearch()
        store.filters.region = "Halton"
        store.query = "BioTroopers"
        await store.previewCurrentFilters()
        XCTAssertEqual(store.opportunities.map(\.id), ["reviewed-biotroopers-open-lab-2026-12-06", "reviewed-biotroopers-open-lab-2027-02-21"])
        store.filters.programSource = .librariesOnly
        await store.previewCurrentFilters()
        XCTAssertTrue(store.opportunities.isEmpty)
        store.filters.programSource = .beyondLibraries
        await store.previewCurrentFilters()
        XCTAssertEqual(store.opportunities.map(\.id), ["reviewed-biotroopers-open-lab-2026-12-06", "reviewed-biotroopers-open-lab-2027-02-21"])

        let container = try ModelContainer(for: SavedHuntRecord.self, OpportunityCacheRecord.self,
                                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        await store.applyBrowseSelection(cache: container.mainContext)
        let resumed = OpportunityStore(api: APIClient(), defaults: defaults, now: { now })
        await resumed.restoreLastHuntIfNeeded(in: container.mainContext)
        XCTAssertEqual(resumed.filters.programSource, .beyondLibraries)
        XCTAssertEqual(resumed.filters.region, "Halton")

        let scopes = OpportunityFilters(programSource: .librariesOnly)
        let encoded = try JSONEncoder().encode(scopes)
        XCTAssertEqual(try JSONDecoder().decode(OpportunityFilters.self, from: encoded), scopes)
        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        legacy.removeValue(forKey: "programSource")
        let legacyBytes = try JSONSerialization.data(withJSONObject: legacy)
        XCTAssertEqual(try JSONDecoder().decode(OpportunityFilters.self, from: legacyBytes).programSource, .all)
        store.resetFilters()
        XCTAssertEqual(store.filters.programSource, .all)

        let winter = "reviewed-trca-meadoway-winter-birding-2026-12-12"
        store.query = "winter birding"
        store.filters.age = "5"
        await store.previewCurrentFilters()
        XCTAssertFalse(store.opportunities.contains { $0.id == winter })
        store.filters.age = "6"
        await store.previewCurrentFilters()
        XCTAssertTrue(store.opportunities.contains { $0.id == winter })
        print("GTA_CATALOGUE_AUDIT bundledRaw=\(original.data.count) bundledVisible=\(expected.count) reviewed=16 combined=\(expected.count + 16)")
    }

    func testProgramSourceUsesVerifiedPublisherAndKeepsUnclassifiedRowsInAll() {
        let library = "https://tpl.bibliocommons.com/events/example"
        let partner = "https://calendar.trca.ca/event/hosted-in-a-library/"
        let unknown = "https://example.com/library-program"
        XCTAssertTrue(OpportunityProgramSource.librariesOnly.includes(sourceURL: library))
        XCTAssertFalse(OpportunityProgramSource.beyondLibraries.includes(sourceURL: library))
        XCTAssertTrue(OpportunityProgramSource.beyondLibraries.includes(sourceURL: partner))
        XCTAssertFalse(OpportunityProgramSource.librariesOnly.includes(sourceURL: partner))
        XCTAssertTrue(OpportunityProgramSource.all.includes(sourceURL: unknown))
        XCTAssertFalse(OpportunityProgramSource.librariesOnly.includes(sourceURL: unknown))
        XCTAssertFalse(OpportunityProgramSource.beyondLibraries.includes(sourceURL: unknown))
        XCTAssertFalse(OpportunityProgramSource.librariesOnly.includes(sourceURL: "https://tpl.bibliocommons.com.example.com/events/example"))
    }

    func testReviewedSupplementRespectsPublishedRestrictionsDuplicatesAndExpiry() throws {
        let reviewed = ReviewedOpportunitySupplement.bundled
        let rom = try XCTUnwrap(reviewed.first { $0.organization == "Royal Ontario Museum" })
        let sample = try XCTUnwrap(reviewed.first { $0.organization == "BioTroopers" })
        let feed = OpportunityListResponse(data: [rom], meta: nil,
                                           contentRights: .init(termsVerifiedAt: "2026-11-26", sources: [], restrictedOpportunityIDs: [sample.id]))
        let admitted = ReviewedOpportunitySupplement.additions(reviewed, to: feed)
        XCTAssertEqual(admitted.count, 13)
        XCTAssertFalse(admitted.contains { $0.id == rom.id || $0.id == sample.id })
        let later = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-16T17:00:00Z"))
        let matches = LocalOpportunitySnapshot.filter(admitted, query: "", mode: .all, filters: OpportunityFilters(), now: later)
        XCTAssertEqual(Set(matches.map(\.id)), [
            "reviewed-uhn-neuroscience-2027-01-13", "reviewed-uoft-blueprint-2027",
            "reviewed-brampton-seedy-saturday-2027-03-13", "reviewed-downsview-world-water-day-2027-03-21",
            "reviewed-biotroopers-open-lab-2027-02-21", "reviewed-richmond-hill-makerspace-2027-03-08",
            "reviewed-first-robotics-durham-2027-03-12"
        ])
        let criteria = NamedSearchCriteria(query: "UHN", mode: .all, filters: OpportunityFilters(programSource: .beyondLibraries))
        XCTAssertEqual(NamedSearchMatching.ids(for: criteria, in: feed, supplemental: admitted, language: .en, now: later),
                       ["reviewed-uhn-neuroscience-2027-01-13"])
    }

    func testReviewedPeelSearchAndMapShareProgramSourceScope() throws {
        let date = try XCTUnwrap(ISO8601DateFormatter().date(from: "2027-02-10T17:00:00Z"))
        let rows = ReviewedOpportunitySupplement.bundled
        let expectedID = "reviewed-brampton-seedy-saturday-2027-03-13"
        for source in OpportunityProgramSource.allCases {
            var filters = OpportunityFilters(programSource: source)
            filters.region = "Peel"
            let results = LocalOpportunitySnapshot.filter(rows, query: "pollinators", mode: .all,
                                                           filters: filters, now: date)
            let expected = source == .librariesOnly ? [] : [expectedID]
            XCTAssertEqual(results.map(\.id), expected)
            XCTAssertEqual(OpportunityMapProjection.pins(from: results).map(\.id), expected)
        }

        let reviewedPins = OpportunityMapProjection.pins(from: rows)
        XCTAssertTrue(reviewedPins.contains { $0.id == "reviewed-rom-third-tuesday-2027-03-23" })
        XCTAssertFalse(reviewedPins.contains { $0.virtual })
    }

    func testReviewedTopicFiltersFindTheMakerspaceAndRoboticsEvents() throws {
        let date = try XCTUnwrap(ISO8601DateFormatter().date(from: "2027-02-10T17:00:00Z"))
        let rows = ReviewedOpportunitySupplement.bundled
        let cases = [
            ("York", "Makerspace & Fabrication", "reviewed-richmond-hill-makerspace-2027-03-08"),
            ("Durham", "Coding & Robotics", "reviewed-first-robotics-durham-2027-03-12")
        ]
        for (region, category, id) in cases {
            let filters = OpportunityFilters(region: region, category: category, programSource: .beyondLibraries)
            let results = LocalOpportunitySnapshot.filter(rows, query: "", mode: .all, filters: filters, now: date)
            XCTAssertEqual(results.map(\.id), [id])
        }
    }

    func testExactBundledFeedPromotesOnlySourceBackedCurrentPathwayInventory() throws {
        let bundled = try LocalOpportunitySnapshot.loadFull()
        let currentFeedMoment = try bundledSnapshotTestNow()

        XCTAssertGreaterThan(bundled.data.count, 1_000)
        XCTAssertEqual(bundled.meta?.activeCount, bundled.data.count)
        XCTAssertTrue(bundled.hasReleaseReadyContentRights(now: currentFeedMoment))
        let promoted = HomePathwayInventory.availableModes(in: bundled.data, now: currentFeedMoment)
        for mode in HomePathwayInventory.promotedModes {
            let rows = LocalOpportunitySnapshot.filter(
                bundled.data, query: "", mode: mode, filters: OpportunityFilters(), now: currentFeedMoment
            )
            XCTAssertEqual(promoted.contains(mode), !rows.isEmpty, "Only promote pathways with current results")
            XCTAssertTrue(rows.allSatisfy(LocalOpportunitySnapshot.isHighSchoolPathwayEligible))
            XCTAssertTrue(rows.allSatisfy(\.isExplicitlyFree))
            XCTAssertTrue(rows.allSatisfy { LocalOpportunitySnapshot.isCurrentlyAvailable($0, on: currentFeedMoment) })
        }
    }

    func testMapPinsAreSubsetOfFilteredListResults() {
        let opportunities = [
            opportunity(id: "mapped", title: "Mapped Lab", city: "Toronto", address: "1 College Street", latitude: 43.654, longitude: -79.384, startDate: "2026-07-01T04:00:00.000Z"),
            opportunity(id: "list-only", title: "List Lab", city: "Toronto", startDate: "2026-07-02T04:00:00.000Z"),
            opportunity(id: "filtered-out", title: "Map Lab", city: "Markham", address: "2 Main Street", latitude: 43.856, longitude: -79.337, startDate: "2026-07-03T04:00:00.000Z")
        ]
        var filters = OpportunityFilters()
        filters.city = "Toronto"

        let filteredListResults = LocalOpportunitySnapshot.filter(
            opportunities,
            query: "lab",
            mode: .all,
            filters: filters,
            now: FeedFreshness.date(from: "2026-06-01T12:00:00Z")!
        )
        let mapPins = OpportunityMapProjection.pins(from: filteredListResults)

        XCTAssertEqual(filteredListResults.map(\.id), ["mapped", "list-only"])
        XCTAssertEqual(mapPins.map(\.id), ["mapped"])
        XCTAssertTrue(Set(mapPins.map(\.id)).isSubset(of: Set(filteredListResults.map(\.id))))
    }

    func testMapProjectionRejectsInvalidAndIncompleteCoordinatePairs() {
        let opportunities = [
            opportunity(id: "valid", title: "Valid Map Lab", address: "1 College Street", latitude: 43.654, longitude: -79.384),
            opportunity(id: "latitude-out-of-range", title: "Bad Latitude", address: "1 College Street", latitude: 91, longitude: -79.384),
            opportunity(id: "longitude-out-of-range", title: "Bad Longitude", address: "1 College Street", latitude: 43.654, longitude: -181),
            opportunity(id: "non-finite", title: "Infinite Coordinate", address: "1 College Street", latitude: .infinity, longitude: -79.384),
            opportunity(id: "latitude-only", title: "Half Coordinate", address: "1 College Street", latitude: 43.654, longitude: nil)
        ]

        XCTAssertEqual(OpportunityMapProjection.pins(from: opportunities).map(\.id), ["valid"])
        XCTAssertTrue(OpportunityCoordinate.isValid(latitude: 43.654, longitude: -79.384))
        XCTAssertFalse(OpportunityCoordinate.isValid(latitude: 91, longitude: -79.384))
        XCTAssertFalse(OpportunityCoordinate.isValid(latitude: 43.654, longitude: -181))
        XCTAssertFalse(OpportunityCoordinate.isValid(latitude: .nan, longitude: -79.384))
        XCTAssertFalse(OpportunityCoordinate.isValid(latitude: 43.654, longitude: nil))
    }

    func testMapKeepsMissingAndOnlineAddressesInListOnly() {
        let records = [
            opportunity(id: "physical", title: "Physical Lab", address: "1 College Street", latitude: 43.654, longitude: -79.384),
            opportunity(id: "missing", title: "Unknown Venue", latitude: 43.654, longitude: -79.384),
            opportunity(id: "blank", title: "Blank Venue", address: "  ", latitude: 43.654, longitude: -79.384),
            opportunity(id: "online", title: "Online Lab", address: "  ONLINE event", latitude: 43.654, longitude: -79.384),
            opportunity(id: "virtual", title: "Virtual Lab", address: "Virtual via Zoom", latitude: 43.654, longitude: -79.384)
        ]
        XCTAssertEqual(OpportunityMapProjection.pins(from: records).map(\.id), ["physical"])
        XCTAssertEqual(records.count, 5, "Projection must not remove list-only records from its input")
    }

    func testExplicitVirtualFlagSurvivesCacheAndArchiveAndPreventsPhysicalPins() throws {
        let physical = opportunity(id: "physical", title: "Library visit", address: "1 College Street", latitude: 43.654, longitude: -79.384)
        var wire = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(physical)) as? [String: Any])
        wire.removeValue(forKey: "virtual")
        let legacy = try JSONDecoder().decode(Opportunity.self, from: JSONSerialization.data(withJSONObject: wire))
        XCTAssertFalse(legacy.virtual, "Existing feeds without the optional field remain compatible")
        wire["id"] = "online-with-provider-address"
        wire["virtual"] = true
        let online = try JSONDecoder().decode(Opportunity.self, from: JSONSerialization.data(withJSONObject: wire))
        XCTAssertTrue(online.virtual)
        XCTAssertEqual(OpportunityMapProjection.pins(from: [legacy, online]).map(\.id), ["physical"],
                       "An online event must not become a physical destination merely because its provider has an address")
        let cached = try JSONDecoder().decode(Opportunity.self, from: JSONEncoder().encode(online))
        XCTAssertTrue(cached.virtual)
        XCTAssertTrue(cached.replacingStatus(with: "archived").virtual)
        let translated = APIClient.mergingBundledTranslations(
            ["fr": OpportunityTranslation(title: "Atelier en ligne")], into: cached)
        XCTAssertTrue(translated.virtual, "Translation augmentation must retain online-only venue safety")
        XCTAssertEqual(translated.translations["fr"]?.title, "Atelier en ligne")
        XCTAssertEqual(translated.address, cached.address)
        XCTAssertEqual(translated.description, cached.description)
        XCTAssertTrue(OpportunityMapProjection.pins(from: [translated]).isEmpty)
        XCTAssertEqual(cached.description, online.description)
        wire["virtual"] = "true"
        XCTAssertThrowsError(try JSONDecoder().decode(Opportunity.self, from: JSONSerialization.data(withJSONObject: wire)),
                             "A supplied safety-relevant flag must be a boolean")
    }

    func testMapGroupsOnlyMatchingPhysicalVenueAndCoordinates() {
        let records = [
            opportunity(id: "first", title: "First Lab", address: "1 College Street", latitude: 43.654, longitude: -79.384),
            opportunity(id: "second", title: "Second Lab", address: "  1  COLLEGE Street  ", latitude: 43.654, longitude: -79.384),
            opportunity(id: "different-address", title: "Elsewhere", address: "2 College Street", latitude: 43.654, longitude: -79.384),
            opportunity(id: "different-coordinate", title: "Another Branch", address: "1 College Street", latitude: 43.7, longitude: -79.4)
        ]
        let venues = OpportunityMapProjection.venues(from: records)
        XCTAssertEqual(venues.count, 3)
        XCTAssertEqual(venues[0].opportunities.map(\.id), ["first", "second"])
        XCTAssertEqual(venues.flatMap(\.opportunities).map(\.id), records.map(\.id))
        let filtered = OpportunityMapProjection.venues(from: [records[1]])
        XCTAssertEqual(filtered.count, 1)
        XCTAssertEqual(filtered[0].id, venues[0].id, "Venue identity stays stable as filters remove events at that venue")
        XCTAssertEqual(filtered[0].opportunities.map(\.id), ["second"])
    }

    func testMapSnapshotPreservesDistinctVenuesAtOneCoordinateAndListOnlyRows() {
        let records = [
            opportunity(id: "one", title: "First", address: "1 College Street", latitude: 43.654, longitude: -79.384),
            opportunity(id: "two", title: "Second", address: "2 College Street", latitude: 43.654, longitude: -79.384),
            opportunity(id: "same-venue", title: "Later session", address: "1 College Street", latitude: 43.654, longitude: -79.384),
            opportunity(id: "online", title: "Online", address: "Online", latitude: 43.654, longitude: -79.384)
        ]
        let snapshot = OpportunityMapProjection.snapshot(from: records)
        XCTAssertEqual(snapshot.venues.count, 2, "Screen clustering must never merge distinct physical source addresses")
        XCTAssertEqual(snapshot.mappedCount, 3)
        XCTAssertEqual(snapshot.venues.map(\.address), ["1 College Street", "2 College Street"])
        XCTAssertEqual(Set(snapshot.venues.flatMap(\.opportunities).map(\.id)), ["one", "two", "same-venue"])
        XCTAssertEqual(records.count, 4, "The online event stays available in List")
    }

    @MainActor
    func testMapProjectionRefreshesChangedMetadataEvenWhenOpportunityIDIsUnchanged() async {
        let projection = OpportunityMapPresentation()
        let first = opportunity(id: "session", title: "Before", address: "1 College Street", latitude: 43.654, longitude: -79.384)
        let updated = opportunity(id: "session", title: "Updated title", address: "2 College Street", latitude: 43.7, longitude: -79.4)
        await projection.prepare([first]).value
        let revision = projection.revision
        await projection.prepare([updated]).value
        XCTAssertGreaterThan(projection.revision, revision)
        XCTAssertEqual(projection.snapshot.venues.first?.address, "2 College Street")
        XCTAssertEqual(projection.snapshot.venues.first?.latitude, 43.7)
        XCTAssertEqual(projection.snapshot.venues.first?.opportunities.first?.title, "Updated title")
        await projection.prepare([]).value
        XCTAssertTrue(projection.snapshot.venues.isEmpty)
        XCTAssertEqual(projection.snapshot.mappedCount, 0)
        XCTAssertNil(projection.snapshot.viewport)
    }

    @MainActor
    func testMapProjectionCancelledOldFilterCannotReplaceNewerPins() async {
        let gate = MapProjectionTestGate()
        let projection = OpportunityMapPresentation(project: { records in
            let prepared = OpportunityMapProjection.snapshot(from: records)
            if records.first?.id == "old" { await gate.hold() }
            return prepared
        })
        let old = opportunity(id: "old", title: "Old filter", address: "1 College Street", latitude: 43.654, longitude: -79.384)
        let latest = opportunity(id: "latest", title: "Latest filter", address: "2 Main Street", latitude: 43.856, longitude: -79.337)
        let oldTask = projection.prepare([old])
        await gate.waitUntilStarted()
        let latestTask = projection.prepare([latest])
        await latestTask.value
        XCTAssertEqual(projection.snapshot.venues.flatMap(\.opportunities).map(\.id), ["latest"])
        let revision = projection.revision
        await gate.release()
        await oldTask.value
        XCTAssertEqual(projection.revision, revision)
        XCTAssertEqual(projection.snapshot.venues.flatMap(\.opportunities).map(\.id), ["latest"])
        XCTAssertFalse(projection.isPreparing)
    }

    @MainActor
    func testMapProjectionResumesOnlyInterruptedPreparationWithoutAnotherPublication() async {
        let gate = MapProjectionTestGate()
        let projection = OpportunityMapPresentation(project: { records in
            let result = OpportunityMapProjection.snapshot(from: records)
            await gate.hold()
            return result
        })
        let row = opportunity(id: "session", title: "Current session", address: "1 College Street", latitude: 43.654, longitude: -79.384)
        let interrupted = projection.prepare([row])
        await gate.waitUntilStarted()
        projection.cancel()
        projection.cancel() // Repeated disappear must not forget the interrupted work.
        await gate.release()
        await interrupted.value
        XCTAssertTrue(projection.snapshot.venues.isEmpty)
        let resumed = projection.resumeIfInterrupted([row])
        XCTAssertNotNil(resumed, "Returning must not depend on another store publication")
        await resumed?.value
        XCTAssertEqual(projection.snapshot.venues.flatMap(\.opportunities).map(\.id), ["session"])
        XCTAssertNil(projection.resumeIfInterrupted([row]), "A completed projection must not restart on appearance")
        projection.cancel()
        XCTAssertNil(projection.resumeIfInterrupted([row]), "Leaving a completed map does not invalidate its cache")
    }

    @MainActor
    func testNativeMapResetKeepsSelectionFocusedAndShowAllClearsItWithoutInterruptingPan() throws {
        let first = opportunity(id: "toronto", title: "Toronto Lab", address: "1 College Street", latitude: 43.654, longitude: -79.384)
        let second = opportunity(id: "markham", title: "Markham Lab", address: "2 Main Street", latitude: 43.856, longitude: -79.337)
        let snapshot = OpportunityMapProjection.snapshot(from: [first, second])
        let venue = try XCTUnwrap(snapshot.venues.first)
        let overview = try XCTUnwrap(snapshot.viewport)
        func presentation(reset: Int, selected: String?) -> ClusteredOpportunityMap {
            ClusteredOpportunityMap(
                snapshot: snapshot, revision: 1, resetRevision: reset,
                selectedVenueID: .constant(selected), colorScheme: .light,
                reduceMotion: true, language: .en,
                venueTitle: { $0.address },
                clusterTitle: { locations, events in "\(locations) locations, \(events) events" },
                selectCoincidentVenues: { _ in }, clearCoincidentVenues: {}
            )
        }
        let selected = presentation(reset: 0, selected: venue.id)
        let coordinator = selected.makeCoordinator()
        let map = MKMapView(frame: CGRect(x: 0, y: 0, width: 390, height: 340))
        let configuration = MKStandardMapConfiguration(elevationStyle: .realistic)
        configuration.pointOfInterestFilter = .excludingAll
        map.preferredConfiguration = configuration
        map.isPitchEnabled = true
        map.isRotateEnabled = true
        // MapKit may clamp requested pitch on this SDK/device. Measure the same
        // selected camera directly, then require the coordinator to preserve it.
        map.setCamera(MKMapCamera(lookingAtCenter: CLLocationCoordinate2D(latitude: venue.latitude, longitude: venue.longitude),
                                  fromDistance: 2_400, pitch: 55, heading: -12), animated: false)
        let supportedSelectedPitch = map.camera.pitch
        XCTAssertGreaterThan(supportedSelectedPitch, 0)
        XCTAssertLessThanOrEqual(supportedSelectedPitch, 55.01)
        defer { map.removeAnnotations(map.annotations) }
        coordinator.update(map)
        XCTAssertEqual(map.camera.centerCoordinate.latitude, venue.latitude, accuracy: 0.001)
        XCTAssertEqual(map.camera.centerCoordinate.longitude, venue.longitude, accuracy: 0.001)
        XCTAssertEqual(map.camera.centerCoordinateDistance, 2_400, accuracy: 100)
        XCTAssertEqual(map.camera.pitch, supportedSelectedPitch, accuracy: 0.01)

        // A regular SwiftUI update must preserve the user's subsequent pan/tilt.
        let panned = MKMapCamera(lookingAtCenter: CLLocationCoordinate2D(latitude: 43.7, longitude: -79.43),
                                 fromDistance: 7_000, pitch: 20, heading: 0)
        map.setCamera(panned, animated: false)
        coordinator.update(map)
        XCTAssertEqual(map.camera.centerCoordinate.latitude, 43.7, accuracy: 0.001)
        XCTAssertEqual(map.camera.centerCoordinate.longitude, -79.43, accuracy: 0.001)
        XCTAssertEqual(map.camera.centerCoordinateDistance, 7_000, accuracy: 100)
        XCTAssertEqual(map.camera.pitch, 20, accuracy: 1)

        // The selection is unchanged, but an overview reset invalidates its old focus.
        coordinator.parent = presentation(reset: 1, selected: venue.id)
        coordinator.update(map)
        XCTAssertEqual(map.camera.centerCoordinate.latitude, venue.latitude, accuracy: 0.001)
        XCTAssertEqual(map.camera.centerCoordinate.longitude, venue.longitude, accuracy: 0.001)
        XCTAssertEqual(map.camera.centerCoordinateDistance, 2_400, accuracy: 100)
        XCTAssertEqual(map.camera.pitch, supportedSelectedPitch, accuracy: 0.01)

        coordinator.parent = presentation(reset: 2, selected: nil)
        coordinator.update(map)
        XCTAssertEqual(map.camera.centerCoordinate.latitude, overview.latitude, accuracy: 0.001)
        XCTAssertEqual(map.camera.centerCoordinate.longitude, overview.longitude, accuracy: 0.001)
        XCTAssertEqual(map.camera.centerCoordinateDistance, overview.distance, accuracy: 100)
        XCTAssertTrue(map.selectedAnnotations.isEmpty, "Show all must clear the actual native selection")
    }

    func testMapCameraFollowsActualFilteredVenueExtent() throws {
        let first = opportunity(id: "toronto", title: "Toronto Lab", address: "1 College Street", latitude: 43.654, longitude: -79.384)
        let second = opportunity(id: "markham", title: "Markham Lab", address: "2 Main Street", latitude: 43.856, longitude: -79.337)
        XCTAssertNil(OpportunityMapProjection.viewport(for: []))
        let single = try XCTUnwrap(OpportunityMapProjection.viewport(for: OpportunityMapProjection.venues(from: [first])))
        XCTAssertEqual(single.latitude, 43.654)
        XCTAssertEqual(single.longitude, -79.384)
        XCTAssertEqual(single.distance, 2_400)
        XCTAssertEqual(single.pitch, 55)
        let broad = try XCTUnwrap(OpportunityMapProjection.viewport(for: OpportunityMapProjection.venues(from: [first, second])))
        XCTAssertEqual(broad.latitude, 43.755, accuracy: 0.000001)
        XCTAssertEqual(broad.longitude, -79.3605, accuracy: 0.000001)
        XCTAssertGreaterThan(broad.distance, single.distance)
        XCTAssertEqual(broad.pitch, 35)
    }

    func testSearchSortsByRelevanceThenDate() {
        var filters = OpportunityFilters()
        filters.sort = .relevance

        let results = LocalOpportunitySnapshot.filter(
            [
                opportunity(id: "tag", title: "General Program", startDate: "2026-06-01T04:00:00.000Z", tags: ["robotics"]),
                opportunity(id: "title", title: "Robotics Program", startDate: "2026-08-01T04:00:00.000Z", tags: [])
            ],
            query: "robotics",
            mode: .all,
            filters: filters,
            now: FeedFreshness.date(from: "2026-05-01T12:00:00Z")!
        )

        XCTAssertEqual(results.map(\.id), ["title", "tag"])
    }

    func testSearchSortsByDistanceWhenLocationIsPresent() {
        var filters = OpportunityFilters()
        filters.latitude = 43.6532
        filters.longitude = -79.3832
        filters.distanceKm = 100
        filters.sort = .distance

        let results = LocalOpportunitySnapshot.filter(
            [
                opportunity(id: "far", title: "Far Lab", latitude: 43.8561, longitude: -79.3370),
                opportunity(id: "near", title: "Near Lab", latitude: 43.6540, longitude: -79.3840)
            ],
            query: "lab",
            mode: .all,
            filters: filters
        )

        XCTAssertEqual(results.map(\.id), ["near", "far"])
    }

    @MainActor
    func testSessionFormatsLocalizedDates() throws {
        let suiteName = "SessionStoreDateFormattingTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }
        let session = SessionStore(defaults: defaults, preferredLanguages: ["en-CA"])
        let formatted = session.formattedDate("2026-06-01T04:00:00.000Z")
        XCTAssertTrue(formatted.contains("6"))
        XCTAssertFalse(formatted.contains("T"))
        XCTAssertFalse(formatted.contains(".000Z"))

        let dateOnly = session.formattedDate("2026-08-06")
        XCTAssertTrue(dateOnly.contains("Aug 6"), "Date-only feed metadata must retain its declared calendar day in Toronto.")
        XCTAssertFalse(dateOnly.contains("-"))

        let offsetDateTime = session.formattedEventDateTime("2026-08-06T14:30:00-04:00")
        XCTAssertTrue(offsetDateTime.contains("2026"))
        XCTAssertTrue(offsetDateTime.contains("2:30"), offsetDateTime)

        let fractionalDateTime = session.formattedEventDateTime("2026-08-06T10:15:30.250Z")
        XCTAssertTrue(fractionalDateTime.contains("10:15"), fractionalDateTime)

        let dateOnlyEvent = session.formattedEventDateTime("2026-08-06")
        XCTAssertTrue(dateOnlyEvent.contains("2026"))
        XCTAssertFalse(dateOnlyEvent.contains(":"), dateOnlyEvent)

        let sameDaySchedule = session.formattedSchedule(
            start: "2026-08-06T14:00:00-04:00",
            end: "2026-08-06T16:00:00-04:00"
        )
        XCTAssertTrue(try XCTUnwrap(sameDaySchedule).contains("2:00"))
        XCTAssertTrue(try XCTUnwrap(sameDaySchedule).contains("4:00"))
    }

    func testAppleMapsDestinationPreservesReservedAddressCharacters() throws {
        let address = "Bayview & Eglinton, Toronto #2"
        let url = try XCTUnwrap(AppleMapsDestinationURL.make(address: address))
        let components = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))

        XCTAssertEqual(components.scheme, "https")
        XCTAssertEqual(components.host, "maps.apple.com")
        XCTAssertEqual(components.queryItems, [URLQueryItem(name: "daddr", value: address)])
        XCTAssertTrue(url.absoluteString.contains("%26"), url.absoluteString)
        XCTAssertTrue(url.absoluteString.contains("%23"), url.absoluteString)
    }

    func testAppleMapsDestinationPrefersCoordinatesThenUsesAReadableFallback() throws {
        let coordinateURL = try XCTUnwrap(
            AppleMapsDestinationURL.make(
                latitude: 43.6532,
                longitude: -79.3832,
                address: "Ambiguous address"
            )
        )
        let coordinateItems = try XCTUnwrap(
            URLComponents(url: coordinateURL, resolvingAgainstBaseURL: false)?.queryItems
        )
        XCTAssertEqual(coordinateItems, [URLQueryItem(name: "daddr", value: "43.653200,-79.383200")])

        let fallbackURL = try XCTUnwrap(
            AppleMapsDestinationURL.make(
                address: "  ",
                fallbackComponents: ["STEM Hub", "Toronto", "Toronto"]
            )
        )
        let fallbackItems = try XCTUnwrap(
            URLComponents(url: fallbackURL, resolvingAgainstBaseURL: false)?.queryItems
        )
        XCTAssertEqual(fallbackItems, [URLQueryItem(name: "daddr", value: "STEM Hub, Toronto")])
    }

    func testDateOnlyOpportunityRemainsAvailableThroughTorontoEndOfDay() throws {
        let event = Opportunity(
            id: "date-only-event",
            title: "Date-only Event",
            organization: "Community Hub",
            description: "Free event.",
            summary: nil,
            category: "Science & Engineering",
            city: "Toronto",
            region: "Toronto",
            address: nil,
            latitude: nil,
            longitude: nil,
            startDate: "2026-08-06",
            endDate: "2026-08-06",
            deadline: nil,
            ageMin: 10,
            ageMax: 18,
            language: ["en"],
            cost: "Free",
            sourceUrl: "https://example.com/date-only",
            registrationUrl: nil,
            status: "active",
            volunteerHoursEligible: false,
            coopEligible: false,
            tags: [],
            distanceKm: nil,
            isNewFind: nil,
            sourceConfidence: nil
        )
        let duringFinalEvening = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-08-07T03:30:00Z"))
        let afterTorontoMidnight = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-08-07T04:01:00Z"))

        XCTAssertTrue(LocalOpportunitySnapshot.isCurrentlyAvailable(event, on: duringFinalEvening))
        XCTAssertFalse(LocalOpportunitySnapshot.isCurrentlyAvailable(event, on: afterTorontoMidnight))
    }

    func testFeedStatusShowsTheDeclaredFreshnessDateInBothiOSSurfaces() throws {
        let repoRoot = testRepositoryRoot
        let content = try String(contentsOf: repoRoot.appendingPathComponent("GTAFreeSTEM/ContentView.swift"))
        let browse = try String(contentsOf: repoRoot.appendingPathComponent("GTAFreeSTEM/BrowseView.swift"))

        for source in [content, browse] {
            XCTAssertTrue(source.contains("store.lastUpdated"))
            XCTAssertTrue(source.contains("session.formattedDate(lastUpdated)"))
            XCTAssertTrue(source.contains("accessibilityIdentifier(\"feed-last-updated\")"))
        }
    }

    func testLayoutDirectionFollowsLanguage() {
        let rtlLanguages: [AppLanguage] = [.ar, .fa, .ur]
        for language in AppLanguage.allCases {
            let direction = language.layoutDirection
            if rtlLanguages.contains(language) {
                XCTAssertEqual(direction, .rightToLeft, "\(language.rawValue) should use RTL layout direction")
            } else {
                XCTAssertEqual(direction, .leftToRight, "\(language.rawValue) should use LTR layout direction")
            }
        }
    }

    private func makeURLSessionForStub() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [URLProtocolStub.self]
        return URLSession(configuration: config)
    }

    private func makeIsolatedDefaults() -> UserDefaults {
        let name = "GTAFreeSTEMTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    func testSwiftUIViewStringsUseLocalizationHelpers() throws {
        let repoRoot = testRepositoryRoot
        let sourceRoot = repoRoot.appendingPathComponent("GTAFreeSTEM")
        let swiftFiles = try FileManager.default.contentsOfDirectory(at: sourceRoot, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" }

        let literalPatterns = [
            "Text(\"",
            "Label(\"",
            "Button(\"",
            "TextField(\"",
            "SecureField(\"",
            "Toggle(\"",
            "Picker(\"",
            "NavigationLink(\"",
            "Link(\"",
            ".navigationTitle(\"",
            ".navigationBarTitle(\"",
            ".accessibilityLabel(\"",
            ".accessibilityHint(\"",
            ".accessibilityValue(\"",
            ".alert(\"",
            ".confirmationDialog(\"",
            ".placeholder(\""
        ]
        var violations = [String]()

        for file in swiftFiles {
            let contents = try String(contentsOf: file)
            for (index, line) in contents.components(separatedBy: .newlines).enumerated() {
                for pattern in literalPatterns where line.contains(pattern) {
                    let tail = line.components(separatedBy: pattern).dropFirst().joined(separator: pattern)
                    if tail.hasPrefix("\\(") || tail.hasPrefix("\")") || line.contains(".accessibilityLabel(\"GTA FREE STEM\")") {
                        continue
                    }
                    violations.append("\(file.lastPathComponent):\(index + 1): \(line.trimmingCharacters(in: .whitespaces))")
                }
            }
        }

        XCTAssertTrue(violations.isEmpty, "Hardcoded visible SwiftUI strings must use session.text/AppText:\n\(violations.joined(separator: "\n"))")
    }

    @MainActor
    func testDetailPresentationRejectsVirtualPhysicalActionsAndUnprovenLanguageClaims() throws {
        let physical = opportunity(id: "physical", title: "Physical event", address: "1 College Street", latitude: 43.654, longitude: -79.384)
        let online = opportunity(id: "online", title: "Online event", address: "1 College Street", latitude: 43.654, longitude: -79.384, virtual: true)
        let addressOnly = opportunity(id: "address-only", title: "Address event", address: "1 College Street")
        XCTAssertTrue(OpportunityDetailView.canShowPhysicalMap(for: physical))
        XCTAssertNotNil(OpportunityDetailView.directionsURL(for: physical, language: .en))
        XCTAssertFalse(OpportunityDetailView.canShowPhysicalMap(for: online), "Valid coordinates must not turn a virtual event into a physical pin")
        XCTAssertNil(OpportunityDetailView.directionsURL(for: online, language: .en))
        XCTAssertFalse(OpportunityDetailView.canShowPhysicalMap(for: addressOnly))
        XCTAssertNotNil(OpportunityDetailView.directionsURL(for: addressOnly, language: .en), "Real address fallback must remain available")
        XCTAssertEqual(OpportunityDetailView.cityAndRegion("Toronto", "Toronto"), "Toronto")
        XCTAssertEqual(OpportunityDetailView.cityAndRegion("Markham", "York Region"), "Markham, York Region")
        let source = try String(contentsOf: testRepositoryRoot.appendingPathComponent("GTAFreeSTEM/OpportunityDetailView.swift"))
        XCTAssertFalse(source.contains("opportunity.language.map"), "Producer language defaults are not evidence of provider delivery languages")
        XCTAssertTrue(
            source.contains(#"translationInput("description", opportunity.description)"#),
            "Translation demand must use the original listing description"
        )
        XCTAssertTrue(
            source.contains("showOriginalDescription ? opportunity.description"),
            "The original-text action must display the provider's full description"
        )
    }

    @MainActor
    func testDiscoveryAgeGuideOmitsUnknownBoundsWithoutChangingGenuineRanges() {
        XCTAssertNil(OpportunityRow.ageGuideRange(for: opportunity(id: "unknown", title: "Unknown age", ageMin: 0, ageMax: nil)))
        XCTAssertEqual(OpportunityRow.ageGuideRange(for: opportunity(id: "bounded", title: "Bounded age", ageMin: 0, ageMax: 12)), "0–12")
        XCTAssertEqual(OpportunityRow.ageGuideRange(for: opportunity(id: "adult", title: "Adult age", ageMin: 18, ageMax: nil)), "18+")
        XCTAssertEqual(OpportunityRow.ageGuideRange(for: opportunity(id: "youth", title: "Youth age", ageMin: 10, ageMax: 18)), "10–18")
    }

    func testOpportunityRowsExposeLocalizedOpenDetailsHint() throws {
        let repoRoot = testRepositoryRoot
        let browseView = repoRoot.appendingPathComponent("GTAFreeSTEM/BrowseView.swift")
        let contents = try String(contentsOf: browseView)

        XCTAssertTrue(
            contents.contains(".accessibilityHint(session.text(\"openDetailsHint\"))"),
            "Opportunity rows should expose a localized VoiceOver hint for opening detail pages."
        )
    }

    func testEverySavedOrBrowseExtractOffersAnOriginalSourceAction() throws {
        let repoRoot = testRepositoryRoot
        let browseSource = try String(contentsOf: repoRoot.appendingPathComponent("GTAFreeSTEM/BrowseView.swift"))
        let savedSource = try String(contentsOf: repoRoot.appendingPathComponent("GTAFreeSTEM/SavedView.swift"))
        let watchSource = try String(contentsOf: repoRoot.appendingPathComponent("GTAFreeSTEMWatch/GTAFreeSTEMWatchApp.swift"))

        XCTAssertTrue(browseSource.contains("ExternalOpportunityURL.make(from: opportunity.sourceUrl)"))
        XCTAssertTrue(browseSource.contains("Label(session.text(\"source\"), systemImage: \"arrow.up.right.square\")"))
        XCTAssertTrue(savedSource.contains("ExternalOpportunityURL.make(from: opportunity.sourceUrl)"))
        XCTAssertTrue(savedSource.contains("Label(session.text(\"source\"), systemImage: \"arrow.up.right.square\")"))
        XCTAssertTrue(watchSource.contains("private struct WatchOriginalSourceLink: View"))
        XCTAssertGreaterThanOrEqual(
            watchSource.components(separatedBy: "WatchOriginalSourceLink(event:").count - 1,
            3,
            "Upcoming, additional, and archived Watch extracts each need a direct original-source action."
        )
        XCTAssertTrue(watchSource.contains("Link(destination: sourceURL)"))
        let mapStart = try XCTUnwrap(browseSource.range(of: "private var opportunityMap"))
        let mapEnd = try XCTUnwrap(browseSource.range(of: "private func venueTitle", range: mapStart.upperBound..<browseSource.endIndex))
        let mapSource = String(browseSource[mapStart.lowerBound..<mapEnd.lowerBound])
        XCTAssertTrue(
            mapSource.contains("ClusteredOpportunityMap(") &&
            mapSource.contains("selectedVenueID: $selectedVenueID") &&
            mapSource.contains("ForEach(selected.opportunities)") &&
            mapSource.contains("NavigationLink(value: opportunity)"),
            "Native map venues must expose selected opportunity rows that open the source-linked detail view."
        )
    }

    func testMapExposesLocalizedVisibleResultCountForVoiceOver() throws {
        let repoRoot = testRepositoryRoot
        let browseView = repoRoot.appendingPathComponent("GTAFreeSTEM/BrowseView.swift")
        let contents = try String(contentsOf: browseView)

        XCTAssertTrue(
            contents.contains(".accessibilityLabel(mapAccessibilityLabel)"),
            "The map should use a composed localized VoiceOver label instead of a generic map-only label."
        )
        XCTAssertTrue(
            contents.contains("session.text(\"map\")") &&
            contents.contains("store.opportunities.count") &&
            contents.contains("session.text(\"visible\")"),
            "The map VoiceOver label should announce localized map context and the visible result count."
        )
    }

    func testBrowseEmptyStateHasWorkingResetAndRetryActions() throws {
        let repoRoot = testRepositoryRoot
        let browseSource = try String(contentsOf: repoRoot.appendingPathComponent("GTAFreeSTEM/BrowseView.swift"))

        XCTAssertTrue(browseSource.contains("Button(session.text(\"reset\"), action: resetEmptySearch)"))
        XCTAssertTrue(browseSource.contains("Button(session.text(\"retry\"), action: retryEmptySearch)"))
        XCTAssertTrue(browseSource.contains("store.query = \"\""))
        XCTAssertTrue(browseSource.contains("store.resetFilters()"))
        XCTAssertTrue(browseSource.contains("store.mode = surface.defaultMode"))
        XCTAssertTrue(browseSource.contains("store.refresh(cache: persistenceContext, force: true)"))
        XCTAssertTrue(browseSource.contains("if store.opportunities.isEmpty {\n            emptyOpportunityState"))
    }

    func testChangingOpportunityStatusUsesAnnouncementsWithoutMovingVoiceOverFocus() throws {
        let repoRoot = testRepositoryRoot
        let contentSource = try String(contentsOf: repoRoot.appendingPathComponent("GTAFreeSTEM/ContentView.swift"))

        XCTAssertTrue(contentSource.contains("@Environment(\\.accessibilityVoiceOverEnabled)"))
        XCTAssertTrue(contentSource.contains("AccessibilityNotification.Announcement(message).post()"))
        XCTAssertTrue(contentSource.contains("case .loading"))
        XCTAssertTrue(contentSource.contains("case let .error(message)"))
        XCTAssertTrue(contentSource.contains("case let .offline(resultCount)"))
        XCTAssertTrue(contentSource.contains("case let .results(count)"))
        XCTAssertFalse(contentSource.contains("AccessibilityNotification.LayoutChanged"))
        XCTAssertFalse(contentSource.contains("AccessibilityNotification.ScreenChanged"))
        XCTAssertFalse(contentSource.contains("accessibilityFocused"))
    }

    func testHomeAlwaysOffersBrowseAndFeedbackAndGatesPathwayPromotionsByInventory() throws {
        let repoRoot = testRepositoryRoot
        let contentSource = try String(contentsOf: repoRoot.appendingPathComponent("GTAFreeSTEM/ContentView.swift"))
        let gridStart = try XCTUnwrap(contentSource.range(of: "private var pathwayGrid"))
        let gridEnd = try XCTUnwrap(
            contentSource.range(of: "private func pathwayRow", range: gridStart.lowerBound..<contentSource.endIndex)
        )
        let gridSource = String(contentSource[gridStart.lowerBound..<gridEnd.lowerBound])

        XCTAssertTrue(contentSource.contains("Button(action: openResults)"))
        XCTAssertTrue(gridSource.contains("pathwayRow(session.text(\"feedback\")"))
        XCTAssertTrue(gridSource.contains("if store.availableHomePathwayModes.contains(.volunteer)"))
        XCTAssertTrue(gridSource.contains("if store.availableHomePathwayModes.contains(.coop)"))
        XCTAssertTrue(gridSource.contains("if store.availableHomePathwayModes.contains(.mentorship)"))
        XCTAssertTrue(contentSource.contains("store.beginNewSearch"))
        XCTAssertTrue(contentSource.contains("selectedTab = .opportunities"))
        let homeStart = try XCTUnwrap(contentSource.range(of: "struct HomeView: View"))
        let homeSource = String(contentSource[homeStart.lowerBound...])
        XCTAssertFalse(homeSource.contains("TextField("), "Home is a topic-led landing page; editable search belongs in Browse")
        XCTAssertTrue(homeSource.contains("store.homeTopics"))
        XCTAssertTrue(homeSource.contains("store.savedSearches"))
        XCTAssertTrue(homeSource.contains("store.openNamedSearch"))
        XCTAssertTrue(homeSource.contains("Brand.contentCanvas"))
        let browseSource = try String(contentsOf: repoRoot.appendingPathComponent("GTAFreeSTEM/BrowseView.swift"))
        XCTAssertTrue(browseSource.contains(".sheet(isPresented: $saveSearchPresented)"))
        XCTAssertTrue(browseSource.contains("store.saveNamedSearch(name: name, updating: persistedSearchID ?? id)"))
        XCTAssertTrue(browseSource.contains(".accessibilityIdentifier(\"confirm-save-search\")"))
        XCTAssertTrue(browseSource.contains(".accessibilityIdentifier(\"saved-search-name\")"))
        XCTAssertTrue(browseSource.contains(".dynamicTypeSize(dynamicTypeSize)"), "Save sheet must preserve the current accessibility text size")
        let sheetStart = try XCTUnwrap(browseSource.range(of: "private struct SaveNamedSearchSheet"))
        let sheetSource = String(browseSource[sheetStart.lowerBound...])
        XCTAssertTrue(sheetSource.contains("Brand.contentCanvas(for: colorScheme)"))
        XCTAssertFalse(sheetSource.contains("session.colorScheme ?? .light"), "System appearance must use the effective sheet environment")
    }

    func testBackgroundRefreshUsesCacheContextAndNewMatchNotifications() throws {
        let repoRoot = testRepositoryRoot
        let appFile = repoRoot.appendingPathComponent("GTAFreeSTEM/GTAFreeSTEMApp.swift")
        let appContents = String(decoding: try Data(contentsOf: appFile), as: UTF8.self)

        XCTAssertTrue(appContents.contains(".backgroundTask(.appRefresh(Self.appRefreshIdentifier))"))
        XCTAssertTrue(appContents.contains("Self.modelContainerResolution.storageAccess.allowsPersistentChanges"))
        XCTAssertTrue(appContents.contains("await opportunities.refresh(cache: context, notifyOnNewMatches: true)"))
        XCTAssertTrue(appContents.contains("Self.scheduleAppRefresh()"))

        let infoURL = repoRoot.appendingPathComponent("GTAFreeSTEM/Info.plist")
        let infoData = try Data(contentsOf: infoURL)
        let plist = try XCTUnwrap(
            PropertyListSerialization.propertyList(from: infoData, options: [], format: nil) as? [String: Any]
        )
        let identifiers = try XCTUnwrap(plist["BGTaskSchedulerPermittedIdentifiers"] as? [String])
        let backgroundModes = try XCTUnwrap(plist["UIBackgroundModes"] as? [String])

        XCTAssertTrue(identifiers.contains("com.rupayonhaldar.gtafreestem.hunt.refresh"))
        XCTAssertTrue(backgroundModes.contains("fetch"))
    }

    func testLaunchExperienceKeepsInteractiveContentOutOfHierarchyUntilFinished() throws {
        let repoRoot = testRepositoryRoot
        let appFile = repoRoot.appendingPathComponent("GTAFreeSTEM/GTAFreeSTEMApp.swift")
        let appContents = try String(contentsOf: appFile)

        XCTAssertNotNil(
            appContents.range(
                of: #"if isShowingLaunchExperience \{[\s\S]*?\} else \{\s*ContentView\(\)"#,
                options: .regularExpression
            ),
            "The launch experience and ContentView should be exclusive branches."
        )
        XCTAssertFalse(
            appContents.contains(".transition(.opacity)"),
            "The launch view must not cross-fade a partially loaded home screen behind it."
        )
    }

    private func opportunity(
        id: String,
        title: String,
        organization: String = "Community Library",
        description: String = "Free STEM program.",
        summary: String? = nil,
        category: String = "Coding & Robotics",
        city: String = "Toronto",
        region: String = "Toronto",
        address: String? = nil,
        latitude: Double? = nil,
        longitude: Double? = nil,
        startDate: String? = nil,
        endDate: String? = nil,
        deadline: String? = nil,
        ageMin: Int = 10,
        ageMax: Int? = 18,
        language: [String] = ["en"],
        cost: String = "Free",
        status: String = "active",
        volunteerHoursEligible: Bool = false,
        coopEligible: Bool = false,
        tags: [String] = [],
        isNewFind: Bool? = nil,
        translations: [String: OpportunityTranslation] = [:],
        sourceURL: String? = nil,
        virtual: Bool = false
    ) -> Opportunity {
        let resolvedSourceURL = sourceURL ?? "https://example.com/\(id)"
        return Opportunity(
            id: id,
            title: title,
            organization: organization,
            description: description,
            summary: summary,
            category: category,
            city: city,
            region: region,
            address: address,
            latitude: latitude,
            longitude: longitude,
            startDate: startDate,
            endDate: endDate,
            deadline: deadline,
            ageMin: ageMin,
            ageMax: ageMax,
            language: language,
            cost: cost,
            sourceUrl: resolvedSourceURL,
            registrationUrl: resolvedSourceURL,
            status: status,
            volunteerHoursEligible: volunteerHoursEligible,
            coopEligible: coopEligible,
            tags: tags,
            distanceKm: nil,
            isNewFind: isNewFind,
            sourceConfidence: nil,
            translations: translations,
            virtual: virtual
        )
    }

    private func approvedProviderOpportunity(
        id: String,
        title: String,
        description: String = "Free STEM program."
    ) -> Opportunity {
        opportunity(
            id: id,
            title: title,
            organization: "Markham Public Library",
            description: description,
            sourceURL: "https://markham.bibliocommons.com/events/\(id)"
        )
    }

    private func approvedProviderRightsSource(
        records: Int,
        termsVerifiedAt: String
    ) -> OpportunityListResponse.ContentRights.Source {
        .init(
            organization: "Markham Public Library",
            sourceHost: "markham.bibliocommons.com",
            records: records,
            status: "terms-permitted",
            basisUrl: "https://markham.bibliocommons.com/info/terms/",
            conditions: [
                "Automated access uses the provider's RSS/XML event feed.",
                "Every displayed extract links to its original BiblioCommons event page.",
                "GTA FREE STEM is free and does not monetize provider content."
            ],
            termsVerifiedAt: termsVerifiedAt,
            termsVersion: "2018-09-19",
            termsDigestVersion: "bibliocommons-relevant-sections-v1",
            termsSectionDigest: "sha256:451e63466c801166653f47336e236d05f9a50a3df45a917fa603e92bcd11c8a0"
        )
    }

    func testPublicationRevisionRoundTripsAndRejectsInvalidRepresentations() throws {
        let raw = try encodedFeed(id: "versioned", lastUpdated: "2026-08-20")
        let base = try XCTUnwrap(JSONSerialization.jsonObject(with: raw) as? [String: Any])
        for invalid in ["", "2026-08-20", "2026-08-20T20:00:00Z", 17, true, NSNull()] as [Any] {
            var json = base
            json["publicationRevision"] = invalid
            XCTAssertThrowsError(try JSONDecoder().decode(OpportunityListResponse.self, from: JSONSerialization.data(withJSONObject: json)))
        }
        var json = base
        json["publicationRevision"] = "2026-08-20T20:00:00.000Z"
        let decoded = try JSONDecoder().decode(OpportunityListResponse.self, from: JSONSerialization.data(withJSONObject: json))
        let encoded = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(decoded)) as? [String: Any])
        XCTAssertEqual(encoded["publicationRevision"] as? String, "2026-08-20T20:00:00.000Z")
        let clock = FeedFreshness.date(from: "2026-08-20T19:55:00Z")!
        XCTAssertTrue(decoded.hasValidPublicationRevision(now: clock))
        XCTAssertFalse(decoded.hasValidPublicationRevision(now: clock.addingTimeInterval(-0.001)))
    }

    func testRevisionMigrationKeepsImmutableTiesAndRejectsLegacyRollback() throws {
        func response(_ revision: String?) throws -> OpportunityListResponse {
            var json = try XCTUnwrap(JSONSerialization.jsonObject(with: encodedFeed(id: UUID().uuidString, lastUpdated: "2026-08-20")) as? [String: Any])
            json["publicationRevision"] = revision
            return try JSONDecoder().decode(OpportunityListResponse.self, from: JSONSerialization.data(withJSONObject: json))
        }
        let legacy = try response(nil)
        let current = try response("2026-08-20T20:00:00.000Z")
        let conflict = try response("2026-08-20T20:00:00.000Z")
        XCTAssertTrue(OpportunityFeedSelection.isOlder(legacy, than: current))
        XCTAssertTrue(OpportunityFeedSelection.isOlder(conflict, than: current))
        XCTAssertFalse(OpportunityFeedSelection.isOlder(current, than: legacy))
        XCTAssertTrue(OpportunityFeedSelection.shouldPrefer(current, over: legacy))
        XCTAssertFalse(OpportunityFeedSelection.shouldPrefer(conflict, over: current))
        XCTAssertFalse(OpportunityFeedSelection.isOlder(legacy, than: try response(nil)))
    }

    func testOwnerPermissionPinsConfirmationAndScope() throws {
        let bundleURL = try XCTUnwrap(AppResources.url(forResource: "opportunities", withExtension: "json"))
        let base = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: bundleURL)) as? [String: Any])
        let clock = try bundledSnapshotTestNow()
        for (key, value) in [("confirmationID", "invented" as Any), ("confirmedAt", "2026-10-26" as Any), ("scope", ["display-event-listings"] as Any)] {
            var json = base
            var rights = try XCTUnwrap(json["contentRights"] as? [String: Any])
            var sources = try XCTUnwrap(rights["sources"] as? [[String: Any]])
            var permission = try XCTUnwrap(sources[0]["ownerPermission"] as? [String: Any])
            permission[key] = value
            sources[0]["ownerPermission"] = permission
            rights["sources"] = sources
            json["contentRights"] = rights
            let response = try JSONDecoder().decode(OpportunityListResponse.self, from: JSONSerialization.data(withJSONObject: json))
            XCTAssertFalse(response.hasReleaseReadyContentRights(now: clock))
        }
    }

    func testActualFullDescriptionTranslationSurvivesFeedSearchAndProjection() async throws {
        URLProtocolStub.reset()
        defer { URLProtocolStub.reset() }
        let url = URL(string: "https://primary.example/full-translation.json")!
        let english = "Build a robot, program its motors, and test it on a maze."
        let french = "Construisez un robot, programmez ses moteurs et testez-le dans un labyrinthe."
        let complete = OpportunityTranslation(title: "Atelier de robotique", description: french)
        let merged = OpportunityTranslation(summary: "Programmez un robot.").merged(with: complete)
        XCTAssertEqual(merged.description, french)
        XCTAssertEqual(merged.title, "Atelier de robotique")
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: encodedFeed(id: "actual-full-translation", lastUpdated: "2026-08-20")) as? [String: Any])
        var rows = try XCTUnwrap(json["data"] as? [[String: Any]])
        rows[0]["description"] = english
        rows[0]["translations"] = ["fr": ["title": "Atelier de robotique", "summary": "Programmez un robot.", "description": french]]
        json["data"] = rows
        URLProtocolStub.register(responseFor: url, statusCode: 200, body: try JSONSerialization.data(withJSONObject: json))
        let client = APIClient(feedURL: url, session: makeURLSessionForStub(), now: { FeedFreshness.date(from: "2026-08-20T12:00:00Z")! })
        let response = try await client.opportunityFeed()
        let filtered = LocalOpportunitySnapshot.filter(response.data, query: "labyrinthe", mode: .all, filters: OpportunityFilters(), displayLanguage: .fr, now: FeedFreshness.date(from: "2026-08-20T12:00:00Z")!)
        XCTAssertEqual(filtered.map(\.id), ["actual-full-translation"])
        XCTAssertEqual(filtered.first?.localizedDescription(language: .fr), french)
        XCTAssertEqual(filtered.first?.description, english)
    }

    func testFuturePublicationRevisionUsesValidFallback() async throws {
        URLProtocolStub.reset()
        defer { URLProtocolStub.reset() }
        let primary = URL(string: "https://primary.example/future-revision.json")!
        let mirror = URL(string: "https://mirror.example/future-revision.json")!
        let clock = FeedFreshness.date(from: "2026-08-20T12:00:00Z")!
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: encodedFeed(id: "future", lastUpdated: "2026-08-20")) as? [String: Any])
        json["publicationRevision"] = "2026-08-20T12:05:00.001Z"
        URLProtocolStub.register(responseFor: primary, statusCode: 200, body: try JSONSerialization.data(withJSONObject: json))
        URLProtocolStub.register(responseFor: mirror, statusCode: 200, body: try encodedFeed(id: "safe-fallback", lastUpdated: "2026-08-20"))
        let response = try await APIClient(feedURL: primary, fallbackFeedURLs: [mirror], session: makeURLSessionForStub(), now: { clock }).opportunityFeed()
        XCTAssertEqual(response.data.map(\.id), ["safe-fallback"])
    }

    private func legacyRights(for response: OpportunityListResponse) throws -> OpportunityListResponse.ContentRights {
        let rights = try XCTUnwrap(response.contentRights)
        let conditions = ["Automated access uses the provider's RSS/XML event feed.", "Every displayed extract links to its original BiblioCommons event page.", "GTA FREE STEM is free and does not monetize provider content."]
        let sources = rights.sources.map { source in
            guard ["tpl.bibliocommons.com", "markham.bibliocommons.com"].contains(source.sourceHost) else {
                return source
            }
            return OpportunityListResponse.ContentRights.Source(
                organization: source.organization, sourceHost: source.sourceHost, records: source.records,
                status: "terms-permitted", basisUrl: "https://\(source.sourceHost)/info/terms/", conditions: conditions,
                termsVerifiedAt: rights.termsVerifiedAt, termsVersion: "2018-09-19", termsDigestVersion: "bibliocommons-relevant-sections-v1",
                termsSectionDigest: source.sourceHost == "tpl.bibliocommons.com"
                    ? "sha256:c9b14cbd531afa09533e844274bb9f07f8042883e12b5a3990be3100ca5d4b43"
                    : "sha256:451e63466c801166653f47336e236d05f9a50a3df45a917fa603e92bcd11c8a0"
            )
        }
        return OpportunityListResponse.ContentRights(termsVerifiedAt: rights.termsVerifiedAt, sources: sources, restrictedOpportunityIDs: rights.restrictedOpportunityIDs)
    }

    private func encodedFeed(id: String, lastUpdated: String?) throws -> Data {
        try encodedFeed(ids: [id], lastUpdated: lastUpdated)
    }

    private func encodedFeed(
        ids: [String],
        lastUpdated: String?,
        sourceHealthStatus: String = "healthy",
        minimumAcceptedListings: Int = 1
    ) throws -> Data {
        let rightsTimestamp = lastUpdated ?? currentFeedTimestamp()
        return try JSONEncoder().encode(
            OpportunityListResponse(
                data: ids.map { approvedProviderOpportunity(id: $0, title: $0) },
                meta: OpportunityListResponse.Metadata(activeCount: ids.count, lastUpdated: lastUpdated),
                sourceHealth: sourceHealth(
                    publishedCount: ids.count,
                    status: sourceHealthStatus,
                    minimumAcceptedListings: minimumAcceptedListings
                ),
                contentRights: OpportunityListResponse.ContentRights(
                    termsVerifiedAt: rightsTimestamp,
                    sources: [
                        approvedProviderRightsSource(
                            records: ids.count,
                            termsVerifiedAt: rightsTimestamp
                        )
                    ],
                    restrictedOpportunityIDs: []
                )
            )
        )
    }

    private func sourceHealth(
        publishedCount: Int,
        status: String = "healthy",
        minimumAcceptedListings: Int = 1
    ) -> OpportunityListResponse.SourceHealth {
        OpportunityListResponse.SourceHealth(
            library: .init(
                status: status,
                attemptedPages: 10,
                successfulPages: 10,
                pageSuccessRatio: 1,
                minimumPageSuccessRatio: 0.75,
                acceptedListings: publishedCount,
                minimumAcceptedListings: minimumAcceptedListings
            ),
            discovery: .init(
                status: status,
                sourcesChecked: 10,
                successfulSources: 10,
                sourceSuccessRatio: 1,
                minimumSourceSuccessRatio: 0.75
            )
        )
    }

    private func currentFeedTimestamp() -> String {
        ISO8601DateFormatter().string(from: .now)
    }
}

final class OpportunityStoreTests: XCTestCase {
    override func setUp() {
        super.setUp()
        URLProtocolStub.reset()
    }

    override func tearDown() {
        URLProtocolStub.reset()
        super.tearDown()
    }

    @MainActor
    func testRefreshDeduplicatesConcurrentCalls() async throws {
        let feedURL = URL(string: "https://gta-free-stem.vercel.app/opportunities.json")!
        let session = makeURLSessionForStub()
        let client = APIClient(feedURL: feedURL, session: session)
        let store = OpportunityStore(api: client)

        URLProtocolStub.register(
            responseFor: feedURL,
            statusCode: 200,
            body: makeOpportunitiesJSON([
                opportunity(
                    id: "one",
                    title: "Alpha",
                    organization: "STEM Club",
                    summary: "A local science event.",
                    category: "Coding & Robotics",
                    city: "Toronto"
                )
            ]).data(using: .utf8)!,
            delaySeconds: 0.30
        )

        await withTaskGroup(of: Void.self) { group in
            group.addTask { await store.refresh(cache: nil) }
            group.addTask { await store.refresh(cache: nil) }
        }

        XCTAssertEqual(URLProtocolStub.requestCount, 1)
        XCTAssertEqual(store.opportunities.count, 1)
    }

    @MainActor
    func testForcedConcurrentRefreshFailurePreservesResultsAndAllowsRetry() async throws {
        let suiteName = "GTAFreeSTEMTests.ForcedFailure.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let bundled = try LocalOpportunitySnapshot.loadFull()
        let now = try bundledSnapshotTestNow()
        let feedURL = URL(string: "https://example.com/forced-refresh.json")!
        let store = OpportunityStore(
            api: APIClient(feedURL: feedURL, session: makeURLSessionForStub(), now: { now }),
            defaults: defaults,
            now: { now }
        )
        _ = await store.prepareInitialSnapshot(cache: nil)
        let retainedIDs = store.opportunities.map(\.id)
        XCTAssertFalse(retainedIDs.isEmpty)
        URLProtocolStub.register(responseFor: feedURL, errorCode: .notConnectedToInternet, holdResponse: true)

        let first = Task { @MainActor in await store.refresh(cache: nil, force: true) }
        for _ in 0..<100 where URLProtocolStub.requestCount == 0 {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(URLProtocolStub.requestCount, 1)
        let overlapFinished = expectation(description: "An overlapping forced refresh returns without a second request")
        let overlap = Task { @MainActor in
            await store.refresh(cache: nil, force: true)
            overlapFinished.fulfill()
        }
        let overlapWait = await XCTWaiter.fulfillment(of: [overlapFinished], timeout: 2)
        // Always release: a broken overlap gate must fail, rather than deadlock the test.
        URLProtocolStub.releaseResponse(for: feedURL)
        await first.value
        await overlap.value

        XCTAssertEqual(overlapWait, .completed)
        XCTAssertEqual(URLProtocolStub.requestCount, 1, "Forced calls must exercise the overlap guard, not the time throttle.")
        XCTAssertEqual(store.opportunities.map(\.id), retainedIDs)
        XCTAssertEqual(store.huntPhase, .offline)
        XCTAssertFalse(store.isLoading)

        URLProtocolStub.register(
            responseFor: feedURL,
            statusCode: 200,
            body: Data(makeOpportunitiesJSON([
                opportunity(id: "recovered", title: "Recovered", organization: "Library", category: "STEM", city: "Toronto")
            ], lastUpdated: now).utf8)
        )
        await store.refresh(cache: nil, force: true)

        XCTAssertEqual(URLProtocolStub.requestCount, 2)
        XCTAssertEqual(store.opportunities.map(\.id), ["recovered"])
        XCTAssertEqual(store.huntPhase, .fresh)
        XCTAssertFalse(store.isLoading)
    }

    @MainActor
    func testFailedRefreshCannotReplaceNewerMemoryWithOlderDiskCache() async throws {
        let suiteName = "GTAFreeSTEMTests.CacheRollback.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let bundled = try LocalOpportunitySnapshot.loadFull()
        let bundleDate = try XCTUnwrap(FeedFreshness.date(from: bundled.meta?.lastUpdated))
        let now = bundleDate.addingTimeInterval(2 * 86_400)
        let feedURL = URL(string: "https://example.com/cache-rollback.json")!
        let context = try makeInMemoryContext()
        let older = opportunity(id: "older-disk", title: "Older Disk", organization: "Library", category: "STEM", city: "Toronto")
        let retained = opportunity(id: "newer-memory", title: "Newer Memory", organization: "Library", category: "STEM", city: "Toronto")
        context.insert(OpportunityCacheRecord(
            cacheKey: "latest-opportunities",
            payload: Data(makeOpportunitiesJSON([older], lastUpdated: bundleDate.addingTimeInterval(86_400)).utf8)
        ))
        context.insert(try SavedOpportunityRecord(opportunity: retained))
        try context.save()
        let store = OpportunityStore(
            api: APIClient(feedURL: feedURL, session: makeURLSessionForStub(), now: { now }),
            defaults: defaults,
            now: { now }
        )
        URLProtocolStub.register(responseFor: feedURL, statusCode: 200, body: Data(makeOpportunitiesJSON([retained], lastUpdated: now).utf8))
        // A successful refresh without persistence leaves the disk snapshot older.
        await store.refresh(cache: nil, force: true)
        XCTAssertEqual(store.opportunities.map(\.id), [retained.id])
        let liveTimestamp = store.lastUpdated

        URLProtocolStub.register(responseFor: feedURL, errorCode: .timedOut)
        store.query = "Newer"
        await store.refresh(cache: context, force: true)

        XCTAssertEqual(store.opportunities.map(\.id), [retained.id])
        XCTAssertEqual(store.lastUpdated, liveTimestamp)
        XCTAssertEqual(store.huntPhase, .offline)
        XCTAssertFalse(store.isLoading)
        let saved = try context.fetch(FetchDescriptor<SavedOpportunityRecord>())
        XCTAssertEqual(saved.first?.opportunity?.status, "active")
    }

    @MainActor
    func testRapidSequentialRefreshReFiltersCurrentResultsWithoutASecondNetworkCall() async throws {
        let feedURL = URL(string: "https://gta-free-stem.vercel.app/opportunities.json")!
        let session = makeURLSessionForStub()
        let client = APIClient(feedURL: feedURL, session: session)
        let store = OpportunityStore(api: client)

        URLProtocolStub.register(
            responseFor: feedURL,
            statusCode: 200,
            body: makeOpportunitiesJSON([
                opportunity(id: "first", title: "First Result", organization: "STEM Club", category: "Coding & Robotics", city: "Toronto"),
                opportunity(id: "second", title: "Second Result", organization: "STEM Club", category: "Coding & Robotics", city: "Toronto")
            ]).data(using: .utf8)!
        )
        await store.refresh(cache: nil)

        store.query = "Second"
        await store.refresh(cache: nil)

        XCTAssertEqual(URLProtocolStub.requestCount, 1)
        XCTAssertEqual(store.opportunities.map(\.id), ["second"])
        XCTAssertEqual(store.huntPhase, .fresh)
        XCTAssertFalse(store.isLoading)
    }

    @MainActor
    func testNewMatchesUseKnownIDsToAvoidDuplicateCountsAcrossRefreshes() async throws {
        let defaults = UserDefaults.standard
        let previousKnownIDs = defaults.stringArray(forKey: "knownOpportunityIDs")
        let previousNotification = defaults.object(forKey: "lastNewOpportunityNotificationAt")
        defaults.removeObject(forKey: "knownOpportunityIDs")
        defaults.removeObject(forKey: "lastNewOpportunityNotificationAt")
        defer {
            if let previousKnownIDs {
                defaults.set(previousKnownIDs, forKey: "knownOpportunityIDs")
            } else {
                defaults.removeObject(forKey: "knownOpportunityIDs")
            }
            if let previousNotification {
                defaults.set(previousNotification, forKey: "lastNewOpportunityNotificationAt")
            } else {
                defaults.removeObject(forKey: "lastNewOpportunityNotificationAt")
            }
        }

        let feedURL = URL(string: "https://gta-free-stem.vercel.app/opportunities.json")!
        let session = makeURLSessionForStub()
        let client = APIClient(feedURL: feedURL, session: session)
        let payload = makeOpportunitiesJSON([
            opportunity(id: "known-once", title: "Known Once", organization: "STEM Club", category: "Coding & Robotics", city: "Toronto")
        ]).data(using: .utf8)!

        URLProtocolStub.register(responseFor: feedURL, statusCode: 200, body: payload)
        let firstStore = OpportunityStore(api: client)
        await firstStore.refresh(cache: nil)
        XCTAssertEqual(firstStore.newMatchesCount, 1)

        URLProtocolStub.register(responseFor: feedURL, statusCode: 200, body: payload)
        let secondStore = OpportunityStore(api: client)
        await secondStore.refresh(cache: nil)
        XCTAssertEqual(secondStore.newMatchesCount, 0)
    }

    @MainActor
    func testFilteredRefreshRetainsFullFeedIDsSoChangingHuntDoesNotCreateFalseNewMatches() async throws {
        let suiteName = "GTAFreeSTEMTests.FilteredKnownIDs.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let feedURL = URL(string: "https://gta-free-stem.vercel.app/opportunities.json")!
        let session = makeURLSessionForStub()
        let client = APIClient(feedURL: feedURL, session: session)
        let payload = makeOpportunitiesJSON([
            opportunity(id: "alpha", title: "Alpha Lab", organization: "STEM Club", category: "Coding & Robotics", city: "Toronto"),
            opportunity(id: "beta", title: "Beta Lab", organization: "STEM Club", category: "Coding & Robotics", city: "Toronto")
        ]).data(using: .utf8)!
        URLProtocolStub.register(responseFor: feedURL, statusCode: 200, body: payload)

        let alphaStore = OpportunityStore(api: client, defaults: defaults)
        alphaStore.query = "Alpha"
        await alphaStore.refresh(cache: nil)

        XCTAssertEqual(alphaStore.opportunities.map(\.id), ["alpha"])
        XCTAssertEqual(alphaStore.newMatchesCount, 1)
        XCTAssertEqual(Set(defaults.stringArray(forKey: "knownOpportunityIDs") ?? []), ["alpha", "beta"])

        let betaStore = OpportunityStore(api: client, defaults: defaults)
        betaStore.query = "Beta"
        await betaStore.refresh(cache: nil)

        XCTAssertEqual(betaStore.opportunities.map(\.id), ["beta"])
        XCTAssertEqual(betaStore.newMatchesCount, 0)
    }

    @MainActor
    func testInitialSnapshotSeedsKnownIDsBeforeBackgroundRefresh() async throws {
        let now = try bundledSnapshotTestNow()
        let suiteName = "GTAFreeSTEMTests.InitialKnownIDBaseline.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let bundledFeed = try LocalOpportunitySnapshot.loadFull()
        let retainedOpportunity = try XCTUnwrap(bundledFeed.data.first)
        let feedURL = URL(string: "https://gta-free-stem.vercel.app/opportunities.json")!
        let session = makeURLSessionForStub()
        let delivery = NewMatchNotificationDeliveryStub(outcomes: [true])
        let store = OpportunityStore(
            api: APIClient(feedURL: feedURL, session: session, now: { now }),
            defaults: defaults,
            notificationDelivery: delivery,
            now: { now }
        )
        URLProtocolStub.register(
            responseFor: feedURL,
            statusCode: 200,
            body: Data(makeOpportunitiesJSON([retainedOpportunity], lastUpdated: now).utf8)
        )

        let prepared = await store.prepareInitialSnapshot(cache: nil)

        XCTAssertTrue(prepared)
        XCTAssertTrue(defaults.stringArray(forKey: "knownOpportunityIDs")?.contains(retainedOpportunity.id) == true)

        await store.refresh(cache: nil, notifyOnNewMatches: true)

        let deliveryCount = await delivery.deliveryCount()
        XCTAssertEqual(store.newMatchesCount, 0)
        XCTAssertEqual(deliveryCount, 0)
        XCTAssertNil(defaults.object(forKey: "lastNewOpportunityNotificationAt"))
    }

    @MainActor
    func testBackgroundOnlyLaunchSeedsTrustedBaselineBeforeNotifying() async throws {
        let now = try bundledSnapshotTestNow()
        let suiteName = "GTAFreeSTEMTests.BackgroundOnlyKnownIDBaseline.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let bundledFeed = try LocalOpportunitySnapshot.loadFull()
        let retainedOpportunity = try XCTUnwrap(bundledFeed.data.first)
        let feedURL = URL(string: "https://gta-free-stem.vercel.app/opportunities.json")!
        let session = makeURLSessionForStub()
        let delivery = NewMatchNotificationDeliveryStub(outcomes: [true])
        let store = OpportunityStore(
            api: APIClient(feedURL: feedURL, session: session, now: { now }),
            defaults: defaults,
            notificationDelivery: delivery,
            now: { now }
        )
        URLProtocolStub.register(
            responseFor: feedURL,
            statusCode: 200,
            body: Data(makeOpportunitiesJSON([retainedOpportunity], lastUpdated: now).utf8)
        )

        // Model the system launching only the BGAppRefresh task: no WindowGroup
        // task or prepareInitialSnapshot call runs before the live request.
        await store.refresh(cache: nil, notifyOnNewMatches: true)

        let deliveryCount = await delivery.deliveryCount()
        XCTAssertEqual(store.newMatchesCount, 0)
        XCTAssertEqual(deliveryCount, 0)
        XCTAssertNil(defaults.object(forKey: "lastNewOpportunityNotificationAt"))
        XCTAssertTrue(defaults.stringArray(forKey: "knownOpportunityIDs")?.contains(retainedOpportunity.id) == true)
    }

    @MainActor
    func testBackgroundOnlyLaunchDoesNotNotifyWithoutSavedFilterOptIn() async throws {
        let now = try bundledSnapshotTestNow()
        let suiteName = "GTAFreeSTEMTests.BackgroundOnlyNewMatch.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let bundledFeed = try LocalOpportunitySnapshot.loadFull()
        let retainedOpportunity = try XCTUnwrap(bundledFeed.data.first)
        let newOpportunity = opportunity(
            id: "newer-than-bundled-baseline",
            title: "New Public Lab",
            organization: "STEM Club",
            category: "Coding & Robotics",
            city: "Toronto"
        )
        let feedURL = URL(string: "https://gta-free-stem.vercel.app/opportunities.json")!
        let session = makeURLSessionForStub()
        let delivery = NewMatchNotificationDeliveryStub(outcomes: [true])
        let store = OpportunityStore(
            api: APIClient(feedURL: feedURL, session: session, now: { now }),
            defaults: defaults,
            notificationDelivery: delivery,
            now: { now }
        )
        URLProtocolStub.register(
            responseFor: feedURL,
            statusCode: 200,
            body: Data(makeOpportunitiesJSON([retainedOpportunity, newOpportunity], lastUpdated: now).utf8)
        )

        await store.refresh(cache: nil, notifyOnNewMatches: true)

        let deliveryCount = await delivery.deliveryCount()
        XCTAssertEqual(store.newMatchesCount, 1)
        XCTAssertEqual(deliveryCount, 0)
        XCTAssertNil(defaults.object(forKey: "lastNewOpportunityNotificationAt"))
    }

    @MainActor
    func testGeneralAndOverlappingSavedAlertsDeliverOneNamedDigestOutsideBrowse() async throws {
        let suite = "FullFeedEventAlerts.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let now = Date()
        let start = ISO8601DateFormatter().string(from: now.addingTimeInterval(86_400))
        let url = URL(string: "https://named.example/full-feed-alerts.json")!
        let session = makeURLSessionForStub()
        let delivery = NewMatchNotificationDeliveryStub(outcomes: [false, true, true])
        let scheduler = OpportunityNotificationSchedulerStub()
        func launch(at date: Date) -> OpportunityStore {
            let client = APIClient(feedURL: url, fallbackFeedURLs: [], session: session, now: { date })
            return OpportunityStore(api: client, defaults: defaults, notificationDelivery: delivery,
                                    notificationScheduler: scheduler, now: { date })
        }
        func event(_ id: String, _ title: String, age: Int) -> Opportunity {
            opportunity(id: id, title: title, organization: "Library", category: "STEM",
                        city: "Toronto", ageMin: age, ageMax: age, startDate: start)
        }
        func publish(_ rows: [Opportunity], secondsBeforeNow: Double) {
            let data = Data(makeOpportunitiesJSON(rows, lastUpdated: now.addingTimeInterval(-secondsBeforeNow)).utf8)
            URLProtocolStub.register(responseFor: url, statusCode: 200, body: data)
        }

        let store = launch(at: now)
        XCTAssertFalse(store.notificationPreferences.generalEnabled)
        let enabled = await store.setGeneralEventAlerts(enabled: true)
        XCTAssertTrue(enabled)
        let baseline = event("existing", "Existing event", age: 13)
        publish([baseline], secondsBeforeNow: 60)
        await store.refresh(notifyOnNewMatches: true, force: true)
        let initialAttempts = await delivery.deliveryCount()
        XCTAssertEqual(initialAttempts, 0)
        XCTAssertNil(store.latestNotificationDigest)

        store.filters.age = "13"
        let savedAge = await store.saveNamedSearch(name: "Family interests")
        XCTAssertTrue(savedAge)
        let ageID = try XCTUnwrap(store.activeSavedSearchID)
        let enabledAge = await store.setSavedFilterAlerts(ageID, enabled: true)
        XCTAssertTrue(enabledAge)
        store.filters.age = ""
        store.query = "Circuit"
        let savedQuery = await store.saveNamedSearch(name: "Circuit fans")
        XCTAssertTrue(savedQuery)
        let queryID = try XCTUnwrap(store.activeSavedSearchID)
        let enabledQuery = await store.setSavedFilterAlerts(queryID, enabled: true)
        XCTAssertTrue(enabledQuery)
        store.query = "no matching public event"

        let overlap = event("shared", "Circuit workshop", age: 13)
        let generalOnly = event("general", "Nature walk", age: 7)
        publish([baseline, overlap, generalOnly], secondsBeforeNow: 30)
        await store.refresh(notifyOnNewMatches: true, force: true)
        XCTAssertTrue(store.opportunities.isEmpty)
        let failedAttempts = await delivery.deliveryCount()
        XCTAssertEqual(failedAttempts, 1)
        XCTAssertNil(store.latestNotificationDigest)
        XCTAssertNil(defaults.object(forKey: "lastNewOpportunityNotificationAt"))

        // Retry the exact publication after a restart. Both filters and general alerts
        // match “shared”, which must appear once, with both private labels in the app.
        let retry = launch(at: now)
        retry.query = store.query
        await retry.refresh(notifyOnNewMatches: true, force: true)
        let acceptedAttempts = await delivery.deliveryCount()
        XCTAssertEqual(acceptedAttempts, 2)
        let requestIDs = await delivery.identifiers()
        XCTAssertEqual(requestIDs.count, 2)
        XCTAssertEqual(Set(requestIDs).count, 1, "Retry the same system notification after relaunch")
        let bodies = await delivery.bodies()
        let body = try XCTUnwrap(bodies.last)
        XCTAssertTrue(body.contains(overlap.title) && body.contains(generalOnly.title))
        XCTAssertFalse(body.contains("Family interests") || body.contains("Circuit fans"))
        let digest = try XCTUnwrap(retry.latestNotificationDigest)
        XCTAssertEqual(digest.totalCount, 2)
        XCTAssertEqual(digest.entries.count, 2)
        let shared = try XCTUnwrap(digest.entries.first { $0.id == overlap.id })
        XCTAssertEqual(shared.title, overlap.title)
        XCTAssertTrue(shared.isGeneral)
        XCTAssertEqual(Set(shared.filterNames), ["Family interests", "Circuit fans"])
        let general = try XCTUnwrap(digest.entries.first { $0.id == generalOnly.id })
        XCTAssertEqual(general.title, generalOnly.title)
        XCTAssertTrue(general.isGeneral)
        XCTAssertTrue(general.filterNames.isEmpty)
        XCTAssertEqual(retry.notificationOpportunity(id: overlap.id)?.title, overlap.title)
        XCTAssertNil(retry.notificationOpportunity(id: "missing"))

        // Advance past the ordinary throttle so repeat suppression proves persistence.
        let restored = launch(at: now.addingTimeInterval(7_200))
        XCTAssertTrue(restored.notificationPreferences.generalEnabled)
        XCTAssertEqual(restored.latestNotificationDigest?.totalCount, 2)
        await restored.refresh(notifyOnNewMatches: true, force: true)
        let totalAttempts = await delivery.deliveryCount()
        XCTAssertEqual(totalAttempts, 2)
    }

    @MainActor
    func testFullGeneralDigestIncludesLateSavedMatchAndDefersRemainingEvents() async throws {
        let suite = "EventAlertBatchLimit.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let now = Date()
        let start = ISO8601DateFormatter().string(from: now.addingTimeInterval(86_400))
        let url = URL(string: "https://named.example/many-events.json")!
        let session = makeURLSessionForStub()
        let delivery = NewMatchNotificationDeliveryStub(outcomes: [true, true])
        func launch(at date: Date) -> OpportunityStore {
            let client = APIClient(feedURL: url, fallbackFeedURLs: [], session: session, now: { date })
            return OpportunityStore(api: client, defaults: defaults, notificationDelivery: delivery,
                                    notificationScheduler: OpportunityNotificationSchedulerStub(), now: { date })
        }
        func event(_ id: String, _ title: String) -> Opportunity {
            opportunity(id: id, title: title, organization: "Library", category: "STEM",
                        city: "Toronto", startDate: start)
        }
        let store = launch(at: now)
        let enabled = await store.setGeneralEventAlerts(enabled: true)
        XCTAssertTrue(enabled)
        let baseline = event("existing", "Existing workshop")
        URLProtocolStub.register(responseFor: url, statusCode: 200,
            body: Data(makeOpportunitiesJSON([baseline], lastUpdated: now.addingTimeInterval(-60)).utf8))
        await store.refresh(notifyOnNewMatches: true, force: true)
        store.query = "Printmaking"
        let saved = await store.saveNamedSearch(name: "Printmaking group")
        XCTAssertTrue(saved)
        let savedID = try XCTUnwrap(store.activeSavedSearchID)
        let subscribed = await store.setSavedFilterAlerts(savedID, enabled: true)
        XCTAssertTrue(subscribed)
        let general = (0..<36).map { event("general-\($0)", "Library talk \($0)") }
        let named = event("saved-last", "Printmaking lab")
        let added = general + [named]
        URLProtocolStub.register(responseFor: url, statusCode: 200,
            body: Data(makeOpportunitiesJSON([baseline] + added, lastUpdated: now.addingTimeInterval(-30)).utf8))

        await store.refresh(notifyOnNewMatches: true, force: true)
        let first = try XCTUnwrap(store.latestNotificationDigest)
        XCTAssertEqual(first.totalCount, 32)
        XCTAssertEqual(first.entries.first { $0.id == named.id }?.filterNames, ["Printmaking group"])
        let firstIDs = Set(first.entries.map(\.id))
        let later = launch(at: now.addingTimeInterval(7_200))
        await later.refresh(notifyOnNewMatches: true, force: true)
        let second = try XCTUnwrap(later.latestNotificationDigest)
        let secondIDs = Set(second.entries.map(\.id))
        XCTAssertEqual(second.totalCount, 5)
        XCTAssertTrue(firstIDs.isDisjoint(with: secondIDs))
        XCTAssertEqual(firstIDs.union(secondIDs), Set(added.map(\.id)))
        let attempts = await delivery.deliveryCount()
        XCTAssertEqual(attempts, 2)
    }

    @MainActor
    func testDeniedGeneralAlertsAndPartialOrOfflineRefreshPreserveDeliveryState() async throws {
        let suite = "EventAlertFailureStates.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let now = Date()
        let url = URL(string: "https://named.example/partial-events.json")!
        let client = APIClient(feedURL: url, fallbackFeedURLs: [], session: makeURLSessionForStub(), now: { now })
        let delivery = NewMatchNotificationDeliveryStub(outcomes: [true])
        let scheduler = OpportunityNotificationSchedulerStub(permission: false)
        func launch() -> OpportunityStore {
            OpportunityStore(api: client, defaults: defaults, notificationDelivery: delivery,
                             notificationScheduler: scheduler, now: { now })
        }
        let store = launch()
        let denied = await store.setGeneralEventAlerts(enabled: true)
        XCTAssertFalse(denied)
        XCTAssertFalse(store.notificationPreferences.generalEnabled)
        XCTAssertFalse(launch().notificationPreferences.generalEnabled)
        await scheduler.configure(permission: true, scheduleAccepted: true)
        let enabled = await store.setGeneralEventAlerts(enabled: true)
        XCTAssertTrue(enabled)
        let start = ISO8601DateFormatter().string(from: now.addingTimeInterval(86_400))
        let old = opportunity(id: "old", title: "Existing workshop", organization: "Library", category: "STEM",
                              city: "Toronto", startDate: start)
        let added = opportunity(id: "added", title: "Added workshop", organization: "Library", category: "STEM",
                                city: "Toronto", startDate: start)
        URLProtocolStub.register(responseFor: url, statusCode: 200,
            body: Data(makeOpportunitiesJSON([old], lastUpdated: now.addingTimeInterval(-60)).utf8))
        await store.refresh(notifyOnNewMatches: true, force: true)
        let baselinePreferences = store.notificationPreferences
        let complete = Data(makeOpportunitiesJSON([old, added], lastUpdated: now.addingTimeInterval(-30)).utf8)
        var partial = try XCTUnwrap(JSONSerialization.jsonObject(with: complete) as? [String: Any])
        partial["count"] = 3 // Only two of three publisher-declared records were received.
        URLProtocolStub.register(responseFor: url, statusCode: 200, body: try JSONSerialization.data(withJSONObject: partial))
        await store.refresh(notifyOnNewMatches: true, force: true)
        XCTAssertEqual(store.notificationPreferences, baselinePreferences)
        XCTAssertNil(store.latestNotificationDigest)
        URLProtocolStub.register(responseFor: url, errorCode: .notConnectedToInternet)
        await store.refresh(notifyOnNewMatches: true, force: true)
        let silentAttempts = await delivery.deliveryCount()
        XCTAssertEqual(silentAttempts, 0)
        XCTAssertEqual(store.notificationPreferences, baselinePreferences)
        XCTAssertNil(defaults.object(forKey: "lastNewOpportunityNotificationAt"))

        let restored = launch()
        XCTAssertEqual(restored.notificationPreferences, baselinePreferences)
        XCTAssertNil(restored.latestNotificationDigest)
        URLProtocolStub.register(responseFor: url, statusCode: 200, body: complete)
        await restored.refresh(notifyOnNewMatches: true, force: true)
        let acceptedAttempts = await delivery.deliveryCount()
        XCTAssertEqual(acceptedAttempts, 1)
        XCTAssertEqual(restored.latestNotificationDigest?.entries.map(\.id), [added.id])
    }

    @MainActor
    func testSavedFilterAlertsMatchIndependentlyRetryAndDeduplicateAcrossRelaunch() async throws {
        let suite = "SavedFilterAlerts.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let now = Date()
        let url = URL(string: "https://named.example/alerts.json")!
        let client = APIClient(feedURL: url, session: makeURLSessionForStub(), now: { now })
        let delivery = NewMatchNotificationDeliveryStub(outcomes: [false, true, true])
        let scheduler = OpportunityNotificationSchedulerStub()
        let store = OpportunityStore(api: client, defaults: defaults, notificationDelivery: delivery,
                                     notificationScheduler: scheduler, now: { now })
        func row(_ id: String, age: Int) -> Opportunity {
            opportunity(id: id, title: "Robotics", organization: "Library", category: "Coding & Robotics", city: "Toronto", ageMin: age, ageMax: age)
        }
        func register(_ rows: [Opportunity], _ revision: Int) {
            URLProtocolStub.register(responseFor: url, statusCode: 200,
                body: Data(makeOpportunitiesJSON(rows, lastUpdated: now.addingTimeInterval(Double(revision) - 60)).utf8))
        }
        register([row("A", age: 4), row("B", age: 10)], 0)
        await store.refresh()
        store.filters.age = "4"
        let firstSaved = await store.saveNamedSearch(name: "Private family filter")
        XCTAssertTrue(firstSaved)
        let first = try XCTUnwrap(store.activeSavedSearchID)
        let optedIn = await store.setSavedFilterAlerts(first, enabled: true)
        XCTAssertTrue(optedIn)
        store.filters.age = "10"
        let secondSaved = await store.saveNamedSearch(name: "Other child")
        XCTAssertTrue(secondSaved)
        let second = try XCTUnwrap(store.activeSavedSearchID)
        XCTAssertFalse(store.savedFilterAlertsEnabled(second))
        // A different current hunt must not change the saved age-4 criteria.
        register([row("A", age: 4), row("B", age: 10), row("C", age: 4), row("D", age: 10)], 1)
        await store.refresh(notifyOnNewMatches: true, force: true)
        let failedCount = await delivery.deliveryCount()
        XCTAssertEqual(failedCount, 1)
        XCTAssertNil(defaults.object(forKey: "lastNewOpportunityNotificationAt"))
        XCTAssertFalse(store.notificationPreferences.filters[first.uuidString]!.acknowledgedIDs.contains("C"))
        // The exact unchanged feed retries a failed delivery, rather than losing C.
        await store.refresh(notifyOnNewMatches: true, force: true)
        let acceptedCount = await delivery.deliveryCount()
        XCTAssertEqual(acceptedCount, 2)
        XCTAssertNotNil(defaults.object(forKey: "lastNewOpportunityNotificationAt"))
        XCTAssertTrue(store.notificationPreferences.filters[first.uuidString]!.acknowledgedIDs.contains("C"))
        let bodies = await delivery.bodies()
        XCTAssertTrue(bodies.allSatisfy { body in
            body.contains("1") && ["Private", "Other child", "Robotics", "Toronto"].allSatisfy { !body.contains($0) }
        })
        let restored = OpportunityStore(api: client, defaults: defaults, notificationDelivery: delivery,
                                        notificationScheduler: scheduler, now: { now })
        XCTAssertTrue(restored.savedFilterAlertsEnabled(first))
        XCTAssertFalse(restored.savedFilterAlertsEnabled(second))
        await restored.refresh(notifyOnNewMatches: true, force: true)
        let finalCount = await delivery.deliveryCount()
        XCTAssertEqual(finalCount, 2)
        let disabled = await restored.setSavedFilterAlerts(first, enabled: false)
        XCTAssertTrue(disabled)
        XCTAssertFalse(restored.savedFilterAlertsEnabled(first))
        let deleted = await restored.deleteNamedSearch(second)
        XCTAssertTrue(deleted)
    }

    func testDailyCalendarRequestUsesOneReplaceableLocalTimeSchedule() throws {
        let request = try XCTUnwrap(SystemOpportunityNotificationScheduler.dailyRequest(
            hour: 8, minute: 30, title: "GTA FREE STEM", body: "Explore free activities."))
        let trigger = try XCTUnwrap(request.trigger as? UNCalendarNotificationTrigger)
        XCTAssertEqual(request.identifier, SystemOpportunityNotificationScheduler.dailyIdentifier)
        XCTAssertTrue(trigger.repeats)
        XCTAssertEqual(trigger.dateComponents.hour, 8)
        XCTAssertEqual(trigger.dateComponents.minute, 30)
        XCTAssertNil(trigger.dateComponents.timeZone, "Follow the phone's local timezone")
        XCTAssertNil(trigger.dateComponents.day)
        XCTAssertNil(trigger.dateComponents.year)
        XCTAssertEqual(request.content.body, "Explore free activities.")
        XCTAssertNil(SystemOpportunityNotificationScheduler.dailyRequest(hour: -1, minute: 30, title: "", body: ""))
        XCTAssertNil(SystemOpportunityNotificationScheduler.dailyRequest(hour: 9, minute: 60, title: "", body: ""))
    }

    @MainActor
    func testSavedFilterAlertsWaitForQuietHealthyBaselineAndDoNotNotifyOnFetchFailure() async throws {
        let suite = "QuietFilterBaseline.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let now = Date()
        let url = URL(string: "https://named.example/quiet-alerts.json")!
        let client = APIClient(feedURL: url, session: makeURLSessionForStub(), now: { now })
        let delivery = NewMatchNotificationDeliveryStub(outcomes: [true])
        let store = OpportunityStore(api: client, defaults: defaults, notificationDelivery: delivery,
            notificationScheduler: OpportunityNotificationSchedulerStub(), now: { now })
        let saved = await store.saveNamedSearch(name: "Before first download")
        XCTAssertTrue(saved)
        let id = try XCTUnwrap(store.activeSavedSearchID)
        let enabled = await store.setSavedFilterAlerts(id, enabled: true)
        XCTAssertTrue(enabled)
        XCTAssertFalse(store.notificationPreferences.filters[id.uuidString]!.hasBaseline)
        let a = opportunity(id: "A", title: "Robotics", organization: "Library", category: "Coding & Robotics", city: "Toronto")
        let b = opportunity(id: "B", title: "Robotics", organization: "Library", category: "Coding & Robotics", city: "Toronto")
        URLProtocolStub.register(responseFor: url, statusCode: 200,
            body: Data(makeOpportunitiesJSON([a], lastUpdated: now.addingTimeInterval(-60)).utf8))
        await store.refresh(notifyOnNewMatches: true, force: true)
        let baselineCount = await delivery.deliveryCount()
        XCTAssertEqual(baselineCount, 0)
        XCTAssertTrue(store.notificationPreferences.filters[id.uuidString]!.hasBaseline)
        URLProtocolStub.register(responseFor: url, errorCode: .notConnectedToInternet)
        await store.refresh(notifyOnNewMatches: true, force: true)
        let failedCount = await delivery.deliveryCount()
        XCTAssertEqual(failedCount, 0)
        URLProtocolStub.register(responseFor: url, statusCode: 200,
            body: Data(makeOpportunitiesJSON([a, b], lastUpdated: now.addingTimeInterval(-59)).utf8))
        await store.refresh(notifyOnNewMatches: true, force: true)
        let newCount = await delivery.deliveryCount()
        XCTAssertEqual(newCount, 1)
    }

    @MainActor
    func testDailyReminderIsOptInAndOnlyPersistsAcceptedSchedules() async throws {
        let suite = "DailyReminder.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let scheduler = OpportunityNotificationSchedulerStub(permission: false)
        let store = OpportunityStore(api: APIClient(), defaults: defaults, notificationScheduler: scheduler)
        XCTAssertFalse(store.notificationPreferences.dailyEnabled)
        let invalid = await store.setDailyReminder(enabled: true, hour: 24, minute: 0)
        XCTAssertFalse(invalid)
        let denied = await store.setDailyReminder(enabled: true, hour: 8, minute: 30)
        XCTAssertFalse(denied)
        XCTAssertFalse(store.notificationPreferences.dailyEnabled)
        await scheduler.configure(permission: true, scheduleAccepted: false)
        let rejected = await store.setDailyReminder(enabled: true, hour: 8, minute: 30)
        XCTAssertFalse(rejected)
        XCTAssertFalse(store.notificationPreferences.dailyEnabled)
        await scheduler.configure(permission: true, scheduleAccepted: true)
        let enabled = await store.setDailyReminder(enabled: true, hour: 8, minute: 30)
        XCTAssertTrue(enabled)
        let restored = OpportunityStore(api: APIClient(), defaults: defaults, notificationScheduler: scheduler)
        XCTAssertTrue(restored.notificationPreferences.dailyEnabled)
        XCTAssertEqual(restored.notificationPreferences.hour, 8)
        XCTAssertEqual(restored.notificationPreferences.minute, 30)
        let disabled = await restored.setDailyReminder(enabled: false, hour: 8, minute: 30)
        XCTAssertTrue(disabled)
        XCTAssertFalse(restored.notificationPreferences.dailyEnabled)
        let cancellations = await scheduler.cancellations()
        XCTAssertEqual(cancellations, 1)
    }

    @MainActor
    func testUnreadExistingFiltersDoNotBecomeAnInitialNotificationAndCorruptPreferencesSurvive() async throws {
        let suite = "NotificationMigration.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let existing = NamedSavedSearch(id: UUID(), name: "Existing saved filter",
            criteria: NamedSearchCriteria(query: "", mode: .all, filters: OpportunityFilters()),
            knownIDs: ["old"], unreadIDs: ["old"], hasBaseline: true)
        let archive = try JSONEncoder().encode(NamedSearchArchive(searches: [existing]))
        defaults.set(archive, forKey: OpportunityStore.namedSearchesKey)
        let scheduler = OpportunityNotificationSchedulerStub()
        let store = OpportunityStore(api: APIClient(), defaults: defaults, notificationScheduler: scheduler)
        XCTAssertEqual(store.savedSearches, [existing])
        XCTAssertFalse(store.savedFilterAlertsEnabled(existing.id))
        let enabled = await store.setSavedFilterAlerts(existing.id, enabled: true)
        XCTAssertTrue(enabled)
        XCTAssertEqual(store.notificationPreferences.filters[existing.id.uuidString]?.acknowledgedIDs, ["old"])
        XCTAssertEqual(defaults.data(forKey: OpportunityStore.namedSearchesKey), archive)
        let corrupt = Data("unknown-future-or-corrupt-preferences".utf8)
        defaults.set(corrupt, forKey: OpportunityStore.notificationPreferencesKey)
        let blocked = OpportunityStore(api: APIClient(), defaults: defaults, notificationScheduler: scheduler)
        let changed = await blocked.setDailyReminder(enabled: true, hour: 9, minute: 0)
        XCTAssertFalse(changed)
        XCTAssertEqual(defaults.data(forKey: OpportunityStore.notificationPreferencesKey), corrupt)
        XCTAssertEqual(blocked.savedSearches, [existing])
    }

    func testKnownIDRetentionKeepsCurrentFeedStableBeyondHistoryCap() {
        let historical = (0..<2_600).map { "historical-\($0)" }
        let current = ["current-a", "current-b"]

        let first = KnownOpportunityHistory.merging(
            currentIDs: current,
            previousIDs: historical + current
        )
        XCTAssertEqual(first.newCount, 0)
        XCTAssertEqual(first.retainedIDs.count, KnownOpportunityHistory.maximumCount)
        XCTAssertTrue(Set(current).isSubset(of: Set(first.retainedIDs)))

        let relaunched = KnownOpportunityHistory.merging(
            currentIDs: Array(current.reversed()),
            previousIDs: Array(first.retainedIDs.reversed())
        )
        XCTAssertEqual(relaunched.newCount, 0)
        XCTAssertTrue(Set(current).isSubset(of: Set(relaunched.retainedIDs)))
    }

    @MainActor
    func testNewerBundledFeedReplacesOlderPersistedCacheAfterAppUpdate() async throws {
        let now = try bundledSnapshotTestNow()
        let context = try makeInMemoryContext()
        let oldCache = OpportunityListResponse(
            data: [
                opportunity(
                    id: "old-cache-only",
                    title: "Old Cache",
                    organization: "Old Source",
                    category: "Coding & Robotics",
                    city: "Toronto"
                )
            ],
            meta: OpportunityListResponse.Metadata(activeCount: 1, lastUpdated: "2025-01-01")
        )
        context.insert(
            OpportunityCacheRecord(
                cacheKey: "latest-opportunities",
                payload: try JSONEncoder().encode(oldCache)
            )
        )
        try context.save()

        let store = OpportunityStore(api: APIClient(now: { now }), now: { now })
        let prepared = await store.prepareInitialSnapshot(cache: context)

        XCTAssertTrue(prepared)
        XCTAssertFalse(store.opportunities.isEmpty)
        XCTAssertFalse(store.opportunities.contains { $0.id == "old-cache-only" })
        XCTAssertEqual(store.dataSourceLabel, .previewDatabase)
    }

    @MainActor
    func testNewerPersistedCacheRemainsPreferredToBundledFeed() async throws {
        let context = try makeInMemoryContext()
        let bundled = try LocalOpportunitySnapshot.loadFull()
        let bundledDate = try XCTUnwrap(FeedFreshness.date(from: bundled.meta?.lastUpdated))
        let newerDate = ISO8601DateFormatter().string(from: bundledDate.addingTimeInterval(86_400))
        let newerCache = OpportunityListResponse(
            data: [
                opportunity(
                    id: "newer-cache",
                    title: "Newer Cache",
                    organization: "Fresh Source",
                    category: "Science & Engineering",
                    city: "Toronto"
                )
            ],
            meta: OpportunityListResponse.Metadata(activeCount: 1, lastUpdated: newerDate)
        )
        context.insert(
            OpportunityCacheRecord(
                cacheKey: "latest-opportunities",
                payload: try JSONEncoder().encode(newerCache)
            )
        )
        try context.save()

        let store = OpportunityStore(api: APIClient())
        let prepared = await store.prepareInitialSnapshot(cache: context)

        XCTAssertTrue(prepared)
        XCTAssertEqual(store.opportunities.map(\.id), ["newer-cache"])
        XCTAssertEqual(store.dataSourceLabel, .savedAppCache)
    }

    func testSameDayPublicationOrderRejectsLaggingMirrorAndAcceptsCorrection() throws {
        func revised(_ id: String, _ revision: String) throws -> OpportunityListResponse {
            let row = opportunity(id: id, title: id, organization: "Markham Public Library", category: "STEM", city: "Markham")
            let data = Data(makeOpportunitiesJSON([row], lastUpdated: FeedFreshness.date(from: "2026-08-20")!).utf8)
            var json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            json["publicationRevision"] = revision
            return try JSONDecoder().decode(OpportunityListResponse.self, from: JSONSerialization.data(withJSONObject: json))
        }
        let old = try revised("old-mirror", "2026-08-20T16:26:56.721Z")
        let current = try revised("current-program", "2026-08-20T20:55:11.491Z")
        XCTAssertTrue(OpportunityFeedSelection.isOlder(old, than: current))
        XCTAssertFalse(OpportunityFeedSelection.isOlder(current, than: old))
        XCTAssertTrue(OpportunityFeedSelection.shouldPrefer(current, over: old))
        XCTAssertFalse(OpportunityFeedSelection.shouldPrefer(old, over: current))
    }

    @MainActor
    func testIdenticalPublicationRefreshRecordsOnlineSuccessWithoutRewritingFeed() async throws {
        let context = try makeInMemoryContext()
        let clock = try bundledSnapshotTestNow()
        let url = URL(string: "https://primary.example/identical.json")!
        let bundleURL = try XCTUnwrap(AppResources.url(forResource: "opportunities", withExtension: "json"))
        URLProtocolStub.register(responseFor: url, statusCode: 200, body: try Data(contentsOf: bundleURL))
        let store = OpportunityStore(api: APIClient(feedURL: url, session: makeURLSessionForStub(), now: { clock }), now: { clock })
        _ = await store.prepareInitialSnapshot(cache: context)
        let accepted = store.opportunities
        XCTAssertNil(store.lastSuccessfulHuntAt)
        await store.refresh(cache: context, force: true)
        XCTAssertEqual(store.opportunities, accepted)
        XCTAssertEqual(store.lastSuccessfulHuntAt, clock)
        XCTAssertEqual(store.dataSourceLabel, .publicLiveFeed)
        XCTAssertEqual(store.huntPhase, .fresh)
        XCTAssertNil(store.errorMessage)
        XCTAssertTrue(try context.fetch(FetchDescriptor<OpportunityCacheRecord>()).isEmpty)
    }

    @MainActor
    func testConflictingEqualPublicationNeverClaimsIdenticalOnlineSuccess() async throws {
        let context = try makeInMemoryContext()
        let clock = try bundledSnapshotTestNow()
        let url = URL(string: "https://primary.example/conflicting.json")!
        let bundleURL = try XCTUnwrap(AppResources.url(forResource: "opportunities", withExtension: "json"))
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: bundleURL)) as? [String: Any])
        var rows = try XCTUnwrap(json["opportunities"] as? [[String: Any]])
        let libraryIndex = try XCTUnwrap(rows.firstIndex { $0["organization"] as? String == "Toronto Public Library" })
        rows[libraryIndex]["title"] = "Conflicting equal revision body"
        json["opportunities"] = rows
        let conflictingBody = try JSONSerialization.data(withJSONObject: json)
        let conflictingFeed = try JSONDecoder().decode(OpportunityListResponse.self, from: conflictingBody)
        XCTAssertTrue(conflictingFeed.hasReleaseReadyContentRights(now: clock), "The conflict must reach revision comparison, not fail rights validation")
        URLProtocolStub.register(responseFor: url, statusCode: 200, body: conflictingBody)
        let store = OpportunityStore(api: APIClient(feedURL: url, session: makeURLSessionForStub(), now: { clock }), now: { clock })
        _ = await store.prepareInitialSnapshot(cache: context)
        let accepted = store.opportunities
        await store.refresh(cache: context, force: true)
        XCTAssertEqual(store.opportunities, accepted)
        XCTAssertNil(store.lastSuccessfulHuntAt)
        XCTAssertEqual(store.dataSourceLabel, .previewDatabase)
        XCTAssertEqual(store.huntPhase, .cached)
        XCTAssertTrue(try context.fetch(FetchDescriptor<OpportunityCacheRecord>()).isEmpty)
    }

    @MainActor
    func testFuturePublicationInPersistedCacheCannotPinTheStore() async throws {
        let context = try makeInMemoryContext()
        let clock = try bundledSnapshotTestNow()
        let row = opportunity(id: "poisoned-future", title: "Future cache", organization: "Markham Public Library", category: "STEM", city: "Markham")
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(makeOpportunitiesJSON([row], lastUpdated: clock).utf8)) as? [String: Any])
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        json["publicationRevision"] = formatter.string(from: clock.addingTimeInterval(86400))
        context.insert(OpportunityCacheRecord(cacheKey: "latest-opportunities", payload: try JSONSerialization.data(withJSONObject: json)))
        try context.save()
        let store = OpportunityStore(api: APIClient(), now: { clock })
        let prepared = await store.prepareInitialSnapshot(cache: context)
        XCTAssertTrue(prepared)
        XCTAssertFalse(store.opportunities.contains { $0.id == "poisoned-future" })
        XCTAssertFalse(store.opportunities.isEmpty)
        XCTAssertEqual(store.dataSourceLabel, .previewDatabase)
    }

    @MainActor
    func testOlderLiveFeedCannotReplaceNewerRetainedFeedOrRemoveSavedEvents() async throws {
        let context = try makeInMemoryContext()
        let retainedSaved = opportunity(
            id: "retained-newer-saved",
            title: "Retained Newer Saved Event",
            organization: "Current Source",
            category: "Science & Engineering",
            city: "Toronto"
        )
        context.insert(try SavedOpportunityRecord(opportunity: retainedSaved))
        try context.save()

        let bundled = try LocalOpportunitySnapshot.loadFull()
        let bundledDate = try XCTUnwrap(FeedFreshness.date(from: bundled.meta?.lastUpdated))
        let now = try bundledSnapshotTestNow()
        let expectedBundledIDs = LocalOpportunitySnapshot.filter(
            bundled.data, query: "", mode: .all, filters: OpportunityFilters(), now: now
        ).map(\.id)
        XCTAssertFalse(expectedBundledIDs.isEmpty)
        let olderLive = opportunity(
            id: "older-live-only",
            title: "Older Live Event",
            organization: "Old Source",
            category: "Coding & Robotics",
            city: "Toronto"
        )
        let feedURL = URL(string: "https://gta-free-stem.vercel.app/opportunities.json")!
        URLProtocolStub.register(
            responseFor: feedURL,
            statusCode: 200,
            body: Data(
                makeOpportunitiesJSON(
                    [olderLive],
                    lastUpdated: bundledDate.addingTimeInterval(-86_400)
                ).utf8
            )
        )
        let store = OpportunityStore(
            api: APIClient(feedURL: feedURL, session: makeURLSessionForStub(), now: { now }),
            now: { now }
        )

        let prepared = await store.prepareInitialSnapshot(cache: context)
        XCTAssertTrue(prepared)
        await store.refresh(cache: context, force: true)

        XCTAssertEqual(store.opportunities.map(\.id), expectedBundledIDs,
                       "An older live feed must preserve every currently available result from the newer full feed")
        XCTAssertFalse(store.opportunities.contains { $0.id == "older-live-only" })
        XCTAssertEqual(store.dataSourceLabel, .previewDatabase)
        XCTAssertEqual(store.huntPhase, .cached)
        let saved = try context.fetch(FetchDescriptor<SavedOpportunityRecord>())
        XCTAssertEqual(saved.first { $0.opportunityID == retainedSaved.id }?.opportunity?.status, "active")
    }

    @MainActor
    func testCancelledRefreshDuringCachePreparationRetainsResultsAndSavedRecords() async throws {
        let now = Date()
        let context = try makeInMemoryContext()
        let suite = "CancelledCacheRefresh.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let url = URL(string: "https://named.example/cancel-cache.json")!
        let first = opportunity(id: "first", title: "First event", organization: "Library", category: "Coding & Robotics", city: "Toronto")
        let replacement = opportunity(id: "replacement", title: "Replacement", organization: "Library", category: "Coding & Robotics", city: "Toronto")
        context.insert(try SavedOpportunityRecord(opportunity: first))
        try context.save()
        URLProtocolStub.register(responseFor: url, statusCode: 200, body: Data(makeOpportunitiesJSON([first], lastUpdated: now.addingTimeInterval(-10)).utf8))
        let store = OpportunityStore(api: APIClient(feedURL: url, session: makeURLSessionForStub(), now: { now }), defaults: defaults, now: { now })
        await store.refresh(cache: context, force: true)
        let previousResults = store.opportunities.map(\.id)
        XCTAssertEqual(previousResults, [first.id], "The initial feed must be accepted before cancellation is tested")
        let previousPayload = try XCTUnwrap(context.fetch(FetchDescriptor<OpportunityCacheRecord>()).first?.payload)
        URLProtocolStub.register(responseFor: url, statusCode: 200, body: Data(makeOpportunitiesJSON([replacement], lastUpdated: now.addingTimeInterval(-5)).utf8))
        let gate = MapProjectionTestGate()
        store.cacheEncodingCommitGate = { await gate.hold() }
        let refresh = Task { @MainActor in await store.refresh(cache: context, force: true) }
        for _ in 0..<200 {
            if await gate.hasStarted() { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        guard await gate.hasStarted() else {
            refresh.cancel()
            await gate.release()
            await refresh.value
            XCTFail("Refresh did not reach the cache commit boundary")
            return
        }
        refresh.cancel()
        await gate.release()
        await refresh.value
        XCTAssertFalse(store.isLoading)
        XCTAssertEqual(store.huntPhase, .cached)
        XCTAssertEqual(store.opportunities.map(\.id), previousResults)
        await store.previewCurrentFilters()
        XCTAssertEqual(store.opportunities.map(\.id), previousResults, "A later filter preview must not reveal the cancelled feed")
        XCTAssertEqual(try context.fetch(FetchDescriptor<OpportunityCacheRecord>()).first?.payload, previousPayload)
        XCTAssertEqual(try context.fetch(FetchDescriptor<SavedOpportunityRecord>()).first?.opportunity?.status, "active")
    }

    @MainActor
    func testValidatedLiveRefreshUpdatesCancelsAndArchivesSavedEvents() async throws {
        let context = try makeInMemoryContext()
        let savedAt = Date(timeIntervalSince1970: 1_700_000_000)
        let savedRecords = [
            try SavedOpportunityRecord(
                opportunity: opportunity(
                    id: "saved-updated",
                    title: "Old Title",
                    organization: "Community Hub",
                    category: "Coding & Robotics",
                    city: "Toronto"
                ),
                savedAt: savedAt
            ),
            try SavedOpportunityRecord(
                opportunity: opportunity(
                    id: "saved-cancelled",
                    title: "Soon Cancelled",
                    organization: "Community Hub",
                    category: "Science & Engineering",
                    city: "Toronto"
                ),
                savedAt: savedAt
            ),
            try SavedOpportunityRecord(
                opportunity: opportunity(
                    id: "saved-removed",
                    title: "Removed Event",
                    organization: "Community Hub",
                    category: "Science & Engineering",
                    city: "Toronto"
                ),
                savedAt: savedAt
            )
        ]
        savedRecords.forEach(context.insert)
        try context.save()

        let updated = opportunity(
            id: "saved-updated",
            title: "Updated Title",
            organization: "Community Hub",
            category: "Coding & Robotics",
            city: "Mississauga",
            address: "100 Updated Street"
        )
        let cancelled = opportunity(
            id: "saved-cancelled",
            title: "Soon Cancelled",
            organization: "Community Hub",
            category: "Science & Engineering",
            city: "Toronto",
            status: "cancelled"
        )

        let feedURL = URL(string: "https://gta-free-stem.vercel.app/opportunities.json")!
        URLProtocolStub.register(
            responseFor: feedURL,
            statusCode: 200,
            body: Data(makeOpportunitiesJSON([updated, cancelled]).utf8)
        )
        let store = OpportunityStore(
            api: APIClient(feedURL: feedURL, session: makeURLSessionForStub())
        )
        await store.refresh(cache: context)

        let refreshed = try context.fetch(FetchDescriptor<SavedOpportunityRecord>())
        let byID = Dictionary(uniqueKeysWithValues: refreshed.map { ($0.opportunityID, $0) })
        XCTAssertEqual(byID["saved-updated"]?.opportunity?.title, "Updated Title")
        XCTAssertEqual(byID["saved-updated"]?.opportunity?.city, "Mississauga")
        XCTAssertEqual(byID["saved-updated"]?.opportunity?.address, "100 Updated Street")
        XCTAssertEqual(byID["saved-cancelled"]?.opportunity?.status, "cancelled")
        XCTAssertTrue(LocalOpportunitySnapshot.isArchived(try XCTUnwrap(byID["saved-cancelled"]?.opportunity)))
        XCTAssertEqual(byID["saved-removed"]?.opportunity?.status, "removed")
        XCTAssertTrue(LocalOpportunitySnapshot.isArchived(try XCTUnwrap(byID["saved-removed"]?.opportunity)))
        XCTAssertEqual(byID["saved-updated"]?.savedAt, savedAt)
        XCTAssertEqual(byID["saved-cancelled"]?.savedAt, savedAt)
        XCTAssertEqual(byID["saved-removed"]?.savedAt, savedAt)
    }

    @MainActor
    func testRefreshFallsBackToCachedResponse() async throws {
        let now = try bundledSnapshotTestNow()
        let feedURL = URL(string: "https://gta-free-stem.vercel.app/opportunities.json")!
        let session = makeURLSessionForStub()
        let client = APIClient(feedURL: feedURL, session: session, now: { now })
        let store = OpportunityStore(api: client, now: { now })
        let context = try makeInMemoryContext()

        let cached = OpportunityListResponse(
            data: [
                opportunity(
                    id: "cached",
                    title: "Cached Event",
                    organization: "Community Hub",
                    category: "Coding & Robotics",
                    city: "Toronto"
                )
            ],
            meta: OpportunityListResponse.Metadata(
                activeCount: 1,
                lastUpdated: ISO8601DateFormatter().string(from: now)
            )
        )
        let payload = try JSONEncoder().encode(cached)
        context.insert(OpportunityCacheRecord(cacheKey: "latest-opportunities", payload: payload))
        try context.save()

        URLProtocolStub.register(
            responseFor: feedURL,
            statusCode: 500,
            body: "fail".data(using: .utf8)!
        )

        await store.refresh(cache: context)

        XCTAssertEqual(store.opportunities.map(\.id), ["cached"])
        XCTAssertEqual(store.dataSourceLabel, DataSource.savedAppCache)
        XCTAssertNil(store.errorMessage)
    }

    @MainActor
    func testFreshEmptyFeedFallsBackToCachedResponse() async throws {
        let now = try bundledSnapshotTestNow().addingTimeInterval(2 * 86_400)
        let feedURL = URL(string: "https://gta-free-stem.vercel.app/opportunities.json")!
        let session = makeURLSessionForStub()
        let client = APIClient(feedURL: feedURL, session: session, now: { now })
        let store = OpportunityStore(api: client, now: { now })
        let context = try makeInMemoryContext()
        let bundled = try LocalOpportunitySnapshot.loadFull()
        let bundledDate = try XCTUnwrap(FeedFreshness.date(from: bundled.meta?.lastUpdated))
        let newerCacheDate = ISO8601DateFormatter().string(
            from: bundledDate.addingTimeInterval(86_400)
        )

        let cached = OpportunityListResponse(
            data: [
                opportunity(
                    id: "cached-after-empty-live-response",
                    title: "Cached Event",
                    organization: "Community Hub",
                    category: "Coding & Robotics",
                    city: "Toronto"
                )
            ],
            meta: OpportunityListResponse.Metadata(activeCount: 1, lastUpdated: newerCacheDate)
        )
        context.insert(OpportunityCacheRecord(cacheKey: "latest-opportunities", payload: try JSONEncoder().encode(cached)))
        try context.save()

        let emptyPayload = """
        {"count":0,"lastDataChange":"\(ISO8601DateFormatter().string(from: now))","opportunities":[]}
        """.data(using: .utf8)!
        URLProtocolStub.register(responseFor: feedURL, statusCode: 200, body: emptyPayload)

        await store.refresh(cache: context)

        XCTAssertEqual(store.opportunities.map(\.id), ["cached-after-empty-live-response"])
        XCTAssertEqual(store.dataSourceLabel, .savedAppCache)
        XCTAssertNil(store.errorMessage)
    }

    @MainActor
    func testBootstrapRefreshesCachedFeedAtEachColdLaunch() async throws {
        let feedURL = URL(string: "https://gta-free-stem.vercel.app/opportunities.json")!
        let session = makeURLSessionForStub()
        let client = APIClient(feedURL: feedURL, session: session)
        let store = OpportunityStore(api: client)
        let context = try makeInMemoryContext()

        let cached = opportunity(
            id: "cached-launch-result",
            title: "Cached Launch Result",
            organization: "Community Hub",
            category: "Coding & Robotics",
            city: "Toronto"
        )
        context.insert(
            OpportunityCacheRecord(
                cacheKey: "latest-opportunities",
                payload: Data(makeOpportunitiesJSON([cached]).utf8)
            )
        )
        try context.save()

        let fresh = opportunity(
            id: "fresh-launch-result",
            title: "Fresh Launch Result",
            organization: "Live Source",
            category: "Science & Engineering",
            city: "Mississauga"
        )
        URLProtocolStub.register(
            responseFor: feedURL,
            statusCode: 200,
            body: makeOpportunitiesJSON([fresh]).data(using: .utf8)!
        )

        await store.bootstrap(cache: context)

        XCTAssertEqual(URLProtocolStub.requestCount, 1)
        XCTAssertEqual(store.opportunities.map(\.id), ["fresh-launch-result"])
        XCTAssertEqual(store.dataSourceLabel, .publicLiveFeed)
        XCTAssertEqual(store.huntPhase, .fresh)
    }

    @MainActor
    func testBootstrapShowsBundledSnapshotBeforeSlowLiveRefreshCompletes() async throws {
        let now = try bundledSnapshotTestNow()
        let feedURL = URL(string: "https://gta-free-stem.vercel.app/opportunities.json")!
        let session = makeURLSessionForStub()
        let client = APIClient(feedURL: feedURL, session: session, now: { now })
        let store = OpportunityStore(api: client, now: { now })
        let live = opportunity(
            id: "slow-live-result",
            title: "Slow Live Result",
            organization: "Live Source",
            category: "Science & Engineering",
            city: "Mississauga"
        )

        URLProtocolStub.register(
            responseFor: feedURL,
            statusCode: 200,
            body: Data(makeOpportunitiesJSON([live], lastUpdated: now).utf8),
            holdResponse: true
        )

        // Observe publication, not simulator decode speed. Hold the live source
        // until the bundled state has actually been asserted; elapsed sleeps can
        // miss that state entirely on a busy runner.
        let bundledReady = expectation(description: "Bootstrap publishes bundled results before the held live response")
        let observation = store.$dataSourceLabel
            .filter { $0 == .previewDatabase }
            .first()
            .sink { _ in bundledReady.fulfill() }
        defer {
            observation.cancel()
            URLProtocolStub.releaseResponse(for: feedURL)
        }
        let bootstrap = Task { @MainActor in
            await store.bootstrap(cache: nil)
        }
        await fulfillment(of: [bundledReady], timeout: 10)

        XCTAssertGreaterThan(store.opportunities.count, 0)
        XCTAssertEqual(store.dataSourceLabel, .previewDatabase)
        let expectedBundledIDs = LocalOpportunitySnapshot.filter(
            try LocalOpportunitySnapshot.loadFull().data,
            query: "", mode: .all, filters: OpportunityFilters(), now: now
        ).map(\.id)
        XCTAssertEqual(store.opportunities.map(\.id), expectedBundledIDs)
        XCTAssertFalse(store.opportunities.contains { $0.id == live.id })
        XCTAssertEqual(URLProtocolStub.deliveredBytes(for: feedURL), 0)

        URLProtocolStub.releaseResponse(for: feedURL)
        await bootstrap.value
        XCTAssertEqual(store.opportunities.map(\.id), ["slow-live-result"])
        XCTAssertEqual(store.dataSourceLabel, .publicLiveFeed)
    }

    @MainActor
    func testPrepareInitialSnapshotMakesBundledResultsUsableWithoutNetwork() async throws {
        let now = try bundledSnapshotTestNow()
        let feedURL = URL(string: "https://gta-free-stem.vercel.app/opportunities.json")!
        let session = makeURLSessionForStub()
        let store = OpportunityStore(api: APIClient(feedURL: feedURL, session: session, now: { now }), now: { now })

        let prepared = await store.prepareInitialSnapshot(cache: nil)

        XCTAssertTrue(prepared)
        XCTAssertGreaterThan(store.opportunities.count, 0)
        XCTAssertEqual(store.dataSourceLabel, .previewDatabase)
        XCTAssertEqual(store.huntPhase, .cached)
        XCTAssertNil(store.errorMessage)
        XCTAssertEqual(URLProtocolStub.requestCount, 0)
        XCTAssertEqual(store.availableHomePathwayModes, HomePathwayInventory.availableModes(in: store.opportunities, now: now))
        for mode in store.availableHomePathwayModes {
            let rows = LocalOpportunitySnapshot.filter(store.opportunities, query: "", mode: mode, filters: OpportunityFilters(), now: now)
            XCTAssertFalse(rows.isEmpty, "Every promoted pathway must have current bundled results")
        }
    }

    @MainActor
    func testApplyingScreenshotFiltersKeepsSamplesAndDoesNotFetch() async throws {
        let url = URL(string: "https://primary.example/capture-filter.json")!
        let store = OpportunityStore(api: APIClient(feedURL: url, session: makeURLSessionForStub()))
        let prepared = await store.prepareScreenshotSnapshot()
        XCTAssertTrue(prepared)
        store.query = "Family Math Makers"
        await store.applyFilterSelection(cache: nil, screenshotCapture: true)
        XCTAssertEqual(store.opportunities.map(\.id), ["sample-family-math"])
        XCTAssertEqual(store.dataSourceLabel, .previewDatabase)
        XCTAssertEqual(URLProtocolStub.requestCount, 0)
    }

    @MainActor
    func testPublishedHomePathwayInventoryUsesRetainedFullFeed() async throws {
        let feedURL = URL(string: "https://gta-free-stem.vercel.app/opportunities.json")!
        let store = OpportunityStore(
            api: APIClient(feedURL: feedURL, session: makeURLSessionForStub())
        )
        let feed = [
            opportunity(
                id: "volunteer-pathway",
                title: "Community Hours Lab",
                organization: "Community Hub",
                category: "Volunteer Hours",
                city: "Toronto",
                volunteerHoursEligible: true
            ),
            opportunity(
                id: "coop-pathway",
                title: "Student Placement Lab",
                organization: "Community Hub",
                category: "Co-op & SHSM",
                city: "Toronto",
                coopEligible: true
            ),
            opportunity(
                id: "mentorship-pathway",
                title: "Youth Mentor Lab",
                organization: "Community Hub",
                category: "Career & Mentorship",
                city: "Toronto",
                tags: ["mentor"]
            ),
            opportunity(
                id: "adult-mentor",
                title: "Adult Mentor Workshop",
                organization: "Community Hub",
                category: "Career & Mentorship",
                city: "Toronto",
                ageMin: 18,
                ageMax: nil,
                tags: ["mentor"]
            )
        ]
        URLProtocolStub.register(
            responseFor: feedURL,
            statusCode: 200,
            body: Data(makeOpportunitiesJSON(feed).utf8)
        )

        await store.refresh(cache: nil)

        XCTAssertEqual(store.availableHomePathwayModes, [.volunteer, .coop, .mentorship])

        store.query = "no retained record matches this hunt"
        await store.refresh(cache: nil)

        XCTAssertTrue(store.opportunities.isEmpty)
        XCTAssertEqual(
            store.availableHomePathwayModes,
            [.volunteer, .coop, .mentorship],
            "Home inventory must describe the retained published feed, not the current query's result subset."
        )
    }

    @MainActor
    func testSearchUsesBundledFullFeedWhileLiveRefreshIsInFlight() async throws {
        let now = try bundledSnapshotTestNow()
        let feedURL = URL(string: "https://gta-free-stem.vercel.app/opportunities.json")!
        let session = makeURLSessionForStub()
        let client = APIClient(feedURL: feedURL, session: session, now: { now })
        let store = OpportunityStore(api: client, now: { now })
        let bundledFeed = try LocalOpportunitySnapshot.loadFull()
        let initiallyVisible = LocalOpportunitySnapshot.filter(
            bundledFeed.data,
            query: "",
            mode: .all,
            filters: OpportunityFilters(),
            now: now
        )
        let searchableOpportunity = try XCTUnwrap(initiallyVisible.first)
        let live = opportunity(
            id: "delayed-live-result",
            title: "Delayed Live Result",
            organization: "Live Source",
            category: searchableOpportunity.category,
            city: searchableOpportunity.city
        )

        URLProtocolStub.register(
            responseFor: feedURL,
            statusCode: 200,
            body: Data(makeOpportunitiesJSON([live], lastUpdated: now).utf8),
            holdResponse: true
        )

        // This matches the real launch contract: GTAFreeSTEMApp prepares the
        // snapshot before ContentView starts its background live refresh.
        let prepared = await store.prepareInitialSnapshot(cache: nil)
        XCTAssertTrue(prepared)
        XCTAssertGreaterThan(store.opportunities.count, 0)

        let liveRefresh = Task { @MainActor in
            await store.refresh(cache: nil)
        }
        defer { URLProtocolStub.releaseResponse(for: feedURL) }
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertTrue(store.isLoading)

        store.query = searchableOpportunity.title
        let expectedIDs = LocalOpportunitySnapshot.filter(
            bundledFeed.data,
            query: store.query,
            mode: store.mode,
            filters: store.filters,
            now: now
        ).map(\.id)
        await store.refresh(cache: nil)

        XCTAssertEqual(store.opportunities.map(\.id), expectedIDs)
        XCTAssertEqual(store.dataSourceLabel, .previewDatabase)
        XCTAssertTrue(store.isLoading)

        URLProtocolStub.releaseResponse(for: feedURL)
        await liveRefresh.value
        XCTAssertEqual(URLProtocolStub.requestCount, 1)
        XCTAssertFalse(store.isLoading)
    }

    @MainActor
    func testRefreshFallsBackToBundledSnapshotWithoutCache() async throws {
        let now = try bundledSnapshotTestNow()
        let feedURL = URL(string: "https://gta-free-stem.vercel.app/opportunities.json")!
        let session = makeURLSessionForStub()
        let client = APIClient(feedURL: feedURL, session: session, now: { now })
        let store = OpportunityStore(api: client, now: { now })

        URLProtocolStub.register(
            responseFor: feedURL,
            statusCode: 500,
            body: "failed".data(using: .utf8)!
        )

        await store.refresh(cache: nil)

        XCTAssertGreaterThan(store.opportunities.count, 0)
        XCTAssertEqual(store.dataSourceLabel, DataSource.previewDatabase)
        XCTAssertEqual(store.huntPhase, .offline)
        XCTAssertNil(store.errorMessage)
    }

    @MainActor
    func testLocalFilterPreviewKeepsLatestPresetAndNeverFetchesOrOverwritesSaves() async throws {
        let suite = "LocalPreview.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let now = Date()
        let url = URL(string: "https://named.example/local-preview.json")!
        let store = OpportunityStore(api: APIClient(feedURL: url, session: makeURLSessionForStub(), now: { now }), defaults: defaults, now: { now })
        let rows = ["Toronto", "Markham"].map { city in
            opportunity(id: city, title: "Robotics", organization: "Library", category: "Coding & Robotics", city: city)
        }
        URLProtocolStub.register(responseFor: url, statusCode: 200, body: Data(makeOpportunitiesJSON(rows, lastUpdated: now).utf8))
        await store.refresh()
        for city in ["Toronto", "Markham"] {
            store.filters.city = city
            let saved = await store.saveNamedSearch(name: city)
            XCTAssertTrue(saved)
        }
        let saved = store.savedSearches
        let requests = URLProtocolStub.requestCount
        let bytes = defaults.data(forKey: OpportunityStore.namedSearchesKey)
        let gate = MapProjectionTestGate()
        store.localPreviewCommitGate = { await gate.hold() }
        let older = Task { @MainActor in await store.openNamedSearch(saved[0].id, acknowledge: false) }
        await gate.waitUntilStarted()
        let latest = await store.openNamedSearch(saved[1].id, acknowledge: false)
        XCTAssertTrue(latest)
        XCTAssertEqual(store.opportunities.map(\.id), ["Markham"])
        await gate.release()
        let stale = await older.value
        XCTAssertFalse(stale)
        XCTAssertEqual(store.activeSavedSearchID, saved[1].id)
        XCTAssertEqual(store.opportunities.map(\.id), ["Markham"])
        store.filters.city = "Toronto"
        await store.previewCurrentFilters()
        XCTAssertEqual(store.activeSavedSearchID, saved[1].id, "Manual modifications keep the preset available for explicit Update")
        XCTAssertEqual(store.opportunities.map(\.id), ["Toronto"])
        store.beginNewSearch()
        store.query = "robotics"
        let context = try makeInMemoryContext()
        await store.applyBrowseSelection(cache: context)
        let resumedStore = OpportunityStore(api: APIClient(), defaults: defaults, now: { now })
        await resumedStore.restoreLastHuntIfNeeded(in: context)
        XCTAssertEqual(resumedStore.query, "robotics")
        XCTAssertNil(store.activeSavedSearchID)
        XCTAssertEqual(Set(store.opportunities.map(\.id)), Set(rows.map(\.id)))
        XCTAssertEqual(store.savedSearches, saved)
        XCTAssertEqual(defaults.data(forKey: OpportunityStore.namedSearchesKey), bytes)
        XCTAssertEqual(URLProtocolStub.requestCount, requests)
    }

    @MainActor
    func testCancelledLocalFilterPreviewCannotPublish() async throws {
        let now = Date()
        let url = URL(string: "https://named.example/cancel-preview.json")!
        let suite = "CancelledPreview.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = OpportunityStore(api: APIClient(feedURL: url, session: makeURLSessionForStub(), now: { now }), defaults: defaults, now: { now })
        let row = opportunity(id: "retained", title: "Robotics", organization: "Library", category: "Coding & Robotics", city: "Toronto")
        URLProtocolStub.register(responseFor: url, statusCode: 200, body: Data(makeOpportunitiesJSON([row], lastUpdated: now).utf8))
        await store.refresh()
        let requests = URLProtocolStub.requestCount
        let gate = MapProjectionTestGate()
        store.localPreviewCommitGate = { await gate.hold() }
        store.filters.city = "Markham"
        let preview = Task { @MainActor in await store.previewCurrentFilters() }
        await gate.waitUntilStarted()
        preview.cancel()
        await gate.release()
        await preview.value
        XCTAssertEqual(store.opportunities.map(\.id), ["retained"])
        XCTAssertEqual(URLProtocolStub.requestCount, requests)
    }

    @MainActor
    func testOpeningLegacyLanguagePresetNormalizesAppliedControlsWithoutRewritingSave() async throws {
        let suite = "LegacyLanguagePreview.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var criteria = NamedSearchCriteria(query: "Robotics", mode: .all, filters: OpportunityFilters())
        criteria.filters.city = "Toronto"
        criteria.filters.language = "ja"
        let saved = NamedSavedSearch(id: UUID(), name: "Legacy", criteria: criteria)
        let bytes = try JSONEncoder().encode(NamedSearchArchive(searches: [saved]))
        defaults.set(bytes, forKey: OpportunityStore.namedSearchesKey)
        let now = Date()
        let url = URL(string: "https://named.example/legacy-preview.json")!
        let row = opportunity(id: "legacy-match", title: "Robotics", organization: "Library", category: "Coding & Robotics", city: "Toronto")
        URLProtocolStub.register(responseFor: url, statusCode: 200, body: Data(makeOpportunitiesJSON([row], lastUpdated: now).utf8))
        let store = OpportunityStore(api: APIClient(feedURL: url, session: makeURLSessionForStub(), now: { now }), defaults: defaults, now: { now })
        await store.refresh()
        let retained = store.savedSearches
        let retainedBytes = defaults.data(forKey: OpportunityStore.namedSearchesKey)
        let opened = await store.openNamedSearch(saved.id, acknowledge: false)
        XCTAssertTrue(opened)
        XCTAssertEqual(store.query, "Robotics")
        XCTAssertEqual(store.filters.city, "Toronto")
        XCTAssertEqual(store.filters.language, "all")
        XCTAssertEqual(store.activeSavedSearchID, saved.id)
        XCTAssertEqual(store.opportunities.map(\.id), ["legacy-match"])
        XCTAssertEqual(store.savedSearches, retained)
        XCTAssertEqual(store.savedSearches[0].criteria.filters.language, "ja")
        XCTAssertEqual(defaults.data(forKey: OpportunityStore.namedSearchesKey), retainedBytes)
    }

    @MainActor
    func testNamedSearchesKeepThreeAgesNamesAndExplicitEditsAcrossRelaunch() async throws {
        let defaults = UserDefaults(suiteName: "NamedSearch.\(UUID())")!
        let now = Date()
        let url = URL(string: "https://named.example/catalog.json")!
        let client = APIClient(feedURL: url, session: makeURLSessionForStub(), now: { now })
        let store = OpportunityStore(api: client, defaults: defaults, now: { now })
        let rows = [4, 10, 16].map { age in opportunity(id: "age-\(age)", title: "Robotics", organization: "Library", category: "Coding & Robotics", city: "Toronto", ageMin: age, ageMax: age) }
        URLProtocolStub.register(responseFor: url, statusCode: 200, body: Data(makeOpportunitiesJSON(rows, lastUpdated: now).utf8))
        await store.refresh()
        for age in [4, 10, 16] {
            store.filters.age = "\(age)"
            store.filters.city = "Toronto"
            store.filters.category = "Coding & Robotics"
            store.query = "Robotics"
            let saved = await store.saveNamedSearch(name: "My choice \(age)")
            XCTAssertTrue(saved)
        }
        XCTAssertEqual(store.savedSearches.count, 3)
        XCTAssertEqual(store.savedSearches.map(\.matchedCount), [1, 1, 1])
        XCTAssertTrue(store.savedSearches.allSatisfy { $0.hasBaseline && $0.unreadIDs.isEmpty })
        let original = store.savedSearches
        let restored = OpportunityStore(api: client, defaults: defaults, now: { now })
        XCTAssertEqual(restored.savedSearches, original)
        let opened = await restored.openNamedSearch(original[0].id)
        XCTAssertTrue(opened)
        XCTAssertEqual(restored.filters.age, "4")
        XCTAssertEqual(restored.filters.city, "Toronto")
        XCTAssertEqual(restored.filters.category, "Coding & Robotics")
        XCTAssertEqual(restored.query, "Robotics")
        restored.filters.age = "16"
        XCTAssertEqual(restored.savedSearches[0].criteria.filters.age, "4", "Editing Browse does not autosave a named search")
        let updated = await restored.saveNamedSearch(name: "Changed explicitly", updating: original[0].id)
        XCTAssertTrue(updated)
        XCTAssertEqual(restored.savedSearches[0].criteria.filters.age, "16")
        XCTAssertEqual(restored.savedSearches[1], original[1])
        XCTAssertEqual(restored.savedSearches[2], original[2])
        let deleted = await restored.deleteNamedSearch(original[1].id)
        XCTAssertTrue(deleted)
        XCTAssertEqual(OpportunityStore(api: client, defaults: defaults).savedSearches.map(\.id), [original[0].id, original[2].id])
    }

    @MainActor
    func testNamedSearchNewIDsPersistOnceAndPruneUnreadWithoutForgettingHistory() async throws {
        let defaults = UserDefaults(suiteName: "NamedUpdates.\(UUID())")!
        let now = Date()
        let url = URL(string: "https://named.example/updates.json")!
        let client = APIClient(feedURL: url, session: makeURLSessionForStub(), now: { now })
        func rows(_ ids: [String]) -> [Opportunity] { ids.map { opportunity(id: $0, title: "Lab \($0)", organization: "Library", category: "Coding & Robotics", city: "Toronto") } }
        func register(_ ids: [String], revision: Int) {
            URLProtocolStub.register(responseFor: url, statusCode: 200, body: Data(makeOpportunitiesJSON(rows(ids), lastUpdated: now.addingTimeInterval(Double(revision) - 60)).utf8))
        }
        let store = OpportunityStore(api: client, defaults: defaults, now: { now })
        register(["A", "B"], revision: 0)
        await store.refresh()
        let saved = await store.saveNamedSearch(name: "Libraries")
        XCTAssertTrue(saved)
        let id = try XCTUnwrap(store.savedSearches.first?.id)
        XCTAssertEqual(store.savedSearches[0].unreadIDs, [])
        register(["A", "B", "C"], revision: 1)
        await store.refresh(force: true)
        XCTAssertEqual(store.savedSearches[0].unreadIDs, ["C"])
        let restored = OpportunityStore(api: client, defaults: defaults, now: { now })
        await restored.refresh()
        XCTAssertEqual(restored.savedSearches[0].unreadIDs, ["C"], "Restart and unchanged refresh cannot recount or acknowledge C")
        let beforeFailure = restored.savedSearches
        URLProtocolStub.register(responseFor: url, errorCode: .notConnectedToInternet)
        await restored.refresh(force: true)
        XCTAssertEqual(restored.savedSearches, beforeFailure, "A failed refresh cannot reset the saved baseline or unread IDs")
        register(["A", "B", "C"], revision: 1)
        await restored.markNamedSearchRead(id)
        await restored.refresh(force: true)
        XCTAssertEqual(restored.savedSearches[0].unreadIDs, [])
        register(["A", "B", "C", "D"], revision: 2)
        await restored.refresh(force: true)
        XCTAssertEqual(restored.savedSearches[0].unreadIDs, ["D"])
        register(["A", "B"], revision: 3)
        await restored.refresh(force: true)
        XCTAssertEqual(restored.savedSearches[0].unreadIDs, [])
        register(["A", "B", "C", "D"], revision: 4)
        await restored.refresh(force: true)
        XCTAssertEqual(restored.savedSearches[0].unreadIDs, [], "A returning known ID is not new")
        XCTAssertTrue(restored.savedSearches[0].knownIDs.isSuperset(of: ["C", "D"]))
        let opened = await restored.openNamedSearch(id)
        XCTAssertTrue(opened)
        XCTAssertEqual(OpportunityStore(api: client, defaults: defaults).savedSearches[0].unreadIDs, [])
    }

    @MainActor
    func testNamedSearchPreviewWaitsForQuietHealthyBaselineIncludingZeroMatches() async throws {
        let defaults = UserDefaults(suiteName: "NamedPending.\(UUID())")!
        let now = Date()
        let url = URL(string: "https://named.example/pending.json")!
        let client = APIClient(feedURL: url, session: makeURLSessionForStub(), now: { now })
        let store = OpportunityStore(api: client, defaults: defaults, now: { now })
        _ = await store.prepareScreenshotSnapshot()
        store.filters.age = "4"
        let saved = await store.saveNamedSearch(name: "Age choice")
        XCTAssertTrue(saved)
        XCTAssertFalse(store.savedSearches[0].hasBaseline)
        XCTAssertNil(store.savedSearches[0].matchedCount)
        let adult = opportunity(id: "adult", title: "Adult", organization: "Library", category: "Science & Engineering", city: "Toronto", ageMin: 18, ageMax: nil)
        URLProtocolStub.register(responseFor: url, statusCode: 200, body: Data(makeOpportunitiesJSON([adult], lastUpdated: now.addingTimeInterval(-60)).utf8))
        await store.refresh()
        XCTAssertTrue(store.savedSearches[0].hasBaseline)
        XCTAssertEqual(store.savedSearches[0].matchedCount, 0)
        XCTAssertTrue(store.savedSearches[0].unreadIDs.isEmpty)
        let child = opportunity(id: "new-four", title: "Four", organization: "Library", category: "Science & Engineering", city: "Toronto", ageMin: 4, ageMax: 4)
        URLProtocolStub.register(responseFor: url, statusCode: 200, body: Data(makeOpportunitiesJSON([adult, child], lastUpdated: now.addingTimeInterval(-59)).utf8))
        await store.refresh(force: true)
        XCTAssertEqual(store.savedSearches[0].unreadIDs, [child.id])
        let updated = await store.saveNamedSearch(name: "Explicit rebase", updating: store.savedSearches[0].id)
        XCTAssertTrue(updated)
        XCTAssertTrue(store.savedSearches[0].unreadIDs.isEmpty)
    }

    func testNamedSearchRejectsEmptyPartialStaleAndRestrictedMatchUpdates() throws {
        let now = Date()
        let a = opportunity(id: "A", title: "Lab", organization: "Library", category: "Coding & Robotics", city: "Toronto")
        let healthy = try JSONDecoder().decode(OpportunityListResponse.self, from: Data(makeOpportunitiesJSON([a], lastUpdated: now).utf8))
        let search = NamedSavedSearch(id: UUID(), name: "Lab", criteria: .init(query: "", mode: .all, filters: OpportunityFilters()), knownIDs: ["old"], unreadIDs: ["old"], matchedCount: 1, hasBaseline: true, checkedAt: now, publicationDate: FeedFreshness.date(from: healthy.meta?.lastUpdated))
        let partial = OpportunityListResponse(data: [a], meta: healthy.meta)
        let empty = OpportunityListResponse(data: [], meta: healthy.meta, sourceHealth: healthy.sourceHealth)
        let stale = try JSONDecoder().decode(OpportunityListResponse.self, from: Data(makeOpportunitiesJSON([a], lastUpdated: now.addingTimeInterval(-86_400)).utf8))
        for rejected in [partial, empty, stale] {
            XCTAssertEqual(NamedSearchMatching.reconcile([search], with: rejected, language: .en, now: now), [search])
        }
        let accepted = NamedSearchMatching.reconcile([search], with: healthy, language: .en, now: now)
        XCTAssertEqual(accepted[0].unreadIDs, ["A"])
        XCTAssertTrue(accepted[0].knownIDs.contains("old"))
        let restricted = OpportunityListResponse(data: healthy.data, meta: healthy.meta, sourceHealth: healthy.sourceHealth,
            contentRights: .init(termsVerifiedAt: ISO8601DateFormatter().string(from: now), sources: [], restrictedOpportunityIDs: ["A"]), publicationRevision: healthy.publicationRevision)
        let pruned = NamedSearchMatching.reconcile(accepted, with: restricted, language: .en, now: now)
        XCTAssertTrue(pruned[0].unreadIDs.isEmpty)
        XCTAssertTrue(pruned[0].knownIDs.contains("A"))
        let b = opportunity(id: "B", title: "Allowed lab", organization: "Library", category: "Coding & Robotics", city: "Toronto")
        let allowedFeed = try JSONDecoder().decode(OpportunityListResponse.self, from: Data(makeOpportunitiesJSON([a, b], lastUpdated: now).utf8))
        let restrictedWithAllowed = OpportunityListResponse(data: allowedFeed.data, meta: allowedFeed.meta, sourceHealth: allowedFeed.sourceHealth,
            contentRights: .init(termsVerifiedAt: ISO8601DateFormatter().string(from: now), sources: [], restrictedOpportunityIDs: ["A"]), publicationRevision: allowedFeed.publicationRevision)
        let onlyAllowedNew = NamedSearchMatching.reconcile(accepted, with: restrictedWithAllowed, language: .en, now: now)
        XCTAssertEqual(onlyAllowedNew[0].unreadIDs, ["B"], "Restricted A must be pruned while allowed B is genuinely new")
        XCTAssertTrue(onlyAllowedNew[0].knownIDs.contains("A"))
    }

    @MainActor
    func testNamedSearchDeleteEditAndReadWinAgainstSuspendedReconciliation() async throws {
        for operation in ["delete", "edit", "read"] {
            let defaults = UserDefaults(suiteName: "NamedRace.\(UUID())")!
            let now = Date()
            let url = URL(string: "https://named.example/race.json")!
            let client = APIClient(feedURL: url, session: makeURLSessionForStub(), now: { now })
            let store = OpportunityStore(api: client, defaults: defaults, now: { now })
            let a = opportunity(id: "A", title: "Lab", organization: "Library", category: "Coding & Robotics", city: "Toronto")
            URLProtocolStub.register(responseFor: url, statusCode: 200, body: Data(makeOpportunitiesJSON([a], lastUpdated: now).utf8))
            await store.refresh()
            let saved = await store.saveNamedSearch(name: "Original")
            XCTAssertTrue(saved)
            let id = store.savedSearches[0].id
            let b = opportunity(id: "B", title: "Another lab", organization: "Library", category: "Coding & Robotics", city: "Toronto")
            URLProtocolStub.register(responseFor: url, statusCode: 200, body: Data(makeOpportunitiesJSON([a, b], lastUpdated: now).utf8))
            // Start from a real persisted unread set, then suspend reconciliation
            // before its CAS commit to exercise read/edit/delete winning the race.
            let baseline = store.savedSearches[0]
            var seeded = baseline
            seeded.knownIDs.insert("B"); seeded.unreadIDs.insert("B")
            defaults.set(try JSONEncoder().encode(NamedSearchArchive(searches: [seeded])), forKey: OpportunityStore.namedSearchesKey)
            let raceStore = OpportunityStore(api: client, defaults: defaults, now: { now })
            await raceStore.refresh()
            XCTAssertEqual(raceStore.savedSearches[0].unreadIDs, ["B"])
            let arrived = expectation(description: "\(operation) reaches reconciliation commit boundary")
            var continuation: CheckedContinuation<Void, Never>?
            var released = false
            var reachedGate = false
            var forceCompleted = false
            let requestsBeforeForce = URLProtocolStub.requestCount(for: url)
            @MainActor func traceRace(_ stage: String) {
                let values: [String: Any] = [
                    "operation": operation, "stage": stage,
                    "isLoading": raceStore.isLoading,
                    "requestDelta": URLProtocolStub.requestCount(for: url) - requestsBeforeForce,
                    "forceCompleted": forceCompleted, "reachedGate": reachedGate,
                    "phase": String(describing: raceStore.huntPhase),
                    "source": String(describing: raceStore.dataSourceLabel),
                    "error": raceStore.errorMessage ?? "none"
                ]
                if let data = try? JSONSerialization.data(withJSONObject: values, options: [.sortedKeys]),
                   let line = String(data: data, encoding: .utf8) {
                    FileHandle.standardOutput.write(Data(("GTA_RACE_DIAGNOSTIC " + line + "\n").utf8))
                }
            }
            XCTAssertFalse(raceStore.isLoading, "The forced reconciliation must start from an idle store")
            traceRace("before-force")
            raceStore.namedSearchReconciliationGate = {
                guard !released else { return }
                reachedGate = true
                traceRace("gate-arrived")
                arrived.fulfill()
                await withCheckedContinuation { continuation = $0 }
            }
            let refresh = Task { @MainActor in
                await raceStore.refresh(force: true)
                forceCompleted = true
                traceRace("force-returned")
            }
            await fulfillment(of: [arrived], timeout: 10)
            traceRace("after-gate-wait")
            if operation == "delete" { let deleted = await raceStore.deleteNamedSearch(id); XCTAssertTrue(deleted) }
            if operation == "edit" {
                raceStore.filters.age = "4"
                let updated = await raceStore.saveNamedSearch(name: "Edited", updating: id)
                XCTAssertTrue(updated)
            }
            if operation == "read" { await raceStore.markNamedSearchRead(id) }
            released = true
            continuation?.resume()
            await refresh.value
            raceStore.namedSearchReconciliationGate = nil
            if operation == "delete" { XCTAssertTrue(raceStore.savedSearches.isEmpty) }
            if operation == "edit" { XCTAssertEqual(raceStore.savedSearches[0].name, "Edited"); XCTAssertEqual(raceStore.savedSearches[0].criteria.filters.age, "4") }
            if operation == "read" { XCTAssertTrue(raceStore.savedSearches[0].unreadIDs.isEmpty) }
        }
    }

    @MainActor
    func testNamedSearchCorruptArchiveAndCollectionLimitNeverOverwritePersonalBytes() async throws {
        let defaults = UserDefaults(suiteName: "NamedBounds.\(UUID())")!
        let future = Data("{\"version\":2,\"searches\":[]}".utf8)
        defaults.set(future, forKey: OpportunityStore.namedSearchesKey)
        let blocked = OpportunityStore(api: APIClient(), defaults: defaults)
        let rejected = await blocked.saveNamedSearch(name: "Do not overwrite")
        XCTAssertFalse(rejected)
        XCTAssertEqual(defaults.data(forKey: OpportunityStore.namedSearchesKey), future)
        XCTAssertNotNil(blocked.savedSearchError)
        defaults.removeObject(forKey: OpportunityStore.namedSearchesKey)
        let store = OpportunityStore(api: APIClient(), defaults: defaults)
        for index in 0..<16 { let saved = await store.saveNamedSearch(name: "Search \(index)"); XCTAssertTrue(saved) }
        let before = defaults.data(forKey: OpportunityStore.namedSearchesKey)
        let overflow = await store.saveNamedSearch(name: "One too many")
        XCTAssertFalse(overflow)
        XCTAssertEqual(store.savedSearches.count, 16)
        XCTAssertEqual(defaults.data(forKey: OpportunityStore.namedSearchesKey), before)
    }

    @MainActor
    func testLastHuntRestoresAllFiltersAndCachedResults() async throws {
        let feedURL = URL(string: "https://gta-free-stem.vercel.app/opportunities.json")!
        let session = makeURLSessionForStub()
        let client = APIClient(feedURL: feedURL, session: session)
        let store = OpportunityStore(api: client)
        let context = try makeInMemoryContext()

        var filters = OpportunityFilters()
        filters.region = "Toronto"
        filters.city = "Toronto"
        filters.category = "Career & Mentorship"
        filters.age = "16"
        filters.language = "es"
        filters.latitude = 43.6532
        filters.longitude = -79.3832
        filters.distanceKm = 50
        filters.sort = .distance
        filters.includeNewFinds = false
        filters.volunteerHours = true
        filters.coop = true
        filters.mentorship = true
        filters.scholarships = true
        filters.blackFocused = true
        filters.girlsFocused = true
        filters.indigenousFocused = true
        filters.leadership = true

        store.query = "leadership"
        store.mode = .mentorship
        store.filters = filters

        URLProtocolStub.register(
            responseFor: feedURL,
            statusCode: 200,
            body: makeOpportunitiesJSON([
                Opportunity(
                    id: "restored",
                    title: "Leadership Mentorship Lab",
                    organization: "Community Hub",
                    description: "Black girls Indigenous leadership mentorship.",
                    summary: "Black girls Indigenous leadership mentorship.",
                    category: "Career & Mentorship",
                    city: "Toronto",
                    region: "Toronto",
                    address: nil,
                    latitude: 43.6540,
                    longitude: -79.3840,
                    startDate: nil,
                    endDate: nil,
                    deadline: nil,
                    ageMin: 14,
                    ageMax: 18,
                    language: ["es"],
                    cost: "Free",
                    sourceUrl: "https://example.com/restored",
                    registrationUrl: "https://example.com/restored",
                    status: "active",
                    volunteerHoursEligible: true,
                    coopEligible: true,
                    tags: ["black", "girls", "indigenous", "leadership", "mentor", "scholarship"],
                    distanceKm: nil,
                    isNewFind: nil,
                    sourceConfidence: nil
                )
            ]).data(using: .utf8)!
        )

        await store.refresh(cache: context)

        XCTAssertEqual(try context.fetch(FetchDescriptor<SavedHuntRecord>()).first?.language, "all")

        let restoredStore = OpportunityStore(api: client)
        await restoredStore.restoreLastHuntIfNeeded(in: context)

        XCTAssertEqual(restoredStore.query, "leadership")
        XCTAssertEqual(restoredStore.mode, .mentorship)
        filters.language = "all"
        XCTAssertEqual(restoredStore.filters, filters)
        XCTAssertEqual(restoredStore.opportunities.map(\.id), ["restored"])
        XCTAssertEqual(restoredStore.dataSourceLabel, DataSource.savedAppCache)
    }

    @MainActor
    func testLegacyProgramLanguageRestoresNeutralWithoutChangingDisplayLanguageOrOtherFilters() async throws {
        let context = try makeInMemoryContext()
        let suite = "GTA-language-migration-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let displaySession = SessionStore(defaults: defaults, preferredLanguages: ["ja"])
        var filters = OpportunityFilters()
        filters.city = "Toronto"
        filters.category = "Coding & Robotics"
        filters.age = "12"
        let record = SavedHuntRecord(cacheKey: "last-hunt", query: "robotics", mode: .all, filters: filters)
        record.language = "ja" // Reproduce bytes written by a previous version.
        context.insert(record)
        let row = opportunity(id: "english-default", title: "Robotics Lab", organization: "Community Library", category: "Coding & Robotics", city: "Toronto")
        context.insert(OpportunityCacheRecord(cacheKey: "latest-opportunities", payload: Data(makeOpportunitiesJSON([row]).utf8)))
        try context.save()

        let store = OpportunityStore(api: APIClient())
        await store.restoreLastHuntIfNeeded(in: context)
        XCTAssertEqual(store.query, "robotics")
        XCTAssertEqual(store.mode, .all)
        XCTAssertEqual(store.filters, filters)
        XCTAssertEqual(store.opportunities.map(\.id), [row.id])
        XCTAssertEqual(displaySession.language, .ja)
        XCTAssertEqual(defaults.string(forKey: AppLanguage.preferredLanguageDefaultsKey), "ja")
        var legacyOnly = OpportunityFilters()
        legacyOnly.language = "ja"
        XCTAssertFalse(legacyOnly.hasActiveFilters)
        XCTAssertEqual(SavedHuntRecord(cacheKey: "new", query: "", mode: .all, filters: legacyOnly).language, "all")
    }

    @MainActor
    func testLegacyEighteenPlusSavedHuntMigratesToAdultBucket() async throws {
        let context = try makeInMemoryContext()
        var legacyFilters = OpportunityFilters()
        legacyFilters.age = "18"
        context.insert(
            SavedHuntRecord(
                cacheKey: "last-hunt",
                query: "",
                mode: .all,
                filters: legacyFilters
            )
        )
        try context.save()

        let restoredStore = OpportunityStore(api: APIClient())
        await restoredStore.restoreLastHuntIfNeeded(in: context)

        XCTAssertEqual(restoredStore.filters.age, "18+")
    }

    @MainActor
    func testLocalSavedOpportunityCanBeToggledWithoutNetwork() throws {
        let context = try makeInMemoryContext()
        let opportunity = opportunity(
            id: "saved-on-device",
            title: "Local Save",
            organization: "Community Lab",
            category: "Coding & Robotics",
            city: "Toronto"
        )

        XCTAssertTrue(try SavedOpportunityLibrary.toggle(opportunity, in: context))
        let records = try context.fetch(FetchDescriptor<SavedOpportunityRecord>())
        XCTAssertEqual(records.count, 1)
        XCTAssertEqual(records.first?.opportunity?.id, opportunity.id)
        XCTAssertTrue(SavedOpportunityLibrary.isSaved(opportunity, in: records))

        XCTAssertFalse(try SavedOpportunityLibrary.toggle(opportunity, in: context))
        XCTAssertTrue(try context.fetch(FetchDescriptor<SavedOpportunityRecord>()).isEmpty)
    }

    @MainActor
    func testRightsRestrictedSavedPayloadIsDeletedWhileOrdinaryArchiveIsPreserved() throws {
        let context = try makeInMemoryContext()
        let restricted = opportunity(
            id: "rights-restricted",
            title: "Restricted Provider Copy",
            organization: "Restricted Provider",
            category: "Science & Engineering",
            city: "Toronto"
        )
        let ordinaryArchive = opportunity(
            id: "ordinary-archive",
            title: "Past Saved Event",
            organization: "Permitted Provider",
            category: "Coding & Robotics",
            city: "Toronto",
            status: "removed"
        )
        context.insert(try SavedOpportunityRecord(opportunity: restricted))
        context.insert(try SavedOpportunityRecord(opportunity: ordinaryArchive))
        try context.save()

        let mutations = try SavedOpportunityLibrary.reconcile(
            with: [],
            in: context,
            markMissingAsUnavailable: false,
            restrictedOpportunityIDs: [restricted.id]
        )

        let retained = try context.fetch(FetchDescriptor<SavedOpportunityRecord>())
        XCTAssertEqual(mutations, 1)
        XCTAssertEqual(retained.map(\.opportunityID), [ordinaryArchive.id])
        XCTAssertEqual(retained.first?.opportunity?.title, ordinaryArchive.title)
    }

    @MainActor
    func testClearingPersonalHistoryKeepsPublicCacheButRemovesHuntAndSeenRecords() async throws {
        let suiteName = "GTAFreeSTEMTests.ClearPersonalHistory.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let context = try makeInMemoryContext()
        let opportunity = opportunity(
            id: "cached-public-opportunity",
            title: "Cached Public Opportunity",
            organization: "Community Lab",
            category: "Coding & Robotics",
            city: "Toronto"
        )
        let payload = makeOpportunitiesJSON([opportunity]).data(using: .utf8)!
        context.insert(OpportunityCacheRecord(cacheKey: "latest-opportunities", payload: payload))
        context.insert(SavedHuntRecord(cacheKey: "last-hunt", query: "robotics", mode: .all, filters: OpportunityFilters()))
        context.insert(SeenOpportunityRecord(opportunityID: opportunity.id))
        try context.save()

        let client = APIClient(feedURL: URL(string: "https://example.com/opportunities.json")!, session: makeURLSessionForStub())
        let scheduler = OpportunityNotificationSchedulerStub()
        let store = OpportunityStore(api: client, defaults: defaults, notificationScheduler: scheduler)
        let reminderEnabled = await store.setDailyReminder(enabled: true, hour: 8, minute: 0)
        XCTAssertTrue(reminderEnabled)
        store.query = "robotics"
        try await store.clearPersonalHistory(in: context)

        XCTAssertTrue(try context.fetch(FetchDescriptor<SavedHuntRecord>()).isEmpty)
        XCTAssertTrue(try context.fetch(FetchDescriptor<SeenOpportunityRecord>()).isEmpty)
        XCTAssertEqual(try context.fetch(FetchDescriptor<OpportunityCacheRecord>()).count, 1)
        XCTAssertFalse(store.notificationPreferences.dailyEnabled)
        XCTAssertTrue(store.notificationPreferences.filters.isEmpty)
        XCTAssertNil(defaults.data(forKey: OpportunityStore.notificationPreferencesKey))
        let cancelled = await scheduler.cancellations()
        XCTAssertEqual(cancelled, 1)
        XCTAssertEqual(store.query, "")
        XCTAssertEqual(store.opportunities.map(\.id), [opportunity.id])
    }

    @MainActor
    func testCacheKeepsTheWholeFeedSoOfflineSearchesStillWork() async throws {
        let feedURL = URL(string: "https://gta-free-stem.vercel.app/opportunities.json")!
        let session = makeURLSessionForStub()
        let client = APIClient(feedURL: feedURL, session: session)
        let context = try makeInMemoryContext()

        URLProtocolStub.register(
            responseFor: feedURL,
            statusCode: 200,
            body: makeOpportunitiesJSON([
                opportunity(id: "alpha", title: "Alpha Robotics", organization: "STEM Club", category: "Coding & Robotics", city: "Toronto"),
                opportunity(id: "beta", title: "Beta Biology", organization: "Science Hub", category: "Science & Engineering", city: "Toronto")
            ]).data(using: .utf8)!
        )

        let firstStore = OpportunityStore(api: client)
        firstStore.query = "alpha"
        await firstStore.refresh(cache: context)
        XCTAssertEqual(firstStore.opportunities.map(\.id), ["alpha"])

        URLProtocolStub.register(
            responseFor: feedURL,
            statusCode: 500,
            body: Data("offline".utf8)
        )

        let offlineStore = OpportunityStore(api: client)
        offlineStore.query = "beta"
        await offlineStore.refresh(cache: context)

        XCTAssertEqual(offlineStore.opportunities.map(\.id), ["beta"])
        XCTAssertEqual(offlineStore.dataSourceLabel, .savedAppCache)
    }

    func testDefaultSearchNeverShowsAnActiveButExpiredOpportunity() {
        let expired = Opportunity(
            id: "expired-active",
            title: "Past workshop",
            organization: "Community Lab",
            description: "An old workshop.",
            summary: nil,
            category: "Science & Engineering",
            city: "Toronto",
            region: "Toronto",
            address: nil,
            latitude: nil,
            longitude: nil,
            startDate: "2020-01-01T09:00:00Z",
            endDate: "2020-01-02T17:00:00Z",
            deadline: "2020-01-01T17:00:00Z",
            ageMin: 12,
            ageMax: 18,
            language: ["en"],
            cost: "Free",
            sourceUrl: "https://example.com/expired",
            registrationUrl: nil,
            status: "active",
            volunteerHoursEligible: false,
            coopEligible: false,
            tags: [],
            distanceKm: nil,
            isNewFind: nil,
            sourceConfidence: nil
        )

        let results = LocalOpportunitySnapshot.filter(
            [expired],
            query: "",
            mode: .all,
            filters: OpportunityFilters()
        )

        XCTAssertTrue(results.isEmpty)
        XCTAssertTrue(LocalOpportunitySnapshot.isArchived(expired))
        XCTAssertTrue(LocalOpportunitySnapshot.hasPassed(expired.endDate))
    }

    func testClosedRegistrationDeadlineArchivesProgramBeforeItsEndDate() throws {
        let program = Opportunity(
            id: "closed-registration",
            title: "Closed summer program",
            organization: "Community Lab",
            description: "Enrollment has closed.",
            summary: nil,
            category: "Science & Engineering",
            city: "Toronto",
            region: "Toronto",
            address: nil,
            latitude: nil,
            longitude: nil,
            startDate: "2026-07-06T08:00:00-04:00",
            endDate: "2026-08-28T15:00:00-04:00",
            deadline: "2026-07-01T23:59:00-04:00",
            ageMin: 12,
            ageMax: 18,
            language: ["en"],
            cost: "Free",
            sourceUrl: "https://example.com/closed-registration",
            registrationUrl: nil,
            status: "active",
            volunteerHoursEligible: false,
            coopEligible: false,
            tags: [],
            distanceKm: nil,
            isNewFind: nil,
            sourceConfidence: nil
        )
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-08-06T16:00:00Z"))

        XCTAssertTrue(LocalOpportunitySnapshot.hasDistinctRegistrationDeadline(program))
        XCTAssertFalse(LocalOpportunitySnapshot.isCurrentlyAvailable(program, on: now))
    }

    func testMirroredStartDeadlineKeepsOngoingDropInAvailable() throws {
        let dropIn = Opportunity(
            id: "ongoing-drop-in",
            title: "Summer reading drop-in",
            organization: "Community Library",
            description: "An ongoing activity.",
            summary: nil,
            category: "STEM",
            city: "Toronto",
            region: "Toronto",
            address: nil,
            latitude: nil,
            longitude: nil,
            startDate: "2026-06-20T04:00:00Z",
            endDate: "2026-09-01T03:59:59Z",
            deadline: "2026-06-20T04:00:00Z",
            ageMin: 6,
            ageMax: 18,
            language: ["en"],
            cost: "Free",
            sourceUrl: "https://example.com/ongoing-drop-in",
            registrationUrl: nil,
            status: "active",
            volunteerHoursEligible: false,
            coopEligible: false,
            tags: [],
            distanceKm: nil,
            isNewFind: nil,
            sourceConfidence: nil
        )
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-08-06T16:00:00Z"))

        XCTAssertFalse(LocalOpportunitySnapshot.hasDistinctRegistrationDeadline(dropIn))
        XCTAssertTrue(LocalOpportunitySnapshot.isCurrentlyAvailable(dropIn, on: now))
    }

    func testSoonestSortHandlesFractionalSecondDates() {
        let first = Opportunity(
            id: "fractional-first",
            title: "First",
            organization: "Community Lab",
            description: "Sooner.",
            summary: nil,
            category: "Science & Engineering",
            city: "Toronto",
            region: "Toronto",
            address: nil,
            latitude: nil,
            longitude: nil,
            startDate: "2099-01-01T10:00:00.000Z",
            endDate: nil,
            deadline: nil,
            ageMin: 12,
            ageMax: 18,
            language: ["en"],
            cost: "Free",
            sourceUrl: "https://example.com/first",
            registrationUrl: nil,
            status: "active",
            volunteerHoursEligible: false,
            coopEligible: false,
            tags: [],
            distanceKm: nil,
            isNewFind: nil,
            sourceConfidence: nil
        )
        let second = Opportunity(
            id: "standard-second",
            title: "Second",
            organization: "Community Lab",
            description: "Later.",
            summary: nil,
            category: "Science & Engineering",
            city: "Toronto",
            region: "Toronto",
            address: nil,
            latitude: nil,
            longitude: nil,
            startDate: "2099-01-02T10:00:00Z",
            endDate: nil,
            deadline: nil,
            ageMin: 12,
            ageMax: 18,
            language: ["en"],
            cost: "Free",
            sourceUrl: "https://example.com/second",
            registrationUrl: nil,
            status: "active",
            volunteerHoursEligible: false,
            coopEligible: false,
            tags: [],
            distanceKm: nil,
            isNewFind: nil,
            sourceConfidence: nil
        )

        let results = LocalOpportunitySnapshot.filter(
            [second, first],
            query: "",
            mode: .all,
            filters: OpportunityFilters()
        )

        XCTAssertEqual(results.map(\.id), ["fractional-first", "standard-second"])
    }

    private func makeURLSessionForStub() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [URLProtocolStub.self]
        return URLSession(configuration: config)
    }

    private func makeInMemoryContext() throws -> ModelContext {
        ModelContext(try makeInMemoryContainer())
    }

    private func makeInMemoryContainer() throws -> ModelContainer {
        let configuration = ModelConfiguration(isStoredInMemoryOnly: true)
        let schema = Schema([
            OpportunityCacheRecord.self,
            SavedHuntRecord.self,
            SeenOpportunityRecord.self,
            SavedOpportunityRecord.self
        ])
        return try ModelContainer(for: schema, configurations: configuration)
    }

    private func approvedProviderFixture(_ opportunity: Opportunity) -> Opportunity {
        let host = URL(string: opportunity.sourceUrl)?.host?.lowercased()
        if (opportunity.organization == "Markham Public Library" && host == "markham.bibliocommons.com") ||
            (opportunity.organization == "Toronto Public Library" && host == "tpl.bibliocommons.com") {
            return opportunity
        }

        let sourceURL = "https://markham.bibliocommons.com/events/\(opportunity.id)"
        return Opportunity(
            id: opportunity.id,
            title: opportunity.title,
            organization: "Markham Public Library",
            description: opportunity.description,
            summary: opportunity.summary,
            category: opportunity.category,
            city: opportunity.city,
            region: opportunity.region,
            address: opportunity.address,
            latitude: opportunity.latitude,
            longitude: opportunity.longitude,
            startDate: opportunity.startDate,
            endDate: opportunity.endDate,
            deadline: opportunity.deadline,
            ageMin: opportunity.ageMin,
            ageMax: opportunity.ageMax,
            language: opportunity.language,
            cost: opportunity.cost,
            sourceUrl: sourceURL,
            registrationUrl: sourceURL,
            status: opportunity.status,
            volunteerHoursEligible: opportunity.volunteerHoursEligible,
            coopEligible: opportunity.coopEligible,
            tags: opportunity.tags,
            distanceKm: opportunity.distanceKm,
            isNewFind: opportunity.isNewFind,
            sourceConfidence: opportunity.sourceConfidence,
            translations: opportunity.translations
        )
    }

    private func makeOpportunitiesJSON(
        _ opportunities: [Opportunity],
        lastUpdated: Date = .now
    ) -> String {
        // Network fixtures must satisfy the same production rights manifest as
        // a Release build. Preserve already-approved bundled records and map
        // synthetic store scenarios onto a real approved provider contract.
        let approvedOpportunities = opportunities.map(approvedProviderFixture)
        let verifiedDate = DateFormatter()
        verifiedDate.locale = Locale(identifier: "en_US_POSIX")
        verifiedDate.timeZone = TimeZone(secondsFromGMT: 0)
        verifiedDate.dateFormat = "yyyy-MM-dd"
        let verifiedAt = verifiedDate.string(from: lastUpdated)
        let groupedSources = Dictionary(grouping: approvedOpportunities) { opportunity in
            let host = URL(string: opportunity.sourceUrl)?.host?.lowercased() ?? "example.com"
            return "\(opportunity.organization)\u{001F}\(host)"
        }
        let rightsSources = groupedSources.values.compactMap { group -> OpportunityListResponse.ContentRights.Source? in
            guard let opportunity = group.first,
                  let host = URL(string: opportunity.sourceUrl)?.host?.lowercased()
            else {
                return nil
            }
            let evidence: (basisURL: String, digest: String)
            switch (opportunity.organization, host) {
            case ("Markham Public Library", "markham.bibliocommons.com"):
                evidence = (
                    "https://markham.bibliocommons.com/info/terms/",
                    "sha256:451e63466c801166653f47336e236d05f9a50a3df45a917fa603e92bcd11c8a0"
                )
            case ("Toronto Public Library", "tpl.bibliocommons.com"):
                evidence = (
                    "https://tpl.bibliocommons.com/info/terms/",
                    "sha256:c9b14cbd531afa09533e844274bb9f07f8042883e12b5a3990be3100ca5d4b43"
                )
            default:
                return nil
            }
            return OpportunityListResponse.ContentRights.Source(
                organization: opportunity.organization,
                sourceHost: host,
                records: group.count,
                status: "terms-permitted",
                basisUrl: evidence.basisURL,
                conditions: [
                    "Automated access uses the provider's RSS/XML event feed.",
                    "Every displayed extract links to its original BiblioCommons event page.",
                    "GTA FREE STEM is free and does not monetize provider content."
                ],
                termsVerifiedAt: verifiedAt,
                termsVersion: "2018-09-19",
                termsDigestVersion: "bibliocommons-relevant-sections-v1",
                termsSectionDigest: evidence.digest
            )
        }
        let response = OpportunityListResponse(
            data: approvedOpportunities,
            meta: OpportunityListResponse.Metadata(
                activeCount: approvedOpportunities.count,
                lastUpdated: ISO8601DateFormatter().string(from: lastUpdated)
            ),
            sourceHealth: OpportunityListResponse.SourceHealth(
                library: .init(
                    status: "healthy",
                    attemptedPages: 1,
                    successfulPages: 1,
                    pageSuccessRatio: 1,
                    minimumPageSuccessRatio: 0.75,
                    acceptedListings: approvedOpportunities.count,
                    minimumAcceptedListings: min(1, approvedOpportunities.count)
                ),
                discovery: .init(
                    status: "healthy",
                    sourcesChecked: 1,
                    successfulSources: 1,
                    sourceSuccessRatio: 1,
                    minimumSourceSuccessRatio: 0.75
                )
            ),
            contentRights: OpportunityListResponse.ContentRights(
                termsVerifiedAt: verifiedAt,
                sources: rightsSources,
                restrictedOpportunityIDs: []
            ),
            publicationRevision: {
                let formatter = ISO8601DateFormatter()
                formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
                return formatter.string(from: lastUpdated)
            }()
        )
        let encoder = JSONEncoder()
        let data = try! encoder.encode(response)
        return String(decoding: data, as: UTF8.self)
    }

    private func opportunity(
        id: String,
        title: String,
        organization: String,
        summary: String? = nil,
        category: String,
        city: String,
        address: String? = nil,
        status: String = "active",
        ageMin: Int = 10,
        ageMax: Int? = 18,
        volunteerHoursEligible: Bool = false,
        coopEligible: Bool = false,
        tags: [String] = [],
        startDate: String? = nil
    ) -> Opportunity {
        Opportunity(
            id: id,
            title: title,
            organization: organization,
            description: summary ?? title,
            summary: summary,
            category: category,
            city: city,
            region: "Toronto",
            address: address,
            latitude: nil,
            longitude: nil,
            startDate: startDate,
            endDate: nil,
            deadline: nil,
            ageMin: ageMin,
            ageMax: ageMax,
            language: ["en"],
            cost: "Free",
            sourceUrl: "https://example.com",
            registrationUrl: "https://example.com",
            status: status,
            volunteerHoursEligible: volunteerHoursEligible,
            coopEligible: coopEligible,
            tags: tags,
            distanceKm: nil,
            isNewFind: nil,
            sourceConfidence: nil,
            translations: [:]
        )
    }
}

private actor NewMatchNotificationDeliveryStub: NewMatchNotificationDelivering {
    private var outcomes: [Bool]
    private var deliveredCount = 0
    private var deliveredBodies: [String] = []
    private var requestIDs: [String] = []
    func bodies() -> [String] { deliveredBodies }
    func identifiers() -> [String] { requestIDs }

    init(outcomes: [Bool]) {
        self.outcomes = outcomes
    }

    func deliverNewMatchNotification(title: String, body: String) async -> Bool {
        deliveredCount += 1
        deliveredBodies.append(body)
        guard !outcomes.isEmpty else { return false }
        return outcomes.removeFirst()
    }

    func deliverNewMatchNotification(identifier: String, title: String, body: String) async -> Bool {
        requestIDs.append(identifier)
        return await deliverNewMatchNotification(title: title, body: body)
    }

    func deliveryCount() -> Int {
        deliveredCount
    }
}

private actor OpportunityNotificationSchedulerStub: OpportunityNotificationScheduling {
    private var permission: Bool
    private var accepted = true
    private var cancelled = 0
    init(permission: Bool = true) { self.permission = permission }
    func configure(permission: Bool, scheduleAccepted: Bool) { self.permission = permission; accepted = scheduleAccepted }
    func requestPermission() async -> Bool { permission }
    func scheduleDaily(hour: Int, minute: Int, title: String, body: String) async -> Bool { accepted }
    func cancelDaily() async { cancelled += 1 }
    func cancellations() -> Int { cancelled }
}

final class URLProtocolStub: URLProtocol {
    struct Response {
        let statusCode: Int
        let chunks: [Data]
        let delaySeconds: TimeInterval
        let errorCode: URLError.Code?
        let headers: [String: String]
        let finalResponseURL: URL?
        let holdResponse: Bool
        let holdBody: Bool
        let holdCompletion: Bool
    }

    private final class State: @unchecked Sendable {
        private var responses = [String: Response]()
        private var requests = [String: Int]()
        private var bytes = [String: Int]()
        private var stops = [String: Int]()
        private var finished = Set<String>()
        private var heldActions = [String: [DispatchWorkItem]]()
        private var releasedStages = Set<String>()
        private let lock = NSLock()

        func register(_ response: Response, for url: URL) {
            lock.lock()
            defer { lock.unlock() }
            responses[url.absoluteString] = response
            releasedStages = Set(releasedStages.filter { !$0.hasPrefix(url.absoluteString + "#") })
        }

        func reset() {
            lock.lock()
            let pending = heldActions.values.flatMap { $0 }
            responses.removeAll()
            requests.removeAll()
            bytes.removeAll()
            stops.removeAll()
            finished.removeAll()
            heldActions.removeAll()
            releasedStages.removeAll()
            lock.unlock()
            pending.forEach { $0.cancel() }
        }

        func takeResponse(for url: URL) -> Response? {
            lock.lock()
            defer { lock.unlock() }
            requests[url.absoluteString, default: 0] += 1
            return responses[url.absoluteString]
        }

        func requestCount(for url: URL? = nil) -> Int {
            lock.lock()
            defer { lock.unlock() }
            return url.map { requests[$0.absoluteString, default: 0] } ?? requests.values.reduce(0, +)
        }

        func recordBytes(_ count: Int, for url: URL) {
            lock.lock()
            defer { lock.unlock() }
            bytes[url.absoluteString, default: 0] += count
        }

        func deliveredBytes(for url: URL) -> Int {
            lock.lock()
            defer { lock.unlock() }
            return bytes[url.absoluteString, default: 0]
        }

        func recordStop(for url: URL) {
            lock.lock()
            defer { lock.unlock() }
            stops[url.absoluteString, default: 0] += 1
        }

        func stopCount(for url: URL) -> Int {
            lock.lock()
            defer { lock.unlock() }
            return stops[url.absoluteString, default: 0]
        }

        func recordFinish(for url: URL) {
            lock.lock()
            defer { lock.unlock() }
            finished.insert(url.absoluteString)
        }

        func didFinish(for url: URL) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            return finished.contains(url.absoluteString)
        }

        func hold(_ action: DispatchWorkItem, for url: URL, stage: String) {
            lock.lock()
            let key = url.absoluteString + "#" + stage
            if releasedStages.contains(key) {
                lock.unlock()
                action.perform()
            } else {
                heldActions[key, default: []].append(action)
                lock.unlock()
            }
        }

        func release(for url: URL, stage: String) {
            lock.lock()
            let key = url.absoluteString + "#" + stage
            releasedStages.insert(key)
            let actions = heldActions.removeValue(forKey: key) ?? []
            lock.unlock()
            actions.forEach { $0.perform() }
        }
    }

    private static let state = State()
    private let pendingLock = NSLock()
    private var pendingWorkItems = [DispatchWorkItem]()
    private var stopped = false

    static var requestCount: Int { state.requestCount() }
    static func requestCount(for url: URL) -> Int { state.requestCount(for: url) }
    static func deliveredBytes(for url: URL) -> Int { state.deliveredBytes(for: url) }
    static func stopCount(for url: URL) -> Int { state.stopCount(for: url) }
    static func didFinish(for url: URL) -> Bool { state.didFinish(for: url) }
    static func releaseResponse(for url: URL) { state.release(for: url, stage: "response") }
    static func releaseBody(for url: URL) { state.release(for: url, stage: "body") }
    static func releaseCompletion(for url: URL) { state.release(for: url, stage: "completion") }

    static func register(
        responseFor url: URL,
        statusCode: Int,
        body: Data,
        delaySeconds: TimeInterval = 0,
        headers: [String: String] = [:],
        finalResponseURL: URL? = nil,
        holdBody: Bool = false,
        holdResponse: Bool = false
    ) {
        state.register(Response(
            statusCode: statusCode, chunks: [body], delaySeconds: delaySeconds,
            errorCode: nil, headers: headers, finalResponseURL: finalResponseURL,
            holdResponse: holdResponse, holdBody: holdBody, holdCompletion: false
        ), for: url)
    }

    static func register(responseFor url: URL, errorCode: URLError.Code, delaySeconds: TimeInterval = 0, holdResponse: Bool = false) {
        state.register(Response(
            statusCode: 0, chunks: [], delaySeconds: delaySeconds,
            errorCode: errorCode, headers: [:], finalResponseURL: nil,
            holdResponse: holdResponse, holdBody: false, holdCompletion: false
        ), for: url)
    }

    static func register(responseFor url: URL, chunks: [Data], holdCompletion: Bool = false) {
        state.register(Response(
            statusCode: 200, chunks: chunks, delaySeconds: 0,
            errorCode: nil, headers: [:], finalResponseURL: nil,
            holdResponse: false, holdBody: false, holdCompletion: holdCompletion
        ), for: url)
    }

    static func reset() { state.reset() }

    override class func canInit(with request: URLRequest) -> Bool { request.url?.scheme == "https" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override class func requestIsCacheEquivalent(_ a: URLRequest, to b: URLRequest) -> Bool { a == b }

    private var hasStopped: Bool {
        pendingLock.lock()
        defer { pendingLock.unlock() }
        return stopped
    }

    private func enqueue(_ action: DispatchWorkItem, for url: URL, heldStage: String? = nil, delay: TimeInterval = 0) {
        pendingLock.lock()
        guard !stopped else {
            pendingLock.unlock()
            action.cancel()
            return
        }
        pendingWorkItems.append(action)
        pendingLock.unlock()
        if let heldStage {
            Self.state.hold(action, for: url, stage: heldStage)
        } else if delay > 0 {
            DispatchQueue.global().asyncAfter(deadline: .now() + delay, execute: action)
        } else {
            action.perform()
        }
    }

    override func startLoading() {
        guard let url = request.url, let stub = Self.state.takeResponse(for: url) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let action = DispatchWorkItem { [weak self] in
            guard let self, !self.hasStopped else { return }
            if let errorCode = stub.errorCode {
                self.client?.urlProtocol(self, didFailWithError: URLError(errorCode))
                return
            }
            guard let response = HTTPURLResponse(
                url: stub.finalResponseURL ?? url, statusCode: stub.statusCode,
                httpVersion: "HTTP/1.1", headerFields: stub.headers
            ) else { return }
            self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            let body = DispatchWorkItem { [weak self] in
                guard let self, !self.hasStopped else { return }
                for chunk in stub.chunks {
                    guard !self.hasStopped else { return }
                    Self.state.recordBytes(chunk.count, for: url)
                    self.client?.urlProtocol(self, didLoad: chunk)
                }
                let finish = DispatchWorkItem { [weak self] in
                    guard let self, !self.hasStopped else { return }
                    Self.state.recordFinish(for: url)
                    self.client?.urlProtocolDidFinishLoading(self)
                }
                self.enqueue(finish, for: url, heldStage: stub.holdCompletion ? "completion" : nil)
            }
            self.enqueue(body, for: url, heldStage: stub.holdBody ? "body" : nil)
        }
        enqueue(action, for: url, heldStage: stub.holdResponse ? "response" : nil, delay: stub.delaySeconds)
    }

    override func stopLoading() {
        pendingLock.lock()
        guard !stopped else { pendingLock.unlock(); return }
        stopped = true
        let pending = pendingWorkItems
        pendingWorkItems.removeAll()
        pendingLock.unlock()
        pending.forEach { $0.cancel() }
        if let url = request.url { Self.state.recordStop(for: url) }
    }
}

private actor APIRequestStartGate {
    private var released = false
    private var waiters = [CheckedContinuation<Void, Never>]()
    func wait() async {
        if released { return }
        await withCheckedContinuation { waiters.append($0) }
    }
    func release() {
        released = true
        let pending = waiters
        waiters.removeAll()
        pending.forEach { $0.resume() }
    }
}

private actor MapProjectionTestGate {
    private var started = false
    private var released = false
    private var startWaiters: [CheckedContinuation<Void, Never>] = []
    private var releaseWaiter: CheckedContinuation<Void, Never>?
    func hasStarted() -> Bool { started }
    func hold() async {
        guard !started else { return }
        started = true
        startWaiters.forEach { $0.resume() }
        startWaiters.removeAll()
        guard !released else { return }
        await withCheckedContinuation { releaseWaiter = $0 }
    }
    func waitUntilStarted() async {
        if started { return }
        await withCheckedContinuation { startWaiters.append($0) }
    }
    func release() {
        released = true
        releaseWaiter?.resume()
        releaseWaiter = nil
    }
}
