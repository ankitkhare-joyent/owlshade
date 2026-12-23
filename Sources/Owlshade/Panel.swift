import AppKit
import ServiceManagement
import SwiftUI

final class PanelModel: ObservableObject {
    struct Display: Identifiable, Equatable { let id: String; let name: String }
    @Published var status: String?
    @Published var shortcutWarning: String?
    @Published var otherDimmer: NSRunningApplication?
    @Published var launchAtLogin = SMAppService.mainApp.status == .enabled
    @Published var displays: [Display] = []
    @Published var pausedUntil: Date?
    @Published var steppedAside = false
    @Published var recording: Action? { didSet { onRecording(recording != nil) } }
    @Published var showsMore = false
    @Published var showsShortcuts = false
    @Published var editsPresets = false
    @Published var addsApp = false
    @Published var newPreset = ""
    struct Controls: Identifiable, Equatable { let id: String; let name: String; var values: [Hardware.Control: Double] }
    @Published var controls: [Controls] = []
    @Published var ruleNotice: String?
    @Published var covered: Set<Cover.Kind> = []
    @Published var apps: [AppRule] = []
    var usePreset: (Preset) -> Void = { _ in }
    var setHardware: (String, Hardware.Control, Double) -> Void = { _, _, _ in }
    var toggleCover: (Cover.Kind) -> Void = { _ in }
    var onRecording: (Bool) -> Void = { _ in }
    var togglePause: () -> Void = {}
    private var monitor: Any?

    func refresh() {
        otherDimmer = NSWorkspace.shared.runningApplications.first { $0.localizedName == "QuickShade" }
        launchAtLogin = SMAppService.mainApp.status == .enabled
        apps = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.processIdentifier != getpid() }
            .compactMap { a in a.bundleIdentifier.map { AppRule(id: $0, name: a.localizedName ?? $0, preset: nil) } }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    func setLaunchAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch { status = "Launch at login: \(error.localizedDescription)" }
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }

    func record(_ action: Action, into settings: Settings) {
        stopRecording()
        recording = action
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            switch event.keyCode {
            case 53: break // Esc cancels
            case 51: settings.setShortcut(action, nil) // Delete clears
            default:
                guard let s = Shortcut(event: event) else { NSSound.beep(); return nil }
                settings.setShortcut(action, s)
            }
            self.stopRecording()
            return nil
        }
    }

    func stopRecording() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        if recording != nil { recording = nil }
    }
}

struct PanelView: View {
    @ObservedObject var settings: Settings
    @ObservedObject var model: PanelModel

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            if model.showsShortcuts { shortcutPage } else if model.showsMore { morePage } else { mainPage }
        }
        .toggleStyle(.switch)
        .padding(16)
        .frame(width: 300)
    }

    private var needsPermission: Bool {
        model.status == Overlay.permissionMessage && settings.enabled && settings.redraws
    }

    @ViewBuilder private var mainPage: some View {
        if needsPermission { permission; Divider() }
        Group {
            heading("Shade", $settings.enabled)
            if settings.separateDisplays, model.displays.count > 1 {
                ForEach(model.displays) { d in
                    slider(d.name, Binding(get: { settings.darkness(for: d.id) },
                                           set: { settings.displayDarkness[d.id] = $0 }))
                }.disabled(!settings.enabled)
            } else {
                slider("Darkness", $settings.darkness)
                    .disabled(!settings.enabled || settings.chalkboard)
            }
            slider("Warmth", $settings.warmth).disabled(!settings.enabled)
            ForEach(model.controls) { c in
                if c.values[.brightness] != nil { control(c, .brightness) }
            }
        }
        presets
        if !needsPermission { drawing }
        notices
        Divider()
        pageButton("More options", "chevron.right") { model.showsMore = true }
        HStack {
            Button(pauseTitle) { model.togglePause() }.disabled(!settings.enabled).located("Pause")
            Spacer()
            Button("Quit") { NSApp.terminate(nil) }
        }
    }

    /// What needs to see the screen.
    @ViewBuilder private var drawing: some View {
        Divider()
        Toggle(isOn: $settings.chalkboard) {
            VStack(alignment: .leading, spacing: 1) {
                Text("Chalkboard").font(.headline)
                Text("Draws the whole screen in chalk. Your own settings return when you turn it off.")
                    .font(.caption).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
            }.frame(maxWidth: .infinity, alignment: .leading)
        }.accessibilityLabel("Chalkboard").located("Chalkboard").disabled(!settings.enabled)
        Divider()
        Group {
            heading("Brighten text", $settings.textBoost)
            if settings.textBoost { slider("Text brightness", $settings.textLevel) }
            Divider()
            heading("Borders and lines", $settings.borders)
            if settings.borders { slider("Border brightness", $settings.borderLevel) }
            Divider()
            heading("Brighten pictures", $settings.pictures)
            if settings.pictures { slider("Picture brightness", $settings.pictureLevel) }
        }.disabled(!settings.enabled || settings.chalkboard)
    }

    /// A page of its own, so the panel fits on a small screen.
    @ViewBuilder private var morePage: some View {
        pageButton("Back", "chevron.left") { model.showsMore = false }
        more
        Divider()
        apps
        Divider()
        pageButton("Shortcuts", "chevron.right") { model.showsShortcuts = true }
    }

    @ViewBuilder private var shortcutPage: some View {
        pageButton("Back", "chevron.left") { model.showsShortcuts = false }
        shortcutList
    }

    private func pageButton(_ title: String, _ symbol: String, _ go: @escaping () -> Void) -> some View {
        Button {
            model.stopRecording()
            go()
        } label: {
            HStack {
                if symbol == "chevron.left" { Image(systemName: symbol) }
                Text(title)
                Spacer()
                if symbol != "chevron.left" { Image(systemName: symbol).foregroundColor(.secondary) }
            }.contentShape(Rectangle())
        }.buttonStyle(.plain).located(title)
    }

    private func heading(_ title: String, _ on: Binding<Bool>) -> some View {
        Toggle(isOn: on) {
            Text(title).font(.headline).frame(maxWidth: .infinity, alignment: .leading)
        }.located(title)
    }

    private var pauseTitle: String {
        guard let until = model.pausedUntil else { return "Pause 5 Minutes" }
        return "Resume (until \(until.formatted(date: .omitted, time: .shortened)))"
    }

    private var permission: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("One step left").font(.headline)
            Text(Overlay.permissionMessage).font(.callout).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Allow…") {
                    CGRequestScreenCaptureAccess() // puts Owlshade in the list
                    NSWorkspace.shared.open(URL(string:
                        "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
                }.located("Allow")
                Button("Relaunch") { AppDelegate.relaunch() }
                Button("Just Dim") {
                    var plain = settings.levels
                    (plain.textBoost, plain.borders, plain.pictures, plain.chalkboard) = (false, false, false, false)
                    settings.levels = plain
                }.located("Just Dim")
            }
        }
    }

    @ViewBuilder private var notices: some View {
        if let rule = model.ruleNotice {
            Text(rule).font(.callout).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        if model.steppedAside {
            Text("Using a simpler shade while a system dialog, screenshot or the App Store is open.")
                .font(.callout).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        if let status = model.status, settings.enabled, settings.redraws, !needsPermission {
            Text(status).font(.callout).foregroundColor(.orange).fixedSize(horizontal: false, vertical: true)
        }
        if let other = model.otherDimmer {
            HStack {
                Text("QuickShade is also dimming.").font(.callout).foregroundColor(.secondary)
                Spacer()
                Button("Quit It") { other.terminate(); model.otherDimmer = nil }
            }
        }
    }

    @ViewBuilder private var more: some View {
        VStack(alignment: .leading, spacing: 8) {
            if model.displays.count > 1 {
                Toggle("Set each display separately", isOn: $settings.separateDisplays)
            }
            Toggle("Dim the pointer too", isOn: $settings.dimPointer).located("Dim the pointer too")
            Toggle("Show the shade in screenshots", isOn: $settings.inScreenshots).located("Show the shade in screenshots")
            Toggle("Launch at login", isOn: Binding(get: { model.launchAtLogin }, set: model.setLaunchAtLogin))
            Toggle("Turn on and off by schedule", isOn: $settings.schedule)
            if settings.schedule {
                if Sun.here != nil {
                    Toggle("From sunset to sunrise", isOn: $settings.scheduleSun).located("From sunset to sunrise")
                }
                if settings.scheduleSun, Sun.here != nil {
                    let h = settings.scheduleHours()
                    Text("Today: \(clock(h.start)) to \(clock(h.end)), going by your time zone.")
                        .font(.caption).foregroundColor(.secondary)
                } else { HStack {
                    DatePicker("From", selection: time($settings.scheduleStart), displayedComponents: .hourAndMinute)
                    DatePicker("to", selection: time($settings.scheduleEnd), displayedComponents: .hourAndMinute)
                } }
            }
            Group {
            Toggle("Shortcuts lower the backlight first", isOn: $settings.backlightFirst).located("Shortcuts lower the backlight first")
            if model.controls.count > 1 {
                Toggle("Other displays follow the built-in one", isOn: $settings.syncDisplays)
            }
            ForEach(model.controls) { c in
                if c.values[.contrast] != nil { control(c, .contrast) }
                if c.values[.volume] != nil { control(c, .volume) }
            }
            HStack {
                Button("Black Out Screen") { model.toggleCover(.black) }.located("Black Out Screen")
                Button(model.covered.contains(.light) ? "Face Light Off" : "Face Light") { model.toggleCover(.light) }.located("Face Light")
            }
            Text("Click a blacked-out screen to bring it back. Face Light rings the screen in white for video calls.")
                .font(.caption).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .toggleStyle(.checkbox)
    }

    @ViewBuilder private var presets: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Presets").font(.headline)
                Spacer()
                Button(model.editsPresets ? "Done" : "Edit") { model.editsPresets.toggle() }
                    .buttonStyle(.plain).foregroundColor(.accentColor).located("Edit presets")
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 80), spacing: 6)], alignment: .leading, spacing: 6) {
                ForEach(settings.presets) { p in
                    let on = settings.enabled && settings.levels == p.levels
                    Button {
                        if model.editsPresets { settings.presets.removeAll { $0.id == p.id } } else { model.usePreset(p) }
                    } label: {
                        HStack(spacing: 4) {
                            Text(p.name).lineLimit(1)
                            if model.editsPresets { Image(systemName: "xmark.circle.fill").foregroundColor(.secondary) }
                        }
                        .padding(.vertical, 4).padding(.horizontal, 8).frame(maxWidth: .infinity)
                        .background(RoundedRectangle(cornerRadius: 7).fill(on ? Color.accentColor.opacity(0.55) : Color.primary.opacity(0.1)))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(model.editsPresets ? "Delete preset \(p.name)" : "Preset \(p.name)")
                    .located("Preset " + p.name)
                }
            }
            if model.editsPresets {
                HStack {
                    TextField("Name", text: $model.newPreset).onSubmit(savePreset)
                    Button("Save Current", action: savePreset).located("Save Current")
                }
            }
        }
    }

    private func savePreset() {
        let typed = model.newPreset.trimmingCharacters(in: .whitespaces)
        var n = 1
        while settings.presets.contains(where: { $0.name == "Preset \(n)" }) { n += 1 }
        let name = typed.isEmpty ? "Preset \(n)" : typed
        if let i = settings.presets.firstIndex(where: { $0.name == name }) {
            settings.presets[i].levels = settings.levels
        } else {
            settings.presets.append(Preset(name: name, levels: settings.levels))
        }
        model.newPreset = ""
        model.editsPresets = false
    }

    @ViewBuilder private var apps: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Apps").font(.headline)
                Spacer()
                Button(model.addsApp ? "Cancel" : "Add…") { model.addsApp.toggle() }.located("Add app")
            }
            Toggle("No shade in games", isOn: $settings.skipGames).toggleStyle(.checkbox).located("No shade in games")
            // Lists sit in the panel because a menu would open behind it.
            if model.addsApp {
                ScrollView {
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(model.apps.filter { a in !settings.appRules.contains { $0.id == a.id } }) { a in
                            Button(a.name) { settings.appRules.append(a); model.addsApp = false }.buttonStyle(.plain)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.frame(height: 110)
            }
            rules
            Text("Click a choice to switch between no shade and your presets while that app is in front.")
                .font(.caption).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private var rules: some View {
        if settings.appRules.count > 4 { ScrollView { ruleList }.frame(height: 110) } else { ruleList }
    }

    private var ruleList: some View {
        VStack(spacing: 6) {
            ForEach(settings.appRules) { r in
                HStack {
                    Text(r.name).lineLimit(1)
                    Spacer()
                    Button(settings.presets.first { $0.id == r.preset }?.name ?? "No shade") { nextChoice(r) }
                        .accessibilityLabel("Change what happens in \(r.name)").located("Rule " + r.name)
                    Button { settings.appRules.removeAll { $0.id == r.id } } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).foregroundColor(.secondary).accessibilityLabel("Remove \(r.name)")
                }
            }
        }
    }

    private func nextChoice(_ rule: AppRule) {
        guard let i = settings.appRules.firstIndex(of: rule) else { return }
        let choices: [String?] = [nil] + settings.presets.map(\.id)
        let now = choices.firstIndex(of: rule.preset) ?? 0
        settings.appRules[i].preset = choices[(now + 1) % choices.count]
    }

    private func control(_ c: PanelModel.Controls, _ kind: Hardware.Control) -> some View {
        let what = kind == .brightness ? "Screen brightness" : kind.rawValue.capitalized
        return slider(model.displays.count > 1 ? "\(c.name) \(what.lowercased())" : what,
                      Binding(get: { c.values[kind] ?? 0 }, set: { model.setHardware(c.id, kind, $0) }))
    }

    private func clock(_ minute: Int) -> String {
        (Calendar.current.date(bySettingHour: minute / 60, minute: minute % 60, second: 0, of: Date()) ?? Date())
            .formatted(date: .omitted, time: .shortened)
    }

    @ViewBuilder private var shortcutList: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Shortcuts").font(.headline)
                Spacer()
                Button("Reset") { model.stopRecording(); settings.resetShortcuts() }.located("Reset")
            }
            ForEach(Action.allCases) { action in
                HStack {
                    Text(action.title)
                    Spacer()
                    Button(model.recording == action ? "Press keys…" : settings.shortcut(action)?.label ?? "None") {
                        model.record(action, into: settings)
                    }.accessibilityLabel("Change shortcut for \(action.title)")
                        .located("Shortcut " + action.title)
                }
            }
            Text(model.shortcutWarning ?? "Click a shortcut, then press the new keys. Delete clears it, Esc cancels.")
                .font(.caption).foregroundColor(model.shortcutWarning == nil ? .secondary : .orange)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func time(_ minutes: Binding<Int>) -> Binding<Date> {
        let midnight = Calendar.current.startOfDay(for: Date())
        return Binding(
            get: {
                Calendar.current.date(bySettingHour: minutes.wrappedValue / 60, minute: minutes.wrappedValue % 60,
                                      second: 0, of: midnight) ?? midnight
            },
            set: {
                let c = Calendar.current.dateComponents([.hour, .minute], from: $0)
                minutes.wrappedValue = (c.hour ?? 0) * 60 + (c.minute ?? 0)
            })
    }

    private func slider(_ name: String, _ value: Binding<Double>) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(name)
                Spacer()
                Text("\(Int((value.wrappedValue * 100).rounded()))%").monospacedDigit().foregroundColor(.secondary)
            }
            Slider(value: value, in: 0...1).accessibilityLabel(name).located(name)
        }
    }
}

/// Where each control is, so the UI test can click it.
enum ControlMap { static var frames: [String: CGRect] = [:] }

private extension View {
    @ViewBuilder func located(_ name: String) -> some View {
        if UITest.folder == nil {
            self
        } else {
            background(GeometryReader { g in
                let frame = g.frame(in: .global)
                Color.clear
                    .onAppear { ControlMap.frames[name] = frame }
                    .onChange(of: frame) { ControlMap.frames[name] = $0 }
            })
        }
    }
}
