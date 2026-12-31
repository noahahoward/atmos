import Foundation
import simd

/// Drops of water on an upright pane of glass.
///
/// A drop clings to the glass until its weight beats the grip at its edge, which varies from place to place. So drops wait, slip
/// and stop again. They grow by meeting others and by rain landing on them, prefer glass that is already wet, and leave
/// small beads and a wiped trail behind. Lengths are shares of the display's height, taken as 25 cm of glass; y points up.
struct WaterSimulation {
    struct Drop {
        var position: SIMD2<Float>, velocity = SIMD2<Float>()
        var radius: Float
        /// Fixed for life; makes each drop's outline its own.
        var seed: Float
        /// How far it is drawn out while running, and how much it still trembles from meeting another.
        var stretch: Float = 0, tremble: Float = 0, age: Float = 0
        /// Distance until it leaves the next bead.
        var untilBead: Float = 0
        /// Where it was when time last moved on, so that its trail has no gaps.
        var from = SIMD2<Float>(repeating: .nan)
        var trailStart: SIMD2<Float> { from.x.isNaN ? position : from }
        var isGone: Bool { radius <= 0 }
        var volume: Float { radius * radius * radius }
    }
    /// 0 to 1 each.
    struct Rain: Equatable { var amount: Float, size: Float }

    private(set) var drops: [Drop] = []
    var rain: Rain
    let aspect: Float
    private var random: UInt64
    private var owed: Float = 0
    static let most = 6000

    // Where water has run lately, on a coarse grid.
    private var wet: [Float]
    private let wetColumns: Int, wetRows = 96
    // Drops by place, for finding neighbors.
    private static let cell: Float = 0.032
    private let columns: Int, rows: Int
    private var heads: [Int32], next: [Int32] = []

    init(aspect: Float, rain: Rain, seed: UInt64 = 7) {
        self.aspect = aspect; self.rain = rain; random = seed &* 0x9E37_79B9_7F4A_7C15 | 1
        wetColumns = max(Int(aspect * 96), 1)
        wet = [Float](repeating: 0, count: wetColumns * wetRows)
        columns = Int(aspect / Self.cell) + 3; rows = Int(1.2 / Self.cell) + 3
        heads = [Int32](repeating: -1, count: columns * rows)
        drops.reserveCapacity(Self.most)
    }

    private mutating func chance() -> Float {
        random ^= random << 13; random ^= random >> 7; random ^= random << 17
        return Float(random >> 40) / Float(1 << 24)
    }

    // MARK: - Glass

    /// Smooth and fixed: how rough the glass is here, 0 to 1.
    private static func roughness(_ p: SIMD2<Float>) -> Float {
        func corner(_ x: Int32, _ y: Int32) -> Float {
            var h = UInt32(bitPattern: x &* 374_761_393 &+ y &* 668_265_263)
            h = (h ^ (h >> 13)) &* 1_274_126_177
            return Float((h ^ (h >> 16)) & 0xFFFF) / 65_535
        }
        let cell = floor(p), f = p - cell, s = f * f * (3 - 2 * f), x = Int32(cell.x), y = Int32(cell.y)
        return simd_mix(simd_mix(corner(x, y), corner(x + 1, y), s.x), simd_mix(corner(x, y + 1), corner(x + 1, y + 1), s.x), s.y)
    }

    private func wetIndex(_ p: SIMD2<Float>) -> Int {
        min(max(Int(p.y * Float(wetRows)), 0), wetRows - 1) * wetColumns + min(max(Int(p.x / aspect * Float(wetColumns)), 0), wetColumns - 1)
    }

    // MARK: - Time

    /// Moves on by `seconds`, in steps small enough for the fastest drops.
    mutating func advance(_ seconds: Float, stepsPerSecond: Float = 90) {
        for index in drops.indices { drops[index].from = drops[index].position }
        let steps = max(Int((seconds * stepsPerSecond).rounded(.up)), 1)
        for _ in 0..<steps { step(seconds / Float(steps)) }
    }

    private mutating func step(_ dt: Float) {
        fillGrid()
        letItRain(dt)
        let dry = exp(-dt / 25)
        for index in wet.indices { wet[index] *= dry }
        for index in drops.indices where !drops[index].isGone { move(index, dt) }
        drops.removeAll(where: \.isGone)
    }

    private mutating func letItRain(_ dt: Float) {
        owed += dt * simd_mix(14, 260, rain.amount * rain.amount) * aspect / 1.55
        while owed >= 1 {
            owed -= 1
            let place = SIMD2(chance() * aspect, chance() * 1.02), scale = simd_mix(Float(0.65), 1.45, rain.size)
            // Mostly fine drops, and now and then a fat one.
            let radius = (chance() < 0.035 ? 0.0050 + 0.0055 * chance() : 0.0010 - 0.0014 * log(max(chance(), 0.02))) * scale
            if let hit = drop(at: place, reach: radius * 0.5) { feed(hit, volume: radius * radius * radius) } else if drops.count < Self.most {
                drops.append(Drop(position: place, radius: radius, seed: chance() * 100, tremble: 0.5, untilBead: 0.02))
            }
        }
    }

    private mutating func move(_ index: Int, _ dt: Float) {
        var drop = drops[index]
        drop.age += dt
        drop.tremble *= exp(-dt * 5)
        // Small drops dry out; big ones hardly change.
        drop.radius -= dt * 0.000_030
        guard drop.radius > 0.0007 else { drops[index].radius = 0; return }

        let here = wetIndex(drop.position), wetness = min(wet[here], 1)
        let grip = 0.0076 * (0.62 + 0.76 * Self.roughness(drop.position * 38)) * (1 - 0.30 * wetness)
        // A moving drop needs less to keep going than a resting one to start.
        let ratio = grip * (drop.velocity.y < -0.01 ? 0.86 : 1) / drop.radius, pull = max(1 - ratio * ratio, 0) * 39
        let drag = 0.0062 / (drop.radius * drop.radius)
        if pull <= 0, simd_length(drop.velocity) < 0.004 {
            drop.velocity = .zero
            drop.stretch *= exp(-dt * 2.5)
            drops[index] = drop
            return
        }
        // Sideways, it feels its way along the roughness and toward wet glass.
        let side = SIMD2<Float>(drop.radius * 1.6, 0), low = SIMD2<Float>(0, -drop.radius * 1.4), speed = -drop.velocity.y
        let slope = Self.roughness((drop.position + low - side) * 30) - Self.roughness((drop.position + low + side) * 30)
        let lure = min(wet[wetIndex(drop.position + low + side * 1.5)], 1) - min(wet[wetIndex(drop.position + low - side * 1.5)], 1)
        drop.velocity.x += dt * speed * (slope * 60 + lure * 45)
        drop.velocity.y -= dt * pull
        drop.velocity /= 1 + dt * drag
        drop.velocity.x = min(max(drop.velocity.x, -abs(drop.velocity.y) * 0.7), abs(drop.velocity.y) * 0.7)
        drop.position += drop.velocity * dt
        drop.stretch += (min(speed * 2.6, 1) - drop.stretch) * min(dt * 9, 1)
        guard drop.position.y > -0.05, drop.position.x > -0.05, drop.position.x < aspect + 0.05 else { drops[index].radius = 0; return }
        wet[wetIndex(drop.position)] = min(wet[wetIndex(drop.position)] + dt * 12, 1.2)

        // Water left behind: a film too thin to see, and beads.
        let moved = simd_length(drop.velocity) * dt
        drop.radius = cbrt(max(drop.volume - drop.radius * drop.radius * moved * 0.012, 0))
        drop.untilBead -= moved
        if drop.untilBead <= 0, drop.radius > 0.004, drops.count < Self.most {
            drop.untilBead = drop.radius * (0.7 + 3.4 * chance())
            let size = drop.radius * (0.10 + 0.22 * chance() * chance())
            let place = drop.position + SIMD2((chance() - 0.5) * drop.radius * 0.7, drop.radius * (1.25 + drop.stretch * 1.4))
            drops.append(Drop(position: place, radius: size, seed: chance() * 100, untilBead: 0.02))
            drop.radius = cbrt(max(drop.volume - size * size * size, 0))
        }
        drops[index] = drop
        meetNeighbors(of: index)
    }

    // MARK: - Meeting

    private func cellIndex(_ p: SIMD2<Float>) -> Int {
        min(max(Int(p.y / Self.cell) + 2, 0), rows - 1) * columns + min(max(Int(p.x / Self.cell) + 1, 0), columns - 1)
    }

    private mutating func fillGrid() {
        for index in heads.indices { heads[index] = -1 }
        next = [Int32](repeating: -1, count: drops.count)
        for index in drops.indices {
            let cell = cellIndex(drops[index].position)
            next[index] = heads[cell]
            heads[cell] = Int32(index)
        }
    }

    /// Calls back for drops near a place. New ones join from the next step on.
    private func near(_ place: SIMD2<Float>, _ body: (Int) -> Bool) {
        let middle = cellIndex(place)
        for row in -1...1 { for column in -1...1 {
            let cell = middle + row * columns + column
            guard heads.indices.contains(cell) else { continue }
            var index = heads[cell]
            while index >= 0 { if !drops[Int(index)].isGone, body(Int(index)) { return }; index = next[Int(index)] }
        } }
    }

    private func drop(at place: SIMD2<Float>, reach: Float) -> Int? {
        var found: Int?
        near(place) { index in
            guard simd_distance(drops[index].position, place) < drops[index].radius + reach else { return false }
            found = index
            return true
        }
        return found
    }

    private mutating func feed(_ index: Int, volume: Float) {
        drops[index].radius = min(cbrt(drops[index].volume + volume), 0.030)
        drops[index].tremble = min(drops[index].tremble + 0.35, 1)
    }

    private mutating func meetNeighbors(of index: Int) {
        var met: [Int] = []
        let drop = drops[index]
        // The lower end leads, so reach a little further there.
        near(drop.position) { other in
            guard other != index else { return false }
            var gap = drops[other].position - drop.position
            if gap.y > 0 { gap.y /= 1 + drop.stretch * 0.8 }
            // Beads it has just left stay behind.
            if gap.y > drop.radius * 0.9, drops[other].radius < drop.radius * 0.4 { return false }
            if simd_length(gap) < (drop.radius + drops[other].radius) * 0.93 { met.append(other) }
            return false
        }
        for other in met {
            let a = drops[index], b = drops[other], total = a.volume + b.volume, share = b.volume / total
            drops[index].position = simd_mix(a.position, b.position, SIMD2(repeating: share))
            drops[index].velocity = simd_mix(a.velocity, b.velocity, SIMD2(repeating: share))
            drops[index].radius = min(cbrt(total), 0.030)
            drops[index].tremble = min(a.tremble + 0.3 + share, 1)
            drops[other].radius = 0
        }
    }
}
