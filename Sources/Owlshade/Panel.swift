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
    var onRecording: (Bool) -> Void = { _ in }
    var togglePause: () -> Void = {}
    private var monitor: Any?

    func refresh() {
        otherDimmer = NSWorkspace.shared.runningApplications.first { $0.localizedName == "QuickShade" }
        launchAtLogin = SMAppService.mainApp.status == .enabled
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
        VStack(alignment: .leading, spacing: 12) {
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
                if settings.enabled {
                    Button(pauseTitle) { model.togglePause() }.located("Pause")
                }
            }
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
            notices
            Divider()
            Button {
                model.stopRecording()
                model.showsMore.toggle()
            } label: {
                Label(model.showsMore ? "Fewer options" : "More options",
                      systemImage: model.showsMore ? "chevron.up" : "chevron.down")
            }.buttonStyle(.plain).located("More options")
            Group { // a builder takes ten views at most
                if model.showsMore { more }
                HStack {
                    Spacer()
                    Button("Quit") { NSApp.terminate(nil) }
                }
            }
        }
        .toggleStyle(.switch)
        .padding(16)
        .frame(width: 300)
    }

    private func heading(_ title: String, _ on: Binding<Bool>) -> some View {
        Toggle(isOn: on) {
            Text(title).font(.headline).frame(maxWidth: .infinity, alignment: .leading)
        }.located(title)
    }

    private var pauseTitle: String {
        guard let until = model.pausedUntil else { return "Pause for 5 Minutes" }
        return "Resume (paused until \(until.formatted(date: .omitted, time: .shortened)))"
    }

    @ViewBuilder private var notices: some View {
        if model.steppedAside {
            Text("Using a simpler shade while a system dialog, screenshot or the App Store is open.")
                .font(.callout).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        if let status = model.status, settings.enabled, settings.redraws {
            Text(status).font(.callout).foregroundColor(.orange).fixedSize(horizontal: false, vertical: true)
            if status == Overlay.permissionMessage {
                HStack {
                    Button("Open Settings") {
                        NSWorkspace.shared.open(URL(string:
                            "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
                    }
                    Button("Relaunch") { AppDelegate.relaunch() }
                }
            }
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
                HStack {
                    DatePicker("From", selection: time($settings.scheduleStart), displayedComponents: .hourAndMinute)
                    DatePicker("to", selection: time($settings.scheduleEnd), displayedComponents: .hourAndMinute)
                }
            }
            HStack {
                Text("Shortcuts").font(.headline)
                Spacer()
                Button("Reset") { model.stopRecording(); settings.resetShortcuts() }.located("Reset")
            }.padding(.top, 4)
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
        .toggleStyle(.checkbox)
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
