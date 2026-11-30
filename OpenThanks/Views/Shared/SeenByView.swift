import SwiftUI

/// Compact eye + count for author/recipient — keeps room for hearted-by names.
struct SeenByView: View {
    let gratitudeId: UUID
    /// Only author/recipient should enable this.
    var enabled: Bool = true
    var onOpenProfile: ((Profile) -> Void)? = nil
    /// When set (feed rows), open via parent — avoid a `.sheet` on every card.
    var onRequestList: (() -> Void)? = nil

    @Environment(AuthService.self) private var auth
    @Environment(\.openProfile) private var openProfileEnv
    @State private var viewers: [Profile] = []
    @State private var count = 0
    @State private var loaded = false
    @State private var lastLoadedAt: Date?
    @State private var showList = false
    @State private var hostedOpenProfile: ((Profile) -> Void)?
    @State private var sheetDetent: PresentationDetent = .medium

    var body: some View {
        VStack(spacing: 0) {
            if enabled, loaded, count > 0 {
                HStack(spacing: 3) {
                    Image(systemName: "eye")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Theme.textTertiary)
                    Text("\(count)")
                        .font(Theme.body(12, weight: .medium))
                        .foregroundStyle(Theme.textTertiary)
                        .monospacedDigit()
                }
                .padding(.vertical, 4)
                .padding(.horizontal, 2)
                .contentShape(Rectangle())
                .onTapGesture {
                    if let onRequestList {
                        onRequestList()
                        return
                    }
                    hostedOpenProfile = onOpenProfile ?? openProfileEnv
                    sheetDetent = .medium
                    showList = true
                }
                .accessibilityAddTraits(.isButton)
                .accessibilityLabel(accessibilityLabel)
            }
        }
        .task(id: "\(gratitudeId.uuidString)-\(enabled)") {
            guard enabled else {
                loaded = true
                count = 0
                viewers = []
                return
            }
            await load(force: true)
        }
        // Feed cards can stay mounted across refresh; re-fetch when visible again
        // (throttled — LazyVStack recycles fire onAppear often while scrolling).
        .onAppear {
            guard enabled else { return }
            let stale = lastLoadedAt.map { Date().timeIntervalSince($0) > 12 } ?? true
            guard stale else { return }
            Task { await load(force: true) }
        }
        .modifier(OptionalPeopleSheet(
            isEnabled: onRequestList == nil,
            isPresented: $showList,
            sheetContent: { viewersSheet }
        ))
    }

    private var accessibilityLabel: String {
        let noun = count == 1 ? "person" : "people"
        return "Seen by \(count) \(noun)"
    }

    private var viewersSheet: some View {
        NavigationStack {
            Group {
                if !loaded && viewers.isEmpty {
                    ProgressView()
                        .tint(Theme.primary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if viewers.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "eye")
                            .font(.system(size: 28, weight: .medium))
                            .foregroundStyle(Theme.textTertiary)
                        Text("No views yet")
                            .font(Theme.body(15, weight: .semibold))
                            .foregroundStyle(Theme.textPrimary)
                        Text("When someone signed in sees this in the feed or opens it, they’ll show up here.")
                            .font(Theme.body(13))
                            .foregroundStyle(Theme.textSecondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(24)
                } else {
                    List {
                        ForEach(viewers) { person in
                            NavigationLink {
                                UserProfileView(profile: person)
                                    .navigationBarBackButtonHidden(true)
                                    .toolbar {
                                        ToolbarItem(placement: .topBarLeading) {
                                            Button {
                                                showList = false
                                            } label: {
                                                Image(systemName: "chevron.backward")
                                                    .font(.system(size: 17, weight: .semibold))
                                                    .foregroundStyle(Theme.primary)
                                            }
                                            .accessibilityLabel("Back")
                                        }
                                    }
                                    .onAppear { sheetDetent = .large }
                            } label: {
                                HStack(spacing: 12) {
                                    AvatarView(profile: person, size: 44)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(person.displayName)
                                            .font(Theme.body(15, weight: .semibold))
                                            .foregroundStyle(Theme.textPrimary)
                                            .lineLimit(1)
                                        if !person.username.isEmpty {
                                            Text("@\(person.username)")
                                                .font(Theme.body(13))
                                                .foregroundStyle(Theme.textSecondary)
                                                .lineLimit(1)
                                        }
                                    }
                                    Spacer(minLength: 0)
                                }
                                .padding(.vertical, 4)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("View \(person.displayName)'s profile")
                            .listRowInsets(EdgeInsets(top: 8, leading: 20, bottom: 8, trailing: 20))
                            .listRowBackground(Theme.background)
                            .listRowSeparator(.hidden)
                            .overlay(alignment: .bottom) {
                                Rectangle()
                                    .fill(Theme.hairline)
                                    .frame(height: 0.5)
                                    .padding(.leading, 56)
                                    .allowsHitTesting(false)
                            }
                        }

                        if count > viewers.count {
                            Text("and \(count - viewers.count) more")
                                .font(Theme.body(12))
                                .foregroundStyle(Theme.textTertiary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .listRowInsets(EdgeInsets(top: 14, leading: 20, bottom: 14, trailing: 20))
                                .listRowBackground(Theme.background)
                                .listRowSeparator(.hidden)
                        }
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                    .environment(\.defaultMinListRowHeight, 0)
                }
            }
            .background(Theme.background)
            .navigationTitle(count == 1 ? "Seen by 1" : "Seen by \(count)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Image(systemName: "eye")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.textTertiary)
                        .accessibilityHidden(true)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { showList = false }
                        .font(Theme.body(16, weight: .semibold))
                        .foregroundStyle(Theme.primary)
                }
            }
            .appDestinations()
            .environment(\.openProfile, hostedOpenProfile ?? onOpenProfile ?? openProfileEnv)
            .task { await load(force: true) }
        }
        .presentationDetents([.medium, .large], selection: $sheetDetent)
        .presentationDragIndicator(.visible)
        .syncAppAppearance()
    }

    private func load(force: Bool = false) async {
        if !force, loaded { return }
        do {
            let result = try await GratitudeService.viewers(
                for: gratitudeId,
                excluding: auth.userId ?? auth.currentProfile?.id
            )
            guard !Task.isCancelled else { return }
            viewers = result.viewers
            count = result.count
            loaded = true
            lastLoadedAt = Date()
        } catch {
            if !error.isCancellation {
                loaded = true
                lastLoadedAt = Date()
            }
        }
    }
}
