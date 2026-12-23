import AppKit

/// Notices system UI that misbehaves under an overlay window. As protection
/// against click-jacking, macOS ignores clicks on permission dialogs and hides
/// App Store install buttons while another window covers them, and an overlay
/// gets in the way of picking a window to screenshot.
final class SystemUIWatcher {
    /// Main thread. True while the shade should stop using a window.
    var onChange: (Bool) -> Void = { _ in }
    private(set) var needsClearScreen = false
    /// Set while the shade should show in screenshots.
    var ignoresScreenshots = false
    private var timer: DispatchSourceTimer?
    private var locked = false
    private let queue = DispatchQueue(label: "owlshade.watch", qos: .utility)

    static let owners: Set<String> = [
        "SecurityAgent", "UserNotificationCenter", "CoreServicesUIAgent", "universalAccessAuthWarn",
        "coreautha", "LocalAuthenticationRemoteService", "screencapture", "Screenshot",
    ]

    init() {
        let center = DistributedNotificationCenter.default()
        for (name, value) in [("com.apple.screenIsLocked", true), ("com.apple.screenIsUnlocked", false)] {
            center.addObserver(forName: Notification.Name(name), object: nil, queue: .main) { [weak self] _ in
                self?.locked = value
                self?.check()
            }
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.check() }
    }

    func setRunning(_ run: Bool) {
        guard run != (timer != nil) else { return }
        timer?.cancel()
        timer = nil
        guard run else { return }
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now(), repeating: 0.5, leeway: .milliseconds(100))
        t.setEventHandler { [weak self] in self?.check() }
        t.resume()
        timer = t
    }

    private func check() {
        let ignored: Set<String> = ignoresScreenshots ? ["screencapture", "Screenshot"] : []
        queue.async { [weak self] in
            let dialog = Self.dialogVisible(CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID)
                as? [[String: Any]] ?? [], screen: CGDisplayBounds(CGMainDisplayID()).size, ignoring: ignored)
            DispatchQueue.main.async {
                guard let self else { return }
                let store = NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.AppStore"
                let now = dialog || store || self.locked
                guard now != self.needsClearScreen else { return }
                self.needsClearScreen = now
                self.onChange(now)
            }
        }
    }

    /// `windows` must be ordered front to back, as the window server lists them.
    static func dialogVisible(_ windows: [[String: Any]], screen: CGSize, ignoring: Set<String> = []) -> Bool {
        var inFront: [CGRect] = []
        for w in windows {
            guard (w[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  let bounds = w[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: bounds) else { continue }
            let owner = w[kCGWindowOwnerName as String] as? String ?? ""
            guard owners.contains(owner), !ignoring.contains(owner) else {
                // Only ordinary windows hide a dialog; the menu bar, Dock and
                // our own shade are on other layers and often see-through.
                if w[kCGWindowLayer as String] as? Int ?? 0 == 0 { inFront.append(rect) }
                continue
            }
            // The screenshot helper can leave an idle full-screen window behind for weeks.
            if owner == "Screenshot", rect.width >= screen.width, rect.height >= screen.height { continue }
            guard rect.width > 60, rect.height > 40 else { continue }
            // A forgotten dialog behind another window shouldn't hold the shade back.
            if !inFront.contains(where: { $0.contains(rect) }) { return true }
        }
        return false
    }
}
