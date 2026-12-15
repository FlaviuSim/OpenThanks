import SwiftUI
import UIKit

/// Observes the enclosing UIScrollView contentOffset (reliable on iOS 17; PreferenceKey
/// on LazyVStack often never updates while scrolling).
struct ScrollOffsetReader: UIViewRepresentable {
    var onChange: (CGFloat) -> Void
    var onScrollView: ((UIScrollView) -> Void)? = nil
    /// Minimum delta before calling `onChange` (cuts per-frame SwiftUI wakeups).
    var emitThreshold: CGFloat = 4

    func makeCoordinator() -> Coordinator {
        Coordinator(onChange: onChange, onScrollView: onScrollView, emitThreshold: emitThreshold)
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
        context.coordinator.attach(from: uiView)
    }

    final class Coordinator {
        var onChange: (CGFloat) -> Void
        var onScrollView: ((UIScrollView) -> Void)?
        var emitThreshold: CGFloat
        private weak var scrollView: UIScrollView?
        private var observation: NSKeyValueObservation?
        private var lastEmitted: CGFloat = .nan

        init(
            onChange: @escaping (CGFloat) -> Void,
            onScrollView: ((UIScrollView) -> Void)?,
            emitThreshold: CGFloat
        ) {
            self.onChange = onChange
            self.onScrollView = onScrollView
            self.emitThreshold = emitThreshold
        }

        func attach(from view: UIView) {
            DispatchQueue.main.async { [weak self, weak view] in
                guard let self, let view else { return }
                guard let scroll = view.enclosingScrollView() else { return }
                if self.scrollView === scroll { return }
                self.observation?.invalidate()
                self.scrollView = scroll
                self.onScrollView?(scroll)
                self.observation = scroll.observe(\.contentOffset, options: [.new]) { [weak self] scrollView, _ in
                    self?.emit(scrollView.contentOffset.y)
                }
                self.emit(scroll.contentOffset.y)
            }
        }

        private func emit(_ y: CGFloat) {
            if lastEmitted.isFinite, abs(y - lastEmitted) < emitThreshold { return }
            lastEmitted = y
            onChange(y)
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
