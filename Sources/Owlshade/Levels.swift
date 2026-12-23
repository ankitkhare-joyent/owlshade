import Foundation

/// Everything that decides how the screen looks: what a preset stores.
struct Levels: Codable, Equatable {
    var darkness = 0.3, warmth = 0.0
    var textBoost = true, textLevel = 0.6
    var borders = true, borderLevel = 0.2
    var pictures = false, pictureLevel = 0.5
    var chalkboard = false

    /// Whether anything but the plain shade is on, which needs to see the screen.
    var redraws: Bool { textBoost || borders || pictures || chalkboard }

    /// The same look with nothing dimmed, which is where fades start and end.
    var clear: Levels { var l = self; l.darkness = 0; l.warmth = 0; l.chalkboard = false; return l }

    /// Part of the way to `end`. Switches change at once, amounts gradually.
    func faded(to end: Levels, _ t: Double) -> Levels {
        guard t < 1 else { return end }
        let e = t * t * (3 - 2 * t)
        func mix(_ a: Double, _ b: Double) -> Double { a + (b - a) * e }
        var l = end
        l.darkness = mix(darkness, end.darkness)
        l.warmth = mix(warmth, end.warmth)
        l.textLevel = mix(textLevel, end.textLevel)
        l.borderLevel = mix(borderLevel, end.borderLevel)
        l.pictureLevel = mix(pictureLevel, end.pictureLevel)
        return l
    }
}

struct Preset: Codable, Equatable, Identifiable {
    var id = UUID().uuidString
    var name: String
    var levels: Levels

    static let starters = [
        Preset(id: "reading", name: "Reading", levels: Levels(darkness: 0.6, warmth: 0.35, textLevel: 0.6)),
        Preset(id: "night", name: "Night", levels: Levels(darkness: 1, warmth: 0.7, textLevel: 0.45, borderLevel: 0.15)),
    ]
}

/// What to do while one app is in front.
struct AppRule: Codable, Equatable, Identifiable {
    var id: String // bundle identifier
    var name: String
    var preset: String? // nil leaves the screen alone
}
