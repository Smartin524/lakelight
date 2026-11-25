import AppKit
import AVFoundation

/// `WallpaperControl --crossfade <assetID>`: called by the rotator after it has rewritten the
/// wallpaper store. The desktop shows the first frame of an aerial as its still image, so we fade
/// that frame of the new scene in over the old wallpaper, restart WallpaperAgent underneath the
/// cover, then fade the cover away once the new wallpaper is drawn.
///
/// Exit status 0 means WallpaperAgent has been restarted; anything else means it has not and the
/// caller should restart it itself.
enum Crossfade {
    private static let fadeIn = 1.2
    private static let fadeOut = 1.0
    private static let settle = 1.5          // after the new agent appears, before fading out
    private static let agentTimeout = 6.0    // stop waiting for the agent after this long
    private static var agentRestarted = false

    @MainActor
    static func run(assetID: String) -> Never {
        let video = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/com.apple.wallpaper/aerials/videos/\(assetID).mov")
        guard let frame = firstFrame(of: video) else { exit(1) }

        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        // Never leave the desktop stuck behind the cover.
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { finish() }

        let covers = NSScreen.screens.map { cover(for: $0, image: frame) }
        guard !covers.isEmpty else {
            restartAgent()
            exit(0)
        }

        NSAnimationContext.runAnimationGroup({ context in
            context.duration = fadeIn
            covers.forEach { $0.animator().alphaValue = 1 }
        }, completionHandler: {
            restartAgent()
            waitForAgent(deadline: Date().addingTimeInterval(agentTimeout)) {
                DispatchQueue.main.asyncAfter(deadline: .now() + settle) {
                    NSAnimationContext.runAnimationGroup({ context in
                        context.duration = fadeOut
                        covers.forEach { $0.animator().alphaValue = 0 }
                    }, completionHandler: { finish() })
                }
            }
        })
        app.run()
        exit(0)
    }

    private static func firstFrame(of video: URL) -> CGImage? {
        guard FileManager.default.fileExists(atPath: video.path) else { return nil }
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: video))
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        return try? generator.copyCGImage(at: .zero, actualTime: nil)
    }

    /// A click-through window just above the wallpaper and below desktop icons and widgets.
    @MainActor
    private static func cover(for screen: NSScreen, image: CGImage) -> NSWindow {
        let window = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)))
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        window.ignoresMouseEvents = true
        window.isOpaque = false
        window.hasShadow = false
        window.backgroundColor = .clear
        window.alphaValue = 0

        let view = NSView(frame: NSRect(origin: .zero, size: screen.frame.size))
        view.wantsLayer = true
        view.layer?.contents = image
        view.layer?.contentsGravity = .resizeAspectFill
        view.layer?.masksToBounds = true
        window.contentView = view
        window.setFrame(screen.frame, display: false)
        window.orderFrontRegardless()
        return window
    }

    private static func restartAgent() {
        guard !agentRestarted else { return }
        agentRestarted = true
        command("/usr/bin/killall", ["WallpaperAgent"])
    }

    /// launchd relaunches WallpaperAgent on demand; wait until it is running again.
    private static func waitForAgent(deadline: Date, then done: @escaping () -> Void) {
        if command("/usr/bin/pgrep", ["-x", "WallpaperAgent"]) == 0 || Date() > deadline {
            done()
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { waitForAgent(deadline: deadline, then: done) }
    }

    private static func finish() {
        restartAgent()
        exit(0)
    }

    @discardableResult
    private static func command(_ path: String, _ arguments: [String]) -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return -1 }
        process.waitUntilExit()
        return process.terminationStatus
    }
}
