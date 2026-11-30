import SwiftUI

/// SwiftUI only allows one sheet at a time. Chained presentations (share →
/// rating, pay-it-forward → calendar) must wait until the previous dismiss settles.
enum SheetSequencer {
    @MainActor
    static func presentAfterDismiss(_ work: @escaping @MainActor () -> Void) {
        Task { @MainActor in
            // 0.45s covers the typical dismiss animation without feeling laggy.
            try? await Task.sleep(for: .milliseconds(450))
            work()
        }
    }
}

/// Applies `.sheet` only when the view owns presentation (detail), not when a
/// feed parent will present a single shared sheet for all rows.
struct OptionalPeopleSheet<SheetContent: View>: ViewModifier {
    let isEnabled: Bool
    @Binding var isPresented: Bool
    @ViewBuilder var content: () -> SheetContent

    func body(content: Content) -> some View {
        if isEnabled {
            content.sheet(isPresented: $isPresented, content: self.content)
        } else {
            content
        }
    }
}

/// Feed / detail host for hearts or seen-by lists (one sheet for the whole list).
enum PeopleListSheet: Identifiable, Equatable {
    case hearts(gratitudeId: UUID, heartCount: Int, viewerHasHearted: Bool)
    case seen(gratitudeId: UUID)

    var id: String {
        switch self {
        case .hearts(let id, _, _): return "hearts-\(id.uuidString)"
        case .seen(let id): return "seen-\(id.uuidString)"
        }
    }
}
