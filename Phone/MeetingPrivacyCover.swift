import SwiftUI
import UIKit

/// An inactive scene can be visible in the app switcher before backgrounding.
/// Cover the scene above presented sheets, without changing the key window,
/// keyboard focus or the state of an active recording.
@MainActor
final class MeetingPrivacyCover: NSObject {
    static let shared = MeetingPrivacyCover()
    private var cover: UIWindow?

    private override init() {
        super.init()
        let center = NotificationCenter.default
        for name in [UIScene.willDeactivateNotification, UIScene.didEnterBackgroundNotification] {
            center.addObserver(self, selector: #selector(conceal), name: name, object: nil)
        }
        for name in [UIScene.didActivateNotification, UIScene.didDisconnectNotification] {
            center.addObserver(self, selector: #selector(removeCover), name: name, object: nil)
        }
    }

    @objc private func conceal(_ notification: Notification) {
        guard let scene = notification.object as? UIWindowScene,
              scene.session.role == .windowApplication, cover?.windowScene !== scene else { return }
        let window = UIWindow(windowScene: scene)
        window.windowLevel = .normal + 1
        window.isUserInteractionEnabled = false
        window.accessibilityElementsHidden = true
        window.backgroundColor = .black
        let controller = UIHostingController(rootView:
            ZStack {
                Color.black.ignoresSafeArea()
                WaxMark(size: 72)
                    .environment(\.waxAccent, WaxAccent.load().readable.color)
            }
        )
        controller.view.backgroundColor = .black
        window.rootViewController = controller
        cover = window
        window.isHidden = false
        window.layoutIfNeeded()
    }

    @objc private func removeCover(_ notification: Notification) {
        guard let scene = notification.object as? UIWindowScene, cover?.windowScene === scene else { return }
        cover?.isHidden = true
        cover?.windowScene = nil
        cover = nil
    }
}
