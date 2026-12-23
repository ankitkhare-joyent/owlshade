import Foundation

/// Finds icons: solid, roughly square objects standing alone on calmer
/// surroundings, such as in the Dock or the app switcher. Each is then dimmed
/// evenly as one picture, so no part of it can be mistaken for lettering.
///
/// Works on the average colours of 8px cells. Smooth cells that join up over a
/// long distance are the surroundings, even if their colour drifts as it does on
/// frosted glass. What is left over in one piece is an object.
struct IconMap {
    static let cell = 8
    /// 64 to 256 px a side: smaller ones may be letters, larger ones cards or photos.
    static let sizes = 8...32

    private var parent: [Int32] = [], runs: [Int32] = []
    private var boxes: [(x0: Int32, y0: Int32, x1: Int32, y1: Int32, count: Int32)] = []

    /// `cells` holds rgb and whether the cell is smooth. Sets `out` to 1 inside icons and 2 in their surroundings.
    mutating func update(_ cells: UnsafePointer<SIMD4<UInt8>>, width: Int, height: Int, out: UnsafeMutablePointer<UInt8>) {
        let n = width * height
        if parent.count != n {
            parent = [Int32](repeating: 0, count: n)
            runs = [Int32](repeating: 0, count: width)
            boxes = [(Int32, Int32, Int32, Int32, Int32)](repeating: (0, 0, 0, 0, 0), count: n)
        }
        memset(out, 0, n)
        runs.withUnsafeMutableBufferPointer { runs in
        parent.withUnsafeMutableBufferPointer { parent in boxes.withUnsafeMutableBufferPointer { boxes in
            func root(_ i: Int) -> Int {
                var i = i
                while Int(parent[i]) != i { parent[i] = parent[Int(parent[i])]; i = Int(parent[i]) }
                return i
            }
            func join(_ a: Int, _ b: Int) {
                let a = root(a), b = root(b)
                if a < b { parent[b] = Int32(a) } else { parent[a] = Int32(b) }
            }
            func close(_ a: SIMD4<UInt8>, _ b: SIMD4<UInt8>, _ most: Int) -> Bool {
                abs(Int(a.x) - Int(b.x)) <= most && abs(Int(a.y) - Int(b.y)) <= most && abs(Int(a.z) - Int(b.z)) <= most
            }
            let colors = UnsafeRawPointer(cells).assumingMemoryBound(to: UInt32.self)
            /// Eight cells at a time: is any of them still 0, so left to sort?
            func anyLeft(_ at: Int) -> Bool {
                let v = UnsafeRawPointer(out + at).loadUnaligned(as: UInt64.self)
                return (v &- 0x0101_0101_0101_0101) & ~v & 0x8080_8080_8080_8080 != 0
            }
            // Parents always come earlier, so one pass makes every parent a root.
            // Neighbours mostly share one, so a whole run is added at once.
            func measure(_ wanted: UInt8) {
                for y in 0..<height {
                    let py = Int32(y), row = y &* width
                    var x = 0
                    while x < width {
                        if wanted == 0, x &+ 8 <= width, !anyLeft(row &+ x) { x &+= 8; continue }
                        guard out[row &+ x] == wanted else { x &+= 1; continue }
                        let first = x, p = parent[row &+ x], r = parent[Int(p)]
                        while x < width, out[row &+ x] == wanted, parent[row &+ x] == p || x == first { parent[row &+ x] = r; x &+= 1 }
                        let a = Int32(first), b = Int32(x &- 1), k = Int(r)
                        if k == row &+ first { boxes[k] = (a, py, b, py, b &- a &+ 1); continue }
                        if a < boxes[k].x0 { boxes[k].x0 = a }
                        if b > boxes[k].x1 { boxes[k].x1 = b }
                        boxes[k].y1 = py
                        boxes[k].count &+= b &- a &+ 1
                    }
                }
            }
            // The surroundings: 9 marks smooth cells for now.
            for y in 0..<height {
                let row = y &* width
                for x in 0..<width {
                    let i = row &+ x, c = colors[i]
                    guard cells[i].w > 0 else { continue }
                    out[i] = 9
                    let left = x > 0 && out[i &- 1] == 9 && (colors[i &- 1] == c || close(cells[i], cells[i &- 1], 14))
                    parent[i] = left ? parent[i &- 1] : Int32(truncatingIfNeeded: i)
                    guard y > 0, out[i &- width] == 9, !(left && parent[i] == parent[i &- width]) else { continue }
                    if colors[i &- width] == c || close(cells[i], cells[i &- width], 14) { join(i, i &- width) }
                }
            }
            measure(9)
            let far = Int32(Self.sizes.upperBound + 4)
            var last: Int32 = -1, verdict: UInt8 = 0
            for i in 0..<n where out[i] == 9 {
                if parent[i] != last {
                    last = parent[i]
                    let b = boxes[Int(last)]
                    verdict = b.x1 - b.x0 > far || b.y1 - b.y0 > far ? 2 : 0
                }
                out[i] = verdict
            }
            /// Marks runs of cells, first along rows and then columns, that are longer or
            /// shorter than allowed.
            func cut(_ mark: UInt8, _ allowed: ClosedRange<Int32>) {
                for y in 0..<height {
                    let row = out + y * width
                    var count: Int32 = 0
                    var x = -1
                    while x < width {
                        x &+= 1
                        if count == 0, x &+ 8 <= width, !anyLeft(y &* width &+ x) { x &+= 7; continue }
                        if x < width, row[x] == 0 { count += 1; continue }
                        if count > 0, !allowed.contains(count) { memset(row + x - Int(count), Int32(mark), Int(count)) }
                        count = 0
                    }
                }
                // All columns at once, which reads memory in order.
                for x in 0..<width { runs[x] = 0 }
                for y in 0...height { var x = -1; while x < width - 1 {
                    x &+= 1
                    if x & 7 == 0, x &+ 8 <= width, y == height || !anyLeft(y &* width &+ x),
                       UnsafeRawPointer(runs.baseAddress! + x).loadUnaligned(as: SIMD8<Int32>.self) == .zero { x &+= 7; continue }
                    if y < height, out[y * width + x] == 0 { runs[x] += 1; continue }
                    let count = runs[x]
                    guard count > 0 else { continue }
                    if !allowed.contains(count) { for k in 1...Int(count) { out[(y - k) * width + x] = mark } }
                    runs[x] = 0
                } }
            }
            /// Marks the icons among what is left over.
            func collect() {
                for y in 0..<height { var x = -1; while x < width - 1 {
                    x &+= 1
                    if x &+ 8 <= width, !anyLeft(y &* width &+ x) { x &+= 7; continue }
                    let i = y &* width &+ x
                    guard out[i] == 0 else { continue }
                    let left = x > 0 && out[i - 1] == 0
                    parent[i] = left ? parent[i - 1] : Int32(i)
                    if y > 0, out[i - width] == 0, !(left && parent[i] == parent[i - width]) { join(i, i - width) }
                } }
                measure(0)
                var taken: [Int] = []
                for i in 0..<n where out[i] == 0 && parent[i] == i {
                    let b = boxes[i]
                    let x0 = Int(b.x0), y0 = Int(b.y0), w = Int(b.x1 - b.x0) + 1, h = Int(b.y1 - b.y0) + 1
                    guard Self.sizes.contains(w), Self.sizes.contains(h), w * 4 >= h * 3, h * 2 >= w,
                          Int(b.count) * 100 > w * h * 72 else { continue }
                    // A strip may have cut off one end: take it back, up to a square.
                    var rows = y0..<y0 + h
                    for down in [true, false] {
                        while rows.count < w {
                            let y = down ? rows.upperBound : rows.lowerBound - 1
                            guard y >= 0, y < height,
                                  (x0 + w / 4..<x0 + w - w / 4).allSatisfy({ out[y * width + $0] == 4 }) else { break }
                            rows = down ? rows.lowerBound..<y + 1 : y..<rows.upperBound
                        }
                    }
                    guard rows.count * 8 >= w * 7, w * 8 >= rows.count * 7 else { continue }
                    func mine(_ x: Int, _ y: Int) -> Bool {
                        let k = (y0 + y) * width + x0 + x
                        return out[k] == 0 && parent[k] == i
                    }
                    // Straight sides all round; letters have gaps in at least one.
                    var gaps = 0
                    for k in w / 5..<(w - w / 5) {
                        if !(mine(k, 0) || mine(k, 1) || mine(k, 2)) { gaps += 1 }
                        if !(mine(k, h - 1) || mine(k, h - 2) || mine(k, h - 3)) { gaps += 1 }
                    }
                    for k in h / 5..<(h - h / 5) {
                        if !(mine(0, k) || mine(1, k) || mine(2, k)) { gaps += 1 }
                        if !(mine(w - 1, k) || mine(w - 2, k) || mine(w - 3, k)) { gaps += 1 }
                    }
                    guard gaps * 12 <= w + h else { continue }
                    // The surroundings showing through mean letters or an outline.
                    var around: [SIMD4<UInt8>] = []
                    for (x, y, dx, dy) in [(x0 + w / 2, y0, 0, -1), (x0 + w / 2, y0 + h - 1, 0, 1), (x0, y0 + h / 2, -1, 0), (x0 + w - 1, y0 + h / 2, 1, 0)] {
                        for step in 1...3 { // past a blurred edge or shadow
                            let x = x + dx * step, y = y + dy * step
                            guard x >= 0, y >= 0, x < width, y < height else { break }
                            if out[y * width + x] == 2 { around.append(cells[y * width + x]); break }
                        }
                    }
                    guard around.count >= 2 else { continue }
                    // Letters let the background in along their sides, too.
                    func open(_ x: Int, _ y: Int, _ dx: Int, _ dy: Int) -> Bool {
                        (0..<3).allSatisfy { d in
                            let c = cells[(y0 + y + dy * d) * width + x0 + x + dx * d]
                            return around.contains { close($0, c, 24) }
                        }
                    }
                    var openings = 0
                    for k in w / 5..<(w - w / 5) { openings += (open(k, 0, 0, 1) ? 1 : 0) + (open(k, h - 1, 0, -1) ? 1 : 0) }
                    for k in h / 5..<(h - h / 5) { openings += (open(0, k, 1, 0) ? 1 : 0) + (open(w - 1, k, -1, 0) ? 1 : 0) }
                    guard openings == 0 else { continue }
                    let start = taken.count
                    // And an icon has flat areas of its own, which letters are too thin for.
                    // Nor does the background show through its middle, as it does in a large letter.
                    var holes = 0, flat = 0, middle = 0
                    for y in 0..<h { for x in 0..<w {
                        let c = cells[(y0 + y) * width + x0 + x]
                        guard c.w > 0 else { continue }
                        if around.contains(where: { close($0, c, 10) }) {
                            holes += 1
                            if x * 5 >= w, x * 5 < w * 4, y * 5 >= h, y * 5 < h * 4 { middle += 1 }
                        } else { flat += 1 }
                    } }
                    guard holes * 5 < w * h, middle * 100 <= w * h, flat * 100 >= w * h * 12 else { continue }
                    for y in rows { for x in x0..<x0 + w {
                        let k = y * width + x
                        if out[k] >= 3 || (out[k] == 0 && parent[k] == i) { taken.append(k) }
                    } }
                    // And what little sticks out, such as the rim of a badge, but only
                    // where it touches: a label or a dot below stands apart.
                    var edge = taken[start...].filter { k in
                        let x = k % width, y = k / width
                        return x == x0 || x == x0 + w - 1 || y == rows.lowerBound || y == rows.upperBound - 1
                    }
                    for _ in 0..<3 {
                        var next: [Int] = []
                        for k in edge {
                            let x = k % width, y = k / width
                            for (a, b) in [(x - 1, y), (x + 1, y), (x, y - 1), (x, y + 1)]
                            where a >= 0 && b >= 0 && a < width && b < height && !(rows.contains(b) && a >= x0 && a < x0 + w) {
                                let m = b * width + a
                                if out[m] == 3 || (out[m] == 0 && parent[m] == i), !taken[start...].contains(m) { taken.append(m); next.append(m) }
                            }
                        }
                        edge = next
                    }
                }
                for i in taken { out[i] = 1 }
            }
            let short = Int32(Self.sizes.lowerBound)
            // What is too thin for an icon (3) isn't part of one it touches.
            cut(3, short...Int32.max)
            collect()
            // Icons on glass can be joined by whatever is blurred behind it. Try again
            // without the strips that are too long for an icon (4).
            for i in 0..<n where out[i] == 3 { out[i] = 0 }
            cut(4, 0...Int32(Self.sizes.upperBound))
            cut(3, short...Int32.max)
            collect()
        } } }
    }
}
