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
        watcher.onChange = { [weak self] clear in
            if clear { self?.endCovers() } // never hide a dialog or the login window
            self?.apply()
        }
        model.usePreset = { [weak self] in self?.usePreset($0) }
        model.setHardware = { [weak self] in self?.setHardware($0, $1, $2) }
        model.toggleCover = { [weak self] kind in
            self?.popover.performClose(nil)
            self?.toggleCover(kind)
        }
        if !testing {
            follow(NSWorkspace.shared.frontmostApplication)
            NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
            ) { [weak self] note in
                self?.follow(note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)
            }
        }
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
        if settings.isFirstRun {
            // Only a small owl in the menu bar shows that anything opened, so
            // show the panel, which explains the permission before macOS asks.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
                if self?.popover.isShown == false { self?.togglePanel() }
            }
        } else if !testing, settings.enabled, settings.redraws, !CGPreflightScreenCaptureAccess() {
            CGRequestScreenCaptureAccess()
        }
    }

    func applicationWillTerminate(_ note: Notification) {
        endCovers()
        Hardware.flush()
        overlays.forEach { $0.close() }
    }

    @objc private func rebuild() {
        endCovers()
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
        hardware = Dictionary(overlays.map { ($0.key, Hardware(display: $0.displayID, real: !testing)) }) { a, _ in a }
        hardware.values.forEach { h in h.load { [weak self] in self?.listHardware() } }
        followSchedule()
        apply()
    }

    /// The app in front, other than Owlshade itself.
    struct Front: Equatable { var id: String, name: String, isGame: Bool }
    var front: Front? { didSet { if front != oldValue { apply() } } }

    private func follow(_ app: NSRunningApplication?) {
        guard let app, app.processIdentifier != getpid(), let id = app.bundleIdentifier else { return }
        let category = app.bundleURL.flatMap { Bundle(url: $0) }?.object(forInfoDictionaryKey: "LSApplicationCategoryType") as? String
        front = Front(id: id, name: app.localizedName ?? id, isGame: category?.hasSuffix("games") == true)
    }

    /// The user's rule for the front app. A deleted preset counts as no rule.
    private var rule: (rule: AppRule, preset: Preset?)? {
        guard let front else { return nil }
        if let r = settings.appRules.first(where: { $0.id == front.id }) {
            guard let id = r.preset else { return (r, nil) }
            return settings.presets.first { $0.id == id }.map { (r, $0) }
        }
        return settings.skipGames && front.isGame ? (AppRule(id: front.id, name: front.name, preset: nil), nil) : nil
    }

    // MARK: Drawing

    static let fadeTime = 0.25
    private var shown: [String: Levels] = [:]
    private var fadeFrom: [String: Levels] = [:]
    private var fadeStart: Double?
    private var fadeTimer: Timer?
    private var source: String?

    /// Sliders act at once; anything that jumps, such as a switch, eases over.
    private func beginFade() {
        guard testing || !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        fadeFrom = shown
        fadeStart = CACurrentMediaTime()
        fadeTimer?.invalidate()
        let t = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in self?.apply() }
        RunLoop.main.add(t, forMode: .common)
        fadeTimer = t
    }

    private func apply() {
        if !settings.schedule { wasInSchedule = nil }
        if !settings.enabled, model.pausedUntil != nil { endPause() }
        let rule = self.rule
        let wanted = settings.enabled && model.pausedUntil == nil && (rule == nil || rule?.preset != nil)
        let from = wanted ? rule?.preset?.id ?? "own" : "off"
        if let source, source != from { beginFade() }
        source = from
        let t = fadeStart.map { min(1, (CACurrentMediaTime() - $0) / Self.fadeTime) } ?? 1
        if t >= 1, fadeStart != nil {
            fadeStart = nil
            fadeTimer?.invalidate()
            fadeTimer = nil
        }
        let active = wanted || t < 1

        watcher.ignoresScreenshots = settings.inScreenshots
        watcher.setRunning(active || !covers.isEmpty)
        // Diagnostics must not depend on what else is on screen.
        let clear = !testing ? watcher.needsClearScreen : forceClearScreen
        if model.steppedAside != (active && clear) { model.steppedAside = active && clear }
        let notice = !settings.enabled ? nil : rule.map { r in
            "\(r.rule.name) is in front, so " + (r.preset.map { "“\($0.name)” is on." } ?? "the shade is off.")
        }
        if model.ruleNotice != notice { model.ruleNotice = notice }
        for overlay in overlays {
            var target = rule?.preset?.levels ?? settings.levels
            if rule?.preset == nil { target.darkness = settings.darkness(for: overlay.key) }
            if !wanted { target = target.clear }
            let l = fadeFrom[overlay.key].map { t < 1 ? $0.faded(to: target, t) : target } ?? target
            shown[overlay.key] = l
            let look = active ? Look(
                darkness: l.darkness, textBoost: l.textBoost,
                textLevel: l.textLevel, borderLevel: l.borders ? l.borderLevel : 0,
                pictureLevel: l.pictures ? l.pictureLevel : 0,
                chalkboard: l.chalkboard, dimPointer: settings.dimPointer,
                clearScreen: clear, panelOpen: popover.isShown || testPanelOpen) : .off
            overlay.apply(look, textBoost: active && l.redraws, warmth: active ? l.warmth : 0)
            if overlay.inScreenshots != settings.inScreenshots { overlay.inScreenshots = settings.inScreenshots }
        }
        let icon = wanted ? MenuIcon.on : MenuIcon.off
        if item?.button?.image !== icon { item?.button?.image = icon }
        followBacklight()
    }

    func usePreset(_ preset: Preset) {
        beginFade()
        settings.levels = preset.levels
        if !settings.enabled { settings.enabled = true }
    }

    // MARK: The displays' own controls

    private(set) var hardware: [String: Hardware] = [:]
    private var syncTimer: Timer?
    private var lastBacklight: Double?

    private func listHardware() {
        hardware.values.forEach { $0.refresh() }
        let list = overlays.compactMap { o -> PanelModel.Controls? in
            guard let v = hardware[o.key]?.values, !v.isEmpty else { return nil }
            return .init(id: o.key, name: o.name, values: v)
        }
        if model.controls != list { model.controls = list }
    }

    func setHardware(_ key: String, _ control: Hardware.Control, _ value: Double) {
        hardware[key]?.set(control, value)
        if let i = model.controls.firstIndex(where: { $0.id == key }) { model.controls[i].values[control] = value }
    }

    /// Passes changes of the built-in display's brightness on to the others.
    private func followBacklight() {
        let run = settings.syncDisplays && hardware.count > 1
        guard run != (syncTimer != nil) else { return }
        syncTimer?.invalidate()
        syncTimer = nil
        lastBacklight = nil
        guard run else { return }
        syncTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.syncBacklight() }
        syncTimer?.tolerance = 0.3
    }

    private func syncBacklight() {
        guard covers.isEmpty, let main = hardware.values.first(where: \.isBuiltin) else { return }
        main.refresh()
        guard let now = main.values[.brightness] else { return }
        defer { lastBacklight = now }
        guard let last = lastBacklight, abs(now - last) > 0.004 else { return }
        for h in hardware.values where !h.isBuiltin { h.set(.brightness, (h.values[.brightness] ?? 0) + now - last) }
        listHardware()
    }

    // MARK: Covers

    private(set) var covers: [String: Cover] = [:]

    func toggleCover(_ kind: Cover.Kind, on key: String? = nil) {
        guard let o = overlays.first(where: { $0.key == key ?? underPointer }) ?? overlays.first else { return }
        let old = covers[o.key]
        endCover(o.key)
        if old?.kind != kind {
            covers[o.key] = Cover(kind, on: o.window.frame, hardware: hardware[o.key], real: !testing) { [weak self] in
                self?.endCover(o.key)
            }
        }
        model.covered = Set(covers.values.map(\.kind))
        apply()
    }

    private func endCover(_ key: String) {
        guard let c = covers.removeValue(forKey: key) else { return }
        c.close()
        model.covered = Set(covers.values.map(\.kind))
    }

    private func endCovers() { Array(covers.keys).forEach(endCover) }

    private var underPointer: String? {
        let mouse = NSEvent.mouseLocation
        return overlays.first { NSMouseInRect(mouse, $0.window.frame, false) }?.key
    }

    /// Switches only when a boundary is crossed, so a manual change holds
    /// until the next one.
    private func followSchedule() {
        guard settings.schedule else { return }
        let c = Calendar.current.dateComponents([.hour, .minute], from: Date())
        let hours = settings.scheduleHours()
        let inside = Settings.isInside(minute: (c.hour ?? 0) * 60 + (c.minute ?? 0), start: hours.start, end: hours.end)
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
        let under = underPointer
        // One scale from full backlight down through the shade and back.
        func backlight(_ by: Double) -> Bool {
            guard settings.backlightFirst, let key = under ?? overlays.first?.key, let h = hardware[key] else { return false }
            h.refresh()
            guard let now = h.values[.brightness], by < 0 ? now > 0.001 : settings.darkness(for: key) < 0.001 else { return false }
            setHardware(key, .brightness, nudge(now, by))
            return true
        }
        switch action {
        case .darker: if !backlight(-0.0625) { settings.nudgeDarkness(0.05, display: under) }
        case .lighter: if !backlight(0.0625) { settings.nudgeDarkness(-0.05, display: under) }
        case .brighterText: settings.textLevel = nudge(settings.textLevel, 0.05)
        case .dimmerText: settings.textLevel = nudge(settings.textLevel, -0.05)
        case .toggleShade:
            // Also the way out if the screen is ever too dark to use.
            if covers.isEmpty { settings.enabled.toggle() } else { endCovers() }
        case .toggleText: settings.textBoost.toggle()
        case .chalkboard: settings.chalkboard.toggle()
        case .pause: togglePause()
        case .blackOut: toggleCover(.black)
        case .faceLight: toggleCover(.light)
        }
    }

    @objc func togglePanel() {
        if popover.isShown { return popover.performClose(nil) }
        guard let button = item?.button else { return }
        model.showsMore = false
        model.showsShortcuts = false
        model.refresh()
        listHardware()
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
