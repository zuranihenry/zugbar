import Foundation

/// What a kind of train can do, for the shortest time it needs. Rounded from data sheets, with passengers on board.
struct Traction: Sendable, Equatable {
    let maxSpeed: Int // km/h
    /// m/s² from a standstill.
    let acceleration: Double
    /// W/kg: what limits the acceleration at speed.
    let power: Double
    /// m/s² in everyday service, not an emergency.
    let braking: Double
    /// Meters: a train speeds up only once its end has left the slower stretch.
    let length: Double

    /// m/s² left at `speed` m/s after rolling and air resistance.
    func acceleration(at speed: Double) -> Double {
        min(acceleration, power / max(speed, 1)) - 0.015 - 1.7e-5 * speed * speed
    }

    static func of(_ trainName: String?, family: TrainFamily? = nil) -> Traction {
        switch family {
        case .ice1: return Traction(maxSpeed: 280, acceleration: 0.4, power: 11.5, braking: 0.5, length: 360)
        case .ice3: return Traction(maxSpeed: 300, acceleration: 0.55, power: 17, braking: 0.55, length: 200)
        case .velaro: return Traction(maxSpeed: 300, acceleration: 0.55, power: 16.5, braking: 0.55, length: 200)
        case .ice4: return Traction(maxSpeed: 265, acceleration: 0.5, power: 13.5, braking: 0.55, length: 346)
        case .iceT: return Traction(maxSpeed: 230, acceleration: 0.45, power: 10, braking: 0.5, length: 185)
        case .railjet: return Traction(maxSpeed: 230, acceleration: 0.4, power: 12.5, braking: 0.5, length: 205)
        case .tgv: return Traction(maxSpeed: 320, acceleration: 0.45, power: 19, braking: 0.5, length: 200)
        case nil: break
        }
        switch TrainKind.of(trainName) {
        case .highSpeed: return Traction(maxSpeed: 265, acceleration: 0.5, power: 13.5, braking: 0.55, length: 300)
        case .intercity: return Traction(maxSpeed: 200, acceleration: 0.4, power: 12, braking: 0.5, length: 250)
        case .suburban: return Traction(maxSpeed: 140, acceleration: 0.8, power: 15, braking: 0.7, length: 140)
        default: return Traction(maxSpeed: 160, acceleration: 0.6, power: 13, braking: 0.65, length: 130)
        }
    }
}

/// The shortest time from a point of a line to the next stop: full acceleration, the line's limits, braking to a stop.
struct RunningTime: Sendable {
    /// Seconds from the start to each sample.
    private let times: [Double]
    /// m/s at each sample.
    private let speeds: [Double]
    private let step: Double

    /// `limits` are km/h at evenly spaced samples, `startSpeed` is the train's speed now in km/h.
    init?(length: Double, limits: [Int], traction: Traction, startSpeed: Double = 0) {
        guard length > 0, limits.count >= 2 else { return nil }
        let step = length / Double(limits.count - 1)
        let reach = Int(traction.length / step)
        var speeds = limits.indices.map { index -> Double in
            let limit = limits[max(0, index - reach)...index].min()!
            return Double(min(max(limit, 20), traction.maxSpeed)) / 3.6
        }
        // A train faster than the limit data says shows that the data is wrong here; it just brakes for the next stop.
        speeds[0] = startSpeed / 3.6
        for i in 1..<speeds.count {
            let before = speeds[i - 1]
            speeds[i] = min(speeds[i], (before * before + 2 * max(traction.acceleration(at: before), 0.02) * step).squareRoot())
        }
        speeds[speeds.count - 1] = 0
        for i in speeds.indices.dropLast().reversed() {
            speeds[i] = min(speeds[i], (speeds[i + 1] * speeds[i + 1] + 2 * traction.braking * step).squareRoot())
        }
        var times = [0.0]
        times.reserveCapacity(speeds.count)
        for i in 1..<speeds.count { times.append(times[i - 1] + step / max((speeds[i - 1] + speeds[i]) / 2, 0.5)) }
        self.times = times
        self.speeds = speeds
        self.step = step
    }

    var total: Double { times[times.count - 1] }

    /// Seconds from the start to `distance` meters.
    func time(at distance: Double) -> Double { value(of: times, at: distance) }

    /// km/h at `distance` meters.
    func speed(at distance: Double) -> Double { value(of: speeds, at: distance) * 3.6 }

    private func value(of samples: [Double], at distance: Double) -> Double {
        let position = min(max(distance / step, 0), Double(samples.count - 1))
        let index = min(Int(position), samples.count - 2)
        return samples[index] + (samples[index + 1] - samples[index]) * (position - Double(index))
    }
}

/// The limits along a route, looked up once: every 100 meters or a little less, km/h.
struct LineLimits: Sendable {
    let limits: [Int]
    let length: Double

    static let step = 100.0

    /// Gaps in the data take the last known limit. `nil` when most of the line is unknown.
    init?(along route: Route, bundle: TrackBundle) {
        guard route.length > 0 else { return nil }
        let count = Int(route.length / Self.step) + 2
        var limits = (0..<count).map { index in
            route.coordinate(at: route.length * Double(index) / Double(count - 1)).flatMap(bundle.limit) ?? 0
        }
        guard limits.count(where: { $0 > 0 }) * 2 >= count, var last = limits.first(where: { $0 > 0 }) else { return nil }
        for index in limits.indices {
            if limits[index] > 0 { last = limits[index] } else { limits[index] = last }
        }
        self.limits = limits
        length = route.length
    }

    /// Between two distances along the route, evenly spaced.
    func section(from start: Double, to end: Double) -> [Int] {
        let step = length / Double(limits.count - 1)
        let count = max(3, Int((end - start) / Self.step) + 1)
        return (0..<count).map { index in
            let position = (start + (end - start) * Double(index) / Double(count - 1)) / step
            return limits[min(max(Int(position), 0), limits.count - 1)]
        }
    }
}
