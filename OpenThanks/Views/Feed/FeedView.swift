import SwiftUI
import UIKit

struct FeedView: View {
    enum Scope: String, CaseIterable {
        case personal = "Personal"
        case world = "World"

        var title: String {
            switch self {
            case .personal: "My Feed"
            case .world: "World Feed"
            }
        }
    }

    @Binding var path: NavigationPath
    /// False when another tab is showing — Home stays mounted, so clear search focus.
    var isSelected: Bool = true
    /// Mirrors search focus so the tab bar can hide during search (native search-mode).
    @Binding var searchActive: Bool
    /// Scroll-hides the brand header / banners and the phone floating chrome.
    @Binding var chromeCollapsed: Bool
    /// When set (iPad sidebar shell), kept for selection reset on block — Home is full-width (no list↔detail).
    var splitSelection: Binding<Gratitude?>? = nil
    /// Signed-out browse: World feed + search only; send/heart/My Feed prompt sign-in.
    var isGuestMode: Bool = false
    var onRequestSignIn: ((GuestSignInReason) -> Void)? = nil
    @Environment(AuthService.self) private var auth
    @Environment(UserBlockService.self) private var userBlocks
    @Environment(\.requestGuestSignIn) private var requestGuestSignIn
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("hasSeenFirstSendTip") private var hasSeenFirstSendTip = false
    @State private var calendarReminder = CalendarConnectReminder.shared
    @State private var campaign = CampaignService.shared
    /// `app_config.competition.cta`. Nil until the remote row is read.
    @State private var campaignConfigCTA: String?
    @State private var six26ClaimMessage: String?
    @State private var six26ClaimBusy = false
    /// True for the visit that is allowed to show the daily Six for '26 ask.
    @State private var six26HomePromptVisible = false
    @State private var six26HomePromptDay: String?
    /// True for the visit that is allowed to show the ordinary 2027 thank-you ask.
    @State private var start2027PromptVisible = false
    @State private var start2027PromptDay: String?
    @State private var homeCalendarSuggestion: CalendarServerAPI.Suggestion?
    @State private var homeCalendarSuggestionDismissedDay: String?
    @State private var scope: Scope = .personal
    /// Per-scope lists so My ↔ World can page without flashing the wrong feed.
    @State private var personalItems: [Gratitude] = []
    @State private var worldItems: [Gratitude] = []
    @State private var personalHeartedIds: Set<UUID> = []
    @State private var worldHeartedIds: Set<UUID> = []
    @State private var personalLoading = true
    @State private var worldLoading = false
    @State private var personalError: String?
    @State private var worldError: String?
    @State private var personalLoadedOnce = false
    @State private var worldLoadedOnce = false
    /// Used so tab / foreground soft-refresh only hits the network when stale.
    @State private var personalLastLoadedAt: Date?
    @State private var worldLastLoadedAt: Date?
    @State private var personalHasMore = false
    @State private var worldHasMore = false
    @State private var personalLoadingMore = false
    @State private var worldLoadingMore = false
    /// Avoid hammering the feed when flipping Home ↔ another tab quickly.
    private static let feedStaleAfter: TimeInterval = 45
    @State private var pendingToAccept: [Gratitude] = []
    /// Ids the user already accepted/declined this session — keeps pull-to-refresh
    /// from resurrecting a card when a stale pending query races the accept write.
    @State private var resolvedPendingIds: Set<UUID> = []
    /// Bumped when a failed accept re-inserts a card so SwiftUI doesn't reuse
    /// stuck "Accepting…" @State from the previous attempt.
    @State private var pendingCardEpoch: [UUID: Int] = [:]
    @State private var pendingSentCount = 0
    @State private var showCompose = false
    @State private var composeRecipient: String?
    @State private var composeRecipientProfile: Profile?
    @State private var composeAnalyticsSource = "home_thank_someone"
    @State private var appVisits = AppVisitCenter.shared
    @AppStorage(FirstThanksSent.sentKey) private var firstThanksSentFlag = false
    @AppStorage(EnjoymentPrompt.successfulSendCountKey) private var successfulSendCount = 0
    @State private var firstThanksDismissedVisit: Int? = FirstThanksCardRule.dismissedVisit(in: .standard)
    @State private var firstThanksSuggestions = FirstThanksSuggestions.resolve([])
    @State private var firstThanksProfiles: [String: Profile] = [:]
    /// True after the app actually left, so a notification shade doesn't count as a new Home view.
    @State private var homeWasBackgrounded = false
    /// After accepting, gently invite the recipient to thank someone else.
    @State private var payItForwardFromName: String?
    @State private var payItForwardSenderProfile: Profile?
    @State private var payItForwardParentId: UUID?
    @State private var payItForwardAcceptedMessage: String?
    @State private var payItForwardPresentedIds: Set<UUID> = []
    /// Set before the sheet dismisses on "Thank someone", so that dismiss is not a dismissal.
    @State private var payItForwardDidThank = false
    @State private var composeInspiredById: UUID?
    @State private var composeInspiredByName: String?
    @State private var composeInitialMessage: String?
    /// Single feed-level sheet slot (SwiftUI only allows one at a time).
    @State private var feedSheet: FeedSheet?
    /// Open compose after the current feed sheet finishes dismissing.
    @State private var pendingComposeAfterSheet = false
    @State private var pendingPostAcceptCalendarQueued = false
    /// Skip dismiss side-effects while we intentionally clear the slot to present another.
    @State private var suppressFeedSheetDismissHandler = false

    private enum FeedSheet: Identifiable, Equatable {
        case payItForward
        case guestSignIn
        case postAcceptCalendar
        case homeCalendarConnect

        var id: String {
            switch self {
            case .payItForward: return "payItForward"
            case .guestSignIn: return "guestSignIn"
            case .postAcceptCalendar: return "postAcceptCalendar"
            case .homeCalendarConnect: return "homeCalendarConnect"
            }
        }
    }
    /// Once per session: if Personal has nothing, land on World instead.
    @State private var didAutoSwitchToWorld = false
    /// Bumped when auto-switching so the page `TabView` resyncs (iPad often
    /// ignores a programmatic selection change without recreating the pager).
    @State private var feedPagerEpoch = 0
    /// Suppresses the scope-change haptic for the automatic empty→World handoff.
    @State private var suppressNextScopeHaptic = false
    @State private var scrollToPendingToken = 0
    @State private var personalLoadGeneration = 0
    @State private var worldLoadGeneration = 0
    @Namespace private var scopePickerNamespace
    @FocusState private var searchFocused: Bool
    /// Collapses when scrolling down the feed; reveals on scroll up (Messages/Safari-style).
    @State private var searchBarVisible = true
    /// Offset bookkeeping without per-frame `@State` writes (those hitch scrolling).
    @State private var scrollTracking = FeedScrollTracking()
    /// Non-empty query keeps the bar visible even while scrolling.
    @State private var searchHasQuery = false
    /// Keyboard overlap of the home column. Zero when the column already sits above the keyboard.
    @State private var homeKeyboardCover: CGFloat = 0
    /// Bumped to close people-search results (navigation, compose, drag on the feed).
    @State private var searchDismissNonce = 0
    /// Local guest sign-in sheet when no host callback/environment is wired.
    @State private var guestSignInReason: GuestSignInReason = .heart

    private var items: [Gratitude] { items(for: scope) }
    private var heartedIds: Set<UUID> { hearts(for: scope) }
    private var loading: Bool { isLoading(for: scope) }
    private var error: String? { loadError(for: scope) }
    private var isEmpty: Bool {
        items.isEmpty && (scope == .personal ? pendingToAccept.isEmpty : true)
    }

    private func items(for scope: Scope) -> [Gratitude] {
        scope == .personal ? personalItems : worldItems
    }
    private func hearts(for scope: Scope) -> Set<UUID> {
        scope == .personal ? personalHeartedIds : worldHeartedIds
    }
    private func isLoading(for scope: Scope) -> Bool {
        scope == .personal ? personalLoading : worldLoading
    }
    private func loadError(for scope: Scope) -> String? {
        scope == .personal ? personalError : worldError
    }
    private func setItems(_ value: [Gratitude], for scope: Scope) {
        if scope == .personal { personalItems = value } else { worldItems = value }
    }
    private func setHearts(_ value: Set<UUID>, for scope: Scope) {
        if scope == .personal { personalHeartedIds = value } else { worldHeartedIds = value }
    }
    private func setLoading(_ value: Bool, for scope: Scope) {
        if scope == .personal { personalLoading = value } else { worldLoading = value }
    }
    private func setError(_ value: String?, for scope: Scope) {
        if scope == .personal { personalError = value } else { worldError = value }
    }
    private func mutateItems(for scope: Scope, _ body: (inout [Gratitude]) -> Void) {
        var copy = items(for: scope)
        body(&copy)
        setItems(copy, for: scope)
    }
    private func mutateHearts(for scope: Scope, _ body: (inout Set<UUID>) -> Void) {
        var copy = hearts(for: scope)
        body(&copy)
        setHearts(copy, for: scope)
    }
    private var isSearchChromeVisible: Bool { searchBarVisible || searchFocused || searchHasQuery }
    private var shouldKeepSearchVisible: Bool { searchFocused || searchHasQuery }
    /// Soft calendar reconnect — skip while the first-send tip, compose, or pay-it-forward is up.
    private var shouldShowCalendarBanner: Bool {
        !isGuestMode
            && calendarReminder.shouldShowBanner
            && hasSeenFirstSendTip
            && !showCompose
            && feedSheet != .homeCalendarConnect
            && feedSheet != .payItForward
            && payItForwardFromName == nil
            && isSelected
    }
    /// Top brand + banners are tucked while scrolling down the feed.
    private var isTopChromeVisible: Bool { !chromeCollapsed || shouldKeepSearchVisible }

    /// Queue one feed sheet at a time — never stack presentations.
    private func presentFeedSheet(_ sheet: FeedSheet) {
        if feedSheet == sheet { return }
        if feedSheet != nil {
            suppressFeedSheetDismissHandler = true
            feedSheet = nil
            SheetSequencer.presentAfterDismiss {
                suppressFeedSheetDismissHandler = false
                feedSheet = sheet
            }
        } else {
            feedSheet = sheet
        }
    }

    private func handleFeedSheetDismissed(_ sheet: FeedSheet) {
        if suppressFeedSheetDismissHandler { return }
        switch sheet {
        case .payItForward:
            dismissPayItForwardSheet()
        case .homeCalendarConnect:
            calendarReminder.refresh()
        case .guestSignIn, .postAcceptCalendar:
            break
        }
    }

    /// User closed pay-it-forward (Not now, close, or swipe).
    private func dismissPayItForwardSheet() {
        let parentId = payItForwardParentId
        let wasShowing = payItForwardFromName != nil
        let openCompose = pendingComposeAfterSheet
        let openCalendar = pendingPostAcceptCalendarQueued
        if wasShowing, !payItForwardDidThank, !openCompose, !openCalendar, let parentId {
            Analytics.payItForwardDismissed(
                parentGratitudeId: parentId,
                surface: "feed",
                source: "feed_accept"
            )
        }
        let shouldOfferPermissions = wasShowing && !payItForwardDidThank && !openCompose && !openCalendar
        let didThank = payItForwardDidThank
        pendingComposeAfterSheet = false
        pendingPostAcceptCalendarQueued = false
        payItForwardDidThank = false
        payItForwardFromName = nil
        payItForwardSenderProfile = nil
        payItForwardAcceptedMessage = nil
        if didThank {
            FirstSendTip.markComposerOpened()
        }
        postRippleSheetPresented(false)
        if openCompose {
            SheetSequencer.presentAfterDismiss { showCompose = true }
        } else if openCalendar {
            SheetSequencer.presentAfterDismiss { presentFeedSheet(.postAcceptCalendar) }
        } else if shouldOfferPermissions {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                PermissionPromptScheduler.shared.scheduleAfterAppreciation(source: "post_accept")
            }
        }
    }

    var body: some View {
        NavigationStack(path: $path) {
            feedRoot
                .syncAppAppearance()
        }
    }

    /// Split out of `body` so SwiftUI type-checking stays tractable.
    @ViewBuilder
    private var feedRoot: some View {
        feedRootLifecycle(feedRootPresentation)
    }

    /// Sheets / covers / destinations — kept separate from lifecycle observers.
    @ViewBuilder
    private var feedRootPresentation: some View {
        feedChromeOrSplit
            .background(Theme.background)
            .task(id: "\(isGuestMode)-\(scope.rawValue)") {
                if isGuestMode, scope != .world {
                    suppressNextScopeHaptic = true
                    scope = .world
                    return
                }
                let loadedOnce = scope == .personal ? personalLoadedOnce : worldLoadedOnce
                if !loadedOnce || isFeedStale(scope) {
                    await load(for: scope)
                }
            }
            // Keep the bar hidden on the Home root; show it when a profile/post is pushed
            // so Back works (especially important on iPad two-pane).
            .toolbar(path.isEmpty ? .hidden : .automatic, for: .navigationBar)
            .appDestinations()
            .environment(\.openProfile) { path.append($0) }
            .composeCover(isPresented: $showCompose) {
                ComposeView(
                    initialRecipient: composeRecipient,
                    initialRecipientProfile: composeRecipientProfile,
                    initialMessage: composeInitialMessage,
                    inspiredByGratitudeId: composeInspiredById,
                    inspiredByAuthorName: composeInspiredByName,
                    analyticsSource: composeAnalyticsSource
                )
            }
            .sheet(item: $feedSheet) { sheet in
                switch sheet {
                case .payItForward:
                    PayItForwardSheet(
                        fromName: payItForwardFromName,
                        senderProfile: payItForwardSenderProfile,
                        senderEmail: payItForwardSenderProfile?.email,
                        acceptedMessage: payItForwardAcceptedMessage,
                        parentGratitudeId: payItForwardParentId,
                        analyticsSurface: "feed",
                        analyticsSource: "feed_accept",
                        onChoose: { choice in
                            handlePostAcceptChoice(choice)
                        },
                        onRequestCalendarConnect: {
                            payItForwardDidThank = true
                            pendingPostAcceptCalendarQueued = true
                            feedSheet = nil
                        },
                        onStartSixFor2026: {
                            payItForwardDidThank = true
                        }
                    )
                    .syncAppAppearance()
                case .guestSignIn:
                    WelcomeView(
                        headline: guestSignInReason.headline,
                        message: guestSignInReason.message,
                        showsCloseButton: true
                    )
                    .syncAppAppearance()
                    .presentationDetents([.large])
                case .postAcceptCalendar:
                    CalendarPermissionView(
                        onFinished: { feedSheet = nil },
                        analyticsSource: "post_accept",
                        marksLaunchGateCompleteOnSkip: false,
                        countsTowardAutomaticCap: false
                    )
                    .syncAppAppearance()
                case .homeCalendarConnect:
                    NavigationStack {
                        CalendarPermissionView(
                            onFinished: {
                                feedSheet = nil
                                calendarReminder.refresh()
                            },
                            analyticsSource: "home_banner",
                            marksLaunchGateCompleteOnSkip: true,
                            countsTowardAutomaticCap: false
                        )
                        .toolbar {
                            ToolbarItem(placement: .topBarTrailing) {
                                Button("Close") {
                                    calendarReminder.snooze()
                                    feedSheet = nil
                                    calendarReminder.refresh()
                                }
                                .font(Theme.body(16, weight: .medium))
                                .foregroundStyle(Theme.textSecondary)
                            }
                        }
                    }
                    .syncAppAppearance()
                    .presentationDetents([.large])
                }
            }
            .onChange(of: feedSheet) { previous, next in
                if let previous, next == nil {
                    handleFeedSheetDismissed(previous)
                }
            }
    }

    /// onChange / onReceive / appear hooks — split so the type checker can finish.
    private func feedRootLifecycle<Content: View>(_ content: Content) -> some View {
        content
            .onChange(of: searchFocused) { _, focused in
                if focused {
                    searchBarVisible = true
                    chromeCollapsed = false
                }
            }
            .onChange(of: isEmpty) { _, empty in
                if empty {
                    searchBarVisible = true
                    chromeCollapsed = false
                }
            }
            .onChange(of: pendingToAccept.count) { _, count in
                NotificationCenter.default.post(
                    name: .homePendingAcceptCount,
                    object: nil,
                    userInfo: ["count": count]
                )
                refreshLocalFirstThanksSuggestions()
            }
            .onChange(of: showCompose) { _, open in
                if open {
                    dismissSearchKeyboard()
                    FirstSendTip.markComposerOpened()
                }
                if !open {
                    composeRecipient = nil
                    composeRecipientProfile = nil
                    composeInitialMessage = nil
                    composeInspiredById = nil
                    composeInspiredByName = nil
                    composeAnalyticsSource = "home_thank_someone"
                }
            }
            .onAppear {
                appVisits.recordReturn()
                captureHomeView(reason: "appear")
                refreshLocalFirstThanksSuggestions()
            }
            .onChange(of: isSelected) { _, selected in
                if !selected {
                    dismissSearchKeyboard()
                } else {
                    appVisits.recordReturn()
                    captureHomeView(reason: "tab")
                    Task { await softRefreshIfStale(reason: "home_selected") }
                }
            }
            .onChange(of: scenePhase) { _, phase in
                handleScenePhaseChange(phase)
            }
            .task(id: firstThanksShownTaskID) {
                guard showsFirstThanksCard else { return }
                await loadRemoteFirstThanksIfNeeded()
                guard showsFirstThanksCard, !Task.isCancelled else { return }
                let visit = appVisits.number
                guard FirstThanksCardRule.markShownIfNeeded(visitNumber: visit, in: .standard) else { return }
                Analytics.firstThanksCardShown(
                    visitNumber: visit,
                    suggestionKind: firstThanksSuggestions.kind.rawValue
                )
            }
            .onChange(of: personalItems.count) { _, _ in
                refreshLocalFirstThanksSuggestions()
            }
            .onChange(of: path.count) { _, _ in
                dismissSearchKeyboard()
            }
            .onReceive(NotificationCenter.default.publisher(for: .focusReceivedThanks)) { _ in
                handleFocusReceivedThanks()
            }
            .onReceive(NotificationCenter.default.publisher(for: .pendingThanksShouldRefresh)) { _ in
                Task { await refreshPendingAccept(reason: "push_or_signal") }
            }
            .onReceive(NotificationCenter.default.publisher(for: .dismissTransientSheets)) { _ in
                suppressFeedSheetDismissHandler = true
                feedSheet = nil
                payItForwardFromName = nil
                payItForwardSenderProfile = nil
                payItForwardParentId = nil
                payItForwardAcceptedMessage = nil
                postRippleSheetPresented(false)
                SheetSequencer.presentAfterDismiss {
                    suppressFeedSheetDismissHandler = false
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .gratitudeAccepted)) { note in
                guard let gratitude = note.object as? Gratitude else { return }
                applyAcceptedPending(gratitude)
            }
            .onReceive(NotificationCenter.default.publisher(for: .gratitudeCreated)) { note in
                guard let gratitude = note.object as? Gratitude else { return }
                applyCreated(gratitude)
                campaign.noteSent(at: gratitude.createdAt ?? Date())
            }
            .onReceive(NotificationCenter.default.publisher(for: .profileDidUpdate)) { note in
                guard let updated = note.object as? Profile else { return }
                applyProfileUpdate(updated)
            }
            .onReceive(NotificationCenter.default.publisher(for: .userDidBlock)) { note in
                guard let blockedId = note.object as? UUID else { return }
                handleUserDidBlock(blockedId)
            }
    }

    private func handleScenePhaseChange(_ phase: ScenePhase) {
        switch phase {
        case .active:
            let previousVisit = appVisits.number
            appVisits.recordReturn()
            let returning = homeWasBackgrounded || appVisits.number != previousVisit
            if returning {
                homeWasBackgrounded = false
                captureHomeView(reason: "foreground")
            }
            refreshLocalFirstThanksSuggestions()
            // Home stays mounted across background — always reload when returning
            // (stale timestamps alone were easy to miss; World could sit frozen).
            if returning, isSelected {
                Task { await softRefreshIfStale(reason: "foreground") }
            }
        case .background:
            homeWasBackgrounded = true
            // Force the next foreground/tab soft-refresh to hit the network.
            invalidateFeedFreshness()
            appVisits.noteActivity()
        case .inactive:
            appVisits.noteActivity()
        @unknown default:
            break
        }
    }

    @ViewBuilder
    private var feedChromeOrSplit: some View {
        feedChrome
    }

    private func handleFocusReceivedThanks() {
        if scope != .personal {
            suppressNextScopeHaptic = true
            withAnimation(Self.scopeSwitchAnimation) {
                scope = .personal
            }
        }
        Task {
            await refreshPendingAccept(reason: "focus_received")
            // Let My Feed appear before scrolling to the pending header.
            try? await Task.sleep(for: .milliseconds(120))
            scrollToPendingToken += 1
        }
    }

    private func handleUserDidBlock(_ blockedId: UUID) {
        setItems(userBlocks.filterGratitudes(personalItems), for: .personal)
        setItems(userBlocks.filterGratitudes(worldItems), for: .world)
        pendingToAccept = userBlocks.filterGratitudes(pendingToAccept)
        let selected = splitSelection?.wrappedValue
        if selected?.authorId == blockedId || selected?.recipientId == blockedId {
            splitSelection?.wrappedValue = nil
        }
    }

    private var feedChrome: some View {
        GeometryReader { geo in
            feedChromeStack(viewportHeight: geo.size.height)
                .frame(width: geo.size.width, height: geo.size.height, alignment: .top)
                .coordinateSpace(name: HomeSearchSpace.name)
                .background {
                    KeyboardCoverReader { cover in
                        if abs(homeKeyboardCover - cover) > 0.5 {
                            homeKeyboardCover = cover
                        }
                    }
                }
        }
    }

    /// Match the floating pill: slide + fade, not a hard height collapse.
    private static let chromeHideAnimation = Animation.smooth(duration: 0.28)

    private func feedChromeStack(viewportHeight: CGFloat) -> some View {
        VStack(spacing: 0) {
            if isTopChromeVisible {
                topChrome
                    .simultaneousGesture(dismissSearchOnDrag)
                    .transition(.opacity.combined(with: .move(edge: .top)))
                    .animation(Self.chromeHideAnimation, value: isTopChromeVisible)
            }
            if isSearchChromeVisible {
                HomeProfileSearch(
                    focused: $searchFocused,
                    viewportHeight: viewportHeight,
                    keyboardCover: homeKeyboardCover,
                    dismissNonce: searchDismissNonce,
                    onQueryChange: { hasQuery in
                        searchHasQuery = hasQuery
                        if hasQuery {
                            searchBarVisible = true
                            chromeCollapsed = false
                        }
                    },
                    onSessionChange: { active in
                        searchActive = active
                        if active {
                            searchBarVisible = true
                            chromeCollapsed = false
                        }
                    },
                    onSelect: { profile in
                        Analytics.capture("home_search_profile_opened")
                        path.append(profile)
                    },
                    onInvite: { name in
                        Analytics.capture("home_search_invite_compose", ["query_length": name.count])
                        composeRecipient = name
                        composeAnalyticsSource = "home_search_invite"
                        showCompose = true
                    }
                )
                .padding(.horizontal, 20)
                .padding(.top, hasTopHomeBanner ? 6 : 10)
                .padding(.bottom, 2)
                .transition(.opacity.combined(with: .move(edge: .top)))
                .animation(Self.chromeHideAnimation, value: isSearchChromeVisible)
                .zIndex(2)
            }

            VStack(spacing: 0) {
                picker
                if isGuestMode {
                    // Guests only get World — no My Feed swipe target.
                    scopePage(for: .world)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    // Page swipe between My Feed and World Feed (picker stays in sync).
                    TabView(selection: $scope) {
                        scopePage(for: .personal)
                            .tag(Scope.personal)
                        scopePage(for: .world)
                            .tag(Scope.world)
                    }
                    .tabViewStyle(.page(indexDisplayMode: .never))
                    .id(feedPagerEpoch)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .simultaneousGesture(dismissSearchOnDrag)
        }
        // Animate chrome only — not the feed TabView resize (that stammers scrolling).
        .animation(.easeInOut(duration: 0.2), value: shouldShowCalendarBanner)
        .onAppear { calendarReminder.refresh() }
        .task {
            await campaign.refresh()
            campaignConfigCTA = await CompetitionConfigService.refresh().cta
        }
        .task(id: six26HomePromptTaskID) {
            await resolveSixFor2026HomePrompt()
        }
        .task(id: start2027PromptTaskID) {
            resolveStart2027HomePrompt()
        }
        .task(id: isSelected) {
            guard isSelected, !isGuestMode, CalendarServerSyncConsent.hasConsented else { return }
            if let today = try? await CalendarServerAPI.todaySuggestion() {
                homeCalendarSuggestion = CalendarSuggestionSuppressStore.visibleSuggestion(today.suggestion)
            }
            await AppleCalendarHistoryUploader.uploadIfNeeded()
        }
        .onChange(of: isSelected) { _, selected in
            if selected { calendarReminder.refresh() }
        }
        .onChange(of: scope) { _, next in
            // Picker taps and feed drags already end search. Dismissing here too
            // hid results when the page TabView republished its selection during layout.
            // Keep chrome tucked if the destination page is already scrolled down —
            // forcing it open made My ↔ World flash the menus for a beat.
            syncChromeToScope(next)
            if suppressNextScopeHaptic {
                suppressNextScopeHaptic = false
            } else {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                Analytics.capture("home_feed_scope_changed", [
                    "scope": next == .personal ? "personal" : "world",
                ])
            }
            // Prefetch the other scope once (generation-guarded; no-ops if already loaded).
            Task { await prefetchOpposite(of: next) }
        }
    }

    /// Home banners; slides away on scroll-down (like the floating pill).
    /// Brand lockup lives in the iPad sidebar; Home opens on search + feed switch.
    @ViewBuilder
    private var topChrome: some View {
        VStack(spacing: 0) {
            if shouldShowCalendarBanner {
                CalendarConnectBanner(
                    onConnect: {
                        calendarReminder.trackConnectTapped()
                        presentFeedSheet(.homeCalendarConnect)
                    },
                    onLater: { calendarReminder.snooze() }
                )
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .padding(.bottom, 4)
                .transition(.opacity.combined(with: .move(edge: .top)))
                .onAppear { calendarReminder.trackBannerShown() }
            }
            if let suggestion = homeCalendarSuggestion,
               CalendarSuggestionSuppressStore.visibleSuggestion(suggestion) != nil {
                CalendarThankSuggestionCard(
                    personName: suggestion.person_name,
                    reason: suggestion.reason,
                    onThank: {
                        CalendarThankSuggestionService.openCompose(from: suggestion)
                        homeCalendarSuggestion = nil
                    },
                    onDismiss: {
                        CalendarThankSuggestionService.dismiss(suggestion)
                        homeCalendarSuggestionDismissedDay = suggestion.for_day
                        homeCalendarSuggestion = nil
                    }
                )
                .padding(.horizontal, 16)
                .padding(.top, shouldShowCalendarBanner ? 4 : 10)
                .padding(.bottom, 4)
            }
            if !isGuestMode, campaign.feed?.isSixFor2026 == true {
                if campaign.isSixFor2026WindowActive, six26HomePromptVisible, let card = six26HomePromptCard {
                    SixFor2026HomePromptCard(
                        content: card.content,
                        onThank: { thankFromSix26Home(card.prompt) },
                        onDismiss: dismissSix26HomePrompt
                    )
                    .padding(.horizontal, 16)
                    .padding(.top, shouldShowCalendarBanner ? 4 : 10)
                    .padding(.bottom, 4)
                    .onAppear { captureSix26HomePromptShown(day: card.content.promptDay) }
                }
            }
            if !isGuestMode, start2027PromptVisible {
                Start2027ThankYouPromptCard(
                    content: Start2027ThankYouPrompt.content,
                    onThank: thankFromStart2027,
                    onDismiss: dismissStart2027HomePrompt
                )
                .padding(.horizontal, 16)
                .padding(.top, shouldShowCalendarBanner ? 4 : 10)
                .padding(.bottom, 4)
                .onAppear { captureStart2027HomePromptShown() }
            }
            if !isGuestMode, campaign.feed?.isSixFor2026 == true {
                if showsSixFor2026ClaimBanner {
                    sixFor2026ClaimBanner
                        .padding(.horizontal, 16)
                        .padding(.top, (six26HomePromptVisible || start2027PromptVisible) ? 0 : (shouldShowCalendarBanner ? 4 : 10))
                        .padding(.bottom, 4)
                }
            } else if !isGuestMode,
               let prompt = campaign.todayPrompt,
               let content = CampaignPromptCardModel.content(
                   feedTitle: campaign.feed?.title,
                   day: prompt.day,
                   theme: prompt.theme,
                   prompt: prompt.prompt,
                   promptCTA: prompt.cta,
                   feedCTA: campaign.feed?.cta,
                   configCTA: campaignConfigCTA,
                   daysSent: campaign.daysSent,
                   totalDays: campaign.progressTotal
               ) {
                CampaignPromptCard(content: content, onSend: { thankFromCampaign(prompt) })
                    .padding(.horizontal, 16)
                    .padding(.top, shouldShowCalendarBanner ? 4 : 10)
                    .padding(.bottom, 4)
                    .task(id: prompt.day) {
                        guard let id = campaign.feed?.id else { return }
                        Analytics.campaignPromptShown(campaign: id, day: prompt.day)
                        // Don't await the push prompt — it can stall Home chrome.
                        Task { await CampaignPushOffer.offer(moment: .openedScreen) }
                        if let userId = auth.userId {
                            await campaign.refreshProgress(authorId: userId)
                        }
                    }
            }
            if isGuestMode {
                Text("Browsing free. Sign in when you’re ready to send or keep one.")
                    .font(Theme.body(13))
                    .foregroundStyle(Theme.textSecondary)
                    .padding(.horizontal, 20)
                    .padding(.top, 8)
                    .padding(.bottom, 4)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var hasTopHomeBanner: Bool {
        shouldShowCalendarBanner || six26HomePromptVisible || start2027PromptVisible || showsNovemberCampaignPrompt
    }

    private var showsNovemberCampaignPrompt: Bool {
        guard !isGuestMode, campaign.feed?.isSixFor2026 != true else { return false }
        return campaign.todayPrompt != nil
    }

    private var six26HomePromptTaskID: String {
        guard campaign.feed?.isSixFor2026 == true else { return "off" }
        let blocked = (showCompose || feedSheet != nil) ? "blocked" : "open"
        return "\(campaign.sixFor2026TodayYMD() ?? "")|\(isSelected)|\(blocked)|\(auth.userId?.uuidString ?? "")"
    }

    private struct Six26HomePromptPresentation {
        var content: SixFor2026HomePromptContent
        var prompt: CampaignPrompt
    }

    private var six26HomePromptCard: Six26HomePromptPresentation? {
        guard campaign.isSixFor2026WindowActive,
              let prompt = campaign.sixFor2026DailyPrompt(),
              let content = SixFor2026HomePrompt.content(
                  seed: SixFor2026PromptSeed(day: prompt.day, theme: prompt.theme, prompt: prompt.prompt),
                  counted: campaign.daysSent ?? 0,
                  total: campaign.progressTotal
              )
        else { return nil }
        return Six26HomePromptPresentation(content: content, prompt: prompt)
    }

    /// Shows the ask on the first open Home visit of the day. Does not ask for
    /// notification permission here — that sheet was covering the thank-you button.
    private func resolveSixFor2026HomePrompt() async {
        guard isSelected, !isGuestMode, campaign.feed?.isSixFor2026 == true else {
            six26HomePromptVisible = false
            return
        }
        guard !showCompose, feedSheet == nil else { return }
        if let userId = auth.userId {
            await campaign.refreshProgress(authorId: userId)
        }
        guard !Task.isCancelled else { return }
        // Keep finisher claim/progress loaded after Dec 31; only the daily ask ends.
        guard campaign.isSixFor2026WindowActive else {
            six26HomePromptVisible = false
            return
        }
        guard let today = campaign.sixFor2026TodayYMD() else { return }
        let slotDays = (campaign.sixFor2026Counted + campaign.sixFor2026Pending).map(\.dayYMD)
        let finished = campaign.daysSent != nil && (campaign.daysSent ?? 0) >= campaign.progressTotal
        if finished || SixFor2026HomePromptGate.alreadySent(todayYMD: today, slotDays: slotDays) {
            six26HomePromptVisible = false
            return
        }
        if six26HomePromptVisible, six26HomePromptDay == today { return }
        let begin = SixFor2026HomePromptGate.mayBegin(
            todayYMD: today,
            qualified: campaign.daysSent ?? 0,
            total: campaign.progressTotal,
            alreadySentToday: SixFor2026HomePromptGate.alreadySent(todayYMD: today, slotDays: slotDays),
            memory: SixFor2026HomePromptStore.load()
        )
        six26HomePromptDay = begin ? today : six26HomePromptDay
        six26HomePromptVisible = begin
    }

    private func captureSix26HomePromptShown(day: Int) {
        guard campaign.isSixFor2026WindowActive else { return }
        guard let today = campaign.sixFor2026TodayYMD(), let id = campaign.feed?.id else { return }
        SixFor2026HomePromptStore.markShown(today)
        Analytics.campaignPromptShown(campaign: id, day: day)
    }

    private func dismissSix26HomePrompt() {
        if let today = campaign.sixFor2026TodayYMD() {
            SixFor2026HomePromptStore.markDismissed(today)
        }
        six26HomePromptVisible = false
    }

    private func thankFromSix26Home(_ prompt: CampaignPrompt) {
        if let today = campaign.sixFor2026TodayYMD() {
            SixFor2026HomePromptStore.markStarted(today)
        }
        six26HomePromptVisible = false
        thankFromCampaign(prompt)
    }

    private var start2027PromptTaskID: String {
        let blocked = (showCompose || feedSheet != nil) ? "blocked" : "open"
        return "\(campaign.homeClockYMD())|\(isSelected)|\(blocked)|\(auth.userId?.uuidString ?? "")|\(isGuestMode)"
    }

    /// After the Six for '26 window, show an ordinary thank-you ask instead.
    /// Finishers keep their claim banner; this card does not change rank or status.
    private func resolveStart2027HomePrompt() {
        guard isSelected, !isGuestMode else {
            start2027PromptVisible = false
            return
        }
        guard !showCompose, feedSheet == nil else { return }
        let today = campaign.homeClockYMD()
        guard Start2027ThankYouPrompt.isActive(todayYMD: today) else {
            start2027PromptVisible = false
            return
        }
        if start2027PromptVisible, start2027PromptDay == today { return }
        let begin = Start2027ThankYouPromptGate.mayBegin(
            todayYMD: today,
            memory: Start2027ThankYouPromptStore.load()
        )
        start2027PromptDay = begin ? today : start2027PromptDay
        start2027PromptVisible = begin
    }

    private func captureStart2027HomePromptShown() {
        let today = campaign.homeClockYMD()
        Start2027ThankYouPromptStore.markShown(today)
        Analytics.capture("start_2027_prompt_shown", ["day": today])
    }

    private func dismissStart2027HomePrompt() {
        Start2027ThankYouPromptStore.markDismissed(campaign.homeClockYMD())
        start2027PromptVisible = false
    }

    /// Opens the normal blank composer — no campaign hint, chips, or challenge copy.
    private func thankFromStart2027() {
        Start2027ThankYouPromptStore.markStarted(campaign.homeClockYMD())
        start2027PromptVisible = false
        dismissSearchKeyboard()
        composeRecipient = nil
        composeRecipientProfile = nil
        composeInitialMessage = nil
        composeInspiredById = nil
        composeInspiredByName = nil
        composeAnalyticsSource = Start2027ThankYouPrompt.analyticsSource
        Analytics.capture("start_2027_prompt_tapped", ["day": campaign.homeClockYMD()])
        showCompose = true
    }

    private func thankFromCampaign(_ prompt: CampaignPrompt) {
        dismissSearchKeyboard()
        if let id = campaign.feed?.id {
            Analytics.campaignPromptTapped(campaign: id, day: prompt.day)
        }
        CampaignPushOffer.interfaceReady = true
        // Open compose first — awaiting CampaignPushOffer.joined used to wait on
        // the permission sheet and made Send feel lagged.
        campaign.openCompose(prompt: prompt, analyticsSource: "campaign_home")
        Task {
            await CampaignPushOffer.offer(moment: .joined)
        }
    }

    /// Avoid an empty outlined card under the Six for '26 prompt.
    private var showsSixFor2026ClaimBanner: Bool {
        if campaign.finisherRank != nil { return true }
        if campaign.canClaimSixFor2026 { return true }
        if (campaign.daysSent ?? 0) > 0 { return true }
        if six26ClaimMessage != nil { return true }
        if (campaign.daysSent ?? 0) >= campaign.progressTotal, !campaign.hasFavoriteNonprofit {
            return true
        }
        return false
    }

    @ViewBuilder
    private var sixFor2026ClaimBanner: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let rank = campaign.finisherRank {
                Text("Six for '26 · You're #\(rank) of 20. We'll contact you outside the app about the $600 donation.")
                    .font(Theme.body(13))
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else if campaign.canClaimSixFor2026 {
                Text("All six public accepts are in. Claim your first-20 spot — payout is offline.")
                    .font(Theme.body(13))
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button {
                    guard !six26ClaimBusy else { return }
                    six26ClaimBusy = true
                    Task {
                        let message = await campaign.claimSixFor2026Finisher()
                        six26ClaimMessage = message
                        six26ClaimBusy = false
                    }
                } label: {
                    Text(six26ClaimBusy ? "Checking…" : "I've finished — claim my spot")
                        .font(Theme.body(13, weight: .semibold))
                        .foregroundStyle(Theme.onPrimary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(Theme.ctaGradient, in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(six26ClaimBusy)
            } else if (campaign.daysSent ?? 0) > 0 {
                Text("Progress counts only after each thank-you is accepted publicly — six people, six days.")
                    .font(Theme.body(12))
                    .foregroundStyle(Theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let six26ClaimMessage {
                Text(six26ClaimMessage)
                    .font(Theme.body(12))
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if campaign.canClaimSixFor2026 == false,
               (campaign.daysSent ?? 0) >= campaign.progressTotal,
               !campaign.hasFavoriteNonprofit {
                Text("Add a favorite charity on your profile before claiming.")
                    .font(Theme.body(12))
                    .foregroundStyle(Theme.textTertiary)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Theme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Theme.hairline, lineWidth: 1)
        )
    }

    private var hasSentThankYou: Bool {
        firstThanksSentFlag || successfulSendCount > 0 || FirstThanksSent.hasSent()
    }

    /// Signed-in, never sent, visit 2+, and not dismissed on this visit.
    private var showsFirstThanksCard: Bool {
        FirstThanksCardRule.shouldShow(
            isSignedIn: !isGuestMode && auth.userId != nil,
            hasSentThankYou: hasSentThankYou,
            visitNumber: appVisits.number,
            dismissedOnVisit: firstThanksDismissedVisit
        )
    }

    private var firstThanksShownTaskID: String {
        "\(showsFirstThanksCard)-\(appVisits.number)-\(auth.userId?.uuidString ?? "")"
    }

    private var firstThanksCard: some View {
        FirstThanksCard(
            suggestions: firstThanksSuggestions,
            onSelect: { openFirstThanks($0) },
            onDismiss: dismissFirstThanksCard
        )
    }

    private func captureHomeView(reason: String, force: Bool = false) {
        guard isSelected else { return }
        guard appVisits.claimHomeView(force: force) else { return }
        Analytics.homeViewed(visitNumber: max(appVisits.number, 1), reason: reason)
    }

    private func openFirstThanks(_ suggestion: FirstThanksSuggestion) {
        let visit = max(appVisits.number, 1)
        switch suggestion {
        case .person(let id, let name, let source):
            Analytics.firstThanksCardTapped(
                visitNumber: visit,
                target: "person",
                source: source.rawValue,
                relationship: nil
            )
            composeRecipientProfile = firstThanksProfiles[id]
            composeRecipient = name
        case .relationship(let relationship):
            Analytics.firstThanksCardTapped(
                visitNumber: visit,
                target: "relationship",
                source: "relationship",
                relationship: relationship.rawValue
            )
            composeRecipientProfile = nil
            composeRecipient = relationship.title
        }
        composeInitialMessage = nil
        composeInspiredById = nil
        composeInspiredByName = nil
        composeAnalyticsSource = "first_thanks_card"
        dismissSearchKeyboard()
        showCompose = true
    }

    private func dismissFirstThanksCard() {
        let visit = max(appVisits.number, 1)
        FirstThanksCardRule.dismiss(visitNumber: visit, in: .standard)
        firstThanksDismissedVisit = visit
        Analytics.firstThanksCardDismissed(visitNumber: visit)
    }

    private func refreshLocalFirstThanksSuggestions() {
        guard !isGuestMode, !hasSentThankYou else { return }
        let gathered = gatherFirstThanksCandidates(extraReceived: [])
        applyFirstThanksCandidates(gathered.candidates, profiles: gathered.profiles)
    }

    private func loadRemoteFirstThanksIfNeeded() async {
        guard !isGuestMode, let userId = auth.userId, !hasSentThankYou else { return }
        if let count = try? await GratitudeService.authoredCount(authorId: userId), count > 0 {
            FirstThanksSent.markSent()
            return
        }
        guard !Task.isCancelled else { return }
        refreshLocalFirstThanksSuggestions()
        guard firstThanksSuggestions.kind != .people else { return }
        guard let page = try? await GratitudeService.receivedBy(
            userId: userId,
            viewerId: userId,
            limit: 8
        ) else { return }
        guard !Task.isCancelled else { return }
        let gathered = gatherFirstThanksCandidates(extraReceived: page.items)
        applyFirstThanksCandidates(gathered.candidates, profiles: gathered.profiles)
    }

    private func applyFirstThanksCandidates(
        _ candidates: [FirstThanksCandidate],
        profiles: [String: Profile]
    ) {
        let resolved = FirstThanksSuggestions.resolve(candidates)
        if resolved.kind == .people || firstThanksSuggestions.kind != .people {
            firstThanksSuggestions = resolved
            if resolved.kind == .people {
                firstThanksProfiles = profiles
            }
        }
    }

    private func gatherFirstThanksCandidates(
        extraReceived: [Gratitude]
    ) -> (candidates: [FirstThanksCandidate], profiles: [String: Profile]) {
        var candidates: [FirstThanksCandidate] = []
        var profiles: [String: Profile] = [:]

        func add(
            id: String,
            name: String?,
            profile: Profile?,
            source: FirstThanksPersonSource
        ) {
            let trimmed = (name ?? profile?.displayName ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed != "Someone" else { return }
            candidates.append(FirstThanksCandidate(id: id, name: trimmed, source: source))
            if let profile {
                profiles[id] = profile
            }
        }

        for item in pendingToAccept + extraReceived {
            add(
                id: item.authorId.uuidString,
                name: item.author?.displayName,
                profile: item.author,
                source: .thankedYou
            )
        }
        for suggestion in CalendarThankSuggestionStore.all().prefix(5) {
            add(
                id: "calendar-\(suggestion.id.uuidString)",
                name: suggestion.personName,
                profile: nil,
                source: .calendar
            )
        }
        if let me = auth.userId {
            for item in personalItems {
                if item.authorId != me {
                    add(
                        id: item.authorId.uuidString,
                        name: item.author?.displayName,
                        profile: item.author,
                        source: .recent
                    )
                } else if let recipient = item.recipient, recipient.id != me {
                    add(
                        id: recipient.id.uuidString,
                        name: recipient.displayName,
                        profile: recipient,
                        source: .recent
                    )
                } else if item.recipientId != me, let name = item.recipientName {
                    let id = item.recipientId?.uuidString ?? "name-\(name)"
                    add(id: id, name: name, profile: nil, source: .recent)
                }
            }
        }
        return (candidates, profiles)
    }

    @ViewBuilder
    private func scopePage(for page: Scope) -> some View {
        feedContent(for: page)
    }

    @ViewBuilder
    private var picker: some View {
        if isGuestMode {
            HStack(spacing: 12) {
                Text("World Feed")
                    .font(Theme.body(17, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                Spacer(minLength: 8)
                Button("Sign in") {
                    promptGuestSignIn(.browse)
                }
                .font(Theme.body(15, weight: .semibold))
                .foregroundStyle(Theme.primary)
                .accessibilityLabel("Sign in")
            }
            .padding(.horizontal, 20)
            .padding(.top, 16)
            .padding(.bottom, 6)
        } else {
            HStack(spacing: 8) {
                ForEach(Scope.allCases, id: \.self) { s in
                    Button {
                        selectScope(s)
                    } label: {
                        Text(s.title)
                            .font(Theme.body(15, weight: .semibold))
                            .foregroundStyle(scope == s ? Theme.textPrimary : Theme.textSecondary)
                            .padding(.horizontal, 18)
                            .padding(.vertical, 9)
                            .background {
                                if scope == s {
                                    RoundedRectangle(cornerRadius: 12)
                                        .fill(Theme.surfaceRaised)
                                        .matchedGeometryEffect(id: "feedScopePill", in: scopePickerNamespace)
                                }
                            }
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(scope == s ? .isSelected : [])
                }
                Spacer()
            }
            .padding(.horizontal, 20)
            .padding(.top, 16)
            .padding(.bottom, 6)
            .animation(Self.scopeSwitchAnimation, value: scope)
        }
    }

    private static let scopeSwitchAnimation = Animation.spring(response: 0.42, dampingFraction: 0.86)

    private func selectScope(_ next: Scope) {
        guard next != scope else { return }
        if isGuestMode, next == .personal {
            promptGuestSignIn(.myFeed)
            return
        }
        dismissSearchKeyboard()
        withAnimation(Self.scopeSwitchAnimation) {
            scope = next
        }
    }

    private func storedScrollOffset(for page: Scope) -> CGFloat {
        page == .personal ? scrollTracking.personalOffset : scrollTracking.worldOffset
    }

    private func recordScrollOffset(_ offset: CGFloat, for page: Scope? = nil) {
        let target = page ?? scope
        scrollTracking.lastOffset = offset
        if target == .personal {
            scrollTracking.personalOffset = offset
        } else {
            scrollTracking.worldOffset = offset
        }
    }

    /// Match top/bottom chrome to the page we’re landing on — no open flash.
    private func syncChromeToScope(_ page: Scope) {
        let offset = storedScrollOffset(for: page)
        scrollTracking.lastOffset = offset
        scrollTracking.ignoreUntil = Date().addingTimeInterval(0.34)

        if shouldKeepSearchVisible {
            searchBarVisible = true
            chromeCollapsed = false
            return
        }

        let expanded = offset <= 12
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            searchBarVisible = expanded
            chromeCollapsed = !expanded
        }
    }

    @ViewBuilder
    private func feedContent(for page: Scope) -> some View {
        let pageItems = items(for: page)
        let pageHearts = hearts(for: page)
        let pageLoading = isLoading(for: page)
        let pageError = loadError(for: page)
        let pageEmpty = pageItems.isEmpty && (page == .personal ? pendingToAccept.isEmpty : true)

        if pageLoading && pageEmpty {
            feedLoadingPlaceholder
        } else if let pageError, pageEmpty {
            feedErrorPlaceholder(message: pageError, page: page)
        } else if pageEmpty {
            emptyFeed(for: page)
        } else {
            populatedFeed(
                for: page,
                pageItems: pageItems,
                pageHearts: pageHearts,
                pageLoading: pageLoading
            )
        }
    }

    private var feedLoadingPlaceholder: some View {
        VStack {
            Spacer()
            ProgressView().tint(Theme.primary)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func feedErrorPlaceholder(message: String, page: Scope) -> some View {
        VStack {
            Spacer()
            VStack(spacing: 8) {
                Text("Couldn't load Home").font(Theme.body(16, weight: .semibold))
                Text(message).font(Theme.body(13)).foregroundStyle(Theme.textSecondary)
                Button("Try again") { Task { await load(for: page) } }
                    .foregroundStyle(Theme.primary)
            }
            .padding(24)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private func emptyFeed(for page: Scope) -> some View {
        ScrollView {
            VStack(spacing: 28) {
                // Card sits in the feed column. The Thanksgiving icon banner
                // stays in top chrome, and the turkey decal stays on the
                // trailing side of the My Feed / World Feed picker.
                if page == .personal, showsFirstThanksCard {
                    firstThanksCard
                        .padding(.top, 8)
                }
                VStack(spacing: 16) {
                    HeartMark(size: 48)
                    Text(page == .personal
                         ? "My Feed shows people you’ve thanked, who’ve thanked you, or whose posts you’ve hearted. Send your first one to get started."
                         : (isGuestMode
                            ? "No public thank-yous yet — sign in to send the first one."
                            : "Nothing public yet — be the first."))
                        .font(Theme.body(15))
                        .foregroundStyle(Theme.textSecondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)
                    if page == .personal, !showsFirstThanksCard {
                        Button {
                            Analytics.capture("home_empty_first_send_tapped")
                            ComposeLaunchBridge.shared.queue(analyticsSource: "home_empty_first_send")
                        } label: {
                            Text("Send your first appreciation")
                                .font(Theme.body(15, weight: .semibold))
                                .foregroundStyle(Theme.onPrimary)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                                .background(Theme.ctaGradient, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .padding(.horizontal, 40)
                        .accessibilityLabel("Send your first appreciation")
                    } else if isGuestMode {
                        Button {
                            promptGuestSignIn(.send)
                        } label: {
                            Text("Sign in to thank someone")
                                .font(Theme.body(15, weight: .semibold))
                                .foregroundStyle(Theme.onPrimary)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                                .background(Theme.ctaGradient, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .padding(.horizontal, 40)
                        .accessibilityLabel("Sign in to thank someone")
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.top, page == .personal && showsFirstThanksCard ? 4 : 72)
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 24)
            .tabChromeBottomPadding()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func populatedFeed(
        for page: Scope,
        pageItems: [Gratitude],
        pageHearts: Set<UUID>,
        pageLoading: Bool
    ) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 14) {
                    if page == .personal, showsFirstThanksCard {
                        firstThanksCard
                            .padding(.top, 4)
                    }
                    if page == .personal, !pendingToAccept.isEmpty {
                        pendingAcceptSection
                    }

                    ForEach(Array(pageItems.enumerated()), id: \.element.id) { index, item in
                        feedCard(
                            item,
                            in: page,
                            pageHearts: pageHearts,
                            isNearEnd: index >= pageItems.count - 3
                        )
                    }

                    if (page == .personal ? personalLoadingMore : worldLoadingMore) {
                        ProgressView()
                            .tint(Theme.primary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                    }
                }
                .padding(.horizontal, 12)
                .tabChromeBottomPadding()
                .opacity(pageLoading ? 0.78 : 1)
                .animation(.easeInOut(duration: 0.28), value: pageLoading)
                // UIScrollView KVO — PreferenceKey on LazyVStack often never moves on iOS 17.
                .background {
                    ScrollOffsetReader { offset in
                        guard page == scope else { return }
                        handleFeedScroll(to: offset)
                    }
                }
            }
            .scrollDismissesKeyboard(.immediately)
            .refreshable { await load(for: page) }
            .onChange(of: scrollToPendingToken) { _, _ in
                guard page == .personal else { return }
                withAnimation(.easeInOut(duration: 0.35)) {
                    proxy.scrollTo("pendingThanks", anchor: .top)
                }
            }
        }
    }

    @ViewBuilder
    private var pendingAcceptSection: some View {
        pendingHeader
            .id("pendingThanks")
        ForEach(pendingToAccept) { item in
            AcceptPendingCard(
                gratitude: item,
                onAccepted: { accepted in
                    applyAcceptedPending(accepted)
                    presentPayItForward(from: accepted)
                },
                onDeclined: { id in
                    resolvedPendingIds.insert(id)
                    pendingToAccept.removeAll { $0.id == id }
                    Task { await refreshWidgetSnapshot() }
                },
                onFailed: { gratitude in
                    // Genuine network failure after optimistic remove —
                    // allow retry with a fresh button state.
                    resolvedPendingIds.remove(gratitude.id)
                    pendingCardEpoch[gratitude.id, default: 0] += 1
                    if !pendingToAccept.contains(where: { $0.id == gratitude.id }) {
                        pendingToAccept.insert(gratitude, at: 0)
                    }
                    mutateItems(for: .personal) { $0.removeAll { $0.id == gratitude.id } }
                    Task { await refreshWidgetSnapshot() }
                }
            )
            .id("pending-\(item.id)-\(pendingCardEpoch[item.id, default: 0])")
        }
    }

    private func feedCard(
        _ item: Gratitude,
        in page: Scope,
        pageHearts: Set<UUID>,
        isNearEnd: Bool
    ) -> some View {
        GratitudeCard(
            gratitude: item,
            isHearted: pageHearts.contains(item.id),
            onHeart: { toggleHeart(item, in: page) },
            onSelect: nil,
            isSelected: false,
            onOpenProfile: { path.append($0) },
            onHeartCountResolved: { count in
                applyResolvedHeartCount(count, for: item.id, in: page, pageHearts: pageHearts)
            },
            onOpenHeartsList: {
                path.append(
                    PeopleListRoute(
                        kind: .hearts,
                        gratitudeId: item.id,
                        heartCount: item.heartCount,
                        viewerHasHearted: pageHearts.contains(item.id)
                    )
                )
            },
            onOpenSeenList: {
                path.append(PeopleListRoute(kind: .seen, gratitudeId: item.id))
            }
        )
        .onAppear {
            if isNearEnd {
                Task { await loadMore(for: page) }
            }
        }
    }

    private func applyResolvedHeartCount(
        _ count: Int,
        for itemId: UUID,
        in page: Scope,
        pageHearts: Set<UUID>
    ) {
        mutateItems(for: page) { list in
            guard let idx = list.firstIndex(where: { $0.id == itemId }) else { return }
            let next = max(0, count)
            let hearted = pageHearts.contains(itemId)
            // Don't let a raced empty hearters query undo an optimistic heart.
            if hearted, next < max(1, list[idx].heartCount) { return }
            guard list[idx].heartCount != next else { return }
            list[idx].hearts = [CountHolder(count: next)]
        }
    }

    private var dismissSearchOnDrag: some Gesture {
        DragGesture(minimumDistance: 8).onChanged { _ in
            // Keep this off the results list — a parent drag was resigning search
            // and swallowing the pan, so rows below the fold could not be reached.
            guard searchFocused || searchActive else { return }
            dismissSearchKeyboard()
        }
    }

    private func dismissSearchKeyboard() {
        searchDismissNonce += 1
        if searchFocused { searchFocused = false }
        if searchActive { searchActive = false }
    }

    /// Hide search + top/bottom chrome while scrolling down; reveal on scroll up or at the top.
    private func handleFeedScroll(to newOffset: CGFloat) {
        // Empty / loading states don't use this ScrollView — still keep bar up if active.
        if shouldKeepSearchVisible {
            if !searchBarVisible { searchBarVisible = true }
            if chromeCollapsed { chromeCollapsed = false }
            recordScrollOffset(newOffset)
            return
        }

        // Near the top — always show.
        if newOffset <= 12 {
            setChromeExpanded(true, trackingOffset: newOffset)
            return
        }

        // Collapsing the chrome resizes the ScrollView and can fake a direction change.
        if Date() < scrollTracking.ignoreUntil {
            recordScrollOffset(newOffset)
            return
        }

        let delta = newOffset - scrollTracking.lastOffset
        // Ignore tiny jitter / rubber-band.
        guard abs(delta) >= 8 else {
            recordScrollOffset(newOffset)
            return
        }
        recordScrollOffset(newOffset)

        if delta > 0 {
            // Scrolling down (content moves up) — tuck chrome away.
            setChromeExpanded(false, trackingOffset: newOffset)
        } else {
            // Scrolling up — bring it back.
            setChromeExpanded(true, trackingOffset: newOffset)
        }
    }

    private func setChromeExpanded(_ expanded: Bool, trackingOffset: CGFloat) {
        recordScrollOffset(trackingOffset)
        let nextSearch = expanded
        let nextCollapsed = !expanded
        let searchChanged = searchBarVisible != nextSearch
        let chromeChanged = chromeCollapsed != nextCollapsed
        guard searchChanged || chromeChanged else { return }
        searchBarVisible = nextSearch
        chromeCollapsed = nextCollapsed
        // Cover the slide animation so the ScrollView resize doesn’t flip direction.
        scrollTracking.ignoreUntil = Date().addingTimeInterval(0.34)
    }

    private var pendingHeader: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(pendingToAccept.count == 1
                 ? "1 appreciation waiting for you"
                 : "\(pendingToAccept.count) appreciations waiting for you")
                .font(Theme.display(18, weight: .semibold))
                .foregroundStyle(Theme.textPrimary)
            Text("Accept to add them to your profile and the feed.")
                .font(Theme.body(13))
                .foregroundStyle(Theme.textSecondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 4)
    }

    private func applyAcceptedPending(_ gratitude: Gratitude) {
        resolvedPendingIds.insert(gratitude.id)
        pendingToAccept.removeAll { $0.id == gratitude.id }
        guard gratitude.status == .accepted else {
            Task { await refreshWidgetSnapshot() }
            return
        }

        // My Feed: anything you sent or received.
        upsertAccepted(gratitude, into: .personal)

        // World Feed: public accepts only (matches worldFeed query).
        if gratitude.senderMarkedPublic {
            upsertAccepted(gratitude, into: .world)
        }

        Task { await refreshWidgetSnapshot() }
    }

    private func upsertAccepted(_ gratitude: Gratitude, into scope: Scope) {
        mutateItems(for: scope) { list in
            if let idx = list.firstIndex(where: { $0.id == gratitude.id }) {
                list[idx] = gratitude
            } else {
                list.insert(gratitude, at: 0)
            }
            list.sort { $0.acceptanceSortDate > $1.acceptanceSortDate }
        }
    }

    /// After compose: bump pending-sent chrome; if somehow already accepted, insert into feeds.
    private func applyCreated(_ gratitude: Gratitude) {
        guard let userId = auth.userId, gratitude.authorId == userId else { return }
        if gratitude.status == .accepted {
            upsertAccepted(gratitude, into: .personal)
            if gratitude.senderMarkedPublic {
                upsertAccepted(gratitude, into: .world)
            }
        } else {
            pendingSentCount += 1
        }
    }

    private func applyProfileUpdate(_ updated: Profile) {
        for scope in Scope.allCases {
            mutateItems(for: scope) { list in
                for i in list.indices {
                    if list[i].authorId == updated.id { list[i].author = updated }
                    if list[i].recipientId == updated.id { list[i].recipient = updated }
                }
            }
        }
        for i in pendingToAccept.indices {
            if pendingToAccept[i].authorId == updated.id { pendingToAccept[i].author = updated }
            if pendingToAccept[i].recipientId == updated.id { pendingToAccept[i].recipient = updated }
        }
    }

    private func presentPayItForward(from gratitude: Gratitude) {
        // Accept fires twice (optimistic + confirmed) — only nudge once per post.
        guard !payItForwardPresentedIds.contains(gratitude.id) else { return }
        payItForwardPresentedIds.insert(gratitude.id)
        payItForwardDidThank = false
        Analytics.payItForwardOffered(
            parentGratitudeId: gratitude.id,
            surface: "feed",
            source: "feed_accept"
        )
        let name = gratitude.author?.fullName
            ?? gratitude.author?.displayName
            ?? gratitude.author?.username
        // Hide the first-send tip for the settle delay, before the sheet exists.
        postRippleSheetPresented(true)
        // Slight delay so the pending card dismiss animation settles first.
        // The impression fires from the card's onAppear, not from this delay.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
            payItForwardParentId = gratitude.id
            payItForwardFromName = name ?? "someone"
            payItForwardSenderProfile = gratitude.author
            payItForwardAcceptedMessage = gratitude.message
            postRippleSheetPresented(true)
            presentFeedSheet(.payItForward)
        }
    }

    private func handlePostAcceptChoice(_ choice: PostAcceptChoice) {
        payItForwardDidThank = true
        if let parentId = payItForwardParentId {
            Analytics.payItForwardTapped(
                parentGratitudeId: parentId,
                surface: "feed",
                source: "feed_accept",
                path: choice.path.rawValue
            )
        }
        // Remind-tonight already scheduled the local notification inside the card.
        guard choice.path != .remindTonight, choice.path != .calendarConnect else { return }

        FirstSendTip.markComposerOpened()
        let toField: String?
        if let email = choice.recipientEmail, !email.isEmpty {
            toField = email
        } else if let name = choice.recipientName, !name.isEmpty {
            toField = name
        } else {
            toField = nil
        }
        composeRecipient = toField
        composeRecipientProfile = choice.path == .thankBack ? payItForwardSenderProfile : nil
        composeInitialMessage = choice.message
        composeInspiredById = payItForwardParentId
        composeInspiredByName = payItForwardFromName
        composeAnalyticsSource = "post_accept_\(choice.path.rawValue)"
        // Dismiss pay-it-forward first — opening compose while it is up stacks sheets.
        pendingComposeAfterSheet = true
        feedSheet = nil
    }

    private func postRippleSheetPresented(_ presented: Bool) {
        NotificationCenter.default.post(
            name: .payItForwardSheetPresented,
            object: nil,
            userInfo: ["presented": presented]
        )
    }

    private func applyPendingList(_ pending: [Gratitude]) {
        // Once accepted/declined this session, never resurrect — even if a stale
        // pending query still returns the row (or a failed twin request tries to).
        pendingToAccept = pending.filter { !resolvedPendingIds.contains($0.id) }
    }

    /// Soft-fail pending load — never blank the accepted feed on a pending error.
    private func loadPendingAcceptBundle(userId: UUID) async -> (pending: [Gratitude], pendingSent: Int) {
        do {
            async let pendingTask = GratitudeService.pendingToAccept(
                userId: userId,
                email: auth.currentProfile?.email,
                phone: auth.currentProfile?.phone
            )
            async let pendingSentTask = GratitudeService.pendingCount(authorId: userId)
            let pending = userBlocks.filterGratitudes(try await pendingTask)
            let pendingSent = try await pendingSentTask
            return (pending, pendingSent)
        } catch {
            if !error.isCancellation {
                Analytics.capture("home_pending_load_failed", [
                    "message": String(error.localizedDescription.prefix(120)),
                ])
            }
            return (pendingToAccept, pendingSentCount)
        }
    }

    /// Lightweight pending refresh (Home selected, push, focusReceived) without reloading the feed.
    private func refreshPendingAccept(reason: String) async {
        guard let userId = auth.userId else { return }
        let bundle = await loadPendingAcceptBundle(userId: userId)
        for item in bundle.pending where !resolvedPendingIds.contains(item.id) {
            await GratitudeService.ensurePendingRecipientLinked(item, userId: userId)
        }
        applyPendingList(bundle.pending)
        pendingSentCount = bundle.pendingSent
        await refreshWidgetSnapshot()
        Analytics.capture("home_pending_refreshed", [
            "reason": reason,
            "pending_count": bundle.pending.count,
        ])
    }

    private func lastLoadedAt(for target: Scope) -> Date? {
        target == .personal ? personalLastLoadedAt : worldLastLoadedAt
    }

    private func markLoaded(for target: Scope, at date: Date = Date()) {
        if target == .personal {
            personalLastLoadedAt = date
            personalLoadedOnce = true
        } else {
            worldLastLoadedAt = date
            worldLoadedOnce = true
        }
    }

    private func invalidateFeedFreshness() {
        personalLastLoadedAt = nil
        worldLastLoadedAt = nil
    }

    private func isFeedStale(_ target: Scope) -> Bool {
        guard let last = lastLoadedAt(for: target) else { return true }
        return Date().timeIntervalSince(last) >= Self.feedStaleAfter
    }

    private func isLoadedOnce(_ target: Scope) -> Bool {
        target == .personal ? personalLoadedOnce : worldLoadedOnce
    }

    /// Tab / foreground refresh. Foreground always reloads the visible feed and
    /// catches up the other feed so World doesn’t lag My Feed after a long absence.
    private func softRefreshIfStale(reason: String) async {
        let target = scope
        let forceVisible = reason == "foreground"
        let loadedOnce = isLoadedOnce(target)

        if forceVisible || !loadedOnce || isFeedStale(target) {
            await load(for: target)
        } else {
            await refreshPendingAccept(reason: reason)
        }

        let other: Scope = target == .personal ? .world : .personal
        guard isLoadedOnce(other), forceVisible || isFeedStale(other) else { return }
        await load(for: other)
    }

    private func prefetchOpposite(of current: Scope) async {
        let other: Scope = current == .personal ? .world : .personal
        let alreadyLoaded = isLoadedOnce(other)
        guard !alreadyLoaded || isFeedStale(other) else { return }
        await load(for: other)
    }

    private func nextLoadGeneration(for target: Scope) -> Int {
        if target == .personal {
            personalLoadGeneration += 1
            return personalLoadGeneration
        }
        worldLoadGeneration += 1
        return worldLoadGeneration
    }

    private func currentLoadGeneration(for target: Scope) -> Int {
        target == .personal ? personalLoadGeneration : worldLoadGeneration
    }

    private func load(for target: Scope) async {
        if isGuestMode {
            guard target == .world else {
                promptGuestSignIn(.myFeed)
                setLoading(false, for: target)
                return
            }
        } else {
            guard auth.userId != nil else { return }
        }
        let userId = auth.userId
        let generation = nextLoadGeneration(for: target)
        setLoading(true, for: target)
        setError(nil, for: target)
        do {
            let pageResult: GratitudeService.GratitudePage
            if target == .personal, let userId {
                pageResult = try await GratitudeService.personalFeed(userId: userId)
            } else {
                pageResult = try await GratitudeService.worldFeed()
            }

            let result = userBlocks.filterGratitudes(pageResult.items)
            // Soft-fail pending so a cancel/error there never blocks applying the feed.
            let pending: [Gratitude]
            let pendingSent: Int
            if let userId {
                let pendingBundle = await loadPendingAcceptBundle(userId: userId)
                pending = pendingBundle.pending
                pendingSent = pendingBundle.pendingSent
            } else {
                pending = []
                pendingSent = 0
            }

            guard generation == currentLoadGeneration(for: target) else { return }

            // Empty personal feed → show World so Home isn't a blank screen
            // (especially on iPad, where the page TabView can ignore a bare
            // selection flip). Keep My Feed when there are pending accepts —
            // those only render on Personal.
            // An empty My Feed normally opens World. Keep My Feed when the
            // first-thanks card is the thing on that page.
            if !isGuestMode, target == .personal, result.isEmpty, pending.isEmpty, !didAutoSwitchToWorld, !showsFirstThanksCard {
                didAutoSwitchToWorld = true
                applyPendingList(pending)
                pendingSentCount = pendingSent
                setItems([], for: .personal)
                setHearts([], for: .personal)
                personalHasMore = false
                markLoaded(for: .personal)
                setLoading(false, for: .personal)
                await refreshWidgetSnapshot()
                suppressNextScopeHaptic = true
                feedPagerEpoch += 1
                withAnimation(Self.scopeSwitchAnimation) {
                    scope = .world
                }
                // Load World here so the rebuilt pager isn't stuck on an empty page
                // waiting for `.task(id: scope)` (unreliable after the id bump on iPad).
                await load(for: .world)
                return
            }

            // Apply posts + pending immediately. Hearts / recipient-link follow-up
            // must not gate the visible feed — refreshable cancellation used to
            // leave users on a stale list after a successful fetch.
            withAnimation(.easeInOut(duration: 0.28)) {
                setItems(result, for: target)
                if target == .personal {
                    personalHasMore = pageResult.hasMore
                } else {
                    worldHasMore = pageResult.hasMore
                }
                applyPendingList(pending)
                pendingSentCount = pendingSent
            }
            markLoaded(for: target)

            if let userId {
                for item in pending where !resolvedPendingIds.contains(item.id) {
                    await GratitudeService.ensurePendingRecipientLinked(item, userId: userId)
                }
            }

            guard generation == currentLoadGeneration(for: target) else { return }

            let heartIds: Set<UUID>
            if let userId {
                heartIds = (try? await GratitudeService.myHearts(
                    userId: userId,
                    among: result.map(\.id)
                )) ?? hearts(for: target)
            } else {
                heartIds = []
            }

            guard generation == currentLoadGeneration(for: target) else { return }

            setHearts(heartIds, for: target)
            await refreshWidgetSnapshot()
        } catch {
            if !error.isCancellation {
                setError(error.localizedDescription, for: target)
            }
        }
        if generation == currentLoadGeneration(for: target) {
            withAnimation(.easeInOut(duration: 0.28)) {
                setLoading(false, for: target)
            }
        }
    }

    /// Append older feed items when the user scrolls near the end of the list.
    private func loadMore(for target: Scope) async {
        if isGuestMode {
            guard target == .world else { return }
        } else {
            guard auth.userId != nil else { return }
        }
        let userId = auth.userId
        let hasMore = target == .personal ? personalHasMore : worldHasMore
        let loadingMore = target == .personal ? personalLoadingMore : worldLoadingMore
        guard hasMore, !loadingMore, !isLoading(for: target) else { return }
        let current = items(for: target)
        guard let before = current.last?.acceptedAt ?? current.last?.createdAt else { return }
        // Ignore this page if a full refresh bumps the generation mid-flight.
        let generation = currentLoadGeneration(for: target)

        if target == .personal { personalLoadingMore = true } else { worldLoadingMore = true }
        defer {
            if target == .personal { personalLoadingMore = false } else { worldLoadingMore = false }
        }

        do {
            let pageResult: GratitudeService.GratitudePage
            if target == .personal, let userId {
                pageResult = try await GratitudeService.personalFeed(userId: userId, before: before)
            } else {
                pageResult = try await GratitudeService.worldFeed(before: before)
            }
            guard generation == currentLoadGeneration(for: target) else { return }
            let fresh = userBlocks.filterGratitudes(pageResult.items)
            var existing = Set(items(for: target).map(\.id))
            let appended = fresh.filter { existing.insert($0.id).inserted }
            guard !appended.isEmpty || !pageResult.hasMore else {
                // Cursor didn't advance — stop to avoid a tight loop.
                if target == .personal { personalHasMore = false } else { worldHasMore = false }
                return
            }
            let newHearts: Set<UUID>
            if let userId {
                newHearts = (try? await GratitudeService.myHearts(
                    userId: userId,
                    among: appended.map(\.id)
                )) ?? []
            } else {
                newHearts = []
            }
            guard generation == currentLoadGeneration(for: target) else { return }
            mutateItems(for: target) { $0.append(contentsOf: appended) }
            mutateHearts(for: target) { $0.formUnion(newHearts) }
            if target == .personal {
                personalHasMore = pageResult.hasMore
            } else {
                worldHasMore = pageResult.hasMore
            }
        } catch {
            if !error.isCancellation {
                // Soft-fail: keep current list; user can pull to refresh.
            }
        }
    }

    private func refreshWidgetSnapshot() async {
        guard let userId = auth.userId else { return }
        await WidgetSnapshotRefresher.refresh(
            displayName: auth.currentProfile?.displayName,
            userId: userId,
            email: auth.currentProfile?.email,
            phone: auth.currentProfile?.phone,
            pendingToAccept: pendingToAccept.count
        )
    }

    private func promptGuestSignIn(_ reason: GuestSignInReason) {
        if let onRequestSignIn {
            onRequestSignIn(reason)
            return
        }
        if let requestGuestSignIn {
            requestGuestSignIn(reason)
            return
        }
        guestSignInReason = reason
        presentFeedSheet(.guestSignIn)
        Analytics.capture("guest_sign_in_prompted", ["reason": reason.rawValue])
    }

    private func toggleHeart(_ item: Gratitude, in page: Scope) {
        guard let userId = auth.userId else {
            promptGuestSignIn(.heart)
            return
        }
        let wasHearted = hearts(for: page).contains(item.id)
        // Optimistic update
        mutateHearts(for: page) { set in
            if wasHearted { set.remove(item.id) } else { set.insert(item.id) }
        }
        Analytics.capture(wasHearted ? "appreciation_unhearted" : "appreciation_hearted", [
            "scope": page.rawValue.lowercased(),
        ])
        let delta = wasHearted ? -1 : 1
        // Snapshot the pre-toggle count from the live list (may already be raised by hearters).
        // Floor at 1 when removing our own heart so a stale embed of 0 doesn’t no-op the drop.
        let storedCount = items(for: page).first(where: { $0.id == item.id })?.heartCount
            ?? item.heartCount
        let previousCount = max(storedCount, wasHearted ? 1 : 0)
        let nextCount = max(0, previousCount + delta)
        mutateItems(for: page) { list in
            if let idx = list.firstIndex(where: { $0.id == item.id }) {
                list[idx].hearts = [CountHolder(count: nextCount)]
            }
        }
        // Keep the other scope's card in sync only when the same post is cached there.
        // Use the same absolute nextCount — delta on a stale other-scope embed is
        // what turned a re-heart into 3 when World still held 2.
        let other: Scope = page == .personal ? .world : .personal
        if items(for: other).contains(where: { $0.id == item.id }) {
            mutateItems(for: other) { list in
                if let idx = list.firstIndex(where: { $0.id == item.id }) {
                    list[idx].hearts = [CountHolder(count: nextCount)]
                }
            }
            mutateHearts(for: other) { set in
                if wasHearted { set.remove(item.id) } else { set.insert(item.id) }
            }
        }
        Task {
            do {
                if wasHearted {
                    try await GratitudeService.unheart(gratitudeId: item.id, userId: userId)
                } else {
                    try await GratitudeService.heart(
                        gratitudeId: item.id,
                        userId: userId,
                        authorId: item.authorId,
                        recipientId: item.recipientId
                    )
                }
            } catch {
                // Revert on failure
                mutateHearts(for: page) { set in
                    if wasHearted { set.insert(item.id) } else { set.remove(item.id) }
                }
                mutateItems(for: page) { list in
                    if let idx = list.firstIndex(where: { $0.id == item.id }) {
                        list[idx].hearts = [CountHolder(count: max(0, previousCount))]
                    }
                }
                if items(for: other).contains(where: { $0.id == item.id }) {
                    mutateHearts(for: other) { set in
                        if wasHearted { set.insert(item.id) } else { set.remove(item.id) }
                    }
                    mutateItems(for: other) { list in
                        if let idx = list.firstIndex(where: { $0.id == item.id }) {
                            list[idx].hearts = [CountHolder(count: max(0, previousCount))]
                        }
                    }
                }
            }
        }
    }
}

struct GratitudeCard: View {
    let gratitude: Gratitude
    let isHearted: Bool
    let onHeart: () -> Void
    /// When set (iPad split), opens the post in the detail column instead of pushing.
    var onSelect: (() -> Void)? = nil
    var isSelected: Bool = false
    /// Prefer programmatic profile open so avatars work inside multi-column shells.
    var onOpenProfile: ((Profile) -> Void)? = nil
    /// Keep the parent list’s embedded count in sync when hearters load a higher value.
    var onHeartCountResolved: ((Int) -> Void)? = nil
    var onOpenHeartsList: (() -> Void)? = nil
    var onOpenSeenList: (() -> Void)? = nil
    @Environment(AuthService.self) private var auth

    @State private var liveHeartCount = 0
    @State private var fullScreenImageURL: URL?

    private var shownHeartCount: Int {
        HeartCountDisplay.resolve(
            embedded: gratitude.heartCount,
            live: liveHeartCount,
            viewerHasHearted: isHearted
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 10) {
                ProfileAvatarLink(
                    profile: gratitude.author,
                    size: 38,
                    onOpen: onOpenProfile
                )
                VStack(alignment: .leading, spacing: 2) {
                    // Single flowing sentence so long names wrap naturally.
                    // Profile names are links; “thanked” / unknown recipient open the post.
                    openControl {
                        Text(thankedHeadline)
                            .multilineTextAlignment(.leading)
                            .lineSpacing(1)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                            .tint(Theme.textPrimary)
                    }
                    .environment(\.openURL, OpenURLAction(handler: handleThankedHeadlineURL))

                    openControl {
                        Group {
                            if let date = gratitude.displayDate {
                                Text(date, format: .relative(presentation: .named))
                                    .font(Theme.body(12))
                                    .foregroundStyle(Theme.textTertiary)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                }
            }

            openControl {
                LinkifiedText(
                    text: gratitude.message,
                    font: Theme.body(15),
                    foreground: Theme.textPrimary.opacity(0.92)
                )
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            if let url = gratitude.mediaURL {
                let isVideo = gratitude.mediaType?.lowercased().hasPrefix("video") == true
                if isVideo {
                    FlexiblePostMedia(url: url, mediaType: gratitude.mediaType, maxHeight: 420)
                } else {
                    Button { fullScreenImageURL = url } label: {
                        FlexiblePostImage(url: url, maxHeight: 420)
                    }
                    .buttonStyle(.plain)
                }
            }

            HStack(spacing: 12) {
                Button(action: onHeart) {
                    HStack(spacing: 5) {
                        Image(systemName: isHearted ? "heart.fill" : "heart")
                            .foregroundStyle(isHearted ? Theme.coral : Theme.textSecondary)
                        Text("\(shownHeartCount)")
                            .foregroundStyle(Theme.textSecondary)
                    }
                    .font(Theme.body(14, weight: .medium))
                    .padding(.vertical, 6)
                    .padding(.horizontal, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(
                    isHearted
                        ? "Remove heart"
                        : (auth.userId == nil ? "Sign in to heart" : "Heart")
                )

                HeartedByView(
                    gratitudeId: gratitude.id,
                    heartCount: shownHeartCount,
                    viewerHasHearted: isHearted,
                    onOpenProfile: onOpenProfile,
                    onCountResolved: { count in
                        // Ignore stale under-counts while our heart is still on
                        // (hearters query can race the insert).
                        if isHearted, count < max(1, gratitude.heartCount, liveHeartCount) {
                            return
                        }
                        if count < liveHeartCount {
                            liveHeartCount = count
                        } else {
                            liveHeartCount = max(liveHeartCount, count)
                        }
                        onHeartCountResolved?(count)
                    },
                    onRequestList: onOpenHeartsList
                )

                SeenByView(
                    gratitudeId: gratitude.id,
                    enabled: {
                        guard let userId = auth.userId else { return false }
                        return gratitude.authorId == userId || gratitude.recipientId == userId
                    }(),
                    onOpenProfile: onOpenProfile,
                    onRequestList: onOpenSeenList
                )

                Spacer(minLength: 0)

                AppreciationPrivacyMark(
                    visibility: gratitude.visibility,
                    acceptedAsPrivate: gratitude.acceptedAsPrivate
                )
            }
        }
        .padding(16)
        .card()
        .overlay {
            if isSelected {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(Theme.coral.opacity(0.85), lineWidth: 2)
            }
        }
        .fullScreenCover(item: $fullScreenImageURL) { url in
            FullScreenImageView(url: url)
        }
        .onChange(of: gratitude.id) { _, _ in
            liveHeartCount = 0
            recordFeedSeenIfNeeded()
        }
        .onChange(of: gratitude.heartCount) { _, newCount in
            // Must follow unheart down — a one-way max left the name row stuck on.
            if newCount < liveHeartCount {
                liveHeartCount = newCount
            } else {
                liveHeartCount = max(liveHeartCount, newCount)
            }
        }
        .onChange(of: isHearted) { _, hearted in
            if !hearted, liveHeartCount > gratitude.heartCount {
                liveHeartCount = gratitude.heartCount
            }
        }
        .onChange(of: auth.userId) { _, userId in
            // Card may appear while auth is still resolving after login.
            if userId != nil { recordFeedSeenIfNeeded() }
        }
        .onAppear {
            recordFeedSeenIfNeeded()
        }
    }

    /// Feed impression counts as “seen by” for the author/recipient list.
    /// Unstructured `Task` so a fast scroll-away doesn’t cancel the RPC.
    private func recordFeedSeenIfNeeded() {
        guard let userId = auth.userId else { return }
        guard userId != gratitude.authorId else { return }
        let gratitudeId = gratitude.id
        let authorId = gratitude.authorId
        Task {
            await GratitudeService.recordView(
                gratitudeId: gratitudeId,
                userId: userId,
                authorId: authorId
            )
        }
    }

    @ViewBuilder
    private func openControl<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        if let onSelect {
            Button(action: onSelect, label: content)
                .buttonStyle(.plain)
        } else {
            NavigationLink(value: gratitude, label: content)
                .buttonStyle(.plain)
        }
    }

    /// “Alex thanked Jordan” as one wrapping Text — avoids HStack gaps when names break.
    private var thankedHeadline: AttributedString {
        var author = AttributedString(gratitude.author?.displayName ?? "Someone")
        author.font = Theme.body(15, weight: .semibold)
        author.foregroundColor = Theme.textPrimary
        author.underlineStyle = []
        if gratitude.author != nil {
            author.link = URL(string: "openthanks-card://author")
        }

        var thanked = AttributedString(" thanked ")
        thanked.font = Theme.body(15)
        thanked.foregroundColor = Theme.textSecondary
        thanked.underlineStyle = []

        var recipient = AttributedString(gratitude.recipientDisplayName)
        recipient.font = Theme.body(15, weight: .semibold)
        recipient.foregroundColor = Theme.textPrimary
        recipient.underlineStyle = []
        if gratitude.recipient != nil {
            recipient.link = URL(string: "openthanks-card://recipient")
        }

        return author + thanked + recipient
    }

    private func handleThankedHeadlineURL(_ url: URL) -> OpenURLAction.Result {
        switch url.host {
        case "author":
            if let profile = gratitude.author {
                onOpenProfile?(profile)
                return .handled
            }
        case "recipient":
            if let profile = gratitude.recipient {
                onOpenProfile?(profile)
                return .handled
            }
        default:
            break
        }
        return .discarded
    }
}

struct AvatarView: View {
    let profile: Profile?
    var size: CGFloat = 40

    var body: some View {
        Group {
            if let url = profile?.avatarURL {
                CachedAsyncImage(url: url, maxPixelSize: RemoteImageCache.avatarMaxPixelSize) { image in
                    image.resizable().aspectRatio(contentMode: .fill)
                } placeholder: {
                    initials
                }
            } else {
                initials
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
    }

    private var initials: some View {
        ZStack {
            Circle().fill(Theme.surfaceRaised)
            Text(String((profile?.displayName ?? "?").prefix(1)).uppercased())
                .font(Theme.body(size * 0.42, weight: .semibold))
                .foregroundStyle(Theme.coralLight)
        }
    }
}

// MARK: - Home people search

/// Per-page scroll offsets without publishing every pixel to SwiftUI.
private final class FeedScrollTracking {
    var lastOffset: CGFloat = 0
    var personalOffset: CGFloat = 0
    var worldOffset: CGFloat = 0
    var ignoreUntil: Date = .distantPast
}

private enum HomeSearchSpace {
    static let name = "homeFeedChrome"
}

/// Tracks the results list's scroll view without publishing on every pixel.
private final class HomeSearchScrollBox {
    weak var scrollView: UIScrollView?
    var keepVisible = false
    var isInteracting: Bool {
        if keepVisible { return true }
        guard let scrollView else { return false }
        return scrollView.isTracking || scrollView.isDragging || scrollView.isDecelerating
    }
}

private struct HomeSearchFieldBottomKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        let next = nextValue()
        if next > 0 { value = next }
    }
}

private struct HomeSearchContentHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

/// Compact people search under the Home brand row — opens profiles or invites
/// someone who isn't on OpenThanks yet (matches the web home search).
private struct HomeProfileSearch: View {
    var focused: FocusState<Bool>.Binding
    var viewportHeight: CGFloat = 0
    var keyboardCover: CGFloat = 0
    var dismissNonce: Int = 0
    /// Reports whether the field has a non-empty query (keeps the bar visible while typing).
    var onQueryChange: ((Bool) -> Void)? = nil
    /// True while the field is focused or results are still on screen.
    var onSessionChange: ((Bool) -> Void)? = nil
    var onSelect: (Profile) -> Void
    var onInvite: (String) -> Void

    @Environment(UserBlockService.self) private var userBlocks
    @State private var query = ""
    @State private var results: [Profile] = []
    @State private var searching = false
    @State private var didSearch = false
    /// Set when the user leaves search without scrolling the results (tap outside, Cancel).
    @State private var resultsDismissed = false
    @State private var fieldBottom: CGFloat = 0
    @State private var scrollBox = HomeSearchScrollBox()

    private var trimmed: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var showResults: Bool {
        trimmed.count >= 2 && !resultsDismissed
    }

    private var searchSessionActive: Bool {
        focused.wrappedValue || showResults
    }

    /// Space under the field, above the keyboard, so the list scrolls instead of
    /// pushing the header off the top of the screen.
    private var resultsMaxHeight: CGFloat {
        let chrome = max(viewportHeight, 0)
        let cover = min(max(keyboardCover, 0), chrome)
        guard fieldBottom > 1 else { return max(0, chrome * 0.62 - cover) }
        return max(0, chrome - fieldBottom - 8 - cover)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            searchField

            if showResults {
                resultsPanel
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .layoutPriority(showResults ? 1 : 0)
        .animation(.easeInOut(duration: 0.18), value: showResults)
        .animation(.easeInOut(duration: 0.18), value: results.map(\.id))
        .onPreferenceChange(HomeSearchFieldBottomKey.self) { newValue in
            // fieldBottom drives resultsMaxHeight. Writing every layout pass
            // (chrome collapse, Cancel, keyboard) loops: preference → layout →
            // preference → "tried to update multiple times per frame" and can
            // freeze the main thread (including over the logout heart splash).
            guard showResults else { return }
            guard abs(newValue - fieldBottom) > 1 else { return }
            Task { @MainActor in
                guard abs(newValue - fieldBottom) > 1 else { return }
                fieldBottom = newValue
            }
        }
        .onChange(of: trimmed) { _, value in
            onQueryChange?(!value.isEmpty)
            if value.count >= 2 && focused.wrappedValue {
                resultsDismissed = false
            }
            if value.count < 2 {
                scrollBox.keepVisible = false
            }
        }
        .onChange(of: focused.wrappedValue) { _, isFocused in
            if isFocused {
                resultsDismissed = false
                scrollBox.keepVisible = false
                onQueryChange?(!trimmed.isEmpty)
                return
            }
            // Scrolling the results resigns the field. Keep the list up so the
            // rest of the people stay reachable after the keyboard drops.
            if scrollBox.isInteracting {
                scrollBox.keepVisible = true
                return
            }
            resultsDismissed = true
        }
        .onChange(of: searchSessionActive) { _, active in
            onSessionChange?(active)
        }
        .onChange(of: dismissNonce) { _, _ in
            resultsDismissed = true
            scrollBox.keepVisible = false
        }
        .task(id: trimmed) {
            await runSearch(for: trimmed)
        }
    }

    private var searchField: some View {
        HStack(spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(focused.wrappedValue ? Theme.coral : Theme.textTertiary)

                TextField("Search for someone to thank", text: $query)
                    .font(Theme.body(15))
                    .foregroundStyle(Theme.textPrimary)
                    .textInputAutocapitalization(.words)
                    .autocorrectionDisabled()
                    .focused(focused)
                    .submitLabel(.search)
                    .accessibilityLabel("Search for someone to thank")

                if !query.isEmpty {
                    Button {
                        query = ""
                        results = []
                        searching = false
                        didSearch = false
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 16))
                            .foregroundStyle(Theme.textTertiary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear search")
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(focused.wrappedValue ? Theme.coral.opacity(0.45) : Theme.hairline, lineWidth: 1)
            )
            .background {
                // Only measure while results need a height cap — continuous
                // preference writes during feed scroll spam the layout engine.
                if showResults {
                    GeometryReader { proxy in
                        Color.clear.preference(
                            key: HomeSearchFieldBottomKey.self,
                            value: proxy.frame(in: .named(HomeSearchSpace.name)).maxY
                        )
                    }
                }
            }

            // Native search-bar Cancel — ends editing and restores the tab bar.
            // Stays up after the keyboard drops so the results can still be dismissed.
            if searchSessionActive {
                Button("Cancel") {
                    clear()
                }
                .font(Theme.body(15, weight: .medium))
                .foregroundStyle(Theme.primary)
                .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.18), value: searchSessionActive)
    }

    private var resultsPanel: some View {
        Group {
            if searching && results.isEmpty {
                HStack(spacing: 10) {
                    ProgressView().tint(Theme.primary).controlSize(.small)
                    Text("Searching…")
                        .font(Theme.body(14))
                        .foregroundStyle(Theme.textSecondary)
                    Spacer()
                }
                .padding(14)
            } else if !results.isEmpty {
                HomeSearchResultsList(maxHeight: resultsMaxHeight, scrollBox: scrollBox) {
                    resultRows
                }
            } else if didSearch {
                VStack(spacing: 12) {
                    Text("No one named “\(trimmed)” yet")
                        .font(Theme.body(14))
                        .foregroundStyle(Theme.textSecondary)
                        .multilineTextAlignment(.center)

                    Button {
                        focused.wrappedValue = false
                        onInvite(trimmed)
                        clear()
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "heart.fill")
                                .font(.system(size: 12, weight: .bold))
                            Text("Thank \(trimmed)")
                                .font(Theme.body(14, weight: .semibold))
                        }
                        .foregroundStyle(Theme.onPrimary)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(Theme.ctaGradient, in: Capsule())
                    }
                    .buttonStyle(.plain)

                    Text("We’ll help you send them an appreciation.")
                        .font(Theme.body(12))
                        .foregroundStyle(Theme.textTertiary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(16)
            }
        }
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Theme.hairline)
        )
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var resultRows: some View {
        VStack(spacing: 0) {
            ForEach(Array(results.enumerated()), id: \.element.id) { index, profile in
                Button {
                    focused.wrappedValue = false
                    onSelect(profile)
                    clear()
                } label: {
                    HStack(spacing: 12) {
                        AvatarView(profile: profile, size: 40)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(profile.displayName)
                                .font(Theme.body(15, weight: .semibold))
                                .foregroundStyle(Theme.textPrimary)
                                .lineLimit(1)
                            if !profile.username.isEmpty {
                                Text("@\(profile.username)")
                                    .font(Theme.body(13))
                                    .foregroundStyle(Theme.textSecondary)
                                    .lineLimit(1)
                            } else if let headline = profile.headline, !headline.isEmpty {
                                Text(headline)
                                    .font(Theme.body(13))
                                    .foregroundStyle(Theme.textSecondary)
                                    .lineLimit(1)
                            }
                        }
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Theme.textTertiary)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 11)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if index < results.count - 1 {
                    Rectangle()
                        .fill(Theme.hairline)
                        .frame(height: 0.5)
                        .padding(.leading, 66)
                }
            }
        }
    }

    private func clear() {
        query = ""
        results = []
        searching = false
        didSearch = false
        resultsDismissed = true
        scrollBox.keepVisible = false
        focused.wrappedValue = false
        onQueryChange?(false)
    }

    private func runSearch(for current: String) async {
        guard current.count >= 2 else {
            results = []
            searching = false
            didSearch = false
            return
        }

        searching = true
        didSearch = false
        try? await Task.sleep(for: .milliseconds(180))
        guard !Task.isCancelled else { return }

        do {
            let found = try await GratitudeService.searchProfiles(query: current)
            guard !Task.isCancelled else { return }
            results = userBlocks.filterProfiles(found)
            didSearch = true
        } catch {
            if !error.isCancellation {
                results = []
                didSearch = true
            }
        }
        searching = false
    }
}

/// Scrolls people-search rows inside the space under the field. Shorter lists
/// stay content-sized so the feed still shows underneath.
private struct HomeSearchResultsList<Content: View>: View {
    var maxHeight: CGFloat
    var scrollBox: HomeSearchScrollBox
    @ViewBuilder var content: () -> Content
    @State private var contentHeight: CGFloat = 0

    var body: some View {
        ScrollView {
            content()
                // Unbounded height so later rows stay in the content size instead of
                // being compressed into the viewport (which makes the list unscrollable).
                .fixedSize(horizontal: false, vertical: true)
                .background {
                    GeometryReader { proxy in
                        Color.clear.preference(key: HomeSearchContentHeightKey.self, value: proxy.size.height)
                    }
                }
                .background {
                    ScrollOffsetReader { offset in
                        if offset > 1 { scrollBox.keepVisible = true }
                    } onScrollView: { scroll in
                        scrollBox.scrollView = scroll
                    }
                }
        }
        .scrollDismissesKeyboard(.immediately)
        .scrollBounceBehavior(.basedOnSize)
        .onPreferenceChange(HomeSearchContentHeightKey.self) { height in
            if abs(height - contentHeight) > 0.5 {
                contentHeight = height
            }
        }
        .frame(height: resolvedHeight)
        .frame(maxWidth: .infinity, alignment: .top)
    }

    private var resolvedHeight: CGFloat {
        guard maxHeight > 1 else { return 0 }
        guard contentHeight > 1 else { return maxHeight }
        return min(contentHeight, maxHeight)
    }
}
