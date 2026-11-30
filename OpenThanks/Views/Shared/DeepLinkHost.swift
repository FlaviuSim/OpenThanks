import SwiftUI

/// Presents Universal Link destinations as a full-screen cover.
/// Pass `auth` explicitly — `@Environment(AuthService.self)` on a modifier
/// applied outside `.environment(auth)` crashes at launch.
struct DeepLinkHostModifier: ViewModifier {
    @Bindable var deepLinks: DeepLinkRouter
    var auth: AuthService
    @Environment(UserBlockService.self) private var userBlocks
    /// Set before the sheet dismisses on "Thank someone", so that dismiss is not a dismissal.
    @State private var payItForwardDidThank = false

    private var showPayItForward: Binding<Bool> {
        Binding(
            get: { deepLinks.payItForwardFromName != nil },
            set: { presented in
                guard !presented else { return }
                let parentId = deepLinks.payItForwardParentId
                let wasShowing = deepLinks.payItForwardFromName != nil
                if wasShowing, !payItForwardDidThank, let parentId {
                    Analytics.payItForwardDismissed(
                        parentGratitudeId: parentId,
                        surface: "claim",
                        source: "claim_accept"
                    )
                }
                // Thank-someone queues compose — offer permissions after that send instead.
                let shouldOfferPermissions = wasShowing && !payItForwardDidThank
                payItForwardDidThank = false
                deepLinks.payItForwardFromName = nil
                deepLinks.payItForwardAcceptedMessage = nil
                if shouldOfferPermissions {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                        PermissionPromptScheduler.shared.scheduleAfterAppreciation(source: "post_accept")
                    }
                }
            }
        )
    }

    func body(content: Content) -> some View {
        content
            .fullScreenCover(item: $deepLinks.destination) { destination in
                destinationView(destination)
                    .environment(auth)
                    .environment(deepLinks)
                    .environment(userBlocks)
                    .syncAppAppearance()
                    .sheet(isPresented: showPayItForward) {
                        PayItForwardSheet(
                            fromName: deepLinks.payItForwardFromName,
                            acceptedMessage: deepLinks.payItForwardAcceptedMessage,
                            parentGratitudeId: deepLinks.payItForwardParentId,
                            analyticsSurface: "claim",
                            analyticsSource: "claim_accept",
                            onChoose: { choice in
                                payItForwardDidThank = true
                                if let parentId = deepLinks.payItForwardParentId {
                                    Analytics.payItForwardTapped(
                                        parentGratitudeId: parentId,
                                        surface: "claim",
                                        source: "claim_accept",
                                        path: choice.path.rawValue
                                    )
                                }
                                let parentId = deepLinks.payItForwardParentId
                                let fromName = deepLinks.payItForwardFromName
                                deepLinks.payItForwardFromName = nil
                                deepLinks.payItForwardParentId = nil
                                deepLinks.payItForwardAcceptedMessage = nil
                                deepLinks.clear()
                                guard choice.path != .remindTonight, choice.path != .calendarConnect else {
                                    return
                                }
                                let toField: String?
                                if let email = choice.recipientEmail, !email.isEmpty {
                                    toField = email
                                } else if let name = choice.recipientName, !name.isEmpty {
                                    toField = name
                                } else {
                                    toField = nil
                                }
                                ComposeLaunchBridge.shared.queue(
                                    recipientName: toField,
                                    message: choice.message,
                                    inspiredByGratitudeId: parentId,
                                    inspiredByAuthorName: fromName,
                                    analyticsSource: "post_accept_\(choice.path.rawValue)"
                                )
                            },
                            onStartSixFor2026: {
                                payItForwardDidThank = true
                            }
                        )
                        .syncAppAppearance()
                    }
            }
    }

    @ViewBuilder
    private func destinationView(_ destination: DeepLinkRouter.Destination) -> some View {
        switch destination {
        case .claim(let token):
            ClaimAppreciationView(token: token)
        case .gratitude(let id):
            NavigationStack {
                GratitudeLoaderView(gratitudeId: id)
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) {
                            Button("Close") { deepLinks.clear() }
                                .foregroundStyle(Theme.textSecondary)
                        }
                    }
                    .appDestinations()
            }
        case .slug(let slug):
            NavigationStack {
                GratitudeSlugLoaderView(slug: slug)
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) {
                            Button("Close") { deepLinks.clear() }
                                .foregroundStyle(Theme.textSecondary)
                        }
                    }
                    .appDestinations()
            }
        case .profile(let username, let tab):
            NavigationStack {
                ProfileUsernameLoaderView(username: username, initialSection: tab?.profileSection)
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) {
                            Button("Close") { deepLinks.clear() }
                                .foregroundStyle(Theme.textSecondary)
                        }
                    }
                    .appDestinations()
            }
        case .profileId(let id, let tab):
            NavigationStack {
                ProfileIdLoaderView(profileId: id, initialSection: tab?.profileSection)
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) {
                            Button("Close") { deepLinks.clear() }
                                .foregroundStyle(Theme.textSecondary)
                        }
                    }
                    .appDestinations()
            }
        case .pendingSent(let resendId):
            NavigationStack {
                PendingAppreciationsView(highlightId: resendId)
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) {
                            Button("Close") { deepLinks.clear() }
                                .foregroundStyle(Theme.textSecondary)
                        }
                    }
                    .appDestinations()
            }
        }
    }
}

extension View {
    func deepLinkHost(_ deepLinks: DeepLinkRouter, auth: AuthService) -> some View {
        modifier(DeepLinkHostModifier(deepLinks: deepLinks, auth: auth))
    }
}

struct GratitudeSlugLoaderView: View {
    let slug: String
    @Environment(AuthService.self) private var auth
    @State private var gratitude: Gratitude?
    @State private var failed = false

    var body: some View {
        Group {
            if let gratitude {
                if gratitude.authorShouldManage(viewerId: auth.userId) {
                    AuthorShareCompose(gratitude: gratitude)
                } else {
                    GratitudeDetailView(gratitude: gratitude)
                }
            } else if failed {
                unavailable
            } else {
                ProgressView().tint(Theme.primary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Theme.background)
            }
        }
        .task {
            do { gratitude = try await GratitudeService.gratitude(slug: slug) }
            catch {
                if !error.isCancellation { failed = true }
            }
        }
    }

    private var unavailable: some View {
        VStack(spacing: 10) {
            HeartMark(size: 40)
            Text("This appreciation isn't available.")
                .font(Theme.body(15))
                .foregroundStyle(Theme.textSecondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.background)
    }
}

struct ProfileUsernameLoaderView: View {
    let username: String
    var initialSection: UserProfileView.Section? = nil
    @State private var profile: Profile?
    @State private var failed = false

    var body: some View {
        Group {
            if let profile {
                UserProfileView(profile: profile, initialSection: initialSection)
            } else if failed {
                VStack(spacing: 10) {
                    HeartMark(size: 40)
                    Text("Profile not found.")
                        .font(Theme.body(15))
                        .foregroundStyle(Theme.textSecondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Theme.background)
            } else {
                ProgressView().tint(Theme.primary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Theme.background)
            }
        }
        .task {
            do { profile = try await GratitudeService.profile(username: username) }
            catch {
                if !error.isCancellation { failed = true }
            }
        }
    }
}

struct ProfileIdLoaderView: View {
    let profileId: UUID
    var initialSection: UserProfileView.Section? = nil
    @State private var profile: Profile?
    @State private var failed = false

    var body: some View {
        Group {
            if let profile {
                UserProfileView(profile: profile, initialSection: initialSection)
            } else if failed {
                VStack(spacing: 10) {
                    HeartMark(size: 40)
                    Text("Profile not found.")
                        .font(Theme.body(15))
                        .foregroundStyle(Theme.textSecondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Theme.background)
            } else {
                ProgressView().tint(Theme.primary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Theme.background)
            }
        }
        .task {
            do { profile = try await GratitudeService.profile(id: profileId) }
            catch {
                if !error.isCancellation { failed = true }
            }
        }
    }
}
