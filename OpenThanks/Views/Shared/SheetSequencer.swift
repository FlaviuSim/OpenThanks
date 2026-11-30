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
    @ViewBuilder var sheetContent: () -> SheetContent

    @ViewBuilder
    func body(content: Content) -> some View {
        if isEnabled {
            content.sheet(isPresented: $isPresented, content: sheetContent)
        } else {
            content
        }
    }
}
