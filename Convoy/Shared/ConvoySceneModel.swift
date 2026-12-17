import Foundation

func convoyUnit(_ x: Double) -> Double { max(0, min(1, x)) }

func convoyEase(_ x: Double) -> Double {
    let t = convoyUnit(x)
    return t * t * (3 - 2 * t)
}

func convoyMix(_ a: CGPoint, _ b: CGPoint, _ t: Double) -> CGPoint {
    CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
}

/// Each crossing has a separate random stream. Sampling an earlier frame, resizing
/// a window or missing a display tick cannot change a later volley.
private struct ConvoyRandom {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var n = state
        n = (n ^ (n >> 30)) &* 0xBF58476D1CE4E5B9
        n = (n ^ (n >> 27)) &* 0x94D049BB133111EB
        return n ^ (n >> 31)
    }

    mutating func value(_ low: Double, _ high: Double) -> Double {
        low + (high - low) * Double(next() >> 11) / 9_007_199_254_740_992
    }
}

enum ConvoyOutcome: Int, CaseIterable {
    case repelled, escortHit, breakthrough
}

struct ConvoyShip {
    enum Hull { case ark, frigate, cruiser }

    let hull: Hull
    let center: CGPoint
    let length: Double
    let angle: Double
    var opacity = 1.0
    var throttle = 0.8
    var damage = 0.0

    /// Hull coordinates are fractions of its length. Gun, hangar and impact
    /// locations rotate with the hull, including when a ship is drifting.
    func mount(_ x: Double, _ y: Double) -> CGPoint {
        CGPoint(x: center.x + (x * cos(angle) - y * sin(angle)) * length,
                y: center.y + (x * sin(angle) + y * cos(angle)) * length)
    }
}

struct ConvoyVolley {
    let launch: Double
    let duration: Double
    let hostile: Bool
    let missile: Bool
    let intercepted: Bool
    let gun: Double
    let target: Double
    let bend: Double
    let decisive: Bool

    var impact: Double { launch + duration }
}

struct ConvoyWing {
    let launch: Double
    let duration: Double
    let hostile: Bool
    let arc: Double
    let count: Int
    let bank: Double
}

/// Times within a crossing are in seconds. All positions use a 1600 × 1000
/// composition with downwards Y. Traffic uses an independent continuous clock.
struct ConvoyEncounter {
    let start: Double
    let end: Double
    let outcome: ConvoyOutcome
    let carrierY: Double
    let escortY: Double
    let standoff: Double
    let elevation: Double
    let reinforcement: Bool
    let volleys: [ConvoyVolley]
    let wings: [ConvoyWing]

    var decision: Double { end - 6 }

    init(seed: UInt64, index: UInt64) {
        var random = ConvoyRandom(state: seed &+ index &* 0xD1342543DE82EF95)
        let opening = random.value(30, 45)
        let closing = opening + random.value(32, 42)
        start = opening
        end = closing
        let result = ConvoyOutcome.allCases[Int(random.next() % 3)]
        outcome = result
        carrierY = random.value(350, 425)
        escortY = random.value(450, 520)
        standoff = random.value(1110, 1235)
        elevation = random.value(-36, 36)
        reinforcement = random.next() % 2 == 0

        var salvos: [ConvoyVolley] = []
        var launch = opening
        while launch < closing - 9 {
            let hostile = salvos.isEmpty || random.next() % 2 == 0
            let missile = random.next() % 3 == 0
            salvos.append(ConvoyVolley(
                launch: launch, duration: missile ? random.value(1.7, 2.7) : random.value(0.65, 1.15),
                hostile: hostile, missile: missile, intercepted: random.next() % 3 == 0,
                gun: random.value(0.12, 0.39), target: random.value(-0.25, 0.30),
                bend: random.value(-135, 95), decisive: false
            ))
            launch += random.value(1.1, 2.35)
        }
        // The last hit determines which ship sheds plating or whether the
        // escort stops the final missile before the civilians pass.
        salvos.append(ConvoyVolley(
            launch: closing - 8.2, duration: 2.2, hostile: result != .repelled,
            missile: true, intercepted: result == .breakthrough, gun: 0.28,
            target: -0.18, bend: random.value(-100, 100), decisive: true
        ))
        volleys = salvos

        var flights: [ConvoyWing] = []
        var takeoff = opening + random.value(0.1, 1.4)
        while takeoff < closing - 12 {
            let hostile = flights.count % 2 == 1
            flights.append(ConvoyWing(launch: takeoff, duration: random.value(9, 12),
                hostile: hostile, arc: random.value(85, 165) * (hostile ? -1 : 1),
                count: Int(random.next() % 3) + 2, bank: random.value(-85, 85)))
            takeoff += random.value(3.8, 5.3)
        }
        wings = flights
    }

    func cruiser(at t: Double) -> ConvoyShip {
        let approach = convoyEase((t - start + 13) / 18)
        let depart = convoyEase((t - end + 4) / 24)
        let damage = outcome == .repelled ? convoyEase((t - decision) / 4) : 0
        let drift = (t - start) * 2.2
        let x = 1960 + (standoff - 1960) * approach - drift + depart * 1120
        let y = carrierY - (1 - approach) * 105 + sin((t - start) / 11) * 13
            - depart * 170 + damage * 75
        let opacity = convoyEase((t - start + 11) / 9) * (1 - convoyEase((t - end - 9) / 10))
        return ConvoyShip(hull: .cruiser, center: CGPoint(x: x, y: y),
            length: 545 + 48 * approach, angle: -0.075 + 0.04 * approach - 0.14 * damage,
            opacity: opacity, throttle: (0.32 + depart * 0.6) * (1 - damage * 0.83), damage: damage)
    }

    func escort(at t: Double) -> ConvoyShip {
        let approach = convoyEase((t - start + 30) / 36)
        let leave = convoyEase((t - end + 3) / 27)
        let damage = outcome == .escortHit ? convoyEase((t - decision) / 4) : 0
        let fall = outcome == .escortHit ? convoyEase((t - decision) / 29) : 0
        let x = -230 + approach * 665 + (t - start) * 3.0 + leave * (1390 - damage * 1140)
        let y = escortY + (1 - approach) * 100 - sin((t - start) / 9) * 18
            + leave * 52 + fall * 765
        return ConvoyShip(hull: .frigate, center: CGPoint(x: x, y: y), length: 357,
            angle: -0.085 + 0.035 * sin(t / 10) + fall * 0.56,
            opacity: 1 - convoyEase((t - end - 18) / 8),
            throttle: (0.62 + leave * 0.38) * (1 - damage), damage: damage)
    }

    /// The rear guard splits off the main formation and rejoins after a clean escape.
    func flank(at t: Double) -> ConvoyShip {
        let approach = convoyEase((t - start + 14) / 24)
        let leave = convoyEase((t - end + 12) / 31)
        let x = -155 + 465 * approach + leave * 1730 + (t - start) * 4
        let y = 410 - 98 * approach + elevation + leave * 110
        return ConvoyShip(hull: .frigate, center: CGPoint(x: x, y: y),
                          length: 175, angle: -0.07 + 0.14 * leave, opacity: 0.8)
    }

    /// A wing makes a banked pass between moving hulls. Fading the engines near
    /// the two hangars keeps trails from appearing before the fighters launch.
    func flight(_ wing: ConvoyWing, progress: Double) -> CGPoint {
        let a = wing.launch
        let b = a + wing.duration
        let home = wing.hostile ? cruiser(at: a) : escort(at: a)
        let returnShip = wing.hostile ? cruiser(at: b) : escort(at: b)
        let other = wing.hostile ? escort(at: (a + b) / 2) : cruiser(at: (a + b) / 2)
        let direction = wing.hostile ? -1.0 : 1.0
        let start = home.mount(0.23 * direction, 0.035)
        let end = returnShip.mount(-0.05 * direction, 0.055)
        let p = convoyUnit(progress)
        let angle = p * .pi
        let middle = convoyMix(start, end, p)
        let distance = other.center.x - middle.x - direction * other.length * 0.11
        return CGPoint(x: middle.x + distance * sin(angle) + wing.bank * sin(2 * angle),
                       y: middle.y + (other.center.y - middle.y) * sin(angle) +
                          wing.arc * sin(2 * angle) + direction * 92 * sin(angle))
    }

    func trajectory(_ shot: ConvoyVolley,
                    mount: (ConvoyShip, Double, Double) -> CGPoint = { $0.mount($1, $2) },
                    verticalScale: Double = 1) -> ConvoyTrajectory {
        let attacker = shot.hostile ? cruiser(at: shot.launch) : escort(at: shot.launch)
        let victim = shot.hostile ? escort(at: shot.impact) : cruiser(at: shot.impact)
        let from = mount(attacker, shot.hostile ? -shot.gun : shot.gun, -0.033)
        var to = mount(victim, shot.target, shot.decisive ? 0 : -0.015)
        if shot.intercepted {
            to = convoyMix(from, to, 0.66)
            to.y += shot.bend * 0.65 * verticalScale
        }
        return ConvoyTrajectory(start: from, end: to, bend: shot.missile ? shot.bend * verticalScale : 0)
    }
}

struct ConvoyTrajectory {
    let start: CGPoint
    let end: CGPoint
    let bend: Double

    func point(_ progress: Double) -> CGPoint {
        let t = convoyUnit(progress)
        var p = convoyMix(start, end, t)
        p.y += 4 * bend * t * (1 - t)
        return p
    }
}

private struct ConvoyRoute {
    let y: Double
    let rise: Double
    let length: Double
    let interval: Double
    let phase: Double
    let speed: Double
    let opacity: Double

    /// A fixed headway on each lane preserves separation even when the ships
    /// accelerate. At the wrap point both the hull and its plume are offscreen.
    func ark(at distanceTime: Double, boost: Double) -> ConvoyShip {
        let age = (distanceTime + phase).truncatingRemainder(dividingBy: interval)
        let x = -270 + age * speed
        let travel = x / 1600
        let arc = 22 * sin(travel * .pi)
        let angle = atan2(rise - 22 * .pi * cos(travel * .pi), 1600)
        return ConvoyShip(hull: .ark,
            center: CGPoint(x: x, y: y + rise * (travel - 0.5) - arc),
            length: length, angle: angle, opacity: opacity, throttle: 0.52 + 0.43 * boost)
    }
}

struct ConvoySceneModel {
    static let crossingDuration = 118.0
    private let seed: UInt64
    private var previousUptime: Double?
    private var routes: [ConvoyRoute] = []
    private(set) var elapsed = 0.0
    private(set) var crossing: UInt64 = 0
    private(set) var encounter: ConvoyEncounter

    init(seed: UInt64 = UInt64.random(in: .min ... .max)) {
        self.seed = seed
        encounter = ConvoyEncounter(seed: seed, index: 0)
        var random = ConvoyRandom(state: seed ^ 0xC40D65422B90857A)
        let lanes = Int(random.next() % 3) + 4
        let slope = random.value(-95, -30)
        for i in 0..<lanes {
            let layer = Double(i) / Double(lanes - 1)
            let speed = random.value(15, 20) + 12 * layer
            let interval = random.value(2170, 2480) / speed
            let offset = (Double(i) * 0.382 + random.value(-0.05, 0.05) + 0.36)
                .truncatingRemainder(dividingBy: 1)
            routes.append(ConvoyRoute(y: 545 + 228 * layer + random.value(-7, 7),
                rise: slope - 22 * layer, length: 76 + 182 * layer * layer + random.value(-10, 10),
                interval: interval, phase: interval * offset, speed: speed, opacity: 0.62 + 0.38 * layer))
        }
    }

    var time: Double { elapsed.truncatingRemainder(dividingBy: Self.crossingDuration) }
    var battleStart: Double { encounter.start }
    var battleEnd: Double { encounter.end }

    var arks: [ConvoyShip] {
        // Integrate an acceleration pulse over the second half of a battle,
        // keeping both position and speed continuous at the crossing boundary.
        let pulse = convoyUnit((time - encounter.decision + 16) / 32)
        let boost = sin(.pi * pulse)
        let distanceTime = elapsed + Double(crossing) * 12 + 6 * (1 - cos(.pi * pulse))
        return routes.map { $0.ark(at: distanceTime, boost: boost) }
    }

    mutating func advance(to timestamp: Double) {
        guard timestamp.isFinite else { return }
        guard let last = previousUptime else {
            previousUptime = timestamp
            return
        }
        guard timestamp >= last else { return }
        previousUptime = timestamp
        update(elapsed + min(timestamp - last, 0.5))
    }

    mutating func skipToBattle() {
        seek(to: Double(crossing) * Self.crossingDuration + battleStart + 0.2)
    }

    mutating func seek(to seconds: Double) {
        guard seconds.isFinite, seconds >= 0 else { return }
        previousUptime = nil
        update(seconds)
    }

    private mutating func update(_ seconds: Double) {
        // Stay in a range where the clock can still represent individual frames.
        elapsed = seconds.truncatingRemainder(dividingBy: Self.crossingDuration * 1_000_000_000)
        let next = UInt64(elapsed / Self.crossingDuration)
        if next != crossing {
            crossing = next
            encounter = ConvoyEncounter(seed: seed, index: next)
        }
    }
}
