import SwiftUI

/// Profile pushed from the hearts sheet. A distinct type so it doesn’t collide
/// with the stack’s existing `navigationDestination(for: Profile.self)`.
private struct HeartedProfileRoute: Hashable {
    let profile: Profile
}

/// Single-post screen: the full appreciation plus share actions,
/// mirroring the web post page (openthanks.com/for/{slug}).
struct GratitudeDetailView: View {
    @State var gratitude: Gratitude
    /// When set (iPad two-pane), open profiles via the parent NavigationPath.
    var onOpenProfile: ((Profile) -> Void)? = nil
    @Environment(AuthService.self) private var auth
    @Environment(UserBlockService.self) private var userBlocks
    @Environment(\.dismiss) private var dismiss
    @Environment(\.requestGuestSignIn) private var requestGuestSignIn

    @State private var isHearted = false
    /// Live hearters query can outpace the embedded `hearts(count)` on the route value.
    @State private var liveHeartCount = 0
    @State private var fullScreenImageURL: URL?
    @State private var linkCopied = false
    @State private var shareHint: String?
    @State private var shareCardImage: UIImage?
    @State private var preparingShare = false
    @State private var preparingPreview = false
    @State private var systemSharePayload: SystemSharePayload?
    @State private var showReportSheet = false
    @State private var confirmBlock = false
    @State private var blocking = false
    @State private var blockError: String?
    /// Set after the hearts sheet dismisses, so Back returns to this appreciation.
    @State private var heartedProfile: HeartedProfileRoute?
    /// One `appreciation_viewed` per time this detail screen is created.
    @State private var didCaptureAppreciationView = false
    /// Fallback when no guest-browse host injected `requestGuestSignIn`.
    @State private var showGuestSignIn = false
    @State private var showThankBackCompose = false
    @State private var peopleListRoute: PeopleListRoute?

    private var shareVoice: AppreciationShareVoice {
        AppreciationShareVoice.resolve(gratitude: gratitude, userId: auth.userId)
    }

    /// Recipient viewing an accepted note they received — offer a thank-back reply.
    private var canThankAuthorBack: Bool {
        guard let userId = auth.userId else { return false }
        guard gratitude.recipientId == userId else { return false }
        guard gratitude.authorId != userId else { return false }
        if let status = gratitude.status, status != .accepted { return false }
        let name = gratitude.author?.fullName
            ?? gratitude.author?.displayName
            ?? gratitude.author?.username
        return !(name?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
    }

    private var thankBackChipTitle: String {
        PayItForwardPromptCopy.thankBackChipTitle(
            fromName: gratitude.author?.fullName
                ?? gratitude.author?.displayName
                ?? gratitude.author?.username
        )
    }

    private var thankBackDraft: String {
        PayItForwardPromptCopy.thankBackMessage(
            fromName: gratitude.author?.fullName
                ?? gratitude.author?.displayName
                ?? gratitude.author?.username,
            acceptedMessage: gratitude.message
        )
    }

    private var canBlockAuthor: Bool {
        guard let userId = auth.userId else { return false }
        return gratitude.authorId != userId
    }

    /// Author/recipient only — private “seen by” list.
    private var canSeeViewers: Bool {
        guard let userId = auth.userId else { return false }
        return gratitude.authorId == userId || gratitude.recipientId == userId
    }

    private var authorDisplayName: String {
        gratitude.author?.displayName ?? "author"
    }

    private var shareContent: AppreciationShareContent {
        AppreciationShareContent(gratitude: gratitude, voice: shareVoice)
    }

    private var shownHeartCount: Int {
        HeartCountDisplay.resolve(
            embedded: gratitude.heartCount,
            live: liveHeartCount,
            viewerHasHearted: isHearted
        )
    }

    private var rippleChipTitle: String {
        if let raw = gratitude.inspiredByParent?.author?.displayName {
            let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !name.isEmpty {
                let first = name.split(separator: " ").first.map(String.init) ?? name
                return "Part of \(first)’s ripple"
            }
        }
        return "Part of a ripple"
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                postCard
                    .softNoteReveal()
                if canThankAuthorBack {
                    thankBackCard
                        .softNoteReveal(delay: 0.05)
                }
                shareStrip
                    .softNoteReveal(delay: 0.08)
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .tabChromeBottomPadding()
            .readableWidth()
        }
        .background(Theme.background)
        .navigationTitle("Appreciation")
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $heartedProfile) { route in
            UserProfileView(profile: route.profile)
        }
        .navigationDestination(item: $peopleListRoute) { route in
            PeopleListRouteView(route: route)
        }
        .composeCover(isPresented: $showThankBackCompose) {
            ComposeView(
                initialRecipient: gratitude.author?.email
                    ?? gratitude.author?.fullName
                    ?? gratitude.author?.displayName,
                initialRecipientProfile: gratitude.author,
                initialMessage: thankBackDraft,
                inspiredByGratitudeId: gratitude.id,
                inspiredByAuthorName: gratitude.author?.fullName
                    ?? gratitude.author?.displayName,
                analyticsSource: "detail_thank_back"
            )
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    if canBlockAuthor {
                        Button(role: .destructive) {
                            confirmBlock = true
                        } label: {
                            Label("Block \(authorDisplayName)", systemImage: "hand.raised")
                        }
                    }
                    Button(role: .destructive) {
                        showReportSheet = true
                    } label: {
                        Label("Report", systemImage: "flag")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .foregroundStyle(Theme.textSecondary)
                }
                .accessibilityLabel("More")
            }
        }
        .sheet(isPresented: $showReportSheet) {
            ReportContentSheet(
                target: .gratitude(gratitude.id),
                title: "Report this appreciation if it violates our community standards."
            )
        }
        .sheet(isPresented: $showGuestSignIn) {
            WelcomeView(
                headline: GuestSignInReason.heart.headline,
                message: GuestSignInReason.heart.message,
                showsCloseButton: true
            )
            .syncAppAppearance()
            .presentationDetents([.large])
        }
        .alert("Block \(authorDisplayName)?", isPresented: $confirmBlock) {
            Button("Cancel", role: .cancel) {}
            Button("Block", role: .destructive) {
                Task { await blockAuthor() }
            }
        } message: {
            Text("You won’t see their appreciations or profile in your feeds. They won’t be notified.")
        }
        .alert("Couldn’t block", isPresented: Binding(
            get: { blockError != nil },
            set: { if !$0 { blockError = nil } }
        )) {
            Button("OK", role: .cancel) { blockError = nil }
        } message: {
            Text(blockError ?? "")
        }
        .fullScreenCover(item: $fullScreenImageURL) { url in
            FullScreenImageView(url: url)
        }
        .sheet(item: $systemSharePayload) { payload in
            ActivityShareView(items: payload.items) { activityType in
                trackShare(channel: SocialShare.analyticsChannel(for: activityType))
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .dismissTransientSheets)) { _ in
            systemSharePayload = nil
        }
        .task {
            captureAppreciationViewIfNeeded()
            await loadHearted()
            if auth.userId == gratitude.recipientId {
                WarmHaptics.received()
            }
            await prepareSharePreviewIfNeeded()
        }
    }

    // MARK: Post

    private var postCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                ProfileAvatarLink(
                    profile: gratitude.author,
                    size: 44,
                    onOpen: onOpenProfile
                )
                VStack(alignment: .leading, spacing: 1) {
                    (Text(gratitude.author?.displayName ?? "Someone")
                        .font(Theme.body(15, weight: .semibold))
                        .foregroundStyle(Theme.textPrimary)
                     + Text(" thanked ").font(Theme.body(15)).foregroundStyle(Theme.textSecondary)
                     + Text(gratitude.recipientDisplayName)
                        .font(Theme.body(15, weight: .semibold))
                        .foregroundStyle(Theme.textPrimary))
                    if let date = gratitude.displayDate {
                        Text(date, format: .dateTime.month(.wide).day().year())
                            .font(Theme.body(12))
                            .foregroundStyle(Theme.textTertiary)
                    }
                }
                Spacer()
                if let recipient = gratitude.recipient {
                    ProfileAvatarLink(
                        profile: recipient,
                        size: 32,
                        onOpen: onOpenProfile
                    )
                }
            }

            LinkifiedText(
                text: gratitude.message,
                font: Theme.display(19, weight: .regular),
                foreground: Theme.textPrimary
            )
            .lineSpacing(4)
            .fixedSize(horizontal: false, vertical: true)

            if let url = gratitude.mediaURL {
                let isVideo = gratitude.mediaType?.lowercased().hasPrefix("video") == true
                if isVideo {
                    FlexiblePostMedia(url: url, mediaType: gratitude.mediaType, maxHeight: 520)
                } else {
                    Button { fullScreenImageURL = url } label: {
                        FlexiblePostImage(url: url, maxHeight: 520)
                    }
                    .buttonStyle(.plain)
                }
            }

            if let parentId = gratitude.inspiredByGratitudeId {
                NavigationLink(value: GratitudeIdRoute(id: parentId)) {
                    HStack(spacing: 8) {
                        Image(systemName: "water.waves")
                            .font(.system(size: 13, weight: .semibold))
                        Text(rippleChipTitle)
                            .font(Theme.body(13, weight: .semibold))
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Theme.textTertiary)
                    }
                    .foregroundStyle(Theme.primary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(Theme.coral.opacity(0.12), in: Capsule())
                    .overlay(Capsule().strokeBorder(Theme.coral.opacity(0.28), lineWidth: 1))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(rippleChipTitle)
            }

            HStack(spacing: 12) {
                Button(action: toggleHeart) {
                    HStack(spacing: 5) {
                        Image(systemName: isHearted ? "heart.fill" : "heart")
                            .foregroundStyle(isHearted ? Theme.coral : Theme.textSecondary)
                        Text("\(shownHeartCount)")
                            .foregroundStyle(Theme.textSecondary)
                    }
                    .font(Theme.body(15, weight: .medium))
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
                    onOpenProfile: onOpenProfile ?? { heartedProfile = HeartedProfileRoute(profile: $0) },
                    onCountResolved: { count in
                        raiseHeartCount(to: count)
                    },
                    onRequestList: {
                        peopleListRoute = PeopleListRoute(
                            kind: .hearts,
                            gratitudeId: gratitude.id,
                            heartCount: shownHeartCount,
                            viewerHasHearted: isHearted
                        )
                    }
                )

                SeenByView(
                    gratitudeId: gratitude.id,
                    enabled: canSeeViewers,
                    onOpenProfile: onOpenProfile ?? { heartedProfile = HeartedProfileRoute(profile: $0) },
                    onRequestList: {
                        peopleListRoute = PeopleListRoute(
                            kind: .seen,
                            gratitudeId: gratitude.id
                        )
                    }
                )

                Spacer(minLength: 0)

                Button {
                    Task { await presentSystemShare() }
                } label: {
                    Group {
                        if preparingShare && systemSharePayload == nil {
                            ProgressView()
                                .controlSize(.small)
                                .tint(Theme.primary)
                        } else {
                            Image(systemName: "square.and.arrow.up")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(Theme.textSecondary)
                        }
                    }
                    .frame(width: 36, height: 36)
                    .background(Theme.surfaceRaised, in: Circle())
                }
                .buttonStyle(.plain)
                .disabled(preparingShare || systemSharePayload != nil)
                .accessibilityLabel("Share")

                AppreciationPrivacyMark(
                    visibility: gratitude.visibility,
                    acceptedAsPrivate: gratitude.acceptedAsPrivate
                )
            }
        }
        .padding(18)
        .card()
    }

    // MARK: Thank back

    private var thankBackCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("They thought of you")
                .font(Theme.body(13, weight: .semibold))
                .foregroundStyle(Theme.textSecondary)

            Button {
                openThankBackCompose()
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "arrow.uturn.left")
                        .font(.system(size: 15, weight: .semibold))
                    Text(thankBackChipTitle)
                        .font(Theme.body(16, weight: .semibold))
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .semibold))
                        .opacity(0.85)
                }
                .foregroundStyle(Theme.onPrimary)
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
                .background(Theme.ctaGradient, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(thankBackChipTitle)
            .accessibilityHint("Opens a drafted thank-you note to them")

            Text("We’ll start a short reply you can edit before sending.")
                .font(Theme.body(12))
                .foregroundStyle(Theme.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .card()
    }

    private func openThankBackCompose() {
        guard canThankAuthorBack else { return }
        FirstSendTip.markComposerOpened()
        Analytics.capture("detail_thank_back_tapped", [
            "gratitude_id": gratitude.id.uuidString,
            "author_id": gratitude.authorId.uuidString,
        ])
        showThankBackCompose = true
    }

    // MARK: Share

    /// Compact strip under the card — preview + one system Share action (no per-app grid).
    private var shareStrip: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(shareSectionTitle)
                .font(Theme.body(14, weight: .semibold))
                .foregroundStyle(Theme.textSecondary)

            HStack(spacing: 14) {
                sharePreviewThumb

                VStack(alignment: .leading, spacing: 10) {
                    Button {
                        Task { await presentSystemShare() }
                    } label: {
                        HStack(spacing: 8) {
                            if preparingShare && systemSharePayload == nil {
                                ProgressView()
                                    .controlSize(.small)
                                    .tint(Theme.onPrimary)
                            } else {
                                Image(systemName: "square.and.arrow.up")
                                    .font(.system(size: 14, weight: .semibold))
                            }
                            Text("Share")
                                .font(Theme.body(15, weight: .semibold))
                        }
                        .foregroundStyle(Theme.onPrimary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(Theme.ctaGradient, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(preparingShare || systemSharePayload != nil)
                    .accessibilityLabel("Share appreciation")

                    Button {
                        UIPasteboard.general.string = shareContent.url.absoluteString
                        trackShare(channel: "copy_link")
                        withAnimation { linkCopied = true }
                        flashHint("Link copied")
                        Task {
                            try? await Task.sleep(for: .seconds(2.5))
                            withAnimation { linkCopied = false }
                        }
                    } label: {
                        Label(
                            linkCopied ? "Link copied" : "Copy link",
                            systemImage: linkCopied ? "checkmark" : "link"
                        )
                        .font(Theme.body(13, weight: .medium))
                        .foregroundStyle(linkCopied ? Theme.coral : Theme.textSecondary)
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.plain)
                }
            }

            if let shareHint {
                Text(shareHint)
                    .font(Theme.body(12))
                    .foregroundStyle(Theme.primary)
                    .fixedSize(horizontal: false, vertical: true)
                    .transition(.opacity)
            }
        }
        .padding(16)
        .card()
    }

    private var shareSectionTitle: String {
        switch shareVoice {
        case .author: return "Share your appreciation"
        case .recipient: return "Share this appreciation"
        case .viewer: return "Share this moment"
        }
    }

    private var sharePreviewThumb: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Theme.surfaceRaised)

            if let shareCardImage {
                Image(uiImage: shareCardImage)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else if preparingPreview {
                ProgressView()
                    .tint(Theme.primary)
            } else {
                Image(systemName: "photo")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(Theme.textTertiary)
            }
        }
        .frame(width: 64, height: 112)
        .clipped()
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Theme.hairline)
        )
        .accessibilityLabel("Share preview")
        .accessibilityHidden(true)
    }

    // MARK: Share actions

    /// Loads the composed visual for the system share sheet preview.
    private func prepareSharePreviewIfNeeded() async {
        guard shareCardImage == nil, !preparingPreview else { return }
        preparingPreview = true
        defer { preparingPreview = false }
        let content = shareContent
        shareCardImage = await AppreciationShareRenderer.storyImage(for: content)
        if shareCardImage == nil {
            await Task.yield()
            shareCardImage = await AppreciationShareRenderer.storyImage(for: content)
        }
    }

    private func captureAppreciationViewIfNeeded() {
        guard !didCaptureAppreciationView else { return }
        didCaptureAppreciationView = true
        Analytics.appreciationViewed(
            gratitude,
            viewerId: auth.userId,
            viewerEmail: auth.currentProfile?.email,
            surface: "detail"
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

    private func trackShare(channel: String) {
        Analytics.appreciationShared(
            appreciationId: gratitude.id,
            channel: channel,
            voice: shareVoice.rawValue,
            hasCard: shareCardImage != nil,
            hasPhoto: shareContent.sharePhotoURL != nil,
            surface: "detail",
            buttonLabel: channel
        )
    }

    private func presentSystemShare() async {
        guard !preparingShare, systemSharePayload == nil else { return }
        preparingShare = true
        defer { preparingShare = false }
        await prepareSharePreviewIfNeeded()
        guard systemSharePayload == nil else { return }
        let content = shareContent
        let items = SocialShare.systemShareItems(
            content: content,
            cardImage: shareCardImage
        )
        // Present via Identifiable payload so the sheet is created with items already set.
        // `appreciation_shared` fires from the sheet's completion handler, not here,
        // so a cancelled share is not counted.
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        systemSharePayload = SystemSharePayload(items: items)
    }

    private func flashHint(_ message: String?) {
        withAnimation(.easeInOut(duration: 0.2)) {
            shareHint = message
        }
        guard message != nil else { return }
        Task {
            try? await Task.sleep(for: .seconds(4))
            withAnimation(.easeInOut(duration: 0.2)) {
                if shareHint == message { shareHint = nil }
            }
        }
    }

    // MARK: Hearts

    private func blockAuthor() async {
        guard let blockerId = auth.userId, canBlockAuthor, !blocking else { return }
        blocking = true
        defer { blocking = false }
        do {
            try await userBlocks.block(userId: gratitude.authorId, blockerId: blockerId)
            dismiss()
        } catch {
            blockError = error.localizedDescription
        }
    }

    private func loadHearted() async {
        guard let userId = auth.userId else { return }
        let hearted = (try? await GratitudeService.myHearts(userId: userId,
                                                            among: [gratitude.id])) ?? []
        isHearted = hearted.contains(gratitude.id)
    }

    /// Sync the displayed count when a live hearters query returns.
    /// Follows unhearts down; only rewrites the embed when the live list is ahead.
    private func raiseHeartCount(to count: Int) {
        let next = max(0, count)
        // Stale empty hearters can arrive before the heart insert commits.
        if isHearted, next < max(1, gratitude.heartCount, liveHeartCount) {
            return
        }
        if next < liveHeartCount {
            liveHeartCount = next
        } else {
            liveHeartCount = max(liveHeartCount, next)
        }
        guard gratitude.heartCount < next else {
            if next < gratitude.heartCount {
                var updated = gratitude
                updated.hearts = [CountHolder(count: next)]
                gratitude = updated
            }
            return
        }
        var updated = gratitude
        updated.hearts = [CountHolder(count: next)]
        gratitude = updated
    }

    /// Replace the count (toggle / rollback). Reassigns `@State` so SwiftUI refreshes.
    private func setHeartCount(_ count: Int) {
        let next = max(0, count)
        liveHeartCount = next
        var updated = gratitude
        updated.hearts = [CountHolder(count: next)]
        gratitude = updated
    }

    private func toggleHeart() {
        guard let userId = auth.userId else {
            // Never silently no-op — open the same guest sign-in path as Home.
            if let requestGuestSignIn {
                requestGuestSignIn(.heart)
            } else {
                showGuestSignIn = true
                Analytics.capture("guest_sign_in_prompted", ["reason": GuestSignInReason.heart.rawValue])
            }
            return
        }
        let wasHearted = isHearted
        let previousCount = shownHeartCount
        isHearted.toggle()
        setHeartCount(previousCount + (wasHearted ? -1 : 1))
        Task {
            do {
                if wasHearted {
                    try await GratitudeService.unheart(gratitudeId: gratitude.id, userId: userId)
                } else {
                    try await GratitudeService.heart(
                        gratitudeId: gratitude.id,
                        userId: userId,
                        authorId: gratitude.authorId,
                        recipientId: gratitude.recipientId
                    )
                }
            } catch {
                isHearted = wasHearted
                setHeartCount(previousCount)
            }
        }
    }
}

extension URL: @retroactive Identifiable {
    public var id: String { absoluteString }
}
