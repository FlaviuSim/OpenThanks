import SwiftUI

/// Review + accept/decline for a pending appreciation.
/// Used from claim links and from notification taps that open a pending post.
struct PendingAppreciationReviewView: View {
    @State var gratitude: Gratitude
    /// Analytics `source` for `appreciation_accepted` / `appreciation_declined`.
    var analyticsSource: String = "claim"
    /// When set, called after a successful accept so the host can navigate to the
    /// accepted appreciation page (claim deep links redirect here).
    var onAccepted: ((Gratitude) -> Void)? = nil
    @Environment(AuthService.self) private var auth
    @Environment(\.dismiss) private var dismiss

    @State private var acting: Action?
    @State private var errorMessage: String?
    @State private var showPrivateConfirm = false
    @State private var outcome: Outcome = .review
    /// Fallback when the embed didn't include author (still navigate by id).
    @State private var loadedAuthor: Profile?

    private enum Action { case accept, decline, acceptPrivate }
    private enum Outcome {
        case review
        case accepted(Gratitude)
        case declined
    }

    @State private var showCompose = false
    @State private var showPayItForward = false
    @State private var composeChoice: PostAcceptChoice?
    /// One `appreciation_viewed` per time this accept screen is created.
    @State private var didCaptureAppreciationView = false

    private var authorProfile: Profile? { gratitude.author ?? loadedAuthor }

    var body: some View {
        Group {
            switch outcome {
            case .review:
                reviewContent
            case .accepted(let accepted):
                // Fallback when the host doesn't redirect (e.g. in-place loaders).
                VStack(spacing: 0) {
                    if showPayItForward {
                        PayItForwardNudgeCard(
                            fromName: authorProfile?.fullName
                                ?? authorProfile?.displayName,
                            senderProfile: authorProfile,
                            senderEmail: authorProfile?.email,
                            acceptedMessage: gratitude.message,
                            onChoose: { choice in
                                Analytics.payItForwardTapped(
                                    parentGratitudeId: gratitude.id,
                                    surface: "claim",
                                    source: "claim_accept",
                                    path: choice.path.rawValue
                                )
                                guard choice.path != .remindTonight,
                                      choice.path != .calendarConnect else {
                                    withAnimation(Motion.note) {
                                        showPayItForward = false
                                    }
                                    return
                                }
                                composeChoice = choice
                                showCompose = true
                            },
                            onDismiss: {
                                Analytics.payItForwardDismissed(
                                    parentGratitudeId: gratitude.id,
                                    surface: "claim",
                                    source: "claim_accept"
                                )
                                withAnimation(Motion.note) {
                                    showPayItForward = false
                                }
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                                    PermissionPromptScheduler.shared.scheduleAfterAppreciation(source: "post_accept")
                                }
                            },
                            analyticsParentId: gratitude.id,
                            analyticsSurface: "claim",
                            analyticsSource: "claim_accept"
                        )
                        .padding(.horizontal, 16)
                        .padding(.top, 12)
                        .padding(.bottom, 4)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                    }
                    GratitudeDetailView(gratitude: accepted)
                }
            case .declined:
                declinedContent
            }
        }
        .background(Theme.background)
        .navigationTitle(outcomeTitle)
        .navigationBarTitleDisplayMode(.inline)
        .composeCover(isPresented: $showCompose) {
            let choice = composeChoice
            let toField: String? = {
                if let email = choice?.recipientEmail, !email.isEmpty { return email }
                if let name = choice?.recipientName, !name.isEmpty { return name }
                return nil
            }()
            ComposeView(
                initialRecipient: toField,
                initialRecipientProfile: choice?.path == .thankBack ? authorProfile : nil,
                initialMessage: choice?.message,
                inspiredByGratitudeId: gratitude.id,
                inspiredByAuthorName: authorProfile?.fullName ?? authorProfile?.displayName,
                analyticsSource: choice.map { "post_accept_\($0.path.rawValue)" }
                    ?? "post_accept_pay_it_forward"
            )
        }
        .task {
            captureAppreciationViewIfNeeded()
            await linkRecipientIfNeeded()
            await loadAuthorIfNeeded()
        }
    }

    private var outcomeTitle: String {
        switch outcome {
        case .review: "Respond"
        case .accepted: "Appreciation"
        case .declined: "Declined"
        }
    }

    private var reviewContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text("Someone appreciates you")
                    .font(Theme.display(26, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)

                Text("Accept this thank-you when you’re ready.")
                    .font(Theme.body(15))
                    .foregroundStyle(Theme.textSecondary)

                Text("OpenThanks is for real thank-yous — not ads or spam.")
                    .font(Theme.body(13))
                    .foregroundStyle(Theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)

                VStack(alignment: .leading, spacing: 14) {
                    ProfilePersonLink(profile: authorProfile, size: 48) {
                        if let date = gratitude.displayDate {
                            Text(date, format: .relative(presentation: .named))
                                .font(Theme.body(12))
                                .foregroundStyle(Theme.textTertiary)
                        }
                    }

                    LinkifiedText(
                        text: gratitude.message,
                        font: Theme.display(18, weight: .regular),
                        foreground: Theme.textPrimary
                    )
                    .lineSpacing(4)
                    .fixedSize(horizontal: false, vertical: true)

                    if let url = gratitude.mediaURL {
                        FlexiblePostMedia(
                            url: url,
                            mediaType: gratitude.mediaType,
                            maxHeight: 420
                        )
                    }
                }
                .padding(18)
                .card()
                .softNoteReveal(delay: 0.05)

                AppreciationVisibilityNote(visibility: gratitude.visibility)
                    .softNoteReveal(delay: 0.12)

                if let errorMessage {
                    Text(errorMessage)
                        .font(Theme.body(13))
                        .foregroundStyle(.red)
                }

                VStack(spacing: 10) {
                    Button {
                        Task { await respond(.accept) }
                    } label: {
                        Text(acting == .accept ? "Accepting…" : "Accept this thank-you")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(CTAButtonStyle())
                    .disabled(acting != nil)

                    if gratitude.senderMarkedPublic {
                        AcceptPrivatelyLink(isEnabled: acting == nil) {
                            errorMessage = nil
                            showPrivateConfirm = true
                        }
                    }
                }
            }
            .padding(20)
            .tabChromeBottomPadding()
            .readableWidth()
        }
        .onAppear { WarmHaptics.received() }
        .sheet(isPresented: $showPrivateConfirm) {
            AcceptPrivatelySheet(
                senderName: authorProfile?.fullName ?? authorProfile?.displayName,
                isWorking: acting == .accept || acting == .acceptPrivate,
                errorMessage: errorMessage,
                onKeepPrivate: { Task { await respond(.acceptPrivate) } },
                onAcceptPublicly: { Task { await respond(.accept) } }
            )
        }
    }

    private var declinedContent: some View {
        VStack(spacing: 14) {
            Image(systemName: "xmark.circle")
                .font(.system(size: 36))
                .foregroundStyle(Theme.primary)
            Text("Declined")
                .font(Theme.display(22, weight: .semibold))
                .foregroundStyle(Theme.textPrimary)
            Text("You declined this appreciation.")
                .font(Theme.body(15))
                .foregroundStyle(Theme.textSecondary)
                .multilineTextAlignment(.center)
            Button("Done") { dismiss() }
                .buttonStyle(CTAButtonStyle())
                .padding(.top, 8)
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func linkRecipientIfNeeded() async {
        guard let userId = auth.userId else { return }
        guard gratitude.recipientId != userId, let token = gratitude.claimToken else { return }
        try? await GratitudeService.assignClaimRecipient(
            gratitudeId: gratitude.id,
            claimToken: token,
            recipientId: userId,
            authorId: gratitude.authorId
        )
    }

    private func loadAuthorIfNeeded() async {
        guard authorProfile == nil else { return }
        loadedAuthor = try? await GratitudeService.profile(id: gratitude.authorId)
    }

    private func captureAppreciationViewIfNeeded() {
        guard !didCaptureAppreciationView else { return }
        didCaptureAppreciationView = true
        Analytics.appreciationViewed(
            gratitude,
            viewerId: auth.userId,
            viewerEmail: auth.currentProfile?.email,
            surface: "claim"
        )
        if let userId = auth.userId {
            Task {
                await GratitudeService.recordView(
                    gratitudeId: gratitude.id,
                    userId: userId,
                    authorId: gratitude.authorId
                )
            }
        }
    }

    private func trackClaimResponse(
        _ action: Action,
        payItForwardEligible: Bool = true,
        payItForwardSkipReason: String? = nil
    ) {
        switch action {
        case .accept:
            Analytics.appreciationAccepted(
                gratitudeId: gratitude.id,
                senderId: gratitude.authorId,
                source: analyticsSource,
                visibility: "public",
                payItForwardEligible: payItForwardEligible,
                payItForwardSkipReason: payItForwardSkipReason
            )
        case .acceptPrivate:
            Analytics.appreciationAccepted(
                gratitudeId: gratitude.id,
                senderId: gratitude.authorId,
                source: analyticsSource,
                visibility: "private",
                acceptedAsPrivate: true,
                payItForwardEligible: payItForwardEligible,
                payItForwardSkipReason: payItForwardSkipReason
            )
        case .decline:
            Analytics.appreciationDeclined(
                gratitudeId: gratitude.id,
                senderId: gratitude.authorId,
                source: analyticsSource
            )
        }
    }

    private func respond(_ action: Action) async {
        guard let userId = auth.userId else { return }
        let accepts = action == .accept || action == .acceptPrivate
        acting = action
        errorMessage = nil
        do {
            if gratitude.recipientId != userId, let token = gratitude.claimToken {
                try? await GratitudeService.assignClaimRecipient(
                    gratitudeId: gratitude.id,
                    claimToken: token,
                    recipientId: userId,
                    authorId: gratitude.authorId
                )
            }
            // Only a public appreciation can be accepted privately. Omit the
            // field otherwise so a plain Accept stays exactly as before.
            let visibility: String? = (action == .acceptPrivate && gratitude.senderMarkedPublic)
                ? "private"
                : nil
            // Clear pending inbox + badge as soon as they tap Accept / Accept privately.
            Task {
                await GratitudeService.markPendingNotificationsRead(
                    gratitudeId: gratitude.id,
                    userId: userId
                )
                await MainActor.run {
                    NotificationCenter.default.post(name: .notificationsShouldRefresh, object: nil)
                }
            }
            let updated = try await GratitudeService.respondToClaim(
                gratitudeId: gratitude.id,
                recipientId: userId,
                accept: accepts,
                visibility: visibility
            )
            gratitude = updated
            showPrivateConfirm = false
            if accepts {
                trackClaimResponse(action, payItForwardEligible: true)
                WarmHaptics.received()
                // Offered, not shown: the card appears later on this screen,
                // on the claim redirect, or on the detail host — or not at all.
                Analytics.payItForwardOffered(
                    parentGratitudeId: updated.id,
                    surface: "claim",
                    source: "claim_accept"
                )
                if let onAccepted {
                    onAccepted(updated)
                    acting = nil
                    return
                }
                showPayItForward = true
            } else {
                trackClaimResponse(action)
            }
            withAnimation(Motion.note) {
                outcome = accepts ? .accepted(updated) : .declined
            }
            acting = nil
        } catch is CancellationError {
            acting = nil
        } catch {
            // Already resolved elsewhere — show the accepted/declined outcome.
            if let current = try? await GratitudeService.gratitude(id: gratitude.id) {
                if accepts, current.status == .accepted {
                    gratitude = current
                    showPrivateConfirm = false
                    // The inline card is not shown on this path. A host callback
                    // presents the nudge; without one, the accept does not offer it.
                    let offersNudge = onAccepted != nil
                    trackClaimResponse(
                        action,
                        payItForwardEligible: offersNudge,
                        payItForwardSkipReason: offersNudge
                            ? nil
                            : Analytics.payItForwardSkipAlreadyResolved
                    )
                    if offersNudge {
                        Analytics.payItForwardOffered(
                            parentGratitudeId: current.id,
                            surface: "claim",
                            source: "claim_accept"
                        )
                        onAccepted?(current)
                        acting = nil
                        return
                    }
                    withAnimation(Motion.note) { outcome = .accepted(current) }
                    acting = nil
                    return
                }
                if action == .decline, current.status == .rejected {
                    trackClaimResponse(.decline)
                    withAnimation(Motion.note) { outcome = .declined }
                    acting = nil
                    return
                }
            }
            errorMessage = error.localizedDescription
            acting = nil
        }
    }
}

/// Recipient flow for `https://openthanks.com/claim/{token}`.
struct ClaimAppreciationView: View {
    let token: UUID
    @Environment(AuthService.self) private var auth
    @Environment(DeepLinkRouter.self) private var deepLinks
    @Environment(\.dismiss) private var dismiss

    @State private var gratitude: Gratitude?
    @State private var phase: Phase = .loading
    /// One `appreciation_viewed` when the claim link resolves to an already
    /// accepted or declined note (the review screen is not shown).
    @State private var didCaptureClaimView = false
    @State private var showSignIn = false

    private enum Phase {
        case loading
        case ready
        /// Signed-out guest can read a public claim teaser before signing in to accept.
        case guestPreview
        case missing
        case alreadyProcessed
        case ownAppreciation
        case ownPublished
        case needsSignIn
    }

    /// After guest taps Accept, complete sign-in then auto-run accept once.
    @State private var acceptAfterSignIn = false

    var body: some View {
        Group {
            if case .ownAppreciation = phase, let gratitude {
                ComposeView(
                    editing: gratitude,
                    analyticsSource: "edit_own",
                    allowsEmptyRecipient: gratitude.hasNoRecipient,
                    opensOnShareScreen: true
                )
            } else {
                claimStack
            }
        }
        .task { await load() }
        .onChange(of: auth.userId) { _, userId in
            guard userId != nil else { return }
            if case .needsSignIn = phase {
                showSignIn = false
                Task { await load() }
                return
            }
            if case .guestPreview = phase {
                showSignIn = false
                Task {
                    await load()
                    if acceptAfterSignIn {
                        acceptAfterSignIn = false
                        // load() sets .ready with full gratitude — accept next tick.
                        try? await Task.sleep(for: .milliseconds(80))
                        if case .ready = phase, let gratitude {
                            // Trigger accept via the review view's host path:
                            // re-present ready with a one-shot flag on the review screen.
                            await autoAcceptIfNeeded(gratitude)
                        }
                    }
                }
            }
        }
        .sheet(isPresented: $showSignIn) {
            WelcomeView(
                headline: GuestSignInReason.claim.headline,
                message: GuestSignInReason.claim.message,
                showsCloseButton: true
            )
            .syncAppAppearance()
            .presentationDetents([.large])
        }
        .syncAppAppearance()
    }

    private var claimStack: some View {
        NavigationStack {
            Group {
                switch phase {
                case .loading:
                    ProgressView().tint(Theme.primary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                case .needsSignIn:
                    VStack(spacing: 14) {
                        Image(systemName: "person.crop.circle.badge.questionmark")
                            .font(.system(size: 36))
                            .foregroundStyle(Theme.primary)
                        Text("Sign in to keep this thank-you")
                            .font(Theme.display(22, weight: .semibold))
                            .foregroundStyle(Theme.textPrimary)
                            .multilineTextAlignment(.center)
                        Text("You can browse OpenThanks without an account. Sign in here to accept or decline — we’ll bring you right back.")
                            .font(Theme.body(15))
                            .foregroundStyle(Theme.textSecondary)
                            .multilineTextAlignment(.center)
                        Button("Sign in to keep") {
                            showSignIn = true
                            Analytics.capture("guest_sign_in_prompted", ["reason": "claim"])
                        }
                        .buttonStyle(CTAButtonStyle())
                        .padding(.top, 8)
                        Button("Not now") { dismiss() }
                            .font(Theme.body(15, weight: .medium))
                            .foregroundStyle(Theme.textSecondary)
                    }
                    .padding(28)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                case .guestPreview:
                    if let gratitude {
                        GuestClaimPreviewView(
                            gratitude: gratitude,
                            onAccept: {
                                acceptAfterSignIn = true
                                showSignIn = true
                                Analytics.capture("guest_sign_in_prompted", ["reason": "claim"])
                            },
                            onDismiss: { dismiss() }
                        )
                    }
                case .missing:
                    messageState(
                        title: "Appreciation not found",
                        body: "This link is invalid or the appreciation is no longer available.",
                        systemImage: "exclamationmark.triangle"
                    )
                case .alreadyProcessed:
                    messageState(
                        title: "Already processed",
                        body: "This appreciation has already been accepted or declined.",
                        systemImage: "heart"
                    )
                    .onAppear { captureProcessedClaimViewIfNeeded() }
                case .ownAppreciation:
                    EmptyView()
                case .ownPublished:
                    if let gratitude {
                        GratitudeDetailView(gratitude: gratitude)
                    }
                case .ready:
                    if let gratitude {
                        PendingAppreciationReviewView(gratitude: gratitude) { accepted in
                            redirectToAcceptedAppreciation(accepted, offerPayItForward: true)
                        }
                    }
                }
            }
            .background(Theme.background)
            .navigationTitle("Claim")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Close") { dismiss() }
                        .foregroundStyle(Theme.textSecondary)
                }
            }
            .appDestinations()
        }
    }

    private func messageState(title: String, body: String, systemImage: String) -> some View {
        VStack(spacing: 14) {
            Image(systemName: systemImage)
                .font(.system(size: 36))
                .foregroundStyle(Theme.primary)
            Text(title)
                .font(Theme.display(22, weight: .semibold))
                .foregroundStyle(Theme.textPrimary)
                .multilineTextAlignment(.center)
            Text(body)
                .font(Theme.body(15))
                .foregroundStyle(Theme.textSecondary)
                .multilineTextAlignment(.center)
            Button("Done") { dismiss() }
                .buttonStyle(CTAButtonStyle())
                .padding(.top, 8)
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func captureProcessedClaimViewIfNeeded() {
        guard !didCaptureClaimView, let gratitude else { return }
        didCaptureClaimView = true
        Analytics.appreciationViewed(
            gratitude,
            viewerId: auth.userId,
            viewerEmail: auth.currentProfile?.email,
            surface: "claim"
        )
        if let userId = auth.userId {
            Task {
                await GratitudeService.recordView(
                    gratitudeId: gratitude.id,
                    userId: userId,
                    authorId: gratitude.authorId
                )
            }
        }
    }

    private func redirectToAcceptedAppreciation(
        _ gratitude: Gratitude,
        offerPayItForward: Bool
    ) {
        let fromName: String?
        if offerPayItForward {
            fromName = gratitude.author?.fullName
                ?? gratitude.author?.displayName
                ?? gratitude.author?.username
                ?? "someone"
        } else {
            fromName = nil
        }
        deepLinks.openAppreciation(gratitude, payItForwardFromName: fromName)
    }

    private func load() async {
        // Signed-out: show a public claim teaser; sign-in only when they Accept.
        if auth.userId == nil {
            do {
                let preview = try await GratitudeService.claimPreview(token: token)
                if preview.status == "accepted", preview.visibility != "private" {
                    // Public accepted note — open the published page without signing in.
                    if let slug = preview.slug, !slug.isEmpty {
                        deepLinks.destination = .slug(slug)
                    } else {
                        deepLinks.destination = .gratitude(id: preview.id)
                    }
                    return
                }
                if preview.status != "pending" {
                    gratitude = preview.asGuestGratitude(claimToken: token)
                    phase = .alreadyProcessed
                    return
                }
                gratitude = preview.asGuestGratitude(claimToken: token)
                phase = .guestPreview
            } catch {
                if !error.isCancellation {
                    // Preview API unavailable — fall back to the old sign-in gate.
                    phase = .needsSignIn
                }
            }
            return
        }

        do {
            let loaded = try await GratitudeService.gratitude(claimToken: token)
            gratitude = loaded

            if loaded.authorId == auth.userId {
                phase = loaded.authorShouldManage(viewerId: auth.userId)
                    ? .ownAppreciation
                    : .ownPublished
                return
            }

            // Already accepted → open the public appreciation page (not the claim UI).
            if loaded.status == .accepted {
                redirectToAcceptedAppreciation(loaded, offerPayItForward: false)
                return
            }

            if loaded.status != .pending {
                phase = .alreadyProcessed
                return
            }

            if let userId = auth.userId, loaded.recipientId != userId {
                try? await GratitudeService.assignClaimRecipient(
                    gratitudeId: loaded.id,
                    claimToken: token,
                    recipientId: userId,
                    authorId: loaded.authorId
                )
            }

            phase = .ready
        } catch {
            if !error.isCancellation {
                phase = .missing
            }
        }
    }

    /// After guest Accept → sign-in, finish accept without a second tap when possible.
    private func autoAcceptIfNeeded(_ loaded: Gratitude) async {
        guard auth.userId != nil else { return }
        // Hand off to the signed-in review UI; user confirms Accept once more if
        // auto-accept isn't safe (e.g. private vs public choice). Showing ready is enough.
        gratitude = loaded
        phase = .ready
    }
}

/// Signed-out claim screen: show who thanked them and gate Accept behind sign-in.
private struct GuestClaimPreviewView: View {
    let gratitude: Gratitude
    var onAccept: () -> Void
    var onDismiss: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text("Someone appreciates you")
                    .font(Theme.display(26, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)

                Text("Read this thank-you. Sign in only when you’re ready to accept.")
                    .font(Theme.body(15))
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)

                VStack(alignment: .leading, spacing: 14) {
                    ProfilePersonLink(profile: gratitude.author, size: 48) {
                        if let date = gratitude.displayDate {
                            Text(date, format: .relative(presentation: .named))
                                .font(Theme.body(12))
                                .foregroundStyle(Theme.textTertiary)
                        }
                    }

                    LinkifiedText(
                        text: gratitude.message,
                        font: Theme.display(18, weight: .regular),
                        foreground: Theme.textPrimary
                    )
                    .lineSpacing(4)
                    .fixedSize(horizontal: false, vertical: true)

                    if let url = gratitude.mediaURL {
                        FlexiblePostMedia(
                            url: url,
                            mediaType: gratitude.mediaType,
                            maxHeight: 420
                        )
                    }
                }
                .padding(18)
                .card()

                AppreciationVisibilityNote(visibility: gratitude.visibility)

                Button(action: onAccept) {
                    Text("Accept this thank-you")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(CTAButtonStyle())

                Text("We’ll ask you to sign in to keep it — browsing stays free.")
                    .font(Theme.body(12))
                    .foregroundStyle(Theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)

                Button("Not now", action: onDismiss)
                    .font(Theme.body(15, weight: .medium))
                    .foregroundStyle(Theme.textSecondary)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 4)
            }
            .padding(20)
            .tabChromeBottomPadding()
            .readableWidth()
        }
        .onAppear { WarmHaptics.received() }
    }
}

/// Quiet text link under the main Accept button. Public stays the default.
struct AcceptPrivatelyLink: View {
    var isEnabled: Bool = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text("Accept privately")
                .font(Theme.body(14))
                .foregroundStyle(Theme.textTertiary)
                .underline(true, color: Theme.textTertiary.opacity(0.65))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 4)
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.45)
        .accessibilityHint("Keeps this thank-you between you and the sender")
    }
}

/// Gentle confirmation before a recipient accepts a public appreciation as private.
struct AcceptPrivatelySheet: View {
    let senderName: String?
    var isWorking: Bool
    var errorMessage: String?
    let onKeepPrivate: () -> Void
    let onAcceptPublicly: () -> Void

    private var firstName: String {
        let trimmed = senderName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if let first = trimmed.split(whereSeparator: \.isWhitespace).first, !first.isEmpty {
            return String(first)
        }
        return "They"
    }

    private var explanation: String {
        "\(firstName) wanted to share this thank-you publicly so others can see it. You can keep it just between the two of you instead. It'll still be yours, it just won't appear in the public feed."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Keep this one just between you?")
                .font(Theme.display(24, weight: .semibold))
                .foregroundStyle(Theme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)

            Text(explanation)
                .font(Theme.body(15))
                .foregroundStyle(Theme.textSecondary)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)

            if let errorMessage {
                Text(errorMessage)
                    .font(Theme.body(13))
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Button(action: onKeepPrivate) {
                Text(isWorking ? "Keeping it private…" : "Keep it private")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(CTAButtonStyle(isLoading: isWorking, isEnabled: !isWorking))
            .disabled(isWorking)

            Button(action: onAcceptPublicly) {
                Text("Accept publicly")
                    .font(Theme.body(14))
                    .foregroundStyle(Theme.textTertiary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
            }
            .buttonStyle(.plain)
            .disabled(isWorking)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.background)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Theme.background)
        .interactiveDismissDisabled(isWorking)
    }
}

/// Small neutral lock. "Accepted privately" when the recipient chose that;
/// "Private" when the sender sent it private.
struct AppreciationPrivacyMark: View {
    var visibility: GratitudeVisibility?
    var acceptedAsPrivate: Bool?
    var fontSize: CGFloat = 12

    private var title: String? {
        if acceptedAsPrivate == true { return "Accepted privately" }
        if visibility == .private { return "Private" }
        return nil
    }

    var body: some View {
        if let title {
            Label(title, systemImage: "lock.fill")
                .font(Theme.body(fontSize, weight: .medium))
                .foregroundStyle(Theme.textTertiary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .accessibilityLabel(title)
        }
    }
}
