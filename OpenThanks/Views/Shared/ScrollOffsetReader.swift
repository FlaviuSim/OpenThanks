import SwiftUI
import UIKit

/// Observes the enclosing UIScrollView contentOffset (reliable on iOS 17; PreferenceKey
/// on LazyVStack often never updates while scrolling).
struct ScrollOffsetReader: UIViewRepresentable {
    var onChange: (CGFloat) -> Void
    var onScrollView: ((UIScrollView) -> Void)? = nil
    /// Minimum delta before calling `onChange` (cuts per-frame SwiftUI wakeups).
    var emitThreshold: CGFloat = 4
    /// Report distance from the resting top. Needed when a top safe-area inset
    /// makes UIKit rest at `-adjustedContentInset.top` instead of 0.
    var pinsOffsetToTop: Bool = false

    init(
        emitThreshold: CGFloat = 4,
        pinsOffsetToTop: Bool = false,
        onScrollView: ((UIScrollView) -> Void)? = nil,
        onChange: @escaping (CGFloat) -> Void
    ) {
        self.emitThreshold = emitThreshold
        self.pinsOffsetToTop = pinsOffsetToTop
        self.onScrollView = onScrollView
        self.onChange = onChange
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(
            onChange: onChange,
            onScrollView: onScrollView,
            emitThreshold: emitThreshold,
            pinsOffsetToTop: pinsOffsetToTop
        )
    }

    func makeUIView(context: Context) -> UIView {
        let view = UIView(frame: .zero)
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        view.isHidden = true
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.onChange = onChange
        context.coordinator.onScrollView = onScrollView
        context.coordinator.emitThreshold = emitThreshold
        context.coordinator.pinsOffsetToTop = pinsOffsetToTop
        // Body re-evaluations (image loads, chrome toggles) used to re-queue
        // attach on every pass and hitch the scroll run loop.
        if context.coordinator.isAttached(from: uiView) { return }
        context.coordinator.attach(from: uiView)
    }

    final class Coordinator {
        var onChange: (CGFloat) -> Void
        var onScrollView: ((UIScrollView) -> Void)?
        var emitThreshold: CGFloat
        var pinsOffsetToTop: Bool
        private weak var scrollView: UIScrollView?
        private var observation: NSKeyValueObservation?
        private var lastEmitted: CGFloat = .nan

        init(
            onChange: @escaping (CGFloat) -> Void,
            onScrollView: ((UIScrollView) -> Void)?,
            emitThreshold: CGFloat,
            pinsOffsetToTop: Bool
        ) {
            self.onChange = onChange
            self.onScrollView = onScrollView
            self.emitThreshold = emitThreshold
            self.pinsOffsetToTop = pinsOffsetToTop
        }

        func isAttached(from view: UIView) -> Bool {
            guard let scrollView else { return false }
            return view.enclosingScrollView() === scrollView && observation != nil
        }

        func attach(from view: UIView) {
            if bindIfPossible(from: view) { return }
            DispatchQueue.main.async { [weak self, weak view] in
                guard let self, let view else { return }
                _ = self.bindIfPossible(from: view)
            }
        }

        @discardableResult
        private func bindIfPossible(from view: UIView) -> Bool {
            guard let scroll = view.enclosingScrollView() else { return false }
            if scrollView === scroll, observation != nil { return true }
            observation?.invalidate()
            scrollView = scroll
            onScrollView?(scroll)
            observation = scroll.observe(\.contentOffset, options: [.new]) { [weak self] scrollView, _ in
                self?.emit(from: scrollView)
            }
            emit(from: scroll)
            return true
        }

        private func emit(from scrollView: UIScrollView) {
            let y = reportedOffset(for: scrollView)
            if lastEmitted.isFinite, abs(y - lastEmitted) < emitThreshold { return }
            lastEmitted = y
            onChange(y)
        }

        private func reportedOffset(for scrollView: UIScrollView) -> CGFloat {
            let raw = scrollView.contentOffset.y
            guard pinsOffsetToTop else { return raw }
            let top = scrollView.adjustedContentInset.top
            // SwiftUI ScrollViews in this app usually rest at 0; a top inset can
            // instead rest at `-top`. Normalize so "near the top" stays `<= 12`.
            return raw < 0 ? raw + top : raw
        }

        deinit {
            observation?.invalidate()
        }
    }
}

private extension UIView {
    func enclosingScrollView() -> UIScrollView? {
        var current: UIView? = self
        while let view = current {
            if let scroll = view as? UIScrollView {
                return scroll
            }
            current = view.superview
        }
        return nil
    }
}
