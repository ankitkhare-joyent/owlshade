import AppKit
import Carbon.HIToolbox

struct Shortcut: Codable, Equatable {
    var key: Int
    var modifiers: Int // Carbon flags
    var label: String

    static let standard = controlKey | optionKey | cmdKey

    init(_ key: Int, _ name: String, modifiers: Int = standard) {
        self.key = key
        self.modifiers = modifiers
        label = Self.symbols(modifiers) + name
    }

    /// Nil when the key would be swallowed from normal typing, e.g. a bare "a".
    init?(event: NSEvent) {
        var m = 0
        if event.modifierFlags.contains(.control) { m |= controlKey }
        if event.modifierFlags.contains(.option) { m |= optionKey }
        if event.modifierFlags.contains(.command) { m |= cmdKey }
        let key = Int(event.keyCode)
        let named = Self.names[key]
        let standalone = named?.standalone ?? false
        guard standalone || m != 0 else { return nil }
        if event.modifierFlags.contains(.shift) { m |= shiftKey }
        self.init(key, named?.name ?? (event.charactersIgnoringModifiers ?? "?").uppercased(), modifiers: m)
    }

    private static func symbols(_ m: Int) -> String {
        (m & controlKey != 0 ? "⌃" : "") + (m & optionKey != 0 ? "⌥" : "")
            + (m & shiftKey != 0 ? "⇧" : "") + (m & cmdKey != 0 ? "⌘" : "")
    }

    private static let names: [Int: (name: String, standalone: Bool)] = {
        var n: [Int: (String, Bool)] = [
            kVK_UpArrow: ("↑", false), kVK_DownArrow: ("↓", false), kVK_LeftArrow: ("←", false),
            kVK_RightArrow: ("→", false), kVK_Space: ("Space", false), kVK_Return: ("↩", false),
            // Brightness keys, as sent by keyboards without a Mac display.
            0x90: ("Brightness Up", true), 0x91: ("Brightness Down", true),
        ]
        let f = [kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10, kVK_F11,
                 kVK_F12, kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20]
        for (i, k) in f.enumerated() { n[k] = ("F\(i + 1)", true) }
        return n
    }()
}

enum Action: String, CaseIterable, Identifiable {
    case darker, lighter, brighterText, dimmerText, toggleShade, toggleText, chalkboard, pause, blackOut, faceLight
    var id: String { rawValue }
    var title: String {
        switch self {
        case .darker: return "Darker"
        case .lighter: return "Lighter"
        case .brighterText: return "Brighter text"
        case .dimmerText: return "Dimmer text"
        case .toggleShade: return "Shade on/off"
        case .toggleText: return "Brighten text on/off"
        case .chalkboard: return "Chalkboard on/off"
        case .pause: return "Pause 5 minutes"
        case .blackOut: return "Black out this screen"
        case .faceLight: return "Face light"
        }
    }
    var standard: Shortcut {
        switch self {
        case .darker: return Shortcut(kVK_DownArrow, "↓")
        case .lighter: return Shortcut(kVK_UpArrow, "↑")
        case .brighterText: return Shortcut(kVK_RightArrow, "→")
        case .dimmerText: return Shortcut(kVK_LeftArrow, "←")
        case .toggleShade: return Shortcut(kVK_ANSI_0, "0")
        case .toggleText: return Shortcut(kVK_ANSI_T, "T")
        case .chalkboard: return Shortcut(kVK_ANSI_B, "B")
        case .pause: return Shortcut(kVK_ANSI_P, "P")
        case .blackOut: return Shortcut(kVK_ANSI_K, "K")
        case .faceLight: return Shortcut(kVK_ANSI_L, "L")
        }
    }
}

final class Settings: ObservableObject {
    static let shared = Settings(store: UITest.folder == nil
        ? .standard : UserDefaults(suiteName: "app.owlshade.uitest")!)
    private let store: UserDefaults
    /// Called on the main thread after any change.
    var onChange: () -> Void = {}
    var onShortcuts: () -> Void = {}

    @Published var enabled: Bool { didSet { save("enabled", enabled) } }
    @Published var darkness: Double { didSet { save("darkness", darkness) } }
    @Published var textBoost: Bool { didSet { save("textBoost", textBoost) } }
    @Published var textLevel: Double { didSet { save("textLevel", textLevel) } }
    @Published var borders: Bool { didSet { save("borders", borders) } }
    @Published var pictures: Bool { didSet { save("pictures", pictures) } }
    @Published var pictureLevel: Double { didSet { save("pictureLevel", pictureLevel) } }
    /// Otherwise screenshots show the screen as it is without Owlshade.
    @Published var inScreenshots: Bool { didSet { save("inScreenshots", inScreenshots) } }
    @Published var borderLevel: Double { didSet { save("borderLevel", borderLevel) } }
    @Published var chalkboard: Bool { didSet { save("chalkboard", chalkboard) } }
    @Published var dimPointer: Bool { didSet { save("dimPointer", dimPointer) } }
    @Published var separateDisplays: Bool { didSet { save("separateDisplays", separateDisplays) } }
    @Published var displayDarkness: [String: Double] { didSet { save("displayDarkness", displayDarkness) } }
    @Published var schedule: Bool { didSet { save("schedule", schedule) } }
    /// Minutes after midnight.
    @Published var scheduleStart: Int { didSet { save("scheduleStart", scheduleStart) } }
    @Published var scheduleEnd: Int { didSet { save("scheduleEnd", scheduleEnd) } }
    @Published var warmth: Double { didSet { save("warmth", warmth) } }
    /// Follow sunset and sunrise instead of the set times.
    @Published var scheduleSun: Bool { didSet { save("scheduleSun", scheduleSun) } }
    /// The darker shortcut lowers the backlight before adding shade.
    @Published var backlightFirst: Bool { didSet { save("backlightFirst", backlightFirst) } }
    @Published var syncDisplays: Bool { didSet { save("syncDisplays", syncDisplays) } }
    @Published var skipGames: Bool { didSet { save("skipGames", skipGames) } }
    @Published var presets: [Preset] { didSet { saveList("presets", presets) } }
    @Published var appRules: [AppRule] { didSet { saveList("appRules", appRules) } }
    /// Only changed shortcuts are stored; an empty label means "none".
    @Published private(set) var shortcuts: [String: Shortcut] {
        didSet {
            store.set(try? JSONEncoder().encode(shortcuts), forKey: "shortcuts")
            onShortcuts()
        }
    }

    /// True once, for somebody who has just installed Owlshade.
    let isFirstRun: Bool

    init(store: UserDefaults) {
        self.store = store
        let saved = store.persistentDomain(forName: Bundle.main.bundleIdentifier ?? "") ?? [:]
        isFirstRun = UITest.folder == nil && saved["welcomed"] == nil && saved["darkness"] == nil
        if UITest.folder == nil { store.set(true, forKey: "welcomed") }
        store.register(defaults: ["enabled": true, "darkness": 0.3, "textBoost": true, "textLevel": 0.6, "borders": true, "borderLevel": 0.2, "pictureLevel": 0.5,
                                  "scheduleStart": 20 * 60, "scheduleEnd": 7 * 60])
        enabled = store.bool(forKey: "enabled")
        darkness = store.double(forKey: "darkness")
        textBoost = store.bool(forKey: "textBoost")
        textLevel = store.double(forKey: "textLevel")
        chalkboard = store.bool(forKey: "chalkboard")
        borders = store.bool(forKey: "borders")
        pictures = store.bool(forKey: "pictures")
        pictureLevel = store.double(forKey: "pictureLevel")
        inScreenshots = store.bool(forKey: "inScreenshots")
        borderLevel = store.double(forKey: "borderLevel")
        dimPointer = store.bool(forKey: "dimPointer")
        separateDisplays = store.bool(forKey: "separateDisplays")
        displayDarkness = store.dictionary(forKey: "displayDarkness") as? [String: Double] ?? [:]
        schedule = store.bool(forKey: "schedule")
        scheduleStart = store.integer(forKey: "scheduleStart")
        scheduleEnd = store.integer(forKey: "scheduleEnd")
        warmth = store.double(forKey: "warmth")
        scheduleSun = store.bool(forKey: "scheduleSun")
        backlightFirst = store.bool(forKey: "backlightFirst")
        syncDisplays = store.bool(forKey: "syncDisplays")
        skipGames = store.bool(forKey: "skipGames")
        presets = Self.list(store, "presets") ?? Preset.starters
        appRules = Self.list(store, "appRules") ?? []
        shortcuts = store.data(forKey: "shortcuts")
            .flatMap { try? JSONDecoder().decode([String: Shortcut].self, from: $0) } ?? [:]
    }

    private func save(_ key: String, _ value: Any) {
        store.set(value, forKey: key)
        onChange()
    }

    private func saveList<T: Encodable>(_ key: String, _ value: T) {
        if let data = try? JSONEncoder().encode(value) { save(key, data) }
    }
    private static func list<T: Decodable>(_ store: UserDefaults, _ key: String) -> T? {
        store.data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }

    /// The look the sliders describe. Setting it is how a preset is applied.
    var levels: Levels {
        get {
            Levels(darkness: darkness, warmth: warmth, textBoost: textBoost, textLevel: textLevel, borders: borders,
                   borderLevel: borderLevel, pictures: pictures, pictureLevel: pictureLevel, chalkboard: chalkboard)
        }
        set {
            let notify = onChange
            onChange = {} // one change, not nine
            darkness = newValue.darkness; warmth = newValue.warmth
            textBoost = newValue.textBoost; textLevel = newValue.textLevel
            borders = newValue.borders; borderLevel = newValue.borderLevel
            pictures = newValue.pictures; pictureLevel = newValue.pictureLevel
            chalkboard = newValue.chalkboard
            displayDarkness = [:]
            onChange = notify
            onChange()
        }
    }

    func shortcut(_ action: Action) -> Shortcut? {
        let s = shortcuts[action.rawValue] ?? action.standard
        return s.label.isEmpty ? nil : s
    }

    func setShortcut(_ action: Action, _ new: Shortcut?) {
        var all = shortcuts
        let none = Shortcut(0, "", modifiers: 0)
        if let new { // one combination can only do one thing
            for other in Action.allCases where other != action {
                if let s = shortcut(other), s.key == new.key, s.modifiers == new.modifiers { all[other.rawValue] = none }
            }
        }
        all[action.rawValue] = new ?? none
        shortcuts = all
    }

    func resetShortcuts() { shortcuts = [:] }

    var redraws: Bool { levels.redraws }

    func darkness(for display: String) -> Double {
        separateDisplays ? displayDarkness[display] ?? darkness : darkness
    }

    func nudgeDarkness(_ by: Double, display: String?) {
        if separateDisplays, let display {
            displayDarkness[display] = min(1, max(0, darkness(for: display) + by))
        } else {
            darkness = min(1, max(0, darkness + by))
        }
    }

    func scheduleHours(_ date: Date = Date()) -> (start: Int, end: Int) {
        guard scheduleSun, let here = Sun.here,
              let sun = Sun.times(date, latitude: here.latitude, longitude: here.longitude) else { return (scheduleStart, scheduleEnd) }
        return (sun.set, sun.rise)
    }

    /// Handles ranges that cross midnight. Equal times mean all day.
    static func isInside(minute: Int, start: Int, end: Int) -> Bool {
        if start == end { return true }
        return start < end ? (start..<end).contains(minute) : minute >= start || minute < end
    }
}

/// How one display should be dimmed: part by overlay, part by colour table.
struct Look: Equatable {
    var gamma: Float            // applied to everything, pointer included
    var plain: Float            // overlay opacity without text boost
    var params: ShadeParams     // overlay with text boost
    var showsWindow: Bool

    static let off = Look(gamma: 1, plain: 0, params: ShadeParams(background: 1, picture: 1, text: 1), showsWindow: false)

    /// Eased so the slider keeps fine control at the dark end. Even at 100% a
    /// little light remains.
    static func light(_ darkness: Double, floor: Double) -> Double {
        floor + (1 - floor) * pow(1 - min(max(darkness, 0), 1), 1.6)
    }
    static let plainFloor = 0.08
    /// Soft enough to read for hours, bright enough to survive the grain.
    static let chalkText = 0.68, chalkBorder = 0.4
    /// System dialogs and the settings panel must stay readable.
    static let readable = 0.35

    init(gamma: Float, plain: Float, params: ShadeParams, showsWindow: Bool) {
        self.gamma = gamma; self.plain = plain; self.params = params; self.showsWindow = showsWindow
    }

    init(darkness: Double, textBoost: Bool, textLevel: Double, borderLevel: Double = 0, pictureLevel: Double = 0, chalkboard: Bool = false,
         dimPointer: Bool, clearScreen: Bool, panelOpen: Bool) {
        // The preset brings its own levels and leaves the user's settings alone.
        let chalk = chalkboard
        let redraws = textBoost || chalk || borderLevel > 0 || pictureLevel > 0
        let textLevel = chalk ? Self.chalkText : textLevel, borderLevel = chalk ? Self.chalkBorder : borderLevel
        guard darkness > 0.001 || chalk else { self = .off; return }
        let plainLight = Self.light(darkness, floor: Self.plainFloor)
        if clearScreen {
            self = .off
            gamma = Float(max(plainLight, Self.readable))
            return
        }
        // Brightening one kind of thing leaves the rest exactly as dark as the
        // plain shade, all the way down the slider.
        let background = chalk ? 0 : plainLight
        let picture = max(background, chalk ? textLevel * 0.6 : pictureLevel)
        let text = textBoost || chalk ? max(textLevel, background) : background
        // Whatever the colour table takes away, the overlay gives back, so the
        // screen looks the same and only the pointer changes.
        var g = 1.0
        if dimPointer {
            g = redraws ? max(plainLight, picture, text, borderLevel) : plainLight
            if panelOpen { g = max(g, Self.readable) }
        }
        gamma = Float(g)
        plain = Float(1 - plainLight / g)
        params = ShadeParams(background: Float(background / g), picture: Float(picture / g), text: Float(text / g),
                             border: Float(min(1, borderLevel / g)), chalk: chalk ? 1 : 0)
        showsWindow = true
    }
}
