import AppKit
import PDFKit
import ZugbarCore

/// What the panel, the window and the menu bar show, put together from what the monitor knows.
extension TrainMonitor {
    /// When the train really gets to the user's stop: the estimate where the reported time doesn't fit.
    func bestArrival(at stop: Stop) -> Date? {
        guard !stop.cancelled, let reported = stop.arrival else { return nil }
        guard let estimate = estimate(for: stop) else { return reported }
        return estimate.arrival
    }

    /// The estimate for a stop, only where the reported time doesn't fit the train's position.
    func estimate(for stop: Stop) -> ArrivalEstimate? {
        guard !stop.passed, !stop.cancelled, let reported = stop.arrival, let estimate = arrivals[stop.id],
              estimate.verdict(on: reported) != .fits
        else { return nil }
        return estimate
    }

    /// Stops the train hasn't got to yet, although the reported times say so.
    private var lateStops: Set<String> { Set(arrivals.keys) }

    /// Which stops the train is between, or stands at. Not from the marker's position, which changes every frame.
    var place: TrainPlace? { status?.place(at: now, position: predictedPosition(at: now), late: lateStops) }

    /// What's on the line beside the train: how far it still is, or what it's passing if no map says so.
    func wayLeft(_ place: TrainPlace, _ strings: Strings, hasMap: Bool) -> String? {
        if !hasMap, let landmark, UserDefaults.standard.object(forKey: "showLandmarks") as? Bool ?? true { return strings.landmark(landmark) }
        return status?.kilometers(from: place, to: place.next).flatMap { $0 >= 1 ? strings.kilometersLeft(Int($0.rounded())) : nil }
    }

    var situation: Situation {
        if let staged = stagedSituation, status != nil { return staged }
        return Situation.of(status, plan: journey.plan, onBoard: tracking == .onBoard || tracking == .demo || isAboardOnline,
                            chosen: chosenSituation, arrival: journey.destination.flatMap(bestArrival), now: now)
    }

    /// Where the user gets on, while waiting there.
    var boardingStop: Stop? {
        guard let status else { return nil }
        if stagedSituation == .waiting { return journey.boarding ?? status.nextStop }
        return status.waitingStop(journey.plan?.boardingStopID, at: now)
    }

    /// Live, or estimated where that's switched on.
    var shownSpeed: (value: Int, estimated: SpeedEstimator.Source?)? {
        if let displaySpeed { return (displaySpeed, nil) }
        guard UserDefaults.standard.object(forKey: "estimatedSpeed") as? Bool ?? true, let status,
              let estimate = estimates.speed(status, at: now)
        else { return nil }
        return (estimate.speed, estimate.source)
    }

    /// Data that stopped coming, e.g. while the train Wi-Fi is down: the times shown may be old.
    var outdatedSince: Date? {
        guard status != nil, let lastUpdate, now.timeIntervalSince(lastUpdate) > 90 else { return nil }
        return lastUpdate
    }

    // MARK: - Planned journeys

    /// Whether another train can be followed right now: on board, the train's own portal leads.
    var canFollowOthers: Bool { tracking != .onBoard }

    /// Reads a ticket or booking for reserved seats: a PDF, or text.
    @discardableResult
    func importTicket(_ url: URL) -> Bool {
        let text = url.pathExtension.lowercased() == "pdf" ? PDFDocument(url: url)?.string : try? String(contentsOf: url, encoding: .utf8)
        guard let text else { return false }
        pasteShared(text)
        return true
    }

    // MARK: - The coaches

    /// The coaches of the train shown: where the user gets on while waiting there, else as last known anywhere.
    var coaches: CoachSequence? {
        guard let status else { return nil }
        if demoMode || madeUpCoaches { return DemoCoaches.sequence }
        if let stop = boardingStop ?? journey.boarding, let here = journey.coachSequence(at: stop) { return here }
        return status.trainName.flatMap { journey.coaches.latest(for: $0) }
    }

    /// Whether `coaches` are as they stand at the stop to get on, so the sectors mean something.
    var coachesAreAtBoarding: Bool {
        if demoMode || madeUpCoaches { return situation == .waiting }
        return boardingStop.flatMap { journey.coachSequence(at: $0) } != nil
    }
}

/// The demo train's coaches: an ICE 4 of twelve.
enum DemoCoaches {
    static let sequence: CoachSequence = {
        let features: [Int: Set<CoachSequence.Feature>] = [1: [.bikes], 3: [.family, .infants], 5: [.comfort], 7: [.quiet], 9: [.wheelchair], 10: [.restaurant], 12: [.quiet]]
        let sectors = ["A", "B", "C", "D", "E", "F", "G"]
        let coaches = (1...12).map { index -> CoachSequence.Coach in
            let start = 20 + Double(index - 1) * 29
            var coach = CoachSequence.Coach(number: "\(index > 12 ? index + 1 : index)", sector: sectors[min(Int((start + 14) / 56), 6)])
            coach.firstClass = index >= 10
            coach.secondClass = index < 10
            coach.features = features[index] ?? []
            (coach.start, coach.end) = (start, start + 28)
            coach.destination = "München Hbf"
            return coach
        }
        return CoachSequence(track: "14", coaches: coaches, sectors: sectors.enumerated().map {
            CoachSequence.Sector(name: $1, start: Double($0) * 56, end: Double($0 + 1) * 56)
        })
    }()
}
