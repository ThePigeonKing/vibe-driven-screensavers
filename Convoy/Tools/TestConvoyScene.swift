import Foundation

@main
enum TestConvoyScene {
    static func main() {
        testScenarios()
        testContinuousEvacuation()
        testFrameRatesAndSeeking()
        testClockRecovery()
        print("Convoy departures, delayed attacks, decisive hits, varied outcomes and clock recovery: OK")
    }

    private static func testScenarios() {
        var outcomes = Set<ConvoyOutcome>()
        var openings = Set<Int>()
        var fleetSizes = Set<Int>()
        var routes = Set<Int>()
        for seed in 0..<128 {
            let model = ConvoySceneModel(seed: UInt64(seed))
            let encounter = model.encounter
            outcomes.insert(encounter.outcome)
            openings.insert(Int(model.battleStart))
            fleetSizes.insert(model.arks.count)
            routes.insert(Int(model.arks[0].center.x))
            precondition(model.arks.contains { (0...1600).contains($0.center.x) })
            precondition(encounter.cruiser(at: 0).opacity == 0)
            checkBattle(encounter)
        }
        precondition(outcomes == Set(ConvoyOutcome.allCases))
        precondition(openings.count >= 8 && fleetSizes.count > 1 && routes.count > 32,
                     "Launches should vary in timing, civilian fleet size and initial positions")
    }

    private static func checkBattle(_ encounter: ConvoyEncounter) {
        precondition((30...45).contains(encounter.start))
        precondition(encounter.end < ConvoySceneModel.crossingDuration)
        precondition((2...32).contains(encounter.volleys.count))
        precondition((2...10).contains(encounter.wings.count))
        precondition(encounter.volleys.first?.launch == encounter.start)
        for shot in encounter.volleys {
            precondition(shot.launch >= encounter.start && shot.duration > 0 && shot.impact <= encounter.end)
            let path = encounter.trajectory(shot)
            let source = shot.hostile ? encounter.cruiser(at: shot.launch) : encounter.escort(at: shot.launch)
            let target = shot.hostile ? encounter.escort(at: shot.impact) : encounter.cruiser(at: shot.impact)
            precondition(distance(path.point(0), source.center) < source.length / 2)
            precondition(distance(path.point(0), path.point(1)) > 50)
            if !shot.intercepted {
                precondition(distance(path.point(1), target.center) < target.length / 2,
                             "Volley misses the moving target at impact")
            }
        }
        for wing in encounter.wings {
            precondition(wing.launch >= encounter.start && wing.duration > 0)
            precondition(wing.launch + wing.duration <= encounter.end && (2...4).contains(wing.count))
            let carrier = wing.hostile ? encounter.cruiser(at:) : encounter.escort(at:)
            for progress in [0.0, 1.0] {
                let ship = carrier(wing.launch + wing.duration * progress)
                precondition(distance(encounter.flight(wing, progress: progress), ship.center) < ship.length / 2,
                             "Squadron loses contact with the moving carrier")
            }
            precondition(distance(encounter.flight(wing, progress: 0),
                                  encounter.flight(wing, progress: 0.5)) > 100)
        }

        guard let last = encounter.volleys.last, last.decisive, last.missile else {
            preconditionFailure("Missing decisive missile")
        }
        precondition(encounter.volleys.dropLast().allSatisfy { !$0.decisive && $0.impact < last.impact })
        precondition(abs(last.impact - encounter.decision) < 0.000001)
        precondition(encounter.escort(at: last.impact - 0.01).damage == 0)
        precondition(encounter.cruiser(at: last.impact - 0.01).damage == 0)
        let escort = encounter.escort(at: encounter.end)
        let cruiser = encounter.cruiser(at: encounter.end)
        switch encounter.outcome {
        case .repelled:
            precondition(!last.hostile && !last.intercepted && cruiser.damage > 0 && escort.damage == 0)
        case .escortHit:
            precondition(last.hostile && !last.intercepted && cruiser.damage == 0 && escort.damage > 0)
        case .breakthrough:
            precondition(last.hostile && last.intercepted && cruiser.damage == 0 && escort.damage == 0)
        }
    }

    private static func testContinuousEvacuation() {
        var model = ConvoySceneModel(seed: 2026)
        var previous = model.arks
        var departures = 0
        var battles = 0
        model.advance(to: 0)
        for frame in 1...(30 * 60 * 30) {
            let previousCrossing = model.crossing
            let previousStart = model.battleStart
            let previousTime = model.time
            model.advance(to: Double(frame) / 30)
            let encounter = model.encounter
            if previousCrossing != model.crossing {
                precondition(model.battleStart != previousStart)
                checkBattle(encounter)
            }
            if previousTime < model.battleStart && model.time >= model.battleStart { battles += 1 }
            let arks = model.arks
            precondition((4...6).contains(arks.count) && arks.count == previous.count)
            for (old, ship) in zip(previous, arks) {
                checkShip(ship)
                if ship.center.x < old.center.x {
                    precondition(old.center.x - old.length / 2 > 1600 && ship.center.x + ship.length / 2 < 0,
                                 "A civilian ship wrapped while visible")
                    departures += 1
                } else {
                    precondition(ship.center.x > old.center.x && distance(ship.center, old.center) < 2,
                                 "A civilian ship froze or jumped during evacuation")
                }
            }
            previous = arks
            checkShip(encounter.escort(at: model.time))
            checkShip(encounter.cruiser(at: model.time))
            if encounter.reinforcement { checkShip(encounter.flank(at: model.time)) }
        }
        precondition(battles >= 12 && departures > 30)
        print("30-minute sample: \(battles) battles, \(departures) civilian departures, continuous crossings")
    }

    private static func testFrameRatesAndSeeking() {
        var slow = ConvoySceneModel(seed: .max)
        var fast = slow
        var replay = slow
        for frame in 0...(60 * 360) {
            let seconds = Double(frame) / 60
            fast.advance(to: 500 + seconds)
            if frame.isMultiple(of: 2) { slow.advance(to: 500 + seconds) }
            if frame.isMultiple(of: 30) {
                replay.seek(to: seconds)
                for actual in [slow, fast] {
                    precondition(actual.crossing == replay.crossing && abs(actual.time - replay.time) < 0.000001)
                    precondition(actual.battleStart == replay.battleStart && actual.battleEnd == replay.battleEnd)
                    precondition(actual.encounter.outcome == replay.encounter.outcome)
                    precondition(actual.encounter.volleys.map(\.launch) == replay.encounter.volleys.map(\.launch))
                    for (a, b) in zip(actual.arks, replay.arks) {
                        precondition(distance(a.center, b.center) < 0.00001)
                    }
                }
            }
        }
        let crossing = replay.crossing
        replay.skipToBattle()
        precondition(replay.crossing == crossing && (replay.battleStart..<replay.battleEnd).contains(replay.time))
    }

    private static func testClockRecovery() {
        var model = ConvoySceneModel(seed: 42)
        model.advance(to: 100)
        model.advance(to: 100.25)
        precondition(model.elapsed == 0.25)
        model.advance(to: 50_000)
        let afterWake = model.elapsed
        precondition((0.25...0.75).contains(afterWake))
        for timestamp in [99, Double.nan, .infinity] { model.advance(to: timestamp) }
        for time in [-1, Double.nan, .infinity] { model.seek(to: time) }
        precondition(model.elapsed == afterWake)
        model.advance(to: 50_000.25)
        precondition(model.elapsed == afterWake + 0.25)
        model.seek(to: Double.greatestFiniteMagnitude)
        precondition((0..<ConvoySceneModel.crossingDuration).contains(model.time))
        model.arks.forEach(checkShip)
    }

    private static func checkShip(_ ship: ConvoyShip) {
        precondition(ship.center.x.isFinite && ship.center.y.isFinite && ship.angle.isFinite)
        precondition(ship.length > 0 && (0...1).contains(ship.opacity))
        precondition((0...1).contains(ship.throttle) && (0...1).contains(ship.damage))
    }

    private static func distance(_ a: CGPoint, _ b: CGPoint) -> Double {
        hypot(a.x - b.x, a.y - b.y)
    }
}
