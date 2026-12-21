import Foundation

/// A reserved seat as tickets, booking confirmations and calendar entries write it: a train, then its coach and seats.
///
///     ICE 1234 … Wg. 7, Pl. 41
///     ICE 1234 / Wagen 7, Sitzplätze 41, 42
public struct SeatReservation: Equatable, Sendable {
    /// As written, "ICE 1234".
    public var train: String
    public var seat: Seat

    public init(train: String, seat: Seat) {
        self.train = train
        self.seat = seat
    }

    /// Every one in `text`, each counting for the train named last before it. The first one per train.
    public static func all(in text: String) -> [SeatReservation] {
        guard text.utf8.count < 200_000 else { return [] }
        let products = CalendarJourney.railProducts.sorted { $0.count > $1.count }.joined(separator: "|")
        let trains = matches(#"(?<![\p{L}\d])(\#(products)) ?(\d{1,5})(?!\d)"#, in: text)
        // In "Pl. 41, 1 Fenster" the 1 counts windows. PDF text breaks lines anywhere, so a few characters of whatever separates the two are let through.
        let coach = #"(?:Wg\.?|Wagen|Coach|Carriage|Voiture)[ :.]*(\d{1,3})"#
        let seats = #"(?:Pl\.|Platz|Plätze|Sitzplatz|Sitzplätze|Seats?|Places?)[ :.]*(\d{1,3}(?:(?:, ?| ?/ ?| )\d{1,3}(?!\d|[:.]\d| ?\p{L}))*)"#
        var found: [SeatReservation] = []
        for match in matches(#"(?<!\p{L})\#(coach)[\s,;·|/-]{1,6}\#(seats)"#, in: text, options: .caseInsensitive) {
            guard let train = trains.last(where: { $0.range.location < match.range.location }) else { continue }
            let name = "\(train.groups[0]) \(train.groups[1])"
            guard !found.contains(where: { TrainName.same($0.train, name) }) else { continue }
            let numbers = match.groups[1].split { !$0.isNumber }.joined(separator: ", ")
            found.append(SeatReservation(train: name, seat: Seat(coach: match.groups[0], number: numbers.nilIfEmpty)))
        }
        return found
    }

    private static func matches(_ pattern: String, in text: String, options: NSRegularExpression.Options = [])
        -> [(range: NSRange, groups: [String])] {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else { return [] }
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).map { match in
            (match.range, (1..<match.numberOfRanges).map { Range(match.range(at: $0), in: text).map { String(text[$0]) } ?? "" })
        }
    }
}

extension JourneyPlan {
    /// Puts reserved seats on the trains they're for. How many of the plan's trains got one.
    @discardableResult
    public mutating func take(_ reservations: [SeatReservation]) -> Int {
        var taken = 0
        if let own = reservations.first(where: { TrainName.same($0.train, trainName) }) {
            seat = own.seat
            taken += 1
        }
        var legs = route
        for index in legs.indices {
            guard let own = reservations.first(where: { TrainName.same($0.train, legs[index].name) }) else { continue }
            legs[index].seat = own.seat
            taken += 1
        }
        if legs != route { route = legs }
        return taken
    }
}
