import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    let settings = Settings.shared
    let model = PanelModel()
    let popover = NSPopover()
    private var item: NSStatusItem? // none while testing off-screen
    private let testing = UITest.folder != nil
    private let hotKeys = HotKeys()
    private let watcher = SystemUIWatcher()
    private(set) var overlays: [Overlay] = []
    private var pauseTimer: Timer?
    private var scheduleTimer: Timer?
    private var wasInSchedule: Bool?
    /// Diagnostics can force the mode used around system dialogs.
    var testPanelOpen = false { didSet { apply() } }
    var forceClearScreen = false { didSet { apply() } }

    func applicationDidFinishLaunching(_ note: Notification) {
        if !testing { item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength) }
        item?.button?.target = self
        item?.button?.action = #selector(togglePanel)
        let host = NSHostingController(rootView: PanelView(settings: settings, model: model))
        host.sizingOptions = .preferredContentSize
        popover.contentViewController = host
        popover.behavior = .transient
        popover.appearance = NSAppearance(named: .darkAqua)
        popover.delegate = self

        // didSet on @Published runs after the value is stored, so this is current.
        settings.onChange = { [weak self] in self?.apply() }
        settings.onShortcuts = { [weak self] in self?.installHotKeys() }
        model.onRecording = { [weak self] recording in
            // Let the recorder see combinations that are already in use.
            recording ? self?.hotKeys.removeAll() : self?.installHotKeys()
        }
        model.togglePause = { [weak self] in self?.togglePause() }
        watcher.onChange = { [weak self] _ in self?.apply() }
        installHotKeys()

        NotificationCenter.default.addObserver(
            self, selector: #selector(rebuild),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(rebuild), name: NSWorkspace.didWakeNotification, object: nil)
        rebuild()
        scheduleTimer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            self?.followSchedule()
        }
        if !testing, settings.enabled, settings.redraws, !CGPreflightScreenCaptureAccess() {
            CGRequestScreenCaptureAccess()
        }
    }

    func applicationWillTerminate(_ note: Notification) {
        overlays.forEach { $0.close() }
    }

    @objc private func rebuild() {
        overlays.forEach { $0.close() }
        overlays = NSScreen.screens.compactMap { screen in
            guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
            else { return nil }
            let overlay = Overlay(screen: screen, displayID: id, offscreen: testing)
            overlay.onStatus = { [weak self] status in
                if self?.model.status != status { self?.model.status = status }
            }
            return overlay
        }
        model.displays = overlays.map { .init(id: $0.key, name: $0.name) }
        followSchedule()
        apply()
    }

    private func apply() {
        if !settings.schedule { wasInSchedule = nil }
        if !settings.enabled, model.pausedUntil != nil { endPause() }
        let active = settings.enabled && model.pausedUntil == nil
        watcher.ignoresScreenshots = settings.inScreenshots
        watcher.setRunning(active)
        // Diagnostics must not depend on what else is on screen.
        let clear = !testing ? watcher.needsClearScreen : forceClearScreen
        if model.steppedAside != (active && clear) { model.steppedAside = active && clear }
        for overlay in overlays {
            let look = active ? Look(
                darkness: settings.darkness(for: overlay.key), textBoost: settings.textBoost,
                textLevel: settings.textLevel, borderLevel: settings.borders ? settings.borderLevel : 0,
                pictureLevel: settings.pictures ? settings.pictureLevel : 0,
                chalkboard: settings.chalkboard, dimPointer: settings.dimPointer,
                clearScreen: clear, panelOpen: popover.isShown || testPanelOpen) : .off
            overlay.apply(look, textBoost: active && settings.redraws)
            overlay.window.sharingType = settings.inScreenshots ? .readOnly : .none
        }
        item?.button?.image = NSImage(systemSymbolName: active ? "moon.fill" : "moon",
                                     accessibilityDescription: "Owlshade")
    }

    /// Switches only when a boundary is crossed, so a manual change holds
    /// until the next one.
    private func followSchedule() {
        guard settings.schedule else { return }
        let c = Calendar.current.dateComponents([.hour, .minute], from: Date())
        let inside = Settings.isInside(minute: (c.hour ?? 0) * 60 + (c.minute ?? 0),
                                       start: settings.scheduleStart, end: settings.scheduleEnd)
        guard inside != wasInSchedule else { return }
        wasInSchedule = inside
        if settings.enabled != inside { settings.enabled = inside }
    }

    private func togglePause() {
        guard settings.enabled else { return }
        if model.pausedUntil != nil {
            endPause()
        } else {
            model.pausedUntil = Date().addingTimeInterval(300)
            pauseTimer = Timer.scheduledTimer(withTimeInterval: 300, repeats: false) { [weak self] _ in
                self?.endPause()
                self?.apply()
            }
        }
        apply()
    }

    private func endPause() {
        pauseTimer?.invalidate()
        pauseTimer = nil
        model.pausedUntil = nil
    }

    private func installHotKeys() {
        hotKeys.removeAll()
        guard model.recording == nil else { return }
        var taken: [String] = []
        for action in Action.allCases {
            guard let shortcut = settings.shortcut(action) else { continue }
            // The UI test runs the actions itself and leaves the real keys alone.
            if !hotKeys.add(shortcut, register: !testing, { [weak self] in self?.perform(action) }) { taken.append(shortcut.label) }
        }
        model.shortcutWarning = taken.isEmpty ? nil : "In use by another app: \(taken.joined(separator: ", "))"
    }

    private func perform(_ action: Action) {
        func nudge(_ value: Double, _ by: Double) -> Double { min(1, max(0, value + by)) }
        let mouse = NSEvent.mouseLocation
        let under = overlays.first { NSMouseInRect(mouse, $0.window.frame, false) }?.key
        switch action {
        case .darker: settings.nudgeDarkness(0.05, display: under)
        case .lighter: settings.nudgeDarkness(-0.05, display: under)
        case .brighterText: settings.textLevel = nudge(settings.textLevel, 0.05)
        case .dimmerText: settings.textLevel = nudge(settings.textLevel, -0.05)
        case .toggleShade: settings.enabled.toggle()
        case .toggleText: settings.textBoost.toggle()
        case .chalkboard: settings.chalkboard.toggle()
        case .pause: togglePause()
        }
    }

    @objc func togglePanel() {
        if popover.isShown { return popover.performClose(nil) }
        guard let button = item?.button else { return }
        model.refresh()
        NSApp.activate(ignoringOtherApps: true)
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        // Above the shade, so the controls stay readable at any darkness.
        if let window = popover.contentViewController?.view.window {
            window.level = NSWindow.Level(rawValue: Overlay.level.rawValue + 1)
            TopSpace.shared.add(window)
            window.makeKey()
        }
        apply()
    }

    func popoverDidClose(_ notification: Notification) {
        model.stopRecording()
        apply()
    }

    static func relaunch() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "sleep 1; /usr/bin/open \"$0\"", Bundle.main.bundlePath]
        try? p.run()
        NSApp.terminate(nil)
    }
}
