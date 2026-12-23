import simd

/// Decides which flat colours are backgrounds. The GPU summarises the frame in
/// 16px tiles, each holding its most common colour and how much shares it.
/// Starting from solid tiles, this follows one colour from tile to tile along
/// clear lines of pixels, so it flows down narrow gutters and between lines of
/// text but can't jump the gap around a Dock icon.
///
/// A background is one large area of a single colour. White icons and flat
/// patches in photos are too small, and wallpaper gradients aren't one colour.
struct PageMap {
    static let tile = 16
    struct Pixels { let base: UnsafePointer<UInt8>, rowBytes: Int, width: Int, height: Int } // BGRA

    private var owner: [Int32] = []   // area a tile's own colour belongs to
    private var visited: [Int32] = [] // last area that reached the tile
    private var stack: [Int32] = [], reached: [Int32] = [], members: [Int32] = []

    /// Fills `out` with up to two backgrounds running through each tile, rgb and a = 1.
    mutating func update(_ tiles: UnsafePointer<SIMD4<Float>>, width: Int, height: Int, pixels: Pixels,
                         out: UnsafeMutablePointer<SIMD4<Float>>) {
        let n = width * height, size = Self.tile
        if owner.count != n {
            owner = [Int32](repeating: -1, count: n)
            visited = owner
        }
        owner.withUnsafeMutableBufferPointer { owner in visited.withUnsafeMutableBufferPointer { visited in
        for i in 0..<n { owner[i] = -1; visited[i] = -1 }
        for i in 0..<n * 2 { out[i] = SIMD4(repeating: 0) }
        func apart(_ a: SIMD4<Float>, _ b: SIMD4<Float>) -> Float {
            var d = abs(a - b)
            d.w = 0
            return d.max()
        }
        /// Is any line of pixels between the centres of two neighbours all about one colour?
        /// Loose enough to take in pale chips and cards lying on the page.
        func clear(_ x: Int, _ y: Int, _ dx: Int, _ dy: Int, _ b: Int, _ g: Int, _ r: Int) -> Bool {
            let cx = x * size + size / 2, cy = y * size + size / 2
            for k in 0..<8 {
                let side = k * 2 - size / 2 + 1
                var ok = true
                for s in stride(from: 0, through: size, by: 2) {
                    let px = cx + dx * s + (dx == 0 ? side : 0), py = cy + dy * s + (dy == 0 ? side : 0)
                    if px >= pixels.width || py >= pixels.height { ok = s > 0; break }
                    let p = pixels.base + py * pixels.rowBytes + px * 4
                    if abs(Int(p[0]) - b) > 22 || abs(Int(p[1]) - g) > 22 || abs(Int(p[2]) - r) > 22 { ok = false; break }
                }
                if ok { return true }
            }
            return false
        }
        // An interface colour repeats exactly in many tiles, a gradient's shades
        // don't, so only repeated colours are worth following. A collision in
        // this small table merely costs time.
        func slot(_ c: SIMD4<Float>) -> Int {
            let r = Int(c.x * 255 + 0.5), g = Int(c.y * 255 + 0.5), b = Int(c.z * 255 + 0.5)
            return (r * 31 * 31 + g * 31 + b) & 8191
        }
        var repeats = [Int32](repeating: 0, count: 8192)
        for i in 0..<n where tiles[i].w > 0.6 { repeats[slot(tiles[i])] += 1 }
        var id: Int32 = -1
        // Most common first, so shades close to a page already traced can be
        // skipped: drawing treats them as part of it.
        let starts = (0..<n).filter { tiles[$0].w > 0.45 && Int(repeats[slot(tiles[$0])]) * 170 > n }
            .map { (count: repeats[slot(tiles[$0])], tile: $0) }
            .sorted { $0.count != $1.count ? $0.count > $1.count : $0.tile < $1.tile }
        func covered(_ i: Int) -> Bool {
            (out[i * 2].w > 0 && apart(out[i * 2], tiles[i]) < 0.05)
                || (out[i * 2 + 1].w > 0 && apart(out[i * 2 + 1], tiles[i]) < 0.05)
        }
        var found: [SIMD4<Float>] = []
        for (_, start) in starts where owner[start] < 0 && !covered(start) {
            id += 1
            let seed = tiles[start]
            let b = Int((seed.z * 255).rounded()), g = Int((seed.y * 255).rounded()), r = Int((seed.x * 255).rounded())
            var (minX, maxX, minY, maxY) = (width, 0, height, 0)
            var sum = SIMD4<Float>(repeating: 0)
            reached.removeAll(keepingCapacity: true)
            members.removeAll(keepingCapacity: true)
            stack.append(Int32(start))
            visited[start] = id
            while let i = stack.popLast().map(Int.init) {
                let x = i % width, y = i / width
                reached.append(Int32(i))
                if apart(tiles[i], seed) < 0.012 {
                    if owner[i] < 0 { owner[i] = id }
                    members.append(Int32(i))
                    sum += tiles[i]
                    minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
                }
                for way in 0..<4 {
                    let dx = way == 0 ? 1 : way == 1 ? -1 : 0, dy = way == 2 ? 1 : way == 3 ? -1 : 0
                    let nx = x + dx, ny = y + dy
                    guard nx >= 0, ny >= 0, nx < width, ny < height else { continue }
                    let j = ny * width + nx
                    // Neighbours that are solidly this colour need no closer look.
                    guard visited[j] != id,
                          (tiles[i].w > 0.99 && tiles[j].w > 0.99 && apart(tiles[j], seed) < 0.012)
                            || clear(x, y, dx, dy, b, g, r) else { continue }
                    visited[j] = id
                    stack.append(Int32(j))
                }
            }
            let area = members.count
            // Other shades of the same gradient would fail as well.
            func giveUp() {
                for i in reached.map(Int.init) where owner[i] < 0 && apart(tiles[i], seed) < 0.03 { owner[i] = id }
            }
            // Set aside by an outline or slightly tinted, such as an input field or
            // a panel: a smaller area will do if it's wide or no icon could fill it.
            var (left, right, top, bottom) = (width, 0, height, 0)
            for i in reached.map(Int.init) {
                left = min(left, i % width); right = max(right, i % width)
                top = min(top, i / width); bottom = max(bottom, i / width)
            }
            let across = right - left + 1, down = bottom - top + 1
            let part = found.contains { apart($0, seed) < ($0.x + $0.y + $0.z > 1.5 ? 0.15 : 0.02) } && reached.count * 10 > across * down * 6
                && ((across >= 5 && across * 2 > down * 5) || area * 100 > n)
            // Bars and gutters fill their bounding box; a diagonal sliver of a gradient doesn't.
            let long = (maxX - minX + 1) * 20 > width * 9 || (maxY - minY + 1) * 20 > height * 9
            let filled = area * 2 > (maxX - minX + 1) * (maxY - minY + 1)
            guard part || area * 100 > n * 3 || (area * 100 > n && long && filled) else { giveUp(); continue }
            // A gradient is spread over shades; an interface colour is one.
            let mean = sum / Float(area)
            let uniform = members.reduce(0) { $0 + (apart(tiles[Int($1)], mean) < 0.003 ? 1 : 0) }
            guard uniform * 100 > area * 60 else { giveUp(); continue }
            found.append(seed)
            let page = SIMD4(seed.x, seed.y, seed.z, 1)
            for i in reached.map(Int.init) {
                if owner[i] == id { out[i * 2 + 1] = out[i * 2]; out[i * 2] = page }
                else if out[i * 2].w == 0 { out[i * 2] = page }
                else if out[i * 2 + 1].w == 0 { out[i * 2 + 1] = page }
            }
        }
        }}
        bridge(width: width, height: height, out: out)
    }

    /// Big letters hide the page inside them, so a tile with the same page a few
    /// tiles away on opposite sides is given it too. Icons are wider than that.
    private func bridge(width: Int, height: Int, out: UnsafeMutablePointer<SIMD4<Float>>) {
        let reach = 4
        for (count, length, step, along) in [(height, width, 1, width), (width, height, width, 1)] {
            for line in 0..<count {
                var last = -1
                for k in 0..<length {
                    let i = line * along + k * step
                    guard out[i * 2].w > 0 else { continue }
                    if last >= 0, k - last > 1, k - last <= reach {
                        let page = out[(line * along + last * step) * 2]
                        if page == out[i * 2] {
                            for m in (last + 1)..<k { out[(line * along + m * step) * 2 + 1] = page }
                        }
                    }
                    last = k
                }
            }
        }
    }
}
