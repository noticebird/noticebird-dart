import UIKit

/// Tells `onChange`, on the main thread, when the app comes to the foreground
/// and when it leaves it.
final class ForegroundObserver: NSObject {
    private let onChange: (Bool) -> Void
    private var started = false

    init(onChange: @escaping (Bool) -> Void) {
        self.onChange = onChange
    }

    /// At every plugin registration, on the main thread; only the first does
    /// anything. An app that is active already is told right away.
    func start() {
        guard !started else { return }
        started = true
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(enter), name: UIApplication.didBecomeActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(leave), name: UIApplication.didEnterBackgroundNotification, object: nil)
        if UIApplication.shared.applicationState == .active { onChange(true) }
    }

    @objc private func enter() { onChange(true) }

    @objc private func leave() { onChange(false) }
}
