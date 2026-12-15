import SwiftUI
import UIKit

struct SettingsView: View {
    @Environment(AuthService.self) private var auth
    @Environment(\.dismiss) private var dismiss
    @State private var pendingCount = 0
    @State private var showEditProfile = false
    @State private var showDeleteAccountConfirm = false
    @State private var deletingAccount = false
    @State private var deleteAccountError: String?
    @AppStorage("fridayGratitudeReminderEnabled") private var fridayReminderEnabled = true
    @AppStorage("calendarGratitudeNudgeEnabled") private var calendarNudgeEnabled = true
    @AppStorage("appAppearance") private var appearance = AppAppearance.light.rawValue
    #if DEBUG
    @AppStorage("ot_analytics_force_enable") private var forceAnalyticsWhileTesting = false
    @State private var campaignDebug = CampaignService.shared
    #endif

    private var appearanceSubtitle: String {
        (AppAppearance(rawValue: appearance) ?? .light).title
    }

    private var notificationsSubtitle: String {
        NotificationsSettingsView.summarySubtitle(
            fridayOn: fridayReminderEnabled,
            eveningOn: calendarNudgeEnabled
        )
    }

    #if DEBUG
    private var campaignDebugDate: Binding<Date> {
        Binding(
            get: {
                if let ymd = campaignDebug.debugDateYMD,
                   let date = CampaignFeed.date(ymd: ymd, timeZone: .current, hour: 12) {
                    return date
                }
                return CampaignService.debugPreviewStart()
            },
            set: { campaignDebug.setDebugDate($0) }
        )
    }

    @ViewBuilder
    private var campaignDebugSection: some View {
        Toggle(isOn: Binding(
            get: { campaignDebug.debugDateYMD != nil },
            set: { enabled in
                if enabled {
                    // Dec 1 → Six for '26 feed. Use Nov for 30 Days of Thanks.
                    campaignDebug.setDebugDate(CampaignService.debugPreviewStart())
                } else {
                    campaignDebug.clearDebugDate()
                }
            }
        )) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Preview campaign date")
                Text("DEBUG only. Dec 1+ loads Six for ’26; Nov loads 30 Days of Thanks.")
                    .font(Theme.body(12))
                    .foregroundStyle(Theme.textSecondary)
            }
        }
        if campaignDebug.debugDateYMD != nil {
            DatePicker("Campaign date", selection: campaignDebugDate, displayedComponents: .date)
            HStack(spacing: 12) {
                Button("Nov 1") {
                    campaignDebug.setDebugDate(CampaignService.debugPreviewNovemberStart())
                }
                .font(Theme.body(13, weight: .semibold))
                Button("Dec 1") {
                    campaignDebug.setDebugDate(CampaignService.debugPreviewStart())
                }
                .font(Theme.body(13, weight: .semibold))
            }
            .foregroundStyle(Theme.coral)
            Text(
                campaignDebug.feed == nil
                    ? "No prompt feed cached yet. The Home card stays hidden until openthanks.com serves it."
                    : "Active feed: \(campaignDebug.feed?.id ?? "—") · \(campaignDebug.feed?.prompts.count ?? 0) prompts."
            )
            .font(Theme.body(12))
            .foregroundStyle(Theme.textSecondary)
        }
    }
    #endif

    private var accountSectionTitle: String {
        let email = auth.currentProfile?.email?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let email, !email.isEmpty {
            return "Account (\(email))"
        }
        return "Account"
    }

    private var feedbackMailURL: URL {
        var components = URLComponents()
        components.scheme = "mailto"
        components.path = "founders@openthanks.com"
        components.queryItems = [
            URLQueryItem(name: "subject", value: "OpenThanks feedback"),
            URLQueryItem(name: "body", value: feedbackMailBody),
        ]
        return components.url ?? URL(string: "mailto:founders@openthanks.com")!
    }

    /// Pre-filled draft: blank space for the note, then diagnostics for support.
    private var feedbackMailBody: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        let bundleId = Bundle.main.bundleIdentifier ?? "unknown"
        let device = UIDevice.current
        let system = "\(device.systemName) \(device.systemVersion)"
        let model = deviceModelIdentifier
        let appearanceTitle = (AppAppearance(rawValue: appearance) ?? .light).title
        let locale = Locale.current.identifier
        let email = auth.currentProfile?.email?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let handle = auth.currentProfile?.username
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let userId = auth.userId?.uuidString

        var lines: [String] = [
            "",
            "",
            "—",
            "Please keep this info — it helps us debug:",
            "App: OpenThanks \(version) (\(build))",
            "Bundle: \(bundleId)",
            "Device: \(model)",
            "System: \(system)",
            "Appearance: \(appearanceTitle)",
            "Locale: \(locale)",
        ]
        if let handle, !handle.isEmpty {
            lines.append("Handle: @\(handle)")
        }
        if let email, !email.isEmpty {
            lines.append("Account email: \(email)")
        }
        if let userId {
            lines.append("User ID: \(userId)")
        }
        return lines.joined(separator: "\n")
    }

    /// Hardware identifier (e.g. iPhone15,2) — more useful than the marketing name.
    private var deviceModelIdentifier: String {
        var info = utsname()
        uname(&info)
        let mirror = Mirror(reflecting: info.machine)
        let identifier = mirror.children.reduce(into: "") { result, element in
            guard let value = element.value as? Int8, value != 0 else { return }
            result.append(Character(UnicodeScalar(UInt8(value))))
        }
        return identifier.isEmpty ? UIDevice.current.model : identifier
    }

    var body: some View {
        NavigationStack {
            List {
                Section(accountSectionTitle) {
                    Button { showEditProfile = true } label: { rowLabel("Edit Profile") }
                    NavigationLink {
                        PendingAppreciationsView()
                    } label: {
                        HStack {
                            Text("Pending Appreciations")
                            Spacer()
                            if pendingCount > 0 {
                                Text("\(pendingCount)")
                                    .font(Theme.body(13, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 8).padding(.vertical, 2)
                                    .background(Theme.coral, in: Capsule())
                            }
                        }
                    }
                    NavigationLink {
                        StatsView()
                    } label: {
                        rowLabel("Your Stats")
                    }
                    NavigationLink {
                        LoggingInView()
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Logging In")
                            Text("Email, Google, phone, and passkeys")
                                .font(Theme.body(12))
                                .foregroundStyle(Theme.textSecondary)
                        }
                    }
                }
                .listRowBackground(Theme.surface)

                Section("App") {
                    NavigationLink {
                        NotificationsSettingsView()
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text("Notifications")
                                Text("Reminders and calendar suggestions")
                                    .font(Theme.body(12))
                                    .foregroundStyle(Theme.textSecondary)
                            }
                            Spacer()
                            Text(notificationsSubtitle)
                                .font(Theme.body(13))
                                .foregroundStyle(Theme.textTertiary)
                        }
                    }

                    #if DEBUG
                    Toggle(isOn: $forceAnalyticsWhileTesting) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Send Analytics (DEBUG)")
                            Text("Off by default on Simulator and DEBUG builds")
                                .font(Theme.body(12))
                                .foregroundStyle(Theme.textSecondary)
                        }
                    }
                    .onChange(of: forceAnalyticsWhileTesting) { _, enabled in
                        Analytics.setForceEnabled(enabled)
                    }
                    #endif

                    #if DEBUG
                    campaignDebugSection
                    #endif

                    NavigationLink {
                        AppearanceView()
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text("Appearance")
                                Text("Theme and app icon")
                                    .font(Theme.body(12))
                                    .foregroundStyle(Theme.textSecondary)
                            }
                            Spacer()
                            Text(appearanceSubtitle)
                                .font(Theme.body(13))
                                .foregroundStyle(Theme.textTertiary)
                        }
                    }

                    Link(destination: feedbackMailURL) {
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text("Send Feedback")
                                Text("Email us at founders@openthanks.com")
                                    .font(Theme.body(12))
                                    .foregroundStyle(Theme.textSecondary)
                            }
                            Spacer()
                            Text("Version \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0")")
                                .font(Theme.body(13))
                                .foregroundStyle(Theme.textSecondary)
                        }
                    }

                    HStack(spacing: 6) {
                        Link("Privacy", destination: URL(string: "https://openthanks.com/privacy")!)
                        Text("·")
                            .foregroundStyle(Theme.textTertiary)
                        Link("Terms of Service", destination: URL(string: "https://openthanks.com/terms")!)
                        Spacer()
                    }
                    .font(Theme.body(16))
                    .foregroundStyle(Theme.textPrimary)

                    Button(role: .destructive) {
                        Task { @MainActor in
                            // Settings is itself a sheet on Home. Sign out immediately
                            // swaps the root to guest browse (+ optional first-run cover)
                            // while this sheet is still dismissing → stacked-sheet warning.
                            dismiss()
                            try? await Task.sleep(for: .milliseconds(500))
                            await auth.signOut()
                        }
                    } label: {
                        Text("Log Out").foregroundStyle(.red)
                    }

                    Button(role: .destructive) {
                        deleteAccountError = nil
                        showDeleteAccountConfirm = true
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(deletingAccount ? "Deleting Account…" : "Delete Account")
                                .foregroundStyle(.red)
                            Text("Permanently deletes your profile and appreciations")
                                .font(Theme.body(12))
                                .foregroundStyle(Theme.textSecondary)
                        }
                    }
                    .disabled(deletingAccount)

                    if let deleteAccountError {
                        Text(deleteAccountError)
                            .font(Theme.body(13))
                            .foregroundStyle(.red)
                    }
                }
                .listRowBackground(Theme.surface)
            }
            .scrollContentBackground(.hidden)
            .background(Theme.background)
            .foregroundStyle(Theme.textPrimary)
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }.foregroundStyle(Theme.primary)
                }
            }
            .sheet(isPresented: $showEditProfile) {
                EditProfileSheet()
                    .syncAppAppearance()
            }
            .confirmationDialog(
                "Delete your OpenThanks account?",
                isPresented: $showDeleteAccountConfirm,
                titleVisibility: .visible
            ) {
                Button("Delete Account", role: .destructive) {
                    Task { await performDeleteAccount() }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This permanently deletes your account, profile, and appreciations. This can’t be undone.")
            }
            .syncAppAppearance()
            .task {
                guard let userId = auth.userId else { return }
                pendingCount = (try? await GratitudeService.pendingCount(authorId: userId)) ?? 0
            }
        }
    }

    private func performDeleteAccount() async {
        deletingAccount = true
        deleteAccountError = nil
        // Dismiss Settings first so delete→signOut doesn’t stack on this sheet.
        dismiss()
        try? await Task.sleep(for: .milliseconds(500))
        let ok = await auth.deleteAccount()
        deletingAccount = false
        if !ok {
            deleteAccountError = auth.errorMessage
                ?? "Couldn't delete your account. Please try again or email founders@openthanks.com."
        }
    }

    private func rowLabel(_ text: String) -> some View {
        HStack { Text(text).foregroundStyle(Theme.textPrimary); Spacer() }
    }
}

struct PendingAppreciationsView: View {
    @Environment(AuthService.self) private var auth
    /// When opened from an author-reminder link (`?resend=`), open that item's share sheet.
    var highlightId: UUID? = nil
    @State private var pending: [Gratitude] = []
    @State private var sharing: Gratitude?
    @State private var editing: Gratitude?
    /// Opens the deliver / share step for a no-recipient draft.
    @State private var delivering: Gratitude?
    @State private var deleting: Gratitude?
    @State private var busyId: UUID?
    @State private var errorMessage: String?
    @State private var didApplyHighlight = false
    /// Compact nav “Pending” — only after a little scroll, keeps the page quiet at rest.
    @State private var showSubtleTitle = false

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 12) {
                if pending.isEmpty {
                    Text("No pending appreciations. Everything you've sent has been claimed.")
                        .font(Theme.body(14))
                        .foregroundStyle(Theme.textSecondary)
                        .multilineTextAlignment(.center)
                        .padding(.top, 48)
                        .padding(.horizontal, 32)
                }

                if let errorMessage {
                    Text(errorMessage)
                        .font(Theme.body(13))
                        .foregroundStyle(.red)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 4)
                }

                ForEach(pending) { g in
                    pendingCard(g)
                }
            }
            .padding(16)
            // Clear the floating tab bar so Edit / Send / Delete stay tappable.
            .tabChromeBottomPadding()
            .readableWidth()
            .background {
                ScrollOffsetReader { offset in
                    let next = offset > 28
                    if next != showSubtleTitle {
                        withAnimation(.easeInOut(duration: 0.22)) {
                            showSubtleTitle = next
                        }
                    }
                }
            }
        }
        .background(Theme.background)
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Text("Pending")
                    .font(Theme.body(15, weight: .semibold))
                    .foregroundStyle(Theme.textSecondary)
                    .opacity(showSubtleTitle ? 1 : 0)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityHidden(!showSubtleTitle)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Pending appreciations")
        .sheet(item: $sharing) { g in
            PendingShareSheet(gratitude: g)
                .presentationDetents([.medium])
        }
        .composeCover(item: $editing) { g in
            // Unfinished pending (no recipient yet) still uses deliver after write.
            ComposeView(
                editing: g,
                analyticsSource: "edit_pending",
                allowsEmptyRecipient: g.hasNoRecipient
            ) { updated in
                if let index = pending.firstIndex(where: { $0.id == updated.id }) {
                    pending[index] = updated
                }
            }
        }
        .composeCover(item: $delivering) { g in
            ComposeView(
                editing: g,
                analyticsSource: "edit_pending",
                allowsEmptyRecipient: g.hasNoRecipient,
                opensOnShareScreen: true
            ) { updated in
                if let index = pending.firstIndex(where: { $0.id == updated.id }) {
                    pending[index] = updated
                }
            }
        }
        .confirmationDialog(
            "Delete this appreciation?",
            isPresented: Binding(
                get: { deleting != nil },
                set: { if !$0 { deleting = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) {
                if let deleting {
                    Task { await delete(deleting) }
                }
            }
            Button("Cancel", role: .cancel) { deleting = nil }
        } message: {
            Text("This pending appreciation will be removed permanently. The link to accept will stop working.")
        }
        .task { await reload() }
    }

    private func applyHighlightIfNeeded() {
        guard !didApplyHighlight, let highlightId else { return }
        didApplyHighlight = true
        if let match = pending.first(where: { $0.id == highlightId }) {
            if match.hasNoRecipient {
                beginDeliver(match)
            } else {
                sharing = match
            }
        }
    }

    /// Drop a stale share sheet so it can't reappear under the editor after save.
    private func beginEdit(_ g: Gratitude) {
        sharing = nil
        delivering = nil
        editing = g
    }

    private func beginDeliver(_ g: Gratitude) {
        sharing = nil
        editing = nil
        delivering = g
    }

    /// True when the appreciation has no recipient at all (Watch / two-step drafts).
    private func hasNoRecipient(_ g: Gratitude) -> Bool {
        g.hasNoRecipient
    }

    private func pendingCard(_ g: Gratitude) -> some View {
        let noRecipient = hasNoRecipient(g)
        return VStack(alignment: .leading, spacing: 12) {
            Button { noRecipient ? beginDeliver(g) : (sharing = g) } label: {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: noRecipient ? "person.badge.plus" : "clock")
                        .foregroundStyle(noRecipient ? Theme.coral : Theme.textSecondary)
                        .frame(width: 36, height: 36)
                        .background(
                            (noRecipient ? Theme.coral.opacity(0.12) : Theme.surfaceRaised),
                            in: Circle()
                        )
                    VStack(alignment: .leading, spacing: 4) {
                        if noRecipient {
                            Text("Add who to thank")
                                .font(Theme.body(14, weight: .semibold))
                                .foregroundStyle(Theme.primary)
                            Text("Tap to choose a recipient and share the link — or edit your note first.")
                                .font(Theme.body(12))
                                .foregroundStyle(Theme.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        } else {
                            Text("To: \(g.recipientDisplayName)")
                                .font(Theme.body(14, weight: .semibold))
                                .foregroundStyle(Theme.textPrimary)
                            if let contact = g.recipientEmail ?? g.recipientPhone {
                                Text(contact)
                                    .font(Theme.body(12))
                                    .foregroundStyle(Theme.textTertiary)
                            }
                        }
                        LinkifiedText(
                            text: g.message,
                            font: Theme.body(13),
                            foreground: Theme.textSecondary
                        )
                        .lineLimit(3)
                        .multilineTextAlignment(.leading)
                        if !noRecipient {
                            Text("Share a link with them")
                                .font(Theme.body(12, weight: .semibold))
                                .foregroundStyle(Theme.primary)
                        }
                    }
                    Spacer(minLength: 0)
                    if let date = g.createdAt {
                        Text(date, format: .relative(presentation: .named))
                            .font(Theme.body(11))
                            .foregroundStyle(Theme.textTertiary)
                    }
                }
            }
            .buttonStyle(.plain)

            HStack(spacing: 8) {
                actionButton(title: "Edit", systemImage: "square.and.pencil") {
                    beginEdit(g)
                }
                actionButton(title: "Send", systemImage: "link") {
                    if noRecipient {
                        beginDeliver(g)
                    } else {
                        sharing = g
                    }
                }
                actionButton(title: "Delete", systemImage: "trash", destructive: true) {
                    deleting = g
                }
                if busyId == g.id {
                    ProgressView()
                        .tint(Theme.primary)
                        .padding(.leading, 4)
                }
            }
        }
        .padding(14)
        .card()
        .contextMenu {
            Button { beginEdit(g) } label: {
                Label("Edit", systemImage: "pencil")
            }
            if !noRecipient {
                Button { sharing = g } label: {
                    Label("Send link to accept", systemImage: "square.and.arrow.up")
                }
            }
            Button(role: .destructive) { deleting = g } label: {
                Label("Delete", systemImage: "trash")
            }
        }
    }

    private func actionButton(
        title: String,
        systemImage: String,
        destructive: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: systemImage)
                    .font(.system(size: 13, weight: .semibold))
                    .symbolRenderingMode(.monochrome)
                Text(title)
                    .font(Theme.body(13, weight: .semibold))
            }
            .foregroundStyle(destructive ? Color.red.opacity(0.9) : Theme.textPrimary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .background(Theme.surfaceRaised, in: Capsule())
        }
        .buttonStyle(.plain)
        .disabled(busyId != nil)
    }

    private func reload() async {
        guard let userId = auth.userId else { return }
        pending = (try? await GratitudeService.pending(authorId: userId)) ?? []
        applyHighlightIfNeeded()
    }

    private func delete(_ gratitude: Gratitude) async {
        busyId = gratitude.id
        errorMessage = nil
        defer {
            busyId = nil
            deleting = nil
        }
        do {
            try await GratitudeService.delete(id: gratitude.id)
            UnsentDraftReminderStore.clear(id: gratitude.id)
            withAnimation {
                pending.removeAll { $0.id == gratitude.id }
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
