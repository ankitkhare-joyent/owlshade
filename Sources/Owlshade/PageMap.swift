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

    private var owner: [Int32] = []   // area a tile's own colour belongs to
    private var visited: [Int32] = [] // last area that reached the tile
    private var stack: [Int] = [], reached: [Int] = [], members: [Int] = []
    private var slots: [Int32] = [], starts: [Int32] = []

    /// Fills `out` with up to two backgrounds running through each tile, rgb and a = 1.
    /// `lines` has eight pixel lines from each tile's centre to the next tile's on
    /// the right, then eight down: the lowest rgb of each line, then the highest.
    mutating func update(_ tiles: UnsafePointer<SIMD4<Float>>, lines: UnsafePointer<SIMD8<UInt8>>, width: Int, height: Int,
                         out: UnsafeMutablePointer<SIMD4<Float>>) {
        let n = width * height
        if owner.count != n {
            owner = [Int32](repeating: -1, count: n)
            visited = owner
            slots = owner
        }
        owner.withUnsafeMutableBufferPointer { owner in visited.withUnsafeMutableBufferPointer { visited in
        for i in 0..<n { owner[i] = -1; visited[i] = -1 }
        for i in 0..<n * 2 { out[i] = SIMD4(repeating: 0) }
        func apart(_ a: SIMD4<Float>, _ b: SIMD4<Float>) -> Float {
            simd_reduce_max(simd_abs(a - b) * SIMD4(1, 1, 1, 0))
        }
        /// Is any line of pixels between the centres of two neighbours all about one colour?
        /// Loose enough to take in pale chips and cards lying on the page.
        /// Plain comparisons, since this runs tens of thousands of times a frame.
        let bytes = UnsafeRawPointer(lines).assumingMemoryBound(to: UInt8.self)
        func clear(_ edge: Int, _ low: SIMD3<UInt8>, _ high: SIMD3<UInt8>) -> Bool {
            var p = bytes + edge &* 64
            for _ in 0..<8 {
                if p[0] >= low.x, p[4] <= high.x, p[1] >= low.y, p[5] <= high.y, p[2] >= low.z, p[6] <= high.z { return true }
                p += 8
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
        for i in 0..<n {
            let k = tiles[i].w > 0.45 ? slot(tiles[i]) : -1
            slots[i] = Int32(k)
            if tiles[i].w > 0.6 { repeats[k] += 1 }
        }
        var id: Int32 = -1
        // Most common first, so shades close to a page already traced can be
        // skipped: drawing treats them as part of it.
        let common = repeats.indices.filter { Int(repeats[$0]) * 170 > n }
            .sorted { repeats[$0] != repeats[$1] ? repeats[$0] > repeats[$1] : $0 < $1 }
        var next = [Int](repeating: -1, count: repeats.count), total = 0
        for k in common { next[k] = 0 }
        for i in 0..<n where slots[i] >= 0 && next[Int(slots[i])] >= 0 { next[Int(slots[i])] += 1 }
        for k in common { (next[k], total) = (total, total + next[k]) }
        if starts.count < n { starts = [Int32](repeating: 0, count: n) }
        for i in 0..<n where slots[i] >= 0 && next[Int(slots[i])] >= 0 {
            starts[next[Int(slots[i])]] = Int32(i)
            next[Int(slots[i])] += 1
        }
        func covered(_ i: Int) -> Bool {
            (out[i * 2].w > 0 && apart(out[i * 2], tiles[i]) < 0.05)
                || (out[i * 2 + 1].w > 0 && apart(out[i * 2 + 1], tiles[i]) < 0.05)
        }
        var found: [SIMD4<Float>] = []
        for at in 0..<total {
            let start = Int(starts[at])
            guard owner[start] < 0, !covered(start) else { continue }
            id += 1
            let seed = tiles[start]
            let near = SIMD3(seed.x, seed.y, seed.z) * 255
            let from = simd_clamp(near.rounded(.toNearestOrEven) - 22, SIMD3(repeating: 0), SIMD3(repeating: 255))
            let to = simd_clamp(near.rounded(.toNearestOrEven) + 22, SIMD3(repeating: 0), SIMD3(repeating: 255))
            let low = SIMD3(UInt8(from.x), UInt8(from.y), UInt8(from.z))
            let high = SIMD3(UInt8(to.x), UInt8(to.y), UInt8(to.z))
            var (minX, maxX, minY, maxY) = (width, 0, height, 0)
            var sum = SIMD4<Float>(repeating: 0)
            reached.removeAll(keepingCapacity: true)
            members.removeAll(keepingCapacity: true)
            stack.append(start)
            visited[start] = id
            while let i = stack.popLast() {
                let x = i % width, y = i / width
                reached.append(i)
                if apart(tiles[i], seed) < 0.012 {
                    if owner[i] < 0 { owner[i] = id }
                    members.append(i)
                    sum += tiles[i]
                    minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
                }
                for way in 0..<4 {
                    let dx = way == 0 ? 1 : way == 1 ? -1 : 0, dy = way == 2 ? 1 : way == 3 ? -1 : 0
                    let nx = x + dx, ny = y + dy
                    guard nx >= 0, ny >= 0, nx < width, ny < height else { continue }
                    let j = ny * width + nx
                    // Neighbours that are solidly this colour need no closer look.
                    guard visited[j] != id else { continue }
                    let gap = tiles[j].w > 0.97 ? apart(tiles[j], seed) : 0
                    guard gap < 0.1, (tiles[i].w > 0.99 && tiles[j].w > 0.99 && gap < 0.012)
                            || clear((way == 1 || way == 3 ? j : i) &* 2 &+ (way < 2 ? 0 : 1), low, high) else { continue }
                    visited[j] = id
                    stack.append(j)
                }
            }
            let area = members.count
            // Other shades of the same gradient would fail as well.
            func giveUp() {
                for i in reached where owner[i] < 0 && apart(tiles[i], seed) < 0.03 { owner[i] = id }
            }
            // Set aside by an outline or slightly tinted, such as an input field or
            // a panel: a smaller area will do if it's wide or no icon could fill it.
            var (left, right, top, bottom) = (width, 0, height, 0)
            for i in reached {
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
            let uniform = members.reduce(0) { $0 + (apart(tiles[$1], mean) < 0.003 ? 1 : 0) }
            guard uniform * 100 > area * 60 else { giveUp(); continue }
            found.append(seed)
            let page = SIMD4(seed.x, seed.y, seed.z, 1)
            for i in reached {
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
