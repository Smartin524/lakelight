import AppKit
import SwiftUI

/// Keep this compact panel out of full screen and tiling, including restored windows.
struct FixedWindow: NSViewRepresentable {
    func makeNSView(context: Context) -> WindowView { WindowView() }
    func updateNSView(_ nsView: WindowView, context: Context) {}

    final class WindowView: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self)
            guard let window else { return }
            window.isRestorable = false
            NotificationCenter.default.addObserver(
                self, selector: #selector(didExitFullScreen),
                name: NSWindow.didExitFullScreenNotification, object: window
            )
            if window.styleMask.contains(.fullScreen) {
                // Let AppKit finish restoring/exiting before removing the resizable style.
                window.toggleFullScreen(nil)
            } else {
                applyConstraints(to: window)
            }
        }

        @objc private func didExitFullScreen(_ notification: Notification) {
            guard let window else { return }
            applyConstraints(to: window)
        }

        private func applyConstraints(to window: NSWindow) {
            window.styleMask.remove(.resizable)
            window.collectionBehavior.subtract([.fullScreenPrimary, .fullScreenAuxiliary, .fullScreenAllowsTiling])
            window.collectionBehavior.formUnion([.fullScreenNone, .fullScreenDisallowsTiling])
            window.standardWindowButton(.zoomButton)?.isEnabled = false
        }
    }
}
