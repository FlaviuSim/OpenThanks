import SwiftUI

/// Pushed from the feed / detail instead of nesting a `.sheet` on every card.
struct PeopleListRoute: Hashable, Identifiable {
    enum Kind: Hashable {
        case hearts
        case seen
    }

    let kind: Kind
    let gratitudeId: UUID
    var heartCount: Int = 0
    var viewerHasHearted: Bool = false

    var id: String {
        switch kind {
        case .hearts: return "hearts-\(gratitudeId.uuidString)"
        case .seen: return "seen-\(gratitudeId.uuidString)"
        }
    }
}

struct PeopleListRouteView: View {
    let route: PeopleListRoute
    @Environment(\.dismiss) private var dismiss
    @Environment(AuthService.self) private var auth

    @State private var people: [Profile] = []
    @State private var count = 0
    @State private var loaded = false

    var body: some View {
        Group {
            if !loaded && people.isEmpty {
                ProgressView()
                    .tint(Theme.primary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if people.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: route.kind == .hearts ? "heart" : "eye")
                        .font(.system(size: 28, weight: .medium))
                        .foregroundStyle(
                            route.kind == .hearts
                                ? Theme.coral.opacity(0.7)
                                : Theme.textTertiary
                        )
                    Text(route.kind == .hearts ? "No hearts yet" : "No views yet")
                        .font(Theme.body(15, weight: .semibold))
                        .foregroundStyle(Theme.textPrimary)
                    Text(
                        route.kind == .hearts
                            ? "Be the first to heart this appreciation."
                            : "When someone sees this in the feed or opens it, they’ll show up here."
                    )
                    .font(Theme.body(13))
                    .foregroundStyle(Theme.textSecondary)
                    .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(24)
            } else {
                List {
                    ForEach(people) { person in
                        NavigationLink {
                            UserProfileView(profile: person)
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
                        }
                        .listRowInsets(EdgeInsets(top: 8, leading: 20, bottom: 8, trailing: 20))
                        .listRowBackground(Theme.background)
                        .listRowSeparator(.hidden)
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
            }
        }
        .background(Theme.background)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Image(systemName: route.kind == .hearts ? "heart.fill" : "eye")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(route.kind == .hearts ? Theme.coral : Theme.textTertiary)
                    .accessibilityHidden(true)
            }
        }
        .task(id: route.gratitudeId) {
            await load()
        }
    }

    private var title: String {
        switch route.kind {
        case .hearts:
            return count == 1 ? "1 heart" : "\(max(count, route.heartCount)) hearts"
        case .seen:
            return count == 1 ? "Seen by 1" : "Seen by \(count)"
        }
    }

    private func load() async {
        switch route.kind {
        case .hearts:
            do {
                let result = try await GratitudeService.hearters(for: route.gratitudeId)
                people = result.hearters
                count = result.count
                if route.viewerHasHearted, let me = auth.currentProfile,
                   !people.contains(where: { $0.id == me.id }) {
                    people.insert(me, at: 0)
                    count = max(count, route.heartCount, people.count)
                }
                loaded = true
            } catch {
                if !error.isCancellation { loaded = true }
            }
        case .seen:
            do {
                let result = try await GratitudeService.viewers(
                    for: route.gratitudeId,
                    excluding: auth.userId ?? auth.currentProfile?.id
                )
                people = result.viewers
                count = result.count
                loaded = true
            } catch {
                if !error.isCancellation { loaded = true }
            }
        }
    }
}
