import Combine
import SwiftUI
import UIKit

enum KeyboardDismissal {
    static let doneBarHeight: CGFloat = 40

    static func dismiss() {
        UIApplication.shared.sendAction(
            #selector(UIResponder.resignFirstResponder),
            to: nil,
            from: nil,
            for: nil
        )
    }
}


private final class KeyboardHeightObserver: ObservableObject {
    @Published var height: CGFloat = 0
    private var observers: [NSObjectProtocol] = []

    init() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(
            forName: UIResponder.keyboardWillChangeFrameNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let frame = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else {
                return
            }
            let screenHeight = UIScreen.main.bounds.height
            let height = max(0, screenHeight - frame.minY)
            withAnimation(.easeOut(duration: 0.2)) {
                self?.height = height
            }
        })
        observers.append(center.addObserver(
            forName: UIResponder.keyboardWillHideNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            withAnimation(.easeOut(duration: 0.2)) {
                self?.height = 0
            }
        })
    }

    deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
    }
}

private struct KeyboardDoneBar: View {
    var body: some View {
        HStack(spacing: 0) {
            Spacer()
            Button(L10n.Common.done) {
                KeyboardDismissal.dismiss()
            }
            .font(.system(size: 18, weight: .semibold))
            .foregroundStyle(Theme.brand)
            .padding(.trailing, 16)
        }
        .frame(height: KeyboardDismissal.doneBarHeight)
        .background(KeyboardMaterialView())
        .overlay(alignment: .top) {
            Divider()
                .opacity(0.55)
        }
    }
}

private struct KeyboardMaterialView: UIViewRepresentable {
    func makeUIView(context: Context) -> UIVisualEffectView {
        let view = UIVisualEffectView(effect: UIBlurEffect(style: .systemChromeMaterial))
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ uiView: UIVisualEffectView, context: Context) {}
}

extension View {
    func keyboardDoneAccessory() -> some View {
        modifier(KeyboardDoneAccessoryModifier())
    }
}

private struct KeyboardDoneAccessoryModifier: ViewModifier {
    @StateObject private var keyboard = KeyboardHeightObserver()

    func body(content: Content) -> some View {
        content.safeAreaInset(edge: .bottom, spacing: 0) {
            if keyboard.height > 0 {
                KeyboardDoneBar()
                    .transition(.opacity)
            }
        }
    }
}

struct KeyboardScrollHelper: UIViewRepresentable {
    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        context.coordinator.attach(to: view)
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {}

    final class Coordinator {
        private weak var hostView: UIView?
        private var observers: [NSObjectProtocol] = []
        private var lastKeyboardFrame: CGRect?
        private var pendingAdjust: DispatchWorkItem?

        deinit {
            pendingAdjust?.cancel()
            observers.forEach(NotificationCenter.default.removeObserver)
        }

        func attach(to view: UIView) {
            hostView = view
            let center = NotificationCenter.default
            observers.append(center.addObserver(
                forName: UIResponder.keyboardWillChangeFrameNotification,
                object: nil,
                queue: .main
            ) { [weak self] note in
                guard let frame = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
                self?.lastKeyboardFrame = frame
                self?.scheduleAdjust()
            })
            observers.append(center.addObserver(
                forName: UIResponder.keyboardDidShowNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                self?.scheduleAdjust(delay: 0.05)
            })
            observers.append(center.addObserver(
                forName: UITextField.textDidBeginEditingNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                self?.scheduleAdjust()
            })
            observers.append(center.addObserver(
                forName: UITextView.textDidBeginEditingNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                self?.scheduleAdjust()
            })
        }

        private func scheduleAdjust(delay: TimeInterval = 0.2) {
            pendingAdjust?.cancel()
            let work = DispatchWorkItem { [weak self] in
                self?.adjustIfNeeded()
            }
            pendingAdjust = work
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
        }

        private func adjustIfNeeded() {
            guard let window = hostView?.window,
                  let responder = firstResponder(in: window),
                  let scrollView = enclosingScrollView(for: responder) else {
                return
            }
            guard let keyboardFrame = lastKeyboardFrame else { return }
            let keyboardTop = keyboardFrame.minY - KeyboardDismissal.doneBarHeight
            let fieldRect = responder.convert(responder.bounds, to: window)
            let visibleBottom = min(window.bounds.height, keyboardTop) - 12
            let delta = fieldRect.maxY - visibleBottom
            guard delta > 0 else { return }

            let maxOffset = max(
                0,
                scrollView.contentSize.height + scrollView.adjustedContentInset.bottom - scrollView.bounds.height
            )
            let targetY = min(maxOffset, scrollView.contentOffset.y + delta + 12)
            guard targetY > scrollView.contentOffset.y + 1 else { return }
            scrollView.setContentOffset(
                CGPoint(x: scrollView.contentOffset.x, y: targetY),
                animated: true
            )
        }

        private func firstResponder(in root: UIView) -> UIView? {
            if root.isFirstResponder { return root }
            for subview in root.subviews {
                if let responder = firstResponder(in: subview) { return responder }
            }
            return nil
        }

        private func enclosingScrollView(for view: UIView) -> UIScrollView? {
            var current: UIView? = view.superview
            while let candidate = current {
                if let scrollView = candidate as? UIScrollView { return scrollView }
                current = candidate.superview
            }
            return nil
        }
    }
}
