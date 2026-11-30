import Accessibility
import SwiftData
import SwiftUI

enum AppTab: Hashable, CaseIterable {
    case home
    case opportunities
    case highSchool
    case support
    case account

    init?(url: URL) {
        let target = [url.host, url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))]
            .compactMap { $0 }
            .first { !$0.isEmpty }?
            .lowercased()

        switch target {
        case "home":
            self = .home
        case "opportunities", "hunt", "search":
            self = .opportunities
        case "high-school", "highschool", "school":
            self = .highSchool
        case "support", "feedback", "submit":
            self = .support
        case "account", "settings":
            self = .account
        default:
            return nil
        }
    }

    static var launchDefault: AppTab {
        let arguments = ProcessInfo.processInfo.arguments.map { $0.lowercased() }
        if arguments.contains("-start-opportunities") {
            return .opportunities
        }
        if arguments.contains("-start-high-school") {
            return .highSchool
        }
        if arguments.contains("-start-support") {
            return .support
        }
        if arguments.contains("-start-account") {
            return .account
        }
        return .home
    }

    var titleKey: String {
        switch self {
        case .home: "home"
        case .opportunities: "browse"
        case .highSchool: "highSchool"
        case .support: "support"
        case .account: "account"
        }
    }

    var artworkAssetName: String {
        switch self {
        case .home: "gta_home_compact"
        case .opportunities: "gta_explore_compact"
        case .highSchool: "gta_school_compact"
        case .support: "gta_support_compact"
        case .account: "gta_profile_compact"
        }
    }

    var symbolName: String {
        switch self {
        case .home: "house.fill"
        case .opportunities: "magnifyingglass"
        case .highSchool: "graduationcap.fill"
        case .support: "plus.message.fill"
        case .account: "person.crop.circle.fill"
        }
    }
}

enum AppLaunchConfiguration {
    static let screenshotQueryEnvironmentKey = "GTA_FREE_STEM_SCREENSHOT_QUERY"
    static let screenshotModeEnvironmentKey = "GTA_FREE_STEM_SCREENSHOT_MODE"
    static let screenshotReadyNonceEnvironmentKey = "GTA_FREE_STEM_SCREENSHOT_READY_NONCE"
    static let screenshotReadyMarkerFilename = "gta-free-stem-screenshot-ready"
    static let screenshotModeArgument = "-screenshot-mode"
    static let screenshotReadyNonceArgument = "-screenshot-ready-nonce"

    static func screenshotQuery(arguments: [String], environment: [String: String] = [:]) -> String? {
        if let optionIndex = arguments.firstIndex(where: { $0.caseInsensitiveCompare("-screenshot-query") == .orderedSame }),
           arguments.indices.contains(optionIndex + 1),
           let query = normalizedScreenshotQuery(arguments[optionIndex + 1]) {
            return query
        }

        return normalizedScreenshotQuery(environment[screenshotQueryEnvironmentKey])
    }

    static var screenshotQuery: String? {
        screenshotQuery(arguments: ProcessInfo.processInfo.arguments, environment: ProcessInfo.processInfo.environment)
    }

    static func isScreenshotCapture(
        arguments: [String] = [],
        environment: [String: String] = [:]
    ) -> Bool {
        if arguments.contains(where: { $0.caseInsensitiveCompare(screenshotModeArgument) == .orderedSame }) {
            return true
        }
        guard let value = environment[screenshotModeEnvironmentKey]?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        else {
            return false
        }
        return ["1", "true", "yes"].contains(value)
    }

    static var isScreenshotCapture: Bool {
        isScreenshotCapture(
            arguments: ProcessInfo.processInfo.arguments,
            environment: ProcessInfo.processInfo.environment
        )
    }

    static func markScreenshotReady(
        _ isReady: Bool,
        arguments: [String] = ProcessInfo.processInfo.arguments,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        fileManager: FileManager = .default
    ) {
        guard isReady,
              let nonce = screenshotReadyNonce(arguments: arguments, environment: environment),
              let cachesDirectory = fileManager.urls(for: .cachesDirectory, in: .userDomainMask).first
        else {
            return
        }

#if DEBUG
        if AppRuntime.isFrontendLayoutReview {
            FileHandle.standardOutput.write(Data(("GTA_LAYOUT_REVIEW_READY " + nonce + "\n").utf8))
        }
#endif
        let marker = cachesDirectory.appendingPathComponent(screenshotReadyMarkerFilename, isDirectory: false)
        try? Data(nonce.utf8).write(to: marker, options: .atomic)
    }

    private static func normalizedScreenshotQuery(_ value: String?) -> String? {
        guard let value else { return nil }
        let query = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return query.isEmpty ? nil : query
    }

    private static func normalizedScreenshotNonce(_ value: String?) -> String? {
        guard let value else { return nil }
        let nonce = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !nonce.isEmpty, nonce.count <= 200 else { return nil }
        return nonce
    }

    private static func screenshotReadyNonce(
        arguments: [String],
        environment: [String: String]
    ) -> String? {
        if let optionIndex = arguments.firstIndex(where: {
            $0.caseInsensitiveCompare(screenshotReadyNonceArgument) == .orderedSame
        }), arguments.indices.contains(optionIndex + 1),
           let nonce = normalizedScreenshotNonce(arguments[optionIndex + 1]) {
            return nonce
        }
        return normalizedScreenshotNonce(environment[screenshotReadyNonceEnvironmentKey])
    }
}

struct ContentView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    @Environment(\.modelContext) private var modelContext
    @Environment(\.appStorageAccess) private var storageAccess
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.scenePhase) private var scenePhase
    @EnvironmentObject private var session: SessionStore
    @EnvironmentObject private var store: OpportunityStore
    @State private var selectedTab: AppTab = AppTab.launchDefault
    @State private var keyboardVisible = false
    @State private var accessibleNavigationPresented = false
    @ObservedObject private var alertRouter = OpportunityAlertRouter.shared
    @State private var showingAlerts = false
    @State private var presentedAlertRequest: OpportunityAlertRouter.Request?
    @State private var highSchoolActivities = false
    @StateObject private var youth = HighSchoolHubStore.shared

    var body: some View {
        Group {
            if usesSidebarNavigation {
                sidebarNavigation
            } else {
                tabNavigation
            }
        }
        .font(PortfolioTypography.body)
        .foregroundStyle(Brand.outline(for: colorScheme))
        .tint(Brand.actionFill(for: colorScheme))
        .accessibilityIdentifier("app-root")
        .task(id: scenePhase == .active ? alertRouter.pendingRequest : nil) {
            guard scenePhase == .active, let request = alertRouter.pendingRequest else { return }
            // Keep an open editor intact when a notification is tapped. Present
            // its summary as soon as the current sheet is dismissed.
            while !showingAlerts && RootFooterKeyboard.isPresentingModal {
                do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
            }
            guard !Task.isCancelled, alertRouter.pendingRequest == request else { return }
            presentedAlertRequest = request
            showingAlerts = true
            alertRouter.consume(request)
        }
        .sheet(isPresented: $showingAlerts) {
            OpportunityAlertsSheet(opensLatestSummary: presentedAlertRequest?.opensLatestSummary == true)
                .id(presentedAlertRequest?.id)
                .environmentObject(session)
                .environmentObject(store)
                .environment(\.layoutDirection, session.language.layoutDirection)
                .environment(\.locale, Locale(identifier: session.language.localeIdentifier))
                .dynamicTypeSize(dynamicTypeSize)
        }
        .onAppear {
#if DEBUG
            // A smoke capture must observe the real shell after the unchanged
            // launch animation hands over, rather than photographing a timer.
            let args = ProcessInfo.processInfo.arguments
            if let index = args.firstIndex(of: "-runtime-ready-nonce"),
               args.indices.contains(index + 1), UUID(uuidString: args[index + 1]) != nil {
                FileHandle.standardOutput.write(Data(("GTA_RUNTIME_SHELL_READY " + args[index + 1] + "\n").utf8))
            }
#endif
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if !storageAccess.allowsPersistentChanges {
                StorageRecoveryBanner()
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.20), value: selectedTab)
        .onChange(of: accessibilityStatus) { oldStatus, newStatus in
            guard voiceOverEnabled,
                  oldStatus != newStatus,
                  let message = accessibilityAnnouncement(for: newStatus)
            else { return }

            // Announcements describe asynchronous updates without moving the
            // VoiceOver cursor away from the control the person is using.
            AccessibilityNotification.Announcement(message).post()
        }
        .onChange(of: selectedTab) { _, newTab in
            keyboardVisible = false
            configureStore(for: newTab)
        }
        .onOpenURL { url in
            guard let tab = AppTab(url: url) else { return }
            if tab == .highSchool { highSchoolActivities = Self.opensSchoolActivities(url) }
            selectedTab = tab
            configureStore(for: tab)
        }
        .task {
            guard !AppRuntime.isRunningTests else { return }
            applyScreenshotConfigurationIfNeeded()
            if AppLaunchConfiguration.isScreenshotCapture {
                if selectedTab == .highSchool && !highSchoolActivities { return }
                // App Store capture uses the exact release UI with app-owned,
                // clearly labelled sample content. Static marketing images
                // cannot carry third-party providers' required clickable links.
                // Browse destinations own their readiness signal because their
                // surface mode and query must be applied before capture.
                if selectedTab != .opportunities && selectedTab != .highSchool {
                    let isReady = await store.prepareScreenshotSnapshot()
                    AppLaunchConfiguration.markScreenshotReady(isReady)
                }
            } else {
                // AppWindowContent prepares the local snapshot before handing
                // off. Only the cold-launch live refresh remains.
                await store.refresh(cache: persistenceContext)
            }
        }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active,
                  !AppRuntime.isRunningTests,
                  !AppLaunchConfiguration.isScreenshotCapture
            else { return }
            Task { await store.refreshIfStale(cache: persistenceContext) }
        }
    }

    private var tabNavigation: some View {
        // TabView owns a UIKit-backed navigation hierarchy. Give its pages their
        // actual available height instead of overlaying the custom footer via
        // a parent safe-area inset, which left the guide's last controls covered.
        VStack(spacing: 0) {
            TabView(selection: $selectedTab) {
                ForEach(AppTab.allCases, id: \.self) { tab in
                    tabContent(for: tab)
                        .toolbar(.hidden, for: .tabBar)
                        .tabItem {
                            Label {
                                Text(session.text(tab.titleKey))
                            } icon: {
                                PortfolioArtwork.tabImage(
                                    tab.artworkAssetName,
                                    scheme: colorScheme,
                                    fallbackSystemImage: tab.symbolName
                                )
                            }
                        }
                        .tag(tab)
                }
            }
            if !keyboardVisible {
                if dynamicTypeSize >= .accessibility3 {
                    accessibleFooterNavigation
                } else {
                    footerNavigation
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { notification in
            // A sheet owns its keyboard. Changing the underlying TabView's
            // footer at the same time perturbs its layout during keyboard input.
            if !keyboardVisible && RootFooterKeyboard.isPresentingModal { return }
            if let frame = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect {
                keyboardVisible = frame.height > 0
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            // A keyboard may begin on the main page before a sheet opens.
            // Always restore the footer when it hides, including that transition.
            keyboardVisible = false
        }
    }

    /// A compact trigger leaves room for content at the largest text sizes.
    /// The native sheet retains fully labeled, independently accessible choices.
    private var accessibleFooterNavigation: some View {
        VStack(spacing: 0) {
            Button { accessibleNavigationPresented = true } label: {
                HStack(spacing: 10) {
                    footerIcon(for: selectedTab)
                    Text(session.text(selectedTab.titleKey))
                        .font(PortfolioTypography.caption.weight(.semibold))
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.up.chevron.down")
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                .foregroundStyle(Brand.outline(for: colorScheme))
                .background(Brand.selectionFill(for: colorScheme), in: RoundedRectangle(cornerRadius: AppRadius.control))
                .overlay(RoundedRectangle(cornerRadius: AppRadius.control).strokeBorder(Brand.surfaceStroke(for: colorScheme), lineWidth: 1.5))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(session.text(selectedTab.titleKey))
            .accessibilityHint(session.text("chooseTabHint"))
            .accessibilityIdentifier("tab-navigation-menu")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Brand.cardFill(for: colorScheme).ignoresSafeArea(edges: .bottom))
        .overlay(alignment: .top) {
            Rectangle().fill(Brand.surfaceStroke(for: colorScheme)).frame(height: 1)
        }
        .accessibilityElement(children: .contain)
        .sheet(isPresented: $accessibleNavigationPresented) {
            NavigationStack {
                ScrollView {
                    VStack(spacing: 8) {
                        ForEach(AppTab.allCases, id: \.self) { tab in
                            Button {
                                selectPrimaryTab(tab)
                                accessibleNavigationPresented = false
                            } label: {
                                HStack(spacing: 12) {
                                    footerIcon(for: tab)
                                    Text(session.text(tab.titleKey))
                                        .font(PortfolioTypography.body)
                                        .fixedSize(horizontal: false, vertical: true)
                                    Spacer(minLength: 0)
                                    if selectedTab == tab {
                                        Image(systemName: "checkmark")
                                            .accessibilityHidden(true)
                                    }
                                }
                                .padding(12)
                                .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                                .foregroundStyle(Brand.outline(for: colorScheme))
                                .background(selectedTab == tab ? Brand.selectionFill(for: colorScheme) : Brand.cardFill(for: colorScheme), in: RoundedRectangle(cornerRadius: AppRadius.control))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(session.text(tab.titleKey))
                            .accessibilityAddTraits(selectedTab == tab ? .isSelected : [])
                            .accessibilityIdentifier("tab-\(tab.titleKey)")
                        }
                    }.padding(20)
                }
                .accessibilityIdentifier("navigation-choices")
                .accessibilityElement(children: .contain)
                .background(StorybookBackground())
                .navigationTitle(session.text(selectedTab.titleKey))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button(session.text("done")) { accessibleNavigationPresented = false }
                            .accessibilityIdentifier("navigation-done")
                    }
                }
            }
            .environment(\.layoutDirection, session.language.layoutDirection)
            .environment(\.locale, Locale(identifier: session.language.localeIdentifier))
        }
    }

    private var footerColumnCount: Int {
        if dynamicTypeSize >= .accessibility3 { return 1 }
        if dynamicTypeSize.isAccessibilitySize { return 2 }
        if dynamicTypeSize > .large { return 3 }
        return 5
    }

    private var footerNavigation: some View {
        LazyVGrid(
            columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: footerColumnCount),
            spacing: 8
        ) {
            ForEach(AppTab.allCases, id: \.self) { tab in
                Button {
                    selectPrimaryTab(tab)
                } label: {
                    Group {
                        if footerColumnCount <= 2 {
                            HStack(spacing: 8) {
                                footerIcon(for: tab)
                                footerTitle(for: tab)
                                Spacer(minLength: 0)
                            }
                        } else {
                            VStack(spacing: 4) {
                                footerIcon(for: tab)
                                footerTitle(for: tab)
                            }
                        }
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 6)
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .foregroundStyle(Brand.outline(for: colorScheme))
                    .background {
                        RoundedRectangle(cornerRadius: AppRadius.control)
                            .fill(selectedTab == tab ? Brand.selectionFill(for: colorScheme) : Brand.cardFill(for: colorScheme))
                    }
                    .overlay {
                        RoundedRectangle(cornerRadius: AppRadius.control)
                            .strokeBorder(selectedTab == tab ? Brand.surfaceStroke(for: colorScheme) : .clear, lineWidth: 1.5)
                    }
                    .contentShape(RoundedRectangle(cornerRadius: AppRadius.control))
                }
                .buttonStyle(PortfolioFooterPressStyle())
                .accessibilityLabel(session.text(tab.titleKey))
                .accessibilityAddTraits(selectedTab == tab ? .isSelected : [])
                .accessibilityIdentifier("tab-\(tab.titleKey)")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Brand.cardFill(for: colorScheme).ignoresSafeArea(edges: .bottom))
        .overlay(alignment: .top) {
            Rectangle().fill(Brand.surfaceStroke(for: colorScheme)).frame(height: 1)
        }
        .accessibilityElement(children: .contain)
    }

    private func footerIcon(for tab: AppTab) -> some View {
        PortfolioArtwork.tabImage(tab.artworkAssetName, scheme: colorScheme, fallbackSystemImage: tab.symbolName)
            .frame(width: 26, height: 26)
            .accessibilityHidden(true)
    }

    private func footerTitle(for tab: AppTab) -> some View {
        Text(session.text(tab.titleKey))
            .font(PortfolioTypography.caption.weight(selectedTab == tab ? .semibold : .regular))
            .multilineTextAlignment(footerColumnCount <= 2 ? .leading : .center)
            .lineLimit(footerColumnCount > 2 ? 1 : nil)
            .allowsTightening(footerColumnCount > 2)
            .minimumScaleFactor(footerColumnCount > 2 ? 0.75 : 1)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var sidebarNavigation: some View {
        NavigationSplitView {
            List {
                Section(Brand.compactName) {
                    ForEach(AppTab.allCases, id: \.self) { tab in
                        Button {
                            selectPrimaryTab(tab)
                        } label: {
                            Label {
                                Text(session.text(tab.titleKey))
                            } icon: {
                                PortfolioArtwork.tabImage(
                                    tab.artworkAssetName,
                                    scheme: colorScheme,
                                    fallbackSystemImage: tab.symbolName
                                )
                            }
                                .font(PortfolioTypography.body.weight(selectedTab == tab ? .semibold : .regular))
                                .foregroundStyle(
                                    selectedTab == tab
                                        ? Brand.actionFill(for: session.colorScheme ?? .light)
                                        : .primary
                                )
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(
                            selectedTab == tab
                                ? Brand.selectionFill(for: session.colorScheme ?? .light)
                                : Color.clear
                        )
                        .accessibilityAddTraits(selectedTab == tab ? .isSelected : [])
                    }
                }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)
            .background(Brand.canvas(for: session.colorScheme ?? .light))
            .navigationTitle(Brand.compactName)
        } detail: {
            tabContent(for: selectedTab)
        }
        .navigationSplitViewStyle(.balanced)
    }

    @ViewBuilder
    private func tabContent(for tab: AppTab) -> some View {
        switch tab {
        case .home:
            HomeView(selectedTab: $selectedTab, onOpenSchoolActivities: { highSchoolActivities = true })
        case .opportunities:
            BrowseView(surface: .opportunities)
        case .highSchool:
            if highSchoolActivities {
                BrowseView(surface: .highSchool, onReturnToHub: { highSchoolActivities = false })
            } else {
                HighSchoolHubView(youth: youth) {
                    highSchoolActivities = true
                    configureStore(for: .highSchool)
                }
            }
        case .support:
            SubmitView()
        case .account:
            if AppRuntime.isFrontendSavedLayoutReview {
                SavedView()
            } else {
                SettingsView(youth: youth)
            }
        }
    }

    private var usesSidebarNavigation: Bool {
        #if targetEnvironment(macCatalyst)
        true
        #else
        horizontalSizeClass == .regular
        #endif
    }

    private var accessibilityStatus: OpportunityAccessibilityStatus {
        guard selectedTab == .home || selectedTab == .opportunities || (selectedTab == .highSchool && highSchoolActivities) else {
            return .inactive
        }
        if store.isLoading {
            return .loading
        }
        if let errorMessage = store.errorMessage {
            return .error(errorMessage)
        }
        if store.huntPhase == .offline {
            return .offline(resultCount: store.opportunities.count)
        }
        return .results(count: store.opportunities.count)
    }

    private func accessibilityAnnouncement(for status: OpportunityAccessibilityStatus) -> String? {
        switch status {
        case .inactive:
            nil
        case .loading:
            session.text("huntingNow")
        case let .error(message):
            message
        case let .offline(resultCount):
            "\(session.text("offlinePreview")). \(localizedResultCount(resultCount))"
        case let .results(count):
            localizedResultCount(count)
        }
    }

    private var persistenceContext: ModelContext? {
        storageAccess.allowsPersistentChanges ? modelContext : nil
    }

    private func localizedResultCount(_ count: Int) -> String {
        OpportunityResultCountText.string(count, language: session.language)
    }

    private func selectPrimaryTab(_ tab: AppTab) {
        if tab == .highSchool { highSchoolActivities = false }
        selectedTab = tab
    }

    /// Plain School URLs open the hub; explicit activity URLs retain the legacy browser.
    static func opensSchoolActivities(_ url: URL) -> Bool {
        url.pathComponents.contains("activities") || URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.contains(where: { $0.name == "view" && $0.value == "activities" }) == true
    }

    private func configureStore(for tab: AppTab) {
        guard tab != .highSchool || highSchoolActivities else { return }
        store.mode = AppNavigationModePolicy.mode(for: tab, currentMode: store.mode)
        guard !AppLaunchConfiguration.isScreenshotCapture else { return }
        switch tab {
        case .opportunities:
            Task { await store.refreshIfStale(cache: persistenceContext) }
        case .highSchool:
            Task { await store.refreshIfStale(cache: persistenceContext) }
        case .home, .support, .account:
            break
        }
    }

    private func applyScreenshotConfigurationIfNeeded() {
        guard let screenshotQuery = AppLaunchConfiguration.screenshotQuery else { return }

        store.query = screenshotQuery
        store.mode = selectedTab == .highSchool ? .highSchool : .all
    }
}

private struct StorageRecoveryBanner: View {
    @EnvironmentObject private var session: SessionStore

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(session.text("localStorageUnavailableTitle"))
                    .font(PortfolioTypography.footnote.weight(.bold))
                Text(session.text("localStorageUnavailableMessage"))
                    .font(PortfolioTypography.caption)
            }
        } icon: {
            Image(systemName: "externaldrive.badge.exclamationmark")
                .foregroundStyle(Brand.coral)
        }
        // This banner deliberately keeps a fixed paper surface in both schemes;
        // fixed dark ink preserves critical recovery-copy contrast in dark mode.
        .foregroundStyle(Brand.ink)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, AppSpacing.standard)
        .padding(.vertical, AppSpacing.small)
        .background(Brand.cream)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(Brand.coral)
                .frame(height: 1)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("storage-read-only-notice")
    }
}

enum AppNavigationModePolicy {
    static func mode(for tab: AppTab, currentMode: SearchMode) -> SearchMode {
        switch tab {
        case .opportunities:
            return .all
        case .highSchool:
            return BrowseSurface.highSchool.modes.contains(currentMode) ? currentMode : .highSchool
        case .home, .support, .account:
            return currentMode
        }
    }
}

struct HomeView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.appStorageAccess) private var storageAccess
    @EnvironmentObject private var session: SessionStore
    @EnvironmentObject private var store: OpportunityStore
    @Binding var selectedTab: AppTab
    var onOpenSchoolActivities: (() -> Void)? = nil
    @State private var deletingSearch: NamedSavedSearch?
    @State private var deletionNotice = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    masthead
                    welcome
                    if !store.savedSearches.isEmpty { savedSearchSection }
                    topicSection
                    if !store.reviewedOrganizations.isEmpty { organizationSection }
                    if !AppRuntime.isFrontendLayoutReview && !AppLaunchConfiguration.isScreenshotCapture {
                        resourcesAtHome
                    }
                    if store.savedSearches.isEmpty { savedSearchSection }
                    if let error = store.savedSearchError {
                        Text(error).font(PortfolioTypography.callout).foregroundStyle(Brand.coral)
                    }
                    if deletionNotice {
                        Label(session.text("searchDeleted"), systemImage: "checkmark.circle")
                            .font(PortfolioTypography.callout).foregroundStyle(Brand.mutedText(for: colorScheme))
                            .accessibilityIdentifier("saved-search-deleted")
                    }
                    pathwayGrid
                    sourceFootnote
#if DEBUG
                    if ProcessInfo.processInfo.arguments.contains("-navigation-diagnostic") {
                        // One-point marker lets the test prove it reached the
                        // actual end, rather than trusting a clipped text frame.
                        Text(session.text("home"))
                            .font(.system(size: 1))
                            .foregroundStyle(.clear)
                            .accessibilityIdentifier("home-content-end")
                    }
#endif
                }
                .frame(maxWidth: 720)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 20)
                .padding(.top, 12)
                .padding(.bottom, AppSpacing.standard)
            }
            .background(Brand.contentCanvas(for: colorScheme).ignoresSafeArea())
            // Keep scrolled content behind an opaque status-bar backdrop even
            // though Home deliberately has no visible navigation bar.
            .safeAreaInset(edge: .top, spacing: 0) {
                Color.clear.frame(height: 0)
                    .background(Brand.contentCanvas(for: colorScheme).ignoresSafeArea(edges: .top))
                    .accessibilityHidden(true)
                    .allowsHitTesting(false)
            }
            .navigationTitle("")
            .toolbar(.hidden, for: .navigationBar)
            .confirmationDialog(session.text("deleteSavedSearch"), isPresented: Binding(
                get: { deletingSearch != nil }, set: { if !$0 { deletingSearch = nil } }
            ), titleVisibility: .visible) {
                Button(session.text("deleteSavedSearch"), role: .destructive) {
                    if let search = deletingSearch { Task { deletionNotice = await store.deleteNamedSearch(search.id) } }
                    deletingSearch = nil
                }
            } message: { Text(deletingSearch?.name ?? "") }
        }
    }

    private var masthead: some View {
        HStack(spacing: 12) {
            if dynamicTypeSize.isAccessibilitySize {
                BrandLogoImage(size: 64)
            } else {
                BrandLogoImage(size: 48).accessibilityHidden(true)
                Text(Brand.compactName).font(PortfolioTypography.headline.weight(.bold))
                    .foregroundStyle(Brand.outline(for: colorScheme))
            }
            Spacer(minLength: 4)
            ThemeToolbarButton(showLabel: false)
        }
    }

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(session.text("homePurpose"))
                .font(PortfolioTypography.largeTitle.weight(.bold))
                .accessibilityAddTraits(.isHeader)
            if !dynamicTypeSize.isAccessibilitySize { homeIntroduction }
            Button(action: openResults) {
                Label(session.text("browseAllActivities"), systemImage: "arrow.forward")
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(StoryButtonStyle(kind: .primary))
            .accessibilityIdentifier("home-browse-all")
            if dynamicTypeSize.isAccessibilitySize { homeIntroduction }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var homeIntroduction: some View {
        Text(session.text("mission"))
            .font(PortfolioTypography.body)
            .foregroundStyle(Brand.mutedText(for: colorScheme))
    }

    private var topicSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(session.text("exploreTopics")).font(PortfolioTypography.title2.weight(.bold))
                .foregroundStyle(Brand.outline(for: colorScheme))
                .accessibilityAddTraits(.isHeader)
            if store.homeTopics.isEmpty {
                Text(session.text(store.isLoading ? "preparingOpportunities" : "noOpportunities"))
                    .foregroundStyle(Brand.mutedText(for: colorScheme))
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: dynamicTypeSize.isAccessibilitySize ? 1 : 2), spacing: 12) {
                ForEach(store.homeTopics, id: \.self) { category in
                    Button {
                        store.beginNewSearch(category: category)
                        selectedTab = .opportunities
                    } label: {
                        VStack(alignment: .leading, spacing: 10) {
                            ActivityCategoryMark(category: category, size: 36)
                            HStack(alignment: .top, spacing: 6) {
                                Text(session.categoryName(category)).font(PortfolioTypography.headline)
                                    .fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 0)
                                Image(systemName: "arrow.up.forward").font(PortfolioTypography.caption.weight(.bold)).accessibilityHidden(true)
                            }
                        }
                        .foregroundStyle(Brand.outline(for: colorScheme))
                        .padding(16)
                        .frame(maxWidth: .infinity, minHeight: 104, alignment: .topLeading)
                        .background(Brand.topicFill(category: category, scheme: colorScheme), in: RoundedRectangle(cornerRadius: 18))
                        .contentShape(RoundedRectangle(cornerRadius: 18))
                    }
                    .buttonStyle(SpringPressButtonStyle())
                    .accessibilityIdentifier("home-topic-\(category)")
                }
            }
        }
    }

    private var organizationSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(session.text("exploreMore"))
                .font(PortfolioTypography.title2.weight(.bold))
                .accessibilityAddTraits(.isHeader)
            ForEach(store.reviewedOrganizations, id: \.self) { organization in
                pathwayRow(organization, icon: "magnifyingglass") {
                    store.beginNewSearch()
                    store.query = organization
                    store.filters.programSource = .beyondLibraries
                    selectedTab = .opportunities
                }
            }
        }
    }

    private var resourcesAtHome: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(session.text("onlineActivity"))
                .font(PortfolioTypography.title2.weight(.bold))
                .accessibilityAddTraits(.isHeader)
            resourceLink(session.text("ontarioScienceAtHome"), url: URL(string: "https://www.ontariosciencecentre.ca/science-at-home")!)
            resourceLink(session.text("torontoZooConservation"), url: URL(string: "https://www.torontozoo.com/greatlakes")!)
        }
    }

    private func resourceLink(_ title: String, url: URL) -> some View {
        Link(destination: url) {
            Label {
                Text(verbatim: title)
            } icon: {
                Image(systemName: "arrow.up.right.square")
            }
            .font(PortfolioTypography.subheadline.weight(.semibold))
            .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
            .contentShape(Rectangle())
        }
    }

    private var savedSearchSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(session.text("mySavedSearches")).font(PortfolioTypography.title2.weight(.bold))
                .foregroundStyle(Brand.outline(for: colorScheme)).accessibilityAddTraits(.isHeader)
            if store.savedSearches.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Image(systemName: "bookmark").font(PortfolioTypography.title2).foregroundStyle(Brand.lake).accessibilityHidden(true)
                    Text(session.text("savedSearchEmpty")).font(PortfolioTypography.body)
                        .foregroundStyle(Brand.mutedText(for: colorScheme))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(18)
                .background(Brand.topicFill(category: "Science & Engineering", scheme: colorScheme), in: RoundedRectangle(cornerRadius: 18))
            } else {
                ForEach(store.savedSearches) { search in
                    VStack(alignment: .leading, spacing: 12) {
                        Button {
                            Task {
                                if await store.openNamedSearch(search.id, acknowledge: storageAccess.allowsPersistentChanges) {
                                    if search.criteria.mode != .all { onOpenSchoolActivities?() }
                                    selectedTab = search.criteria.mode == .all ? .opportunities : .highSchool
                                }
                            }
                        } label: {
                            VStack(alignment: .leading, spacing: 8) {
                                HStack(alignment: .firstTextBaseline) {
                                    Text(search.name).font(PortfolioTypography.headline)
                                    Spacer(minLength: 4)
                                    Image(systemName: "arrow.forward").accessibilityHidden(true)
                                }
                                Text(NamedSearchSummary.text(search.criteria, session: session))
                                    .font(PortfolioTypography.subheadline).foregroundStyle(Brand.mutedText(for: colorScheme))
                                if let count = search.matchedCount {
                                    Text(OpportunityResultCountText.string(count, language: session.language)).font(PortfolioTypography.subheadline.weight(.semibold))
                                } else {
                                    Text(session.text("savedSearchPending")).font(PortfolioTypography.subheadline)
                                }
                                if !search.unreadIDs.isEmpty {
                                    Text(session.text("newSinceViewed").replacingOccurrences(of: "{count}", with: "\(search.unreadIDs.count)"))
                                        .font(PortfolioTypography.subheadline.weight(.semibold)).foregroundStyle(Brand.lake)
                                }
                                if let checked = search.checkedAt {
                                    Text("\(session.text("lastChecked")): \(checked.formatted(date: .abbreviated, time: .omitted))")
                                        .font(PortfolioTypography.caption).foregroundStyle(Brand.mutedText(for: colorScheme))
                                }
                            }
                            .foregroundStyle(Brand.outline(for: colorScheme))
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .fixedSize(horizontal: false, vertical: true)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(SpringPressButtonStyle())
                        .accessibilityIdentifier("open-saved-search-\(search.id)")
                        HStack {
                            if !search.unreadIDs.isEmpty {
                                Button(session.text("markRead")) { Task { await store.markNamedSearchRead(search.id) } }
                                    .frame(minHeight: 44)
                            }
                            Spacer()
                            Button(session.text("deleteSavedSearch"), role: .destructive) { deletingSearch = search }
                                .frame(minHeight: 44)
                        }
                        .font(PortfolioTypography.subheadline).disabled(!storageAccess.allowsPersistentChanges)
                        Divider()
                    }
                }
            }
        }
    }

    private var pathwayGrid: some View {
        VStack(alignment: .leading, spacing: 0) {
            if store.availableHomePathwayModes.contains(.volunteer) {
                pathwayRow(session.text("volunteerHours"), icon: "hands.sparkles") { openPathway(.volunteer) }
            }
            if store.availableHomePathwayModes.contains(.coop) {
                pathwayRow(session.text("coop"), icon: "briefcase") { openPathway(.coop) }
            }
            if store.availableHomePathwayModes.contains(.mentorship) {
                pathwayRow(session.text("mentorship"), icon: "person.2") { openPathway(.mentorship) }
            }
            pathwayRow(session.text("feedback"), icon: "bubble.left") { selectedTab = .support }
        }
    }

    private func pathwayRow(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon).font(PortfolioTypography.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
        }
        .foregroundStyle(Brand.lake).buttonStyle(SpringPressButtonStyle())
    }

    private var sourceFootnote: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(session.text("homeCatalogNote"))
            if let lastUpdated = store.lastUpdated {
                Text("\(session.text("date")): \(session.formattedDate(lastUpdated))")
                    .accessibilityIdentifier("feed-last-updated")
            }
        }
        .font(PortfolioTypography.footnote).foregroundStyle(Brand.mutedText(for: colorScheme))
        .fixedSize(horizontal: false, vertical: true)
    }

    private func openResults() {
        store.beginNewSearch()
        selectedTab = .opportunities
    }

    private func openPathway(_ mode: SearchMode) {
        store.beginNewSearch()
        store.mode = mode
        onOpenSchoolActivities?()
        selectedTab = .highSchool
    }
}

@MainActor
enum NamedSearchSummary {
    static func text(_ criteria: NamedSearchCriteria, session: SessionStore) -> String {
        var parts: [String] = []
        if !criteria.query.isEmpty { parts.append(criteria.query) }
        if criteria.filters.programSource != .all { parts.append(session.text(criteria.filters.programSource.textKey)) }
        if !criteria.filters.city.isEmpty { parts.append(criteria.filters.city) }
        if criteria.filters.category != "All" { parts.append(session.categoryName(criteria.filters.category)) }
        if !criteria.filters.age.isEmpty { parts.append("\(session.text("age")): \(criteria.filters.age)") }
        if criteria.mode != .all { parts.append(session.text(criteria.mode.textKey)) }
        if criteria.filters.region != "All" { parts.append(criteria.filters.region) }
        if criteria.filters.volunteerHours { parts.append(session.text("volunteerHours")) }
        if criteria.filters.coop { parts.append(session.text("coop")) }
        if criteria.filters.mentorship { parts.append(session.text("mentorship")) }
        if criteria.filters.scholarships { parts.append(session.categoryName("Scholarships")) }
        for support in AccessibilitySupportKind.allCases where criteria.filters.requiredSupport.contains(support.rawValue) {
            parts.append(session.text(support.textKey))
        }
        if !criteria.filters.requiredSupport.isEmpty && criteria.filters.includeSupportOnRequest {
            parts.append(session.text("supportIncludeRequests"))
        }
        if criteria.filters.hasLocation { parts.append(session.text("distanceRadius").replacingOccurrences(of: "{km}", with: "\(Int(criteria.filters.distanceKm))")) }
        return parts.isEmpty ? session.text("allCategories") : parts.joined(separator: " · ")
    }
}

private enum OpportunityAccessibilityStatus: Equatable {
    case inactive
    case loading
    case error(String)
    case offline(resultCount: Int)
    case results(count: Int)
}

enum OpportunityResultCountText {
    static func string(_ count: Int, language: AppLanguage) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.locale = Locale(identifier: language.localeIdentifier)
        let formattedCount = formatter.string(from: NSNumber(value: count)) ?? String(count)
        let key = count == 1 ? "resultCountOne" : "resultCountMany"
        return AppText.shared.string(key, language: language)
            .replacingOccurrences(of: "{count}", with: formattedCount)
    }
}

/// Keyboard notifications are app-wide, including keyboards inside sheets.
/// Keep the root footer reaction scoped to its own page's keyboard.
@MainActor
private enum RootFooterKeyboard {
    static var isPresentingModal: Bool {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .filter { $0.activationState == .foregroundActive }
        let windows = scenes.flatMap(\.windows)
            .filter { $0.isKeyWindow && !$0.isHidden && $0.windowLevel == .normal }
        // In ambiguous scene states retain the existing root keyboard behavior.
        guard windows.count == 1, let root = windows[0].rootViewController else { return false }
        return hasPresentedController(root)
    }

    private static func hasPresentedController(_ controller: UIViewController) -> Bool {
        if controller.presentedViewController != nil { return true }
        return controller.children.contains(where: hasPresentedController)
    }
}
