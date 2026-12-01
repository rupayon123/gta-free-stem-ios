import MapKit
import SwiftData
import SwiftUI

enum BrowseSurface {
    case opportunities
    case highSchool

    var titleKey: String {
        switch self {
        case .opportunities: "browse"
        case .highSchool: "highSchool"
        }
    }

    var defaultMode: SearchMode {
        switch self {
        case .opportunities: .all
        case .highSchool: .highSchool
        }
    }

    var modes: [SearchMode] {
        switch self {
        case .opportunities:
            [.all]
        case .highSchool:
            [.highSchool, .volunteer, .coop, .mentorship]
        }
    }
}

struct BrowseView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.openURL) private var openURL
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.modelContext) private var modelContext
    @Environment(\.appStorageAccess) private var storageAccess
    @EnvironmentObject private var session: SessionStore
    @EnvironmentObject private var store: OpportunityStore
    let surface: BrowseSurface
    let onReturnToHub: (() -> Void)?
    @StateObject private var locationManager = HuntLocationManager()
    @State private var saveSearchPresented = false
    @State private var filtersPresented = false
    @State private var websiteUnavailable = false
    @State private var displayMode: BrowseDisplayMode = .list
    @State private var selectedVenueID: String?
    @State private var navigationPath: [Opportunity] = []
    @StateObject private var mapProjection = OpportunityMapPresentation()
    @State private var mapResetRevision = 0
    @State private var coincidentVenueIDs: Set<String> = []
    @FocusState private var searchFocused: Bool

    init(surface: BrowseSurface = .opportunities, onReturnToHub: (() -> Void)? = nil) {
        self.surface = surface
        self.onReturnToHub = onReturnToHub
#if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-review-map") {
            _displayMode = State(initialValue: .map)
        }
#endif
    }

    var body: some View {
        NavigationStack(path: $navigationPath) {
            ZStack {
                background

                ScrollViewReader { scrollProxy in
                ScrollView {
                    VStack(spacing: AppSpacing.standard) {
                        queryField
                        searchControls
                        if usesCompactAccessibilityLayout {
                            resultCount
                                .frame(maxWidth: .infinity, alignment: .leading)
                            huntFeedback
                        } else {
                            huntPanel
                            resultsSummary
                        }
                        resultsContent
                    }
                    .frame(maxWidth: 880)
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, AppSpacing.standard)
                    .padding(.top, AppSpacing.small)
                    .padding(.bottom, AppSpacing.standard)
                }
                .scrollDismissesKeyboard(.interactively)
                .onChange(of: selectedVenueID) { _, newID in
                    if newID != nil { scrollProxy.scrollTo("map-selected-location", anchor: .top) }
                }
                .onChange(of: coincidentVenueIDs) { _, ids in
                    if !ids.isEmpty { scrollProxy.scrollTo("map-selected-location", anchor: .top) }
                }
                }
            }
            .navigationTitle(session.text(surface.titleKey))
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(Brand.canvas(for: colorScheme), for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                if let onReturnToHub, navigationPath.isEmpty {
                    ToolbarItem(placement: .topBarLeading) {
                        Button(action: onReturnToHub) { Label(session.text("highSchool"), systemImage: "chevron.backward") }
                            .accessibilityIdentifier("school-return-hub")
                    }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if usesCompactAccessibilityLayout {
                        browseOptions
                    }
                    Button {
                        Task { await store.refresh(cache: persistenceContext) }
                    } label: {
                        Label(session.text("refreshResearch"), systemImage: "arrow.clockwise")
                            .labelStyle(.iconOnly)
                    }
                    .accessibilityIdentifier("browse-refresh")
                }
            }
            .navigationDestination(for: Opportunity.self) { opportunity in
                OpportunityDetailView(opportunity: opportunity)
            }
            .sheet(isPresented: $saveSearchPresented) {
                SaveNamedSearchSheet().environmentObject(session).environmentObject(store)
                    .environment(\.layoutDirection, session.language.layoutDirection)
                    .environment(\.locale, Locale(identifier: session.language.localeIdentifier))
                    .dynamicTypeSize(dynamicTypeSize)
            }
            .sheet(isPresented: $filtersPresented) {
                OpportunityFilterSheet(
                    filters: $store.filters,
                    surface: surface,
                    apply: {
                        filtersPresented = false
                        Task { await store.applyFilterSelection(cache: persistenceContext) }
                    },
                    reset: {
                        store.resetFilters()
                    }
                )
                .environmentObject(session)
                .environment(\.layoutDirection, session.language.layoutDirection)
                .environment(\.locale, Locale(identifier: session.language.localeIdentifier))
                .dynamicTypeSize(dynamicTypeSize)
            }
            .task {
                await preparePresentedSurface()
#if DEBUG
                let arguments = ProcessInfo.processInfo.arguments
                if AppRuntime.isFrontendLayoutReview,
                   arguments.contains("-review-save-search") || arguments.contains("-review-update-search") {
                    if arguments.contains("-review-update-search") {
                        await store.prepareNamedSearchLayoutReview()
                        if let first = store.savedSearches.first { _ = await store.openNamedSearch(first.id) }
                    }
                    saveSearchPresented = true
                }
#endif
            }
            .onChange(of: session.language) { _, _ in
                Task { await preparePresentedSurface() }
            }
            .task(id: store.query) {
                // Only live-preview typing on this page. The filter sheet and
                // saved presets own their own immediate preview.
                guard searchFocused else { return }
                try? await Task.sleep(for: .milliseconds(220))
                guard !Task.isCancelled else { return }
                await store.previewCurrentFilters()
            }
            .onReceive(store.$opportunities) { records in
                if displayMode == .map { mapProjection.prepare(records) }
            }
            .onChange(of: displayMode) { _, mode in
                if mode == .map { mapProjection.prepare(store.opportunities) }
                else { mapProjection.cancel() }
            }
            .onAppear {
                if displayMode == .map { mapProjection.resumeIfInterrupted(store.opportunities) }
            }
            .onDisappear {
                searchFocused = false
                mapProjection.cancel()
            }
            .onReceive(locationManager.$coordinate.compactMap { $0 }) { coordinate in
                store.useCurrentLocation(coordinate)
                Task { await store.refresh(cache: persistenceContext) }
            }
        }
    }

    private var queryField: some View {
        HStack(spacing: AppSpacing.small) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 20))
                .frame(width: 24, height: 24)
                .foregroundStyle(Brand.mutedText(for: colorScheme))
                .accessibilityHidden(true)

            TextField(
                session.text("searchPlaceholder"),
                text: $store.query,
                prompt: Text(session.text("searchPlaceholder")).foregroundStyle(Brand.mutedText(for: colorScheme))
            )
                .font(PortfolioTypography.body)
                .focused($searchFocused)
                .submitLabel(.search)
                .accessibilityLabel(session.text("search"))
                .accessibilityHint(session.text("searchPlaceholder"))
                .accessibilityIdentifier("browse-query")
                .onSubmit {
                    searchFocused = false
                    Task { await store.applyBrowseSelection(cache: persistenceContext) }
                }
                .frame(minHeight: 44)

            if !store.query.isEmpty {
                Button {
                    store.query = ""
                    Task { await store.applyBrowseSelection(cache: persistenceContext) }
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 18))
                        .frame(minWidth: 44, minHeight: 44)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(session.text("clearSearch"))
                .accessibilityIdentifier("browse-query-clear")
            }
        }
        .padding(.vertical, AppSpacing.xSmall)
        .modifier(StoryFieldModifier())
    }

    @ViewBuilder
    private var resultsContent: some View {
        if store.opportunities.isEmpty {
            emptyOpportunityState
        } else if displayMode == .map {
            opportunityMap
        } else {
            opportunityList
        }
    }

    private var usesCompactAccessibilityLayout: Bool {
        surface == .opportunities && horizontalSizeClass == .compact && dynamicTypeSize.isAccessibilitySize
    }

    private var browseOptions: some View {
        Menu {
            nearbyButton
            alertsButton
            Section {
                feedStatusLines
            }
        } label: {
            Label(session.text("exploreMore"), systemImage: "ellipsis.circle")
        }
        .accessibilityHint(
            [locationButtonTitle, session.text("alerts"), localizedDataSource]
                .formatted(.list(type: .and).locale(Locale(identifier: session.language.localeIdentifier)))
        )
        .accessibilityIdentifier("browse-options")
    }

    private var resultsSummary: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                resultCount
                Spacer(minLength: 0)
                feedStatus
            }
            VStack(alignment: .leading, spacing: 4) {
                resultCount
                feedStatus
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var resultCount: some View {
        HStack(spacing: 8) {
            Text(OpportunityResultCountText.string(store.activeCount, language: session.language))
                .font(PortfolioTypography.headline.weight(.bold))
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("browse-result-count")
            if store.isLoading { ProgressView().accessibilityLabel(session.text("checkingLiveSources")) }
        }
    }

    private var feedStatus: some View {
        VStack(alignment: .leading, spacing: 2) {
            feedStatusLines
        }
        .font(PortfolioTypography.caption)
        .foregroundStyle(Brand.mutedText(for: colorScheme))
    }

    @ViewBuilder
    private var feedStatusLines: some View {
        Text(localizedDataSource)
        if let lastUpdated = store.lastUpdated {
            Text(session.formattedDate(lastUpdated))
                .accessibilityIdentifier("feed-last-updated")
        }
    }

    private var searchControls: some View {
        VStack(spacing: 12) {
            if surface.modes.count > 1 {
                if horizontalSizeClass == .compact {
                    WrappingHStack(
                        horizontalSpacing: 8,
                        verticalSpacing: 8,
                        layoutDirection: layoutDirection
                    ) {
                        modeButtons
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    HStack(spacing: 8) {
                        modeButtons
                    }
                    .padding(.horizontal, 2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }

            if usesCompactAccessibilityLayout {
                filterButton
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: AppSpacing.small) { displayModeButtons }
                        .fixedSize(horizontal: true, vertical: false)
                    VStack(spacing: AppSpacing.small) { displayModeButtons }
                }
            } else if dynamicTypeSize.isAccessibilitySize {
                VStack(spacing: 8) { filterButton; displayPicker }
            } else {
                HStack(spacing: 10) {
                    filterButton
                    displayPicker
                }
            }
        }
    }

    private var displayPicker: some View {
        Picker(session.text("view"), selection: $displayMode) {
            ForEach(BrowseDisplayMode.allCases) { mode in
                Text(session.text(mode.textKey)).tag(mode)
            }
        }
        .pickerStyle(.segmented)
        .frame(minHeight: 44)
    }

    private var displayModeButtons: some View {
        ForEach(BrowseDisplayMode.allCases) { mode in
            Button {
                displayMode = mode
            } label: {
                HStack(spacing: AppSpacing.xSmall) {
                    if mode == displayMode {
                        Image(systemName: "checkmark")
                            .accessibilityHidden(true)
                    }
                    Text(session.text(mode.textKey))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .font(PortfolioTypography.body)
                .frame(minHeight: 44)
            }
            .buttonStyle(.bordered)
            .accessibilityAddTraits(mode == displayMode ? .isSelected : [])
        }
    }

    private var modeButtons: some View {
        ForEach(surface.modes) { mode in
            Button {
                store.mode = mode
                Task { await store.applyBrowseSelection(cache: persistenceContext) }
            } label: {
                Text(modeTitle(for: mode))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .buttonStyle(SelectionChipStyle(isSelected: store.mode == mode))
            .accessibilityLabel("\(session.text(surface.titleKey)): \(modeTitle(for: mode))")
            .accessibilityAddTraits(store.mode == mode ? .isSelected : [])
        }
    }

    private func modeTitle(for mode: SearchMode) -> String {
        mode == surface.defaultMode ? session.text("all") : session.text(mode.textKey)
    }

    private var filterButton: some View {
        Button {
            // The filter sheet owns input until Done; do not refocus the page's
            // search field (and reopen its keyboard) when the sheet dismisses.
            searchFocused = false
            filtersPresented = true
        } label: {
            Label(session.text("filters"), systemImage: store.filters.hasActiveFilters ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                .fixedSize(horizontal: false, vertical: true)
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.roundedRectangle(radius: 12))
        .controlSize(.large)
        .accessibilityValue(store.savedSearches.first { $0.id == store.activeSavedSearchID }?.name ?? "")
        .accessibilityIdentifier("browse-filters")
    }

    private var huntPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(spacing: 10) {
                    nearbyButton
                    alertsButton
                }
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) {
                        nearbyButton
                        alertsButton
                    }

                    VStack(spacing: 10) {
                        nearbyButton
                        alertsButton
                    }
                }
            }

            huntFeedback
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var huntFeedback: some View {
        if store.filters.programSource != .all || store.filters.hasLocation || store.filters.sort != .date || store.newMatchesCount > 0 {
            FlowLabels {
                if store.filters.programSource != .all {
                    StickerBadge(text: session.text(store.filters.programSource.textKey), color: Brand.sky, systemImage: "building.2")
                }
                if store.filters.hasLocation {
                    StickerBadge(text: radiusLabel, color: Brand.sky, systemImage: "scope")
                }
                if store.filters.sort != .date {
                    StickerBadge(text: session.text(store.filters.sort.textKey), color: Brand.lavender, systemImage: "arrow.up.arrow.down")
                }
                if store.newMatchesCount > 0 {
                    StickerBadge(text: session.text("newCountShort").replacingOccurrences(of: "{count}", with: "\(store.newMatchesCount)"), color: Brand.coral, systemImage: "burst.fill")
                }
            }
        }

        if let message = locationManager.message ?? store.notificationStatusMessage {
            Text(message)
                .font(PortfolioTypography.footnote)
                .foregroundStyle(Brand.mutedText(for: colorScheme))
        }

        if let message = store.errorMessage, !(usesCompactAccessibilityLayout && store.opportunities.isEmpty) {
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .font(PortfolioTypography.footnote)
                .foregroundStyle(Brand.coral)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var nearbyButton: some View {
        Button {
            locationManager.requestOneShotLocation()
        } label: {
            Label(locationButtonTitle, systemImage: "location.circle.fill")
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(.borderless)
    }

    private var alertsButton: some View {
        Button {
            OpportunityAlertRouter.shared.open()
        } label: {
            Label(session.text("alerts"), systemImage: "bell.badge.fill")
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(.borderless)
        .accessibilityIdentifier("browse-alerts")
    }

    private var opportunityList: some View {
        LazyVStack(spacing: 0) {
            ForEach(store.opportunities) { opportunity in
                VStack(alignment: .leading, spacing: 8) {
                    NavigationLink(value: opportunity) {
                        OpportunityRow(opportunity: opportunity)
                    }
                    .buttonStyle(.plain)

                    if let sourceURL = ExternalOpportunityURL.make(from: opportunity.sourceUrl) {
                        Divider()
                            .overlay(Brand.surfaceStroke(for: colorScheme))

                        Link(destination: sourceURL) {
                            let source = Label(session.text("source"), systemImage: "arrow.up.right.square")
                                .font(PortfolioTypography.subheadline.weight(.semibold))
                            let action = Text(session.text("openProgramPage"))
                                .font(PortfolioTypography.caption)

                            ViewThatFits(in: .horizontal) {
                                HStack(alignment: .firstTextBaseline, spacing: 10) {
                                    source.fixedSize()
                                    Spacer(minLength: 0)
                                    action.fixedSize()
                                }
                                VStack(alignment: .leading, spacing: 4) {
                                    source
                                    action
                                }
                                .fixedSize(horizontal: false, vertical: true)
                            }
                            .foregroundStyle(Brand.lake)
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(session.text("source")): \(store.title(for: opportunity, session: session))")
                        .accessibilityHint(session.text("sourceDetails"))
                        .accessibilityIdentifier(opportunity.id == store.opportunities.last?.id ? "browse-last-result-source" : "browse-result-source-\(opportunity.id)")
                    }
                }
                .padding(.vertical, 16)
                .overlay(alignment: .bottom) { Divider() }
            }
        }
    }

    @ViewBuilder
    private var emptyOpportunityState: some View {
        if store.isLoading {
            ContentUnavailableView(session.text("huntingNow"), systemImage: "hourglass")
                .padding(.vertical, AppSpacing.large)
        } else if usesCompactAccessibilityLayout {
            VStack(alignment: .leading, spacing: AppSpacing.small) {
                Text(store.errorMessage ?? session.text("noOpportunities"))
                    .font(PortfolioTypography.body)
                    .fixedSize(horizontal: false, vertical: true)
                emptyResultActions
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            ContentUnavailableView {
                Label(
                    store.errorMessage ?? session.text("noOpportunities"),
                    systemImage: store.errorMessage == nil ? "magnifyingglass" : "wifi.exclamationmark"
                )
            } actions: {
                emptyResultActions
            }
            .padding(.vertical, AppSpacing.large)
        }
    }

    @ViewBuilder
    private var emptyResultActions: some View {
        if hasResettableSearch {
            Button(session.text("reset"), action: resetEmptySearch)
                .buttonStyle(.bordered)
        }

        if store.errorMessage != nil {
            Button {
                openURL(Self.onlineBrowseURL) { accepted in
                    websiteUnavailable = !accepted
                }
            } label: {
                Label(session.text("browseOnline"), systemImage: "arrow.up.right.square")
            }
            .accessibilityHint(session.text("opensWebsite"))
            .accessibilityIdentifier("browse-online")
            Text(session.text("opensWebsite"))
                .font(PortfolioTypography.caption)
            if websiteUnavailable {
                Text(session.text("websiteUnavailable"))
                    .foregroundStyle(Brand.coral)
            }
        }

        if store.errorMessage != nil || !hasResettableSearch {
            Button(session.text("retry"), action: retryEmptySearch)
                .buttonStyle(.borderedProminent)
        }
    }

    static let onlineBrowseURL = URL(string: "https://gta-free-stem.pages.dev/opportunities/")!

    private var hasResettableSearch: Bool {
        !store.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
            store.filters.hasActiveFilters ||
            store.mode != surface.defaultMode
    }

    private func resetEmptySearch() {
        // Reset every constraint that can hide an otherwise valid listing,
        // including a one-shot nearby coordinate retained inside the filters.
        store.clearActiveSavedSearch()
        store.query = ""
        store.resetFilters()
        store.mode = surface.defaultMode
        Task { await store.applyBrowseSelection(cache: persistenceContext) }
    }

    private func retryEmptySearch() {
        // A retry is an explicit user request and should bypass only the short
        // anti-thrashing window; OpportunityStore still prevents concurrency.
        Task { await store.refresh(cache: persistenceContext, force: true) }
    }

    private var mapVenues: [OpportunityMapVenue] {
        mapProjection.snapshot.venues
    }

    private var opportunityMap: some View {
        let venues = mapVenues
        let mappedCount = mapProjection.snapshot.mappedCount
        let selectedVenues = venues.filter { $0.id == selectedVenueID || coincidentVenueIDs.contains($0.id) }
        return VStack(alignment: .leading, spacing: 12) {
            StorySectionTitle(text: session.text("map"), systemImage: "map")
            if mapProjection.isPreparing && venues.isEmpty {
                ProgressView(session.text("preparingOpportunities"))
            } else if venues.isEmpty {
                ContentUnavailableView(session.text("mapNoLocations"), systemImage: "mappin.slash")
            } else {
                Text(session.text("mapLocationCount")
                    .replacingOccurrences(of: "{locations}", with: "\(venues.count)")
                    .replacingOccurrences(of: "{count}", with: "\(mappedCount)"))
                    .font(PortfolioTypography.subheadline.weight(.semibold))
                ClusteredOpportunityMap(
                    snapshot: mapProjection.snapshot,
                    revision: mapProjection.revision,
                    resetRevision: mapResetRevision,
                    selectedVenueID: $selectedVenueID,
                    colorScheme: colorScheme,
                    reduceMotion: reduceMotion,
                    language: session.language,
                    venueTitle: venueTitle,
                    clusterTitle: { count, events in
                        session.text("mapLocationCount")
                            .replacingOccurrences(of: "{locations}", with: "\(count)")
                            .replacingOccurrences(of: "{count}", with: "\(events)")
                    },
                    selectCoincidentVenues: { ids in coincidentVenueIDs = Set(ids) },
                    clearCoincidentVenues: { coincidentVenueIDs = [] }
                )
                .frame(height: horizontalSizeClass == .compact ? 340 : 520)
                .clipShape(RoundedRectangle(cornerRadius: AppRadius.card, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: AppRadius.card, style: .continuous)
                        .strokeBorder(Brand.surfaceStroke(for: colorScheme), lineWidth: 0.75)
                }
                .accessibilityLabel(mapAccessibilityLabel)
                .accessibilityHint(session.text("mapLocationsHint"))
                .accessibilityIdentifier("opportunity-map")
                .onAppear { updateMap(for: venues) }
                .onChange(of: mapProjection.revision) { _, _ in
                    coincidentVenueIDs.formIntersection(Set(venues.map(\.id)))
                    updateMap(for: venues)
                }

                Button { updateMap(for: venues, clearSelection: true) } label: {
                    Label(session.text("mapShowLocations"), systemImage: "arrow.up.left.and.arrow.down.right")
                        .frame(minHeight: 44)
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("map-show-locations")
                Text(session.text("mapLocationsHint"))
                    .font(PortfolioTypography.caption)
                    .foregroundStyle(Brand.mutedText(for: colorScheme))
            }

            if !selectedVenues.isEmpty {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(selectedVenues) { selected in
                        Text(selected.address)
                            .font(PortfolioTypography.headline)
                            .fixedSize(horizontal: false, vertical: true)
                        ForEach(selected.opportunities) { opportunity in
                            NavigationLink(value: opportunity) {
                                HStack(alignment: .top) {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(store.title(for: opportunity, session: session)).font(PortfolioTypography.subheadline.weight(.semibold))
                                        Text(session.organization(for: opportunity)).font(PortfolioTypography.caption)
                                        if let schedule = session.formattedSchedule(start: opportunity.startDate, end: opportunity.endDate) {
                                            Text(schedule)
                                                .font(PortfolioTypography.caption)
                                                .foregroundStyle(Brand.mutedText(for: colorScheme))
                                                .fixedSize(horizontal: false, vertical: true)
                                        }
                                    }
                                    Spacer(minLength: 8)
                                    Image(systemName: "chevron.right").accessibilityHidden(true)
                                }
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityHint(session.text("details"))
                            .accessibilityIdentifier("map-opportunity-\(opportunity.id)")
                            .modifier(ListingTranslationDemand(opportunity: opportunity))
                            Divider()
                        }
                    }
                }
                .id("map-selected-location")
                .cardSurface(padding: AppSpacing.medium)
                .accessibilityIdentifier("map-selected-location")
            }

            if mappedCount < store.opportunities.count {
                Text(session.text("mapMissingLocations").replacingOccurrences(of: "{count}", with: "\(store.opportunities.count - mappedCount)"))
                    .font(PortfolioTypography.footnote)
                    .foregroundStyle(Brand.mutedText(for: colorScheme))
            }
            Button { displayMode = .list } label: {
                Label(session.text("list"), systemImage: "list.bullet")
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(StoryButtonStyle(kind: .quiet))
            .accessibilityIdentifier("map-list-fallback")
        }
        .cardSurface()
    }

    private func venueTitle(_ venue: OpportunityMapVenue) -> String {
        venue.opportunities.count == 1
            ? store.title(for: venue.opportunities[0], session: session)
            : "\(venue.opportunities.count) \(session.text("navOpportunities")) · \(session.city(for: venue.opportunities[0]))"
    }

    private func focusMap(on venue: OpportunityMapVenue) {
        selectedVenueID = venue.id
    }

    private func updateMap(for venues: [OpportunityMapVenue], clearSelection: Bool = false) {
        if clearSelection || !venues.contains(where: { $0.id == selectedVenueID }) { selectedVenueID = nil }
        coincidentVenueIDs.formIntersection(Set(venues.map(\.id)))
        if clearSelection { coincidentVenueIDs = [] }
        guard !venues.isEmpty else { return }
        mapResetRevision &+= 1
#if DEBUG
        // Isolated runtime review can open a real selected-location state.
        // It never fabricates a venue or mutates the feed, saved state or loader.
        let arguments = ProcessInfo.processInfo.arguments
        if !clearSelection, arguments.contains("-review-map-selected"), let first = venues.first(where: { $0.opportunities.count > 1 }) ?? venues.first {
            selectedVenueID = first.id
            focusMap(on: first)
            if arguments.contains("-review-map-detail"), let opportunity = first.opportunities.first, navigationPath.isEmpty {
                navigationPath = [opportunity]
            }
        }
        if !clearSelection, arguments.contains("-review-virtual-detail"),
           let opportunity = store.opportunities.first(where: { $0.virtual }), navigationPath.isEmpty {
            navigationPath = [opportunity]
        }
        if arguments.contains("-review-map") {
            let mode = (arguments.contains("-review-map-detail") || arguments.contains("-review-virtual-detail")) ? "detail" : (selectedVenueID == nil ? "overview" : "selected")
            let mapped = venues.reduce(0) { $0 + $1.opportunities.count }
            FileHandle.standardOutput.write(Data(("GTA_MAP_REVIEW_READY \(mode) venues=\(venues.count) mapped=\(mapped) filtered=\(store.opportunities.count)\n").utf8))
        }
#endif
    }


    private var localizedDataSource: String {
        switch store.dataSourceLabel {
        case DataSource.publicLiveFeed:
            session.text("publicLiveFeed")
        case DataSource.previewDatabase:
            session.text("previewDatabase")
        case DataSource.savedAppCache:
            session.text("savedAppCache")
        }
    }

    private var mapAccessibilityLabel: String {
        "\(session.text("map")): \(mapProjection.snapshot.mappedCount) / \(store.opportunities.count) \(session.text("visible"))"
    }

    private var background: some View {
        StorybookBackground()
    }

    private var highSchoolSummary: String {
        "\(session.text("volunteerHours")) · \(session.text("coop")) · \(session.text("mentorship")) · \(session.text("leadership"))"
    }

    private var locationButtonTitle: String {
        store.filters.hasLocation ? session.text("updateNearby") : session.text("useNearby")
    }

    private var radiusLabel: String {
        store.filters.hasLocation ? session.text("kmRadius").replacingOccurrences(of: "{km}", with: "\(Int(store.filters.distanceKm))") : session.text("chooseCityOrNearby")
    }

    @discardableResult
    private func prepareSurface() -> Bool {
        if !surface.modes.contains(store.mode) {
            store.clearActiveSavedSearch()
            store.mode = surface.defaultMode
            return true
        }
        return false
    }

    private func preparePresentedSurface() async {
        if AppLaunchConfiguration.isScreenshotCapture {
            // Configure the destination here as well as in ContentView so a
            // child-view task can never signal readiness before the requested
            // capture query and mode have been applied.
            if let screenshotQuery = AppLaunchConfiguration.screenshotQuery {
                store.query = screenshotQuery
            }
            store.mode = surface.defaultMode
            let isReady = await store.prepareScreenshotSnapshot()
            AppLaunchConfiguration.markScreenshotReady(isReady)
            return
        }

        _ = prepareSurface()
        await store.refreshIfStale(cache: persistenceContext)
    }

    private var persistenceContext: ModelContext? {
        storageAccess.allowsPersistentChanges ? modelContext : nil
    }
}

struct ListingTranslationDemand: ViewModifier {
    @EnvironmentObject private var session: SessionStore
    @EnvironmentObject private var store: OpportunityStore
    let opportunity: Opportunity

    private var inputs: [ListingTranslationInput] {
        let titleFields: [(String, String)] = store.preparedText(for: opportunity, locale: session.language) == nil ? [("title", opportunity.title)] : []
        return (titleFields + [("organization", opportunity.organization), ("city", opportunity.city)])
            .map { ListingTranslationInput(listingID: opportunity.id, field: $0.0, source: $0.1, sourceHint: opportunity.description) }
    }

    func body(content: Content) -> some View {
        content.modifier(VisibleListingTranslationDemand(inputs: inputs))
    }
}

private struct VisibleListingTranslationDemand: ViewModifier {
    @EnvironmentObject private var session: SessionStore
    @State private var owner = UUID()
    let inputs: [ListingTranslationInput]

    func body(content: Content) -> some View {
        content
            .onAppear { session.setTranslationDemand(owner: owner, inputs: inputs) }
            .onDisappear { session.removeTranslationDemand(owner: owner) }
            .onChange(of: session.preferredLanguageCode) { _, _ in
                session.setTranslationDemand(owner: owner, inputs: inputs)
            }
            .onChange(of: inputs) { _, updated in
                session.setTranslationDemand(owner: owner, inputs: updated)
            }
    }
}

struct OpportunityRow: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @EnvironmentObject private var session: SessionStore
    @EnvironmentObject private var store: OpportunityStore
    let opportunity: Opportunity
    var showsDisclosure = true

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            if !dynamicTypeSize.isAccessibilitySize {
                ActivityCategoryMark(category: opportunity.category)
            }
            VStack(alignment: .leading, spacing: 7) {
                Text(session.categoryName(for: opportunity))
                    .font(PortfolioTypography.caption.weight(.semibold))
                    .foregroundStyle(Brand.lake)
                    .fixedSize(horizontal: false, vertical: true)
                Text(store.title(for: opportunity, session: session))
                    .font(PortfolioTypography.headline.weight(.semibold))
                    .foregroundStyle(Brand.outline(for: colorScheme))
                    .fixedSize(horizontal: false, vertical: true)
                if let schedule = session.formattedSchedule(start: opportunity.startDate, end: opportunity.endDate) {
                    Label(schedule, systemImage: "calendar")
                        .font(PortfolioTypography.subheadline.weight(.semibold))
                        .foregroundStyle(Brand.outline(for: colorScheme))
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let notice = translationNotice {
                    Text(notice).font(PortfolioTypography.footnote)
                        .foregroundStyle(Brand.mutedText(for: colorScheme))
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text("\(session.organization(for: opportunity)) · \(session.city(for: opportunity))")
                    .font(PortfolioTypography.subheadline)
                    .foregroundStyle(Brand.mutedText(for: colorScheme))
                    .fixedSize(horizontal: false, vertical: true)
                FlowLabels {
                    if let ageGuide = Self.ageGuideRange(for: opportunity) {
                        Text("\(session.text("ageGuide")): \(ageGuide)")
                    }
                    Label(session.cost(for: opportunity), systemImage: "ticket")
                    if opportunity.status == "needs_review" || opportunity.isNewFind == true {
                        Label(session.text("newFind"), systemImage: "sparkles")
                    }
                    if let distanceKm = opportunity.distanceKm {
                        Label(session.text("distanceRadius").replacingOccurrences(of: "{km}", with: String(format: "%.1f", distanceKm)), systemImage: "mappin.and.ellipse")
                    }
                    if opportunity.volunteerHoursEligible {
                        Label(session.text("volunteerHours"), systemImage: "checkmark.seal")
                    }
                    if opportunity.coopEligible {
                        Label(session.text("coop"), systemImage: "briefcase")
                    }
                }
                .font(PortfolioTypography.caption)
                .foregroundStyle(Brand.mutedText(for: colorScheme))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if showsDisclosure {
                Image(systemName: "chevron.forward")
                    .font(PortfolioTypography.caption.weight(.semibold))
                    .foregroundStyle(Brand.mutedText(for: colorScheme))
                    .accessibilityHidden(true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityHint(session.text("openDetailsHint"))
        .modifier(ListingTranslationDemand(opportunity: opportunity))
    }

    static func ageGuideRange(for opportunity: Opportunity) -> String? {
        // A zero lower bound without an upper bound can be an unknown fallback,
        // not provider-confirmed eligibility for every age.
        guard opportunity.ageMin > 0 || opportunity.ageMax != nil else { return nil }
        return "\(opportunity.ageMin)\(opportunity.ageMax.map { "–\($0)" } ?? "+")"
    }

    private var translationNotice: String? {
        if !opportunity.localizedTitle(language: session.language).utf8.elementsEqual(opportunity.title.utf8) { return nil }
        if store.preparedText(for: opportunity, locale: session.language) != nil { return nil }
        let input = ListingTranslationInput(listingID: opportunity.id, field: "title", source: opportunity.title, sourceHint: opportunity.description)
        switch session.translationState(for: input) {
        case .waiting: return session.text("translatingListing")
        case .unavailable: return session.text("translationUnavailable")
        case .failed: return session.text("translationFailed")
        case .original, .translated: return nil
        }
    }

    private var accessibilityLabel: String {
        var parts = [
            "\(session.text("details")): \(store.title(for: opportunity, session: session))",
            "\(session.text("category")): \(session.categoryName(for: opportunity))"
        ]
        if let schedule = session.formattedSchedule(start: opportunity.startDate, end: opportunity.endDate) {
            parts.append("\(session.text("date")): \(schedule)")
        }
        parts.append("\(session.text("hostOrgName")): \(session.organization(for: opportunity))")
        parts.append("\(session.text("city")) \(session.city(for: opportunity))")
        if let notice = translationNotice { parts.append(notice) }
        if let ageGuide = Self.ageGuideRange(for: opportunity) {
            parts.append("\(session.text("ageGuide")) \(ageGuide)")
        }
        parts.append(session.cost(for: opportunity))
        if opportunity.status == "needs_review" || opportunity.isNewFind == true {
            parts.append(session.text("newFind"))
        }
        if let distanceKm = opportunity.distanceKm {
            parts.append(session.text("distanceRadius").replacingOccurrences(of: "{km}", with: String(format: "%.1f", distanceKm)))
        }
        if opportunity.volunteerHoursEligible {
            parts.append(session.text("volunteerHours"))
        }
        if opportunity.coopEligible {
            parts.append(session.text("coop"))
        }
        return parts.joined(separator: ". ")
    }
}

struct OpportunityFilterSheet: View {
    @Environment(\.appStorageAccess) private var storageAccess
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @EnvironmentObject private var store: OpportunityStore
    @State private var saveFilterPresented = false
    @State private var savedFilterConfirmed = false
    @State private var previewing = false
    @State private var previewRevision = UUID()
    @State private var showsAccessibilityOptions = false
    @State private var showsCommunityFilters = false
    @State private var showsMoreFilters = false
    @Environment(\.colorScheme) private var colorScheme
    @EnvironmentObject private var session: SessionStore
    @Binding var filters: OpportunityFilters
    let surface: BrowseSurface
    let apply: () -> Void
    let reset: () -> Void

    private let regions = ["Toronto", "Peel", "York", "Durham", "Halton"]
    private let cities = [
        "Toronto", "Mississauga", "Brampton", "Caledon", "Markham", "Richmond Hill", "Vaughan",
        "Aurora", "Newmarket", "Pickering", "Ajax", "Whitby", "Oshawa", "Clarington",
        "Oakville", "Burlington", "Milton", "Halton Hills"
    ]
    private let categories = [
        "Family Learning", "Arts & Media", "Camps", "Coding & Robotics", "Science & Engineering",
        "Makerspace & Fabrication", "STEM", "Family STEM", "AI & Digital Media",
        "Newcomer & Settlement", "Hackathons & Competitions", "Career & Mentorship",
        "Volunteer Hours", "Co-op & SHSM", "Youth Leadership", "Scholarships"
    ]

    var body: some View {
        NavigationStack {
            Form {
                if !compatiblePresets.isEmpty {
                    savedFiltersSection
                }
                everydayFiltersSection
                accessibilityFiltersSection
                communityFiltersSection
                moreFiltersSection
                filterActionsSection
            }
            .scrollContentBackground(.hidden)
            .scrollDismissesKeyboard(.interactively)
            .background(Brand.canvas(for: colorScheme))
            .tint(Brand.actionFill(for: colorScheme))
            .navigationTitle(session.text("filters"))
            .navigationBarTitleDisplayMode(.inline)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: 8) {
                    if previewing {
                        ProgressView(session.text("updatingFilterResults"))
                    } else {
                        Text(session.text(store.opportunities.count == 1 ? "resultCountOne" : "resultCountMany")
                            .replacingOccurrences(of: "{count}", with: localizedNumber(store.opportunities.count)))
                            .font(PortfolioTypography.callout)
                            .accessibilityIdentifier("filter-result-count")
                    }
                    doneButton
                }
                .padding(.horizontal)
                .padding(.vertical, 8)
                .background(Brand.canvas(for: colorScheme))
            }
            .sheet(isPresented: $saveFilterPresented) {
                SaveNamedSearchSheet(onSaved: { savedFilterConfirmed = true })
                    .environmentObject(session).environmentObject(store)
                    .environment(\.layoutDirection, session.language.layoutDirection)
                    .environment(\.locale, Locale(identifier: session.language.localeIdentifier))
            }
            .onChange(of: criteria) { _, _ in
                savedFilterConfirmed = false
                previewRevision = UUID()
            }
            .task(id: previewRevision) {
                previewing = true
                // Coalesce typing without delaying the preset selection itself.
                try? await Task.sleep(for: .milliseconds(150))
                guard !Task.isCancelled else { return }
                await store.previewCurrentFilters()
                guard !Task.isCancelled else { return }
                previewing = false
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }

    private var criteria: NamedSearchCriteria {
        NamedSearchCriteria(query: store.query, mode: store.mode, filters: filters)
    }

    private var selectedPreset: NamedSavedSearch? {
        compatiblePresets.first { $0.id == store.activeSavedSearchID }
    }

    private var compatiblePresets: [NamedSavedSearch] {
        store.savedSearches.filter { surface.modes.contains($0.criteria.mode) }
    }

    private var savedFiltersSection: some View {
        Section(session.text("mySavedSearches")) {
            Menu {
                Button(session.text("newFilter"), action: startNewFilter)
                ForEach(compatiblePresets) { preset in
                    Button {
                        savedFilterConfirmed = false
                        Task { await store.openNamedSearch(preset.id, acknowledge: false) }
                    } label: {
                        if store.activeSavedSearchID == preset.id {
                            Label(preset.name, systemImage: "checkmark")
                        } else {
                            Text(preset.name)
                        }
                    }
                }
            } label: {
                HStack(alignment: .firstTextBaseline) {
                    Text(selectedPreset?.name ?? session.text("filterChooseSaved"))
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 12)
                    Image(systemName: "chevron.up.chevron.down")
                        .accessibilityHidden(true)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .accessibilityLabel(session.text("mySavedSearches"))
            .accessibilityValue(selectedPreset?.name ?? session.text("filterChooseSaved"))
            .accessibilityIdentifier("saved-filter-picker")
            if let preset = selectedPreset,
               NamedSearchCriteria(query: preset.criteria.query, mode: preset.criteria.mode, filters: preset.criteria.filters) != criteria {
                Text(session.text("filterModified"))
                    .font(PortfolioTypography.callout)
                    .foregroundStyle(Brand.mutedText(for: colorScheme))
            }
        }
    }

    private var everydayFiltersSection: some View {
        Section {
            Picker(session.text("city"), selection: $filters.city) {
                Text(session.text("allCities")).tag("")
                ForEach(cities, id: \.self) { city in
                    Text(city).tag(city)
                }
            }
            .accessibilityIdentifier("filter-city")
            Picker(session.text("age"), selection: $filters.age) {
                Text(session.text("hsAnyAge")).tag("")
                ForEach(0...17, id: \.self) { age in
                    Text(localizedNumber(age)).tag(String(age))
                }
                Text("\(localizedNumber(18))+").tag("18+")
            }
            .accessibilityIdentifier("filter-age")
            Picker(session.text("filterActivityType"), selection: $filters.category) {
                Text(session.text("filterAnyActivity")).tag("All")
                ForEach(categories, id: \.self) { category in
                    Text(session.categoryName(category)).tag(category)
                }
            }
            .accessibilityIdentifier("filter-activity")
        }
    }

    private var accessibilityFiltersSection: some View {
        Section {
            DisclosureGroup(isExpanded: $showsAccessibilityOptions) {
                ForEach(AccessibilitySupportKind.allCases) { support in
                    Toggle(session.text(support.textKey), isOn: Binding(
                        get: { filters.requiredSupport.contains(support.rawValue) },
                        set: { enabled in
                            if enabled { filters.requiredSupport.insert(support.rawValue) }
                            else { filters.requiredSupport.remove(support.rawValue) }
                        }
                    ))
                    .accessibilityIdentifier("support-filter-" + support.rawValue)
                }
                if !filters.requiredSupport.isEmpty || filters.includeSupportOnRequest {
                    Toggle(session.text("filterSupportAsk"), isOn: $filters.includeSupportOnRequest)
                        .accessibilityIdentifier("support-filter-include-requests")
                }
                Text(session.text("accessibilitySupportExplanation"))
                    .font(PortfolioTypography.callout)
                    .foregroundStyle(Brand.mutedText(for: colorScheme))
            } label: {
                disclosureLabel(
                    "filterAccessibility",
                    hint: "filterAccessibilityHint",
                    selected: filters.requiredSupport.count + (filters.includeSupportOnRequest ? 1 : 0)
                )
            }
            .accessibilityIdentifier("filter-accessibility-options")
        }
    }

    private var communityFiltersSection: some View {
        Section {
            let selected = [filters.blackFocused, filters.girlsFocused, filters.indigenousFocused, filters.leadership]
                .filter { $0 }.count
            DisclosureGroup(isExpanded: $showsCommunityFilters) {
                Toggle(session.text("black"), isOn: $filters.blackFocused)
                Toggle(session.text("girls"), isOn: $filters.girlsFocused)
                Toggle(session.text("indigenous"), isOn: $filters.indigenousFocused)
                Toggle(session.text("leadership"), isOn: $filters.leadership)
            } label: {
                disclosureLabel("equity", selected: selected)
            }
            .accessibilityIdentifier("filter-community-options")
        }
    }

    private var moreFiltersSection: some View {
        Section {
            DisclosureGroup(isExpanded: $showsMoreFilters) {
                TextField(
                    session.text("searchPlaceholder"),
                    text: $store.query,
                    prompt: Text(session.text("searchPlaceholder")).foregroundStyle(Brand.mutedText(for: colorScheme))
                )
                .accessibilityIdentifier("filter-query")
                Picker(session.text("region"), selection: $filters.region) {
                    Text(session.text("allGta")).tag("All")
                    ForEach(regions, id: \.self) { region in
                        Text(region).tag(region)
                    }
                }
                Picker(session.text("programSource"), selection: $filters.programSource) {
                    ForEach(OpportunityProgramSource.allCases) { source in
                        Text(session.text(source.textKey)).tag(source)
                    }
                }
                .pickerStyle(.menu)
                .accessibilityIdentifier("filter-program-source")
                Picker(session.text("sortResults"), selection: $filters.sort) {
                    ForEach(SearchSort.allCases) { sort in
                        Text(session.text(sort.textKey)).tag(sort)
                    }
                }
                Toggle(session.text("includeNewFinds"), isOn: $filters.includeNewFinds)
                Toggle(session.text("volunteerHours"), isOn: $filters.volunteerHours)
                Toggle(session.text("coop"), isOn: $filters.coop)
                Toggle(session.text("mentorship"), isOn: $filters.mentorship)
                Toggle(session.categoryName("Scholarships"), isOn: $filters.scholarships)
                VStack(alignment: .leading, spacing: 8) {
                    let distance = session.text("distanceRadius").replacingOccurrences(
                        of: "{km}", with: localizedNumber(Int(filters.distanceKm))
                    )
                    Text(distance).accessibilityHidden(true)
                    Slider(value: $filters.distanceKm, in: 5...100, step: 5) {
                        Text(distance)
                    }
                    .labelsHidden()
                    .accessibilityLabel(distance)
                }
                if filters.hasLocation {
                    Button(session.text("clearNearbyLocation")) {
                        filters.latitude = nil
                        filters.longitude = nil
                        if filters.sort == .distance {
                            filters.sort = .date
                        }
                    }
                }
            } label: {
                disclosureLabel("filterMoreOptions", selected: moreFilterCount)
            }
            .accessibilityIdentifier("filter-more-options")
        }
    }

    private var moreFilterCount: Int {
        let defaults = OpportunityFilters()
        return [
            !store.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            filters.region != defaults.region,
            filters.programSource != defaults.programSource,
            filters.sort != defaults.sort,
            filters.includeNewFinds != defaults.includeNewFinds,
            filters.volunteerHours, filters.coop, filters.mentorship, filters.scholarships,
            filters.hasLocation || filters.distanceKm != defaults.distanceKm
        ].filter { $0 }.count
    }

    private func disclosureLabel(_ key: String, hint: String? = nil, selected: Int) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(session.text(key))
            if let hint {
                Text(session.text(hint))
                    .font(PortfolioTypography.callout)
                    .foregroundStyle(Brand.mutedText(for: colorScheme))
            }
            if selected > 0 {
                Text(session.text("filterOptionsSelected").replacingOccurrences(of: "{count}", with: localizedNumber(selected)))
                    .font(PortfolioTypography.callout)
                    .foregroundStyle(Brand.mutedText(for: colorScheme))
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, 4)
    }

    private func localizedNumber(_ value: Int) -> String {
        value.formatted(.number.locale(Locale(identifier: session.language.localeIdentifier)))
    }

    private var filterActionsSection: some View {
        Section {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 0) {
                    saveButton
                    resetButton
                }
            } else {
                HStack(spacing: 16) {
                    saveButton
                    Spacer(minLength: 4)
                    resetButton
                }
            }
            if savedFilterConfirmed {
                Label(session.text("saved"), systemImage: "checkmark.circle")
                    .font(PortfolioTypography.callout)
                    .accessibilityIdentifier("filter-save-confirmed")
            }
        }
    }

    private var saveButton: some View {
        Button {
            savedFilterConfirmed = false
            saveFilterPresented = true
        } label: {
            Label(session.text(store.activeSavedSearchID == nil ? "saveSearch" : "updateSearch"), systemImage: "bookmark.badge.plus")
                .fixedSize(horizontal: false, vertical: true)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .disabled(!storageAccess.allowsPersistentChanges)
        .accessibilityIdentifier("save-named-search")
    }

    private func startNewFilter() {
        store.clearActiveSavedSearch()
        store.query = ""
        store.mode = surface.defaultMode
        reset()
        savedFilterConfirmed = false
        previewRevision = UUID()
    }

    private var resetButton: some View {
        Button(action: startNewFilter) {
            Text(session.text("reset"))
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 12)
                .frame(minWidth: 72, minHeight: 44)
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.roundedRectangle(radius: 14))
        .accessibilityIdentifier("reset-filters")
    }

    private var doneButton: some View {
        Button(action: apply) {
            Text(session.text("filterShowResults"))
                .foregroundStyle(Brand.actionForeground(for: colorScheme))
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(.borderedProminent)
        .buttonBorderShape(.roundedRectangle(radius: 14))
        .accessibilityIdentifier("done-filters")
    }
}

/// Projection runs only when filtered records are published, never on map gestures.
@MainActor
final class OpportunityMapPresentation: ObservableObject {
    @Published private(set) var snapshot = OpportunityMapSnapshot.empty
    @Published private(set) var revision = 0
    @Published private(set) var isPreparing = false
    private var generation = 0
    private var needsResume = false
    private var pending: Task<Void, Never>?
    private let project: @Sendable ([Opportunity]) async -> OpportunityMapSnapshot

    init(project: @escaping @Sendable ([Opportunity]) async -> OpportunityMapSnapshot = { records in
        let worker = Task.detached(priority: .userInitiated) {
            OpportunityMapProjection.snapshot(from: records)
        }
        return await withTaskCancellationHandler(operation: { await worker.value }, onCancel: { worker.cancel() })
    }) {
        self.project = project
    }

    @discardableResult
    func prepare(_ records: [Opportunity]) -> Task<Void, Never> {
        generation &+= 1
        needsResume = false
        let requestedGeneration = generation
        pending?.cancel()
        // Never display pins from a previous filter while its replacement is pending.
        snapshot = .empty
        isPreparing = true
        let project = project
        let task = Task { [weak self] in
            let result = await project(records)
            guard !Task.isCancelled, let self, self.generation == requestedGeneration else { return }
            self.snapshot = result
            self.revision = requestedGeneration
            self.isPreparing = false
        }
        pending = task
        return task
    }

    @discardableResult
    func resumeIfInterrupted(_ records: [Opportunity]) -> Task<Void, Never>? {
        guard needsResume else { return nil }
        return prepare(records)
    }

    func cancel() {
        needsResume = needsResume || isPreparing
        generation &+= 1
        pending?.cancel()
        pending = nil
        isPreparing = false
    }
}

/// MapKit owns zoom-dependent clustering and camera gestures. SwiftUI retains only
/// the selected real venue, so panning cannot rescan the opportunity catalogue.
struct ClusteredOpportunityMap: UIViewRepresentable {
    let snapshot: OpportunityMapSnapshot
    let revision: Int
    let resetRevision: Int
    @Binding var selectedVenueID: String?
    let colorScheme: ColorScheme
    let reduceMotion: Bool
    let language: AppLanguage
    let venueTitle: (OpportunityMapVenue) -> String
    let clusterTitle: (Int, Int) -> String
    let selectCoincidentVenues: ([String]) -> Void
    let clearCoincidentVenues: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> MKMapView {
        let map = MKMapView()
        let configuration = MKStandardMapConfiguration(elevationStyle: .realistic)
        configuration.pointOfInterestFilter = .excludingAll
        map.preferredConfiguration = configuration
        map.isPitchEnabled = true
        map.isRotateEnabled = true
        map.showsCompass = false
        map.register(OpportunityMapMarker.self, forAnnotationViewWithReuseIdentifier: "venue")
        map.register(OpportunityMapMarker.self, forAnnotationViewWithReuseIdentifier: MKMapViewDefaultClusterAnnotationViewReuseIdentifier)
        map.delegate = context.coordinator
        context.coordinator.addControls(to: map)
        return map
    }

    func updateUIView(_ map: MKMapView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.update(map)
    }

    static func dismantleUIView(_ map: MKMapView, coordinator: Coordinator) {
        map.delegate = nil
    }

    @MainActor
    final class Coordinator: NSObject, MKMapViewDelegate {
        var parent: ClusteredOpportunityMap
        private var displayedRevision: Int?
        private var displayedLanguage: AppLanguage?
        private var displayedResetRevision: Int?
        private var focusedVenueID: String?
        private var annotations: [String: OpportunityVenueAnnotation] = [:]
        private weak var map: MKMapView?
        private let pitchButton = UIButton(type: .system)
        private var applyingUpdate = false

        init(_ parent: ClusteredOpportunityMap) { self.parent = parent }

        func addControls(to map: MKMapView) {
            self.map = map
            var appearance = UIButton.Configuration.filled()
            appearance.baseBackgroundColor = .secondarySystemBackground
            appearance.baseForegroundColor = UIColor(Brand.lake)
            appearance.cornerStyle = .capsule
            pitchButton.configuration = appearance
            pitchButton.addTarget(self, action: #selector(togglePitch), for: .touchUpInside)
            let compass = MKCompassButton(mapView: map)
            compass.compassVisibility = .visible
            let scale = MKScaleView(mapView: map)
            scale.scaleVisibility = .adaptive
            for control in [pitchButton, compass, scale] {
                control.translatesAutoresizingMaskIntoConstraints = false
                map.addSubview(control)
            }
            NSLayoutConstraint.activate([
                pitchButton.topAnchor.constraint(equalTo: map.safeAreaLayoutGuide.topAnchor, constant: 8),
                pitchButton.trailingAnchor.constraint(equalTo: map.safeAreaLayoutGuide.trailingAnchor, constant: -8),
                pitchButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 44),
                pitchButton.heightAnchor.constraint(equalToConstant: 44),
                compass.topAnchor.constraint(equalTo: pitchButton.bottomAnchor, constant: 8),
                compass.centerXAnchor.constraint(equalTo: pitchButton.centerXAnchor),
                compass.widthAnchor.constraint(equalToConstant: 44),
                compass.heightAnchor.constraint(equalToConstant: 44),
                scale.topAnchor.constraint(equalTo: map.safeAreaLayoutGuide.topAnchor, constant: 8),
                scale.leadingAnchor.constraint(equalTo: map.safeAreaLayoutGuide.leadingAnchor, constant: 8),
                scale.trailingAnchor.constraint(lessThanOrEqualTo: pitchButton.leadingAnchor, constant: -8)
            ])
            updatePitchLabel(map)
        }

        func update(_ map: MKMapView) {
            applyingUpdate = true
            defer { applyingUpdate = false }
            map.overrideUserInterfaceStyle = parent.colorScheme == .dark ? .dark : .light
            let newRecords = displayedRevision != parent.revision
            let newLabels = displayedLanguage != parent.language
            if newRecords || newLabels {
                map.removeAnnotations(Array(annotations.values))
                annotations = Dictionary(uniqueKeysWithValues: parent.snapshot.venues.map { venue in
                    let value = OpportunityVenueAnnotation(venue: venue, title: parent.venueTitle(venue))
                    return (venue.id, value)
                })
                map.addAnnotations(Array(annotations.values))
                displayedRevision = parent.revision
                displayedLanguage = parent.language
                focusedVenueID = nil
            }
            let cameraWasReset = newRecords || displayedResetRevision != parent.resetRevision
            if cameraWasReset {
                displayedResetRevision = parent.resetRevision
                if let viewport = parent.snapshot.viewport {
                    let camera = MKMapCamera(lookingAtCenter: CLLocationCoordinate2D(latitude: viewport.latitude, longitude: viewport.longitude),
                                             fromDistance: viewport.distance, pitch: viewport.pitch, heading: -12)
                    map.setCamera(camera, animated: false)
                }
            }
            if let id = parent.selectedVenueID, (cameraWasReset || id != focusedVenueID), let annotation = annotations[id] {
                focusedVenueID = id
                let camera = MKMapCamera(lookingAtCenter: annotation.coordinate, fromDistance: 2_400, pitch: 55, heading: -12)
                map.setCamera(camera, animated: !parent.reduceMotion)
                map.selectAnnotation(annotation, animated: !parent.reduceMotion)
            } else if parent.selectedVenueID == nil, focusedVenueID != nil {
                focusedVenueID = nil
                for annotation in map.selectedAnnotations { map.deselectAnnotation(annotation, animated: false) }
            }
            updatePitchLabel(map)
        }

        func mapView(_ mapView: MKMapView, viewFor annotation: any MKAnnotation) -> MKAnnotationView? {
            if annotation is MKUserLocation { return nil }
            let isCluster = annotation is MKClusterAnnotation
            let identifier = isCluster ? MKMapViewDefaultClusterAnnotationViewReuseIdentifier : "venue"
            let view = mapView.dequeueReusableAnnotationView(withIdentifier: identifier, for: annotation) as! OpportunityMapMarker
            view.annotation = annotation
            view.clusteringIdentifier = isCluster ? nil : "gta-physical-venues"
            view.collisionMode = .circle
            view.displayPriority = isCluster ? .required : .defaultHigh
            view.canShowCallout = false
            view.markerTintColor = UIColor(Brand.lake)
            view.titleVisibility = .adaptive
            view.subtitleVisibility = .hidden
            view.glyphText = nil
            view.glyphImage = nil
            if let cluster = annotation as? MKClusterAnnotation {
                view.glyphText = "\(cluster.memberAnnotations.count)"
            } else if let venue = annotation as? OpportunityVenueAnnotation {
                view.glyphImage = UIImage(systemName: venue.eventCount > 1 ? "square.stack.3d.up.fill" : "mappin")
            }
            view.accessibilityLabel = annotation.title ?? nil
            view.accessibilityTraits.insert(.button)
            return view
        }

        func mapView(_ mapView: MKMapView, clusterAnnotationForMemberAnnotations members: [any MKAnnotation]) -> MKClusterAnnotation {
            let cluster = MKClusterAnnotation(memberAnnotations: members)
            let eventCount = members.compactMap { $0 as? OpportunityVenueAnnotation }.reduce(0) { $0 + $1.eventCount }
            cluster.title = parent.clusterTitle(members.count, eventCount)
            return cluster
        }

        func mapView(_ mapView: MKMapView, didSelect view: MKAnnotationView) {
            guard !applyingUpdate else { return }
            if let cluster = view.annotation as? MKClusterAnnotation {
                let members = cluster.memberAnnotations.compactMap { $0 as? OpportunityVenueAnnotation }
                guard let first = members.first else { return }
                let coincident = members.allSatisfy {
                    $0.coordinate.latitude == first.coordinate.latitude && $0.coordinate.longitude == first.coordinate.longitude
                }
                // Different source addresses at one coordinate remain separate venues.
                // They cannot be separated by zoom, so expose every real venue's rows.
                let revision = parent.revision
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.parent.revision == revision else { return }
                    self.parent.selectedVenueID = nil
                    if coincident { self.parent.selectCoincidentVenues(members.map(\.venueID)) }
                    else { self.parent.clearCoincidentVenues() }
                }
                mapView.showAnnotations(cluster.memberAnnotations, animated: !parent.reduceMotion)
                mapView.deselectAnnotation(cluster, animated: false)
            } else if let venue = view.annotation as? OpportunityVenueAnnotation {
                let revision = parent.revision
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.parent.revision == revision else { return }
                    self.parent.clearCoincidentVenues()
                    self.parent.selectedVenueID = venue.venueID
                }
            }
        }

        func mapView(_ mapView: MKMapView, regionDidChangeAnimated animated: Bool) { updatePitchLabel(mapView) }

        @objc private func togglePitch() {
            guard let map else { return }
            let camera = map.camera.copy() as! MKMapCamera
            camera.pitch = map.camera.pitch > 1 ? 0 : 55
            map.setCamera(camera, animated: !parent.reduceMotion)
            updatePitchLabel(map)
        }

        private func updatePitchLabel(_ map: MKMapView) {
            let target = map.camera.pitch > 1 ? "2D" : "3D"
            pitchButton.setTitle(target, for: .normal)
            pitchButton.accessibilityLabel = target
        }
    }
}

private final class OpportunityVenueAnnotation: NSObject, MKAnnotation {
    let venueID: String
    let coordinate: CLLocationCoordinate2D
    let title: String?
    let eventCount: Int

    init(venue: OpportunityMapVenue, title: String) {
        venueID = venue.id
        coordinate = CLLocationCoordinate2D(latitude: venue.latitude, longitude: venue.longitude)
        self.title = title
        eventCount = venue.opportunities.count
        super.init()
    }
}

private final class OpportunityMapMarker: MKMarkerAnnotationView {
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        let target = bounds.insetBy(dx: -max(0, (44 - bounds.width) / 2), dy: -max(0, (44 - bounds.height) / 2))
        return target.contains(point)
    }
}

private struct SaveNamedSearchSheet: View {
    @Environment(\.appStorageAccess) private var storageAccess
    var onSaved: () -> Void = {}
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @EnvironmentObject private var session: SessionStore
    @EnvironmentObject private var store: OpportunityStore
    @State private var name = ""
    @State private var saving = false
    @State private var failed = false
    @State private var alertsEnabled = false
    @State private var persistedSearchID: UUID?
    @State private var savedButAlertsFailed = false

    var body: some View {
        NavigationStack {
            Form {
                Section(session.text("filterName")) {
                    TextField(session.text("filterName"), text: $name)
                        .textInputAutocapitalization(.sentences)
                        .accessibilityIdentifier("saved-search-name")
                }
                Section(session.text("filters")) {
                    Text(NamedSearchSummary.text(NamedSearchCriteria(query: store.query, mode: store.mode, filters: store.filters), session: session))
                        .fixedSize(horizontal: false, vertical: true)
                }
                Section {
                    Toggle(session.text("savedFilterAlertToggle"), isOn: $alertsEnabled)
                        .accessibilityIdentifier("save-filter-alerts")
                        .disabled(!storageAccess.allowsPersistentChanges || saving)
                } footer: {
                    Text(session.text("savedFilterAlertExplanation"))
                }
                if store.activeSavedSearchID != nil || saving || failed || savedButAlertsFailed {
                    Section {
                        if store.activeSavedSearchID != nil {
                            Button(session.text("saveAsNew")) { save(updating: nil) }
                                .disabled(!canSave || persistedSearchID != nil)
                        }
                        if saving { ProgressView() }
                        if savedButAlertsFailed {
                            Text(session.text("filterSavedAlertsOff")).font(.headline)
                            Text(store.notificationStatusMessage ?? session.text("notificationSaveError"))
                                .foregroundStyle(Brand.coral).fixedSize(horizontal: false, vertical: true)
                        } else if failed {
                            Text(store.savedSearchError ?? session.text("savedSearchWriteError")).foregroundStyle(Brand.coral)
                        }
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Brand.contentCanvas(for: colorScheme))
#if DEBUG
            .safeAreaInset(edge: .bottom) {
                if AppRuntime.isFrontendLayoutReview {
                    Text(session.text("layoutReviewBanner"))
                        .font(PortfolioTypography.caption.weight(.semibold))
                        .frame(maxWidth: .infinity).padding(8)
                        .foregroundStyle(Brand.navy).background(Brand.sun)
                }
            }
#endif
            .navigationTitle(saveTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: { Image(systemName: "xmark") }
                        .accessibilityLabel(session.text("done"))
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        save(updating: store.activeSavedSearchID)
                    } label: {
                        Label(saveTitle, systemImage: "checkmark")
                            .labelStyle(.iconOnly)
                    }
                    .disabled(!canSave)
                    .accessibilityIdentifier("confirm-save-search")
                }
            }
            .onAppear {
                if let id = store.activeSavedSearchID, let search = store.savedSearches.first(where: { $0.id == id }) {
                    name = search.name
                    alertsEnabled = store.savedFilterAlertsEnabled(id)
                }
#if DEBUG
                if AppRuntime.isFrontendLayoutReview {
                    if store.activeSavedSearchID == nil { name = "Sample: Weekend science" }
                    let arguments = ProcessInfo.processInfo.arguments
                    if let index = arguments.firstIndex(of: "-runtime-ready-nonce"), arguments.indices.contains(index + 1), UUID(uuidString: arguments[index + 1]) != nil {
                        FileHandle.standardOutput.write(Data(("GTA_NAMED_SEARCH_SHEET_READY " + arguments[index + 1] + "\n").utf8))
                    }
                }
#endif
            }
        }
    }

    private var saveTitle: String {
        session.text(store.activeSavedSearchID == nil ? "saveSearch" : "updateSearch")
    }

    private var canSave: Bool {
        storageAccess.allowsPersistentChanges && !saving &&
            !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && name.count <= 80
    }

    private func save(updating id: UUID?) {
        guard canSave else { return }
        saving = true
        Task {
            defer { saving = false }
            let saved = await store.saveNamedSearch(name: name, updating: persistedSearchID ?? id)
            if saved {
                guard let savedID = store.activeSavedSearchID else { failed = true; return }
                persistedSearchID = savedID
                guard await store.setSavedFilterAlerts(savedID, enabled: alertsEnabled) else {
                    savedButAlertsFailed = true
                    return
                }
                savedButAlertsFailed = false
                onSaved()
                dismiss()
            } else { failed = true }
        }
    }
}


/// System controls keep the same interaction, text scaling and accessibility
/// treatment as the app's other native forms. Opening this screen never prompts.
struct OpportunityAlertsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.appStorageAccess) private var storageAccess
    @EnvironmentObject private var session: SessionStore
    @EnvironmentObject private var store: OpportunityStore

    private enum Route: Hashable {
        case summary
        case details(Opportunity)
    }
    @State private var path: [Route]

    init(opensLatestSummary: Bool = false) {
        _path = State(initialValue: opensLatestSummary ? [.summary] : [])
    }

    private var preferencesDisabled: Bool {
        !storageAccess.allowsPersistentChanges || store.isUpdatingNotificationPreferences
    }

    private var reminderTime: Date {
        Calendar.current.date(from: DateComponents(year: 2001, month: 1, day: 1,
            hour: store.notificationPreferences.hour, minute: store.notificationPreferences.minute)) ?? .now
    }

    var body: some View {
        NavigationStack(path: $path) {
            Form {
                if let digest = store.latestNotificationDigest {
                    Section {
                        NavigationLink(value: Route.summary) {
                            digestHeading(digest)
                        }
                        .accessibilityIdentifier("latest-event-summary")
                    } header: { Text(session.text("latestEventSummary")) }
                }
                Section {
                    Toggle(session.text("dailyReminder"), isOn: Binding(
                        get: { store.notificationPreferences.dailyEnabled },
                        set: { enabled in
                            Task { _ = await store.setDailyReminder(enabled: enabled,
                                hour: store.notificationPreferences.hour, minute: store.notificationPreferences.minute) }
                        }))
                        .accessibilityIdentifier("daily-reminder-toggle")
                    if store.notificationPreferences.dailyEnabled {
                        DatePicker(session.text("reminderTime"), selection: Binding(
                            get: { reminderTime },
                            set: { date in
                                let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
                                Task { _ = await store.setDailyReminder(enabled: true, hour: parts.hour ?? 9, minute: parts.minute ?? 0) }
                            }), displayedComponents: .hourAndMinute)
                    }
                } footer: { Text(session.text("dailyReminderExplanation")) }
                .disabled(preferencesDisabled)
                Section {
                    Toggle(session.text("generalEventAlerts"), isOn: Binding(
                        get: { store.notificationPreferences.generalEnabled },
                        set: { enabled in Task { _ = await store.setGeneralEventAlerts(enabled: enabled) } }
                    ))
                    .accessibilityIdentifier("general-event-alert-toggle")
                } footer: { Text(session.text("generalEventAlertExplanation")) }
                .disabled(preferencesDisabled)
                Section {
                    if store.savedSearches.isEmpty {
                        Text(session.text("saveFilterForAlerts"))
                    }
                    ForEach(store.savedSearches) { saved in
                        Toggle(isOn: Binding(
                            get: { store.savedFilterAlertsEnabled(saved.id) },
                            set: { enabled in Task { _ = await store.setSavedFilterAlerts(saved.id, enabled: enabled) } })) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(saved.name).fixedSize(horizontal: false, vertical: true)
                                Text(NamedSearchSummary.text(saved.criteria, session: session))
                                    .font(.caption).foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .accessibilityIdentifier("saved-filter-alert-" + saved.id.uuidString)
                    }
                } header: { Text(session.text("mySavedSearches")) }
                  footer: { Text(session.text("savedFilterAlertExplanation")) }
                .disabled(preferencesDisabled)
                if store.latestNotificationDigest == nil {
                    Section {
                        Text(session.text("eventAlertSummaryEmpty"))
                            .foregroundStyle(.secondary)
                    } header: { Text(session.text("latestEventSummary")) }
                }
                if let message = store.notificationStatusMessage {
                    Section { Text(message).foregroundStyle(Brand.coral).fixedSize(horizontal: false, vertical: true) }
                }
                Section {
                    Button(session.text("notificationSystemSettings")) {
                        if let url = URL(string: UIApplication.openNotificationSettingsURLString) { openURL(url) }
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Brand.contentCanvas(for: colorScheme))
            .navigationDestination(for: Route.self) { route in
                switch route {
                case .summary: latestSummary
                case .details(let opportunity): OpportunityDetailView(opportunity: opportunity)
                }
            }
            .navigationTitle(session.text("alerts"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(session.text("done")) { dismiss() }
                        .frame(minWidth: 60, minHeight: 44)
                        .accessibilityIdentifier("alerts-done")
                }
            }
        }
    }

    private func digestHeading(_ digest: OpportunityAlertDigest) -> some View {
        VStack(alignment: .leading, spacing: AppSpacing.xSmall) {
            Text(session.text("eventAlertSummaryCount").replacingOccurrences(
                of: "{count}", with: digest.totalCount.formatted(.number.locale(Locale(identifier: session.language.localeIdentifier)))
            ))
            .font(PortfolioTypography.headline)
            Text(digest.generatedAt, format: .dateTime.year().month().day().hour().minute())
                .font(PortfolioTypography.subheadline)
                .foregroundStyle(.secondary)
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }

    private var latestSummary: some View {
        List {
            if let digest = store.latestNotificationDigest {
                digestHeading(digest)
                ForEach(digest.entries) { entry in
                    if let opportunity = store.notificationOpportunity(id: entry.id) {
                        NavigationLink(value: Route.details(opportunity)) {
                            eventLabel(entry, opportunity: opportunity)
                        }
                        .accessibilityIdentifier("alert-event-" + entry.id)
                    } else {
                        eventLabel(entry, opportunity: nil)
                    }
                }
            } else {
                Text(session.text("eventAlertSummaryEmpty"))
            }
        }
        .scrollContentBackground(.hidden)
        .background(Brand.contentCanvas(for: colorScheme))
        .navigationTitle(session.text("latestEventSummary"))
        .navigationBarTitleDisplayMode(.inline)
    }

    private func eventLabel(_ entry: OpportunityAlertDigest.Entry, opportunity: Opportunity?) -> some View {
        let input = ListingTranslationInput(listingID: entry.id, field: "title",
                                           source: opportunity?.title ?? entry.title,
                                           sourceHint: opportunity?.description)
        let hasLocalizedTitle = opportunity.map {
            !$0.localizedTitle(language: session.language).utf8.elementsEqual($0.title.utf8)
                || store.preparedText(for: $0, locale: session.language) != nil
        } ?? false
        return VStack(alignment: .leading, spacing: AppSpacing.xSmall) {
            Text(opportunity.map { store.title(for: $0, session: session) } ?? session.translatedText(for: input))
                .font(PortfolioTypography.headline)
                .modifier(VisibleListingTranslationDemand(inputs: hasLocalizedTitle ? [] : [input]))
            if entry.isGeneral {
                Label(session.text("newFind"), systemImage: "sparkle")
                    .font(PortfolioTypography.subheadline)
            }
            if !entry.filterNames.isEmpty {
                let names = entry.filterNames.formatted(.list(type: .and).locale(Locale(identifier: session.language.localeIdentifier)))
                Text(session.text("eventAlertMatchedFilters").replacingOccurrences(of: "{filters}", with: names))
                    .font(PortfolioTypography.subheadline)
            }
            if opportunity == nil {
                Text(session.text("eventAlertDetailsUnavailable"))
                    .font(PortfolioTypography.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, AppSpacing.xSmall)
        .accessibilityElement(children: .combine)
    }
}
