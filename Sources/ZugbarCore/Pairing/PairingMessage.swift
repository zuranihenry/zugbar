import Foundation

/// What Mac and phone tell each other, as JSON with the kind under "t". A kind the other side doesn't know yet is
/// skipped, so either app can be updated first.
public enum PairingMessage: Sendable, Equatable {
    /// First from both sides; `name` is what the device is called.
    case hello(name: String)
    /// What the sender could use right now. Nothing else is sent unasked: the phone's GPS and radio cost power.
    case want(position: Bool, train: Bool)
    case position(SharedFix)
    /// The train whose Wi-Fi the sender is on, `nil` once it isn't on one any more.
    case train(TrainStatus?)
    /// Keeps the connection open, and shows that it is.
    case ping
    /// The sender forgot the pairing.
    case unpair
    case unknown(String)

    private struct Envelope: Codable {
        var t: String
        var name: String?
        var position: Bool?
        var train: Bool?
        var fix: SharedFix?
        var status: SharedTrain?
    }

    func encoded() throws -> Data {
        var envelope = Envelope(t: "")
        switch self {
        case .hello(let name): (envelope.t, envelope.name) = ("hello", name)
        case .want(let position, let train): (envelope.t, envelope.position, envelope.train) = ("want", position, train)
        case .position(let fix): (envelope.t, envelope.fix) = ("position", fix)
        case .train(let status): (envelope.t, envelope.status) = ("train", status.map(SharedTrain.init))
        case .ping: envelope.t = "ping"
        case .unpair: envelope.t = "unpair"
        case .unknown(let kind): envelope.t = kind
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return try encoder.encode(envelope)
    }

    init(decoding data: Data) throws {
        guard let envelope = try? JSONDecoder().decode(Envelope.self, from: data) else { throw PairingError.malformed }
        switch envelope.t {
        case "hello": self = .hello(name: String((envelope.name ?? "").prefix(60)))
        case "want": self = .want(position: envelope.position ?? false, train: envelope.train ?? false)
        case "position":
            guard let fix = envelope.fix, fix.coordinate != nil else { throw PairingError.malformed }
            self = .position(fix)
        case "train": self = .train(envelope.status?.status)
        case "ping": self = .ping
        case "unpair": self = .unpair
        default: self = .unknown(envelope.t)
        }
    }
}

/// Where the phone is.
public struct SharedFix: Sendable, Equatable, Codable {
    public var lat: Double
    public var lon: Double
    /// km/h
    public var speed: Int
    /// Course over ground, only while moving.
    public var heading: Double?
    /// Seconds since the GPS had it when it was sent: the two clocks may differ.
    public var age: Double

    public init(lat: Double, lon: Double, speed: Int, heading: Double? = nil, age: Double) {
        self.lat = lat
        self.lon = lon
        self.speed = speed
        self.heading = heading
        self.age = age
    }

    var coordinate: Coordinate? { Coordinate(lat, lon) }

    /// As if a train's router had sent it.
    public var fix: Icomera.Fix? {
        coordinate.map { Icomera.Fix(coordinate: $0, speed: min(max(speed, 0), 540), heading: heading, age: max(age, 0)) }
    }
}

/// A `TrainStatus` without what the other side has or finds itself: the track, links and the Wi-Fi of this device.
private struct SharedTrain: Codable {
    struct Place: Codable { var lat: Double, lon: Double }

    struct SharedStop: Codable {
        var id: String
        var name: String
        /// Scheduled and expected arrival and departure, in seconds since 1970.
        var sa: Double?, ea: Double?, sd: Double?, ed: Double?
        var track: String?
        var scheduledTrack: String?
        var passed: Bool?
        var cancelled: Bool?
        var reasons: [String]?
        var at: Place?
    }

    var provider: String
    var name: String?
    var destination: String?
    var speed: Int?
    var stops: [SharedStop]
    var next: String?
    var progress: Double?
    var live: Bool?
    var vehicle: String?
    var family: String?
    var at: Place?

    init(_ status: TrainStatus) {
        provider = status.provider
        name = status.trainName
        destination = status.destination
        speed = status.speed
        next = status.nextStopID
        progress = status.progress
        live = status.hasLiveData
        vehicle = status.vehicle
        family = status.family?.rawValue
        at = status.position.map { Place(lat: $0.latitude, lon: $0.longitude) }
        stops = status.stops.map { stop in
            SharedStop(
                id: stop.id, name: stop.name, sa: stop.scheduledArrival?.timeIntervalSince1970, ea: stop.expectedArrival?.timeIntervalSince1970,
                sd: stop.scheduledDeparture?.timeIntervalSince1970, ed: stop.expectedDeparture?.timeIntervalSince1970,
                track: stop.track, scheduledTrack: stop.scheduledTrack, passed: stop.passed ? true : nil, cancelled: stop.cancelled ? true : nil,
                reasons: stop.delayReasons.isEmpty ? nil : stop.delayReasons, at: stop.coordinate.map { Place(lat: $0.latitude, lon: $0.longitude) }
            )
        }
    }

    var status: TrainStatus {
        var status = TrainStatus(
            provider: provider, trainName: name, destination: destination, speed: speed,
            stops: stops.map { stop in
                Stop(
                    id: stop.id, name: stop.name, scheduledArrival: stop.sa.map(Date.init(timeIntervalSince1970:)),
                    expectedArrival: stop.ea.map(Date.init(timeIntervalSince1970:)),
                    scheduledDeparture: stop.sd.map(Date.init(timeIntervalSince1970:)),
                    expectedDeparture: stop.ed.map(Date.init(timeIntervalSince1970:)),
                    track: stop.track, scheduledTrack: stop.scheduledTrack, passed: stop.passed ?? false, delayReasons: stop.reasons ?? [],
                    coordinate: stop.at.flatMap { Coordinate($0.lat, $0.lon) }, cancelled: stop.cancelled ?? false
                )
            },
            nextStopID: next, progress: progress, vehicle: vehicle, family: family.flatMap(TrainFamily.init(rawValue:)),
            position: at.flatMap { Coordinate($0.lat, $0.lon) }
        )
        status.hasLiveData = live
        return status
    }
}
