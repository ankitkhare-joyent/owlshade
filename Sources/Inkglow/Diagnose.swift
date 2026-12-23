import AppKit

/// `open Inkglow.app --args --diagnose out.json` runs the real app for a few
/// seconds with separate settings, writes what it measured, and quits. It
/// records numbers and a picture of its own panel, never the screen.
enum Diagnose {
    static let path: String? = {
        let a = CommandLine.arguments
        return a.firstIndex(of: "--diagnose").flatMap { a.indices.contains($0 + 1) ? a[$0 + 1] : nil }
    }()

    static func run(_ app: AppDelegate, to path: String) {
        var report: [String: Any] = ["screenAccess": CGPreflightScreenCaptureAccess(),
                                     "topSpace": TopSpace.shared.isAvailable]
        let s = app.settings
        (s.enabled, s.textBoost, s.darkness, s.textLevel, s.dimPointer) = (true, true, 0.7, 0.6, false)
        func snap(_ name: String) {
            var r = app.overlays.map { $0.diagnostics() }
            for i in r.indices { r[i]["status"] = app.model.status ?? "ok" }
            report[name] = r
        }
        func panel(_ suffix: String) {
            guard let v = app.popover.contentViewController?.view,
                  let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            NSColor(white: 0.16, alpha: 1).setFill()
            v.bounds.fill()
            NSGraphicsContext.restoreGraphicsState()
            v.cacheDisplay(in: v.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?
                .write(to: URL(fileURLWithPath: path + suffix + ".png"))
        }
        let steps: [() -> Void] = [
            { snap("1 normal"); app.forceClearScreen = true },
            { snap("2 system dialog"); app.forceClearScreen = false },
            { snap("3 dialog closed"); s.dimPointer = true },
            { snap("4 dim pointer"); app.togglePanel() },
            { panel("-panel"); app.model.showsMore = true; s.schedule = false },
            { panel("-more"); app.popover.performClose(nil); app.model.togglePause() },
            { snap("5 paused"); app.model.togglePause(); s.textBoost = false },
            { snap("6 text off, pointer dim"); s.enabled = false },
            {
                snap("7 off")
                let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
                try? data?.write(to: URL(fileURLWithPath: path))
                UserDefaults.standard.removePersistentDomain(forName: "app.inkglow.diagnose")
                NSApp.terminate(nil)
            },
        ]
        for (i, step) in steps.enumerated() {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5 + Double(i) * 1.2, execute: step)
        }
    }
}
