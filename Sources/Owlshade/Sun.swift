import Foundation

/// Sunrise and sunset without asking for the user's location: the time zone's
/// main city, from the system's own table, is close enough for a schedule.
enum Sun {
    static let here = place(of: TimeZone.current.identifier)

    static func place(of zone: String) -> (latitude: Double, longitude: Double)? {
        guard let table = try? String(contentsOfFile: "/usr/share/zoneinfo/zone.tab", encoding: .utf8) else { return nil }
        for line in table.split(separator: "\n") where !line.hasPrefix("#") {
            let c = line.split(separator: "\t")
            if c.count > 2, c[2] == zone { return parse(String(c[1])) }
        }
        return nil
    }

    /// ISO 6709: ±DDMM±DDDMM or ±DDMMSS±DDDMMSS.
    private static func parse(_ s: String) -> (Double, Double)? {
        guard let split = s.dropFirst().firstIndex(where: { $0 == "+" || $0 == "-" }) else { return nil }
        func degrees(_ part: Substring, _ whole: Int) -> Double? {
            let digits = part.dropFirst()
            guard let d = Double(digits.prefix(whole)), let m = Double(digits.dropFirst(whole).prefix(2)) else { return nil }
            let sec = Double(digits.dropFirst(whole + 2)) ?? 0
            return (part.first == "-" ? -1 : 1) * (d + m / 60 + sec / 3600)
        }
        guard let lat = degrees(s[..<split], 2), let lon = degrees(s[split...], 3) else { return nil }
        return (lat, lon)
    }

    /// Minutes after local midnight, or nil where the sun doesn't rise or set that day.
    static func times(_ date: Date, latitude: Double, longitude: Double, zone: TimeZone = .current) -> (rise: Int, set: Int)? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let day = Double(calendar.ordinality(of: .day, in: .year, for: date) ?? 1)
        let g = 2 * Double.pi / 365 * (day - 1)
        let equation = 229.18 * (0.000075 + 0.001868 * cos(g) - 0.032077 * sin(g) - 0.014615 * cos(2 * g) - 0.040849 * sin(2 * g))
        let tilt = 0.006918 - 0.399912 * cos(g) + 0.070257 * sin(g) - 0.006758 * cos(2 * g) + 0.000907 * sin(2 * g)
        let lat = latitude * .pi / 180
        let c = cos(90.833 * .pi / 180) / (cos(lat) * cos(tilt)) - tan(lat) * tan(tilt)
        guard abs(c) <= 1 else { return nil }
        let half = acos(c) * 180 / .pi * 4
        let noon = 720 - 4 * longitude - equation + Double(zone.secondsFromGMT(for: date)) / 60
        func wrap(_ m: Double) -> Int { ((Int(m.rounded()) % 1440) + 1440) % 1440 }
        return (wrap(noon - half), wrap(noon + half))
    }
}
