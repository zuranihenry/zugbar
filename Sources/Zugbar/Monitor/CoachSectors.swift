import Foundation
import Observation
import ZugbarCore

/// DB's coach sequences: which coaches a train has, what's in them, and which platform sector each stops in.
/// Asked for sparingly, see `CoachSequencePolicy`: once per train while it's shown, and where the user gets on.
@MainActor
@Observable
final class CoachSectors {
    /// A train leaving a stop, as the cards know it.
    struct Spot: Hashable {
        let train: String
        let stop: String
        let departure: Date
    }

    /// A spot as asked about. After a platform change the coaches stop in other sectors, so the new platform is
    /// asked about on its own, without waiting out the old one's half hour.
    private struct Asked: Hashable {
        let spot: Spot
        let platform: String?
    }

    private(set) var sequences: [Spot: CoachSequence] = [:]
    /// The platform the cards had when each sequence was asked for. DB often knows of a platform change before
    /// Transitous does; a sequence only counts as outdated once the cards' own track changed after loading it.
    @ObservationIgnored private var loadedFor: [Spot: String?] = [:]
    @ObservationIgnored private var policy = CoachSequencePolicy<Asked>()
    @ObservationIgnored private var loading = false
    /// DB station numbers by stop name and train category, which don't change.
    @ObservationIgnored private var stations: [String: String] = [:]
    private let client: CoachSequenceClient

    init(client: CoachSequenceClient = CoachSequenceClient()) {
        self.client = client
    }

    /// The coach sequence of `train` leaving `stop` at `departure` from `track`, once it's been loaded.
    /// Nil while DB still has it on another platform.
    func sequence(train: String, at stop: Stop, departure: Date?, track: String?) -> CoachSequence? {
        guard let departure else { return nil }
        let spot = Spot(train: train, stop: stop.name, departure: departure)
        return isCurrent(spot, track: track) ? sequences[spot] : nil
    }

    /// The coaches of `train`, from whichever stop they were last asked about.
    func latest(for train: String) -> CoachSequence? {
        sequences.filter { TrainName.same($0.key.train, train) }.max { $0.key.departure < $1.key.departure }?.value
    }

    private func isCurrent(_ spot: Spot, track: String?) -> Bool {
        guard let sequence = sequences[spot] else { return false }
        return sequence.fits(track: track) || loadedFor[spot].map { $0 == CoachSequence.platform(track) } == true
    }

    /// Asks for the coach sequence of `train` leaving `stop` at its planned `departure` from `track`, when the policy
    /// allows. A train's last stop has no departure, and no coach sequence either.
    func load(train: String, at stop: Stop, departure: Date?, track: String?, now: Date) {
        guard !loading, let departure, let category = TrainStatus(provider: "", trainName: train).trainNumber?.category
        else { return }
        let spot = Spot(train: train, stop: stop.name, departure: departure)
        // A sequence loaded for another platform is asked about again; a track that only just became known isn't a change.
        let moved = sequences[spot] != nil && !isCurrent(spot, track: track)
        let asked = Asked(spot: spot, platform: moved ? CoachSequence.platform(track) : nil)
        guard policy.mayAsk(asked, departure: departure, now: now) else { return }
        loading = true
        // Earlier trains are no use any more.
        for old in sequences.keys where old.departure < now.addingTimeInterval(-60 * 60) {
            sequences[old] = nil
            loadedFor[old] = nil
        }
        Task {
            defer { loading = false }
            do {
                guard let station = try await stationNumber(for: stop, category: category),
                      let query = CoachSequenceClient.Query(trainName: train, station: station, departure: departure),
                      let sequence = try await client.sequence(query)
                else { return }
                sequences[spot] = sequence
                loadedFor[spot] = CoachSequence.platform(track)
            } catch {
                policy.failed(error, now: Date())
            }
        }
    }

    private func stationNumber(for stop: Stop, category: String) async throws -> String? {
        let key = stop.name + "|" + category
        if let known = stations[key] { return known }
        let number = try await client.stationNumber(for: stop, category: category)
        stations[key] = number
        return number
    }
}

/// The coach being entered in one of the cards, one at a time.
@MainActor
@Observable
final class SeatEditor {
    enum Field: Equatable {
        case boarding, destination, connection
    }

    var editing: Field?
    var coach = ""
    var number = ""

    func edit(_ field: Field, seat: Seat?) {
        coach = seat?.coach ?? ""
        number = seat?.number ?? ""
        editing = field
    }
}
