import SwiftUI
import ZugbarCore

/// The one thing that matters right now, large at the top of the sheet: when the train leaves, when it gets in, or
/// how long there is to change.
struct Headline: Equatable {
    struct Note: Equatable {
        var icon: String
        var text: String
        var tone = Tone.quiet
        var help: String?
    }

    var caption: String
    var value: String
    var tone = Tone.plain
    /// Struck through, next to the time that counts.
    var planned: Date?
    var time: String?
    var detail: String?
    var detailTone = Tone.quiet
    var notes: [Note] = []
}

extension TrainMonitor {
    /// The stop the headline is about: where the user gets on or off, else the next one.
    var focusStop: Stop? {
        guard let status else { return nil }
        if situation == .waiting { return boardingStop }
        return journey.destination ?? place.map { status.stops[$0.next] } ?? status.nextStop ?? status.stops.last
    }

    func headline(_ strings: Strings) -> Headline? {
        guard let status, let stop = focusStop else { return nil }
        var headline: Headline
        switch situation {
        case .planning:
            return nil
        case .waiting:
            headline = Headline(caption: strings.departureIn(stop.name), value: "–")
            if stop.cancelled {
                headline = Headline(caption: stop.name, value: strings.cancelled, tone: .bad)
            } else if let departure = stop.departure {
                let left = departure.timeIntervalSince(now)
                headline.value = strings.span(left, roundingUp: false)
                headline.tone = left < 3 * 60 ? .warning : .plain
                let delay = stop.departureDelayMinutes ?? 0
                if delay > 0 { headline.planned = stop.scheduledDeparture }
                headline.time = departure.formatted(.dateTime.hour().minute())
                (headline.detail, headline.detailTone) = punctuality(stop.departureDelayMinutes, strings)
                if stop.isCurrent(at: now) {
                    headline.notes.append(.init(icon: "tram.fill", text: strings.trainAtPlatform, tone: .accent))
                }
            }
        case .onBoard, .pickUp:
            headline = arrival(at: stop, countingDown: situation == .pickUp, strings)
        case .transfer:
            guard let connection = journey.plan?.connection else { return arrival(at: stop, countingDown: false, strings) }
            let line = TransitousClient.lineName(from: connection.name)
            headline = Headline(caption: strings.changeTo(line), value: "–")
            let arrival = bestArrival(at: stop)
            if connection.cancelled {
                (headline.value, headline.tone) = (strings.cancelled, .bad)
            } else if let departure = connection.departure {
                let isThere = arrival.map { $0 <= now } ?? true
                if isThere { headline.caption = strings.leavesIn(line) }
                let left = departure.timeIntervalSince(isThere ? now : arrival ?? now)
                headline.value = left < 0 ? strings.missed : strings.span(left, roundingUp: false)
                headline.tone = left < 0 ? .bad : left < 5 * 60 ? .warning : .plain
                if (connection.delayMinutes ?? 0) > 0 { headline.planned = connection.scheduledDeparture }
                headline.time = departure.formatted(.dateTime.hour().minute())
                (headline.detail, headline.detailTone) = connection.live == false
                    ? (strings.timetable, .quiet) : punctuality(connection.delayMinutes, strings)
                if !isThere, let arrival {
                    headline.notes.append(.init(icon: "arrow.down.right", text: strings.arrives(arrival.formatted(.dateTime.hour().minute()))
                                                + (stop.track.map { " · " + strings.shortTrack($0) } ?? "")))
                }
            }
        }
        if !stop.delayReasons.isEmpty {
            let reasons = stop.delayReasons.joined(separator: ", ")
            headline.notes.append(.init(icon: "exclamationmark.triangle", text: reasons, tone: .warning, help: reasons))
        }
        if let since = outdatedSince {
            headline.notes.append(.init(icon: "wifi.slash", text: strings.offlineSince(since.formatted(date: .omitted, time: .shortened))))
        } else if status.hasLiveData == false, situation != .transfer {
            headline.notes.append(.init(icon: "calendar.badge.clock", text: strings.timetableOnly, help: strings.timetableOnlyHelp))
        }
        return headline
    }

    private func arrival(at stop: Stop, countingDown: Bool, _ strings: Strings) -> Headline {
        if stop.cancelled {
            return Headline(caption: stop.name, value: strings.cancelled, tone: .bad,
                            notes: [.init(icon: "exclamationmark.triangle.fill", text: strings.noStopHere, tone: .bad)])
        }
        let isThere = stop.passed || place.map { $0.isStanding && status?.stops[$0.next].id == stop.id } ?? false
        if isThere {
            var headline = Headline(caption: strings.nowAt, value: stop.name)
            if let departure = stop.departure, !stop.passed { headline.time = strings.departs(departure.formatted(.dateTime.hour().minute())) }
            (headline.detail, headline.detailTone) = punctuality(stop.delayMinutes ?? stop.departureDelayMinutes, strings)
            return headline
        }
        guard let reported = stop.arrival else { return Headline(caption: strings.arrival(stop.name), value: "–") }
        let estimate = estimate(for: stop)
        let due = estimate?.arrival ?? reported
        let left = due.timeIntervalSince(now)
        let clock = due.formatted(.dateTime.hour().minute())
        var headline = Headline(caption: countingDown ? strings.arrivalIn(stop.name) : strings.arrival(stop.name),
                                value: countingDown ? strings.span(left) : clock)
        if let estimate {
            let verdict = estimate.verdict(on: reported)
            headline.tone = verdict == .earlier ? .good : .warning
            headline.time = countingDown ? "≈ " + clock : strings.left(left)
            headline.detail = strings.reported(reported.formatted(.dateTime.hour().minute()))
            headline.notes.append(.init(icon: "location", text: strings.arrivalCheck(estimate, verdict),
                                        tone: verdict == .earlier ? .good : .warning, help: strings.arrivalCheckHelp))
        } else {
            headline.time = countingDown ? clock : strings.left(left)
            (headline.detail, headline.detailTone) = punctuality(stop.delayMinutes, strings)
            if let checked = arrivals[stop.id] {
                headline.notes.append(.init(icon: "location", text: strings.arrivalCheck(checked, .fits), help: strings.arrivalCheckHelp))
            }
        }
        return headline
    }

    private func punctuality(_ delay: Int?, _ strings: Strings) -> (String?, Tone) {
        guard let delay else { return (nil, .quiet) }
        if delay == 0 { return (strings.onTime, .quiet) }
        return (delay > 0 ? "+\(delay)" : "\(delay)", .delay(delay))
    }
}

struct HeadlineView: View {
    let headline: Headline

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            VStack(alignment: .leading, spacing: 0) {
                Text(headline.caption).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                HStack(alignment: .lastTextBaseline, spacing: 10) {
                    Text(headline.value)
                        .font(.system(size: 42, weight: .semibold))
                        .monospacedDigit()
                        .contentTransition(.numericText())
                        .foregroundStyle(headline.tone.color)
                        .lineLimit(1)
                        .minimumScaleFactor(0.45)
                    Spacer(minLength: 4)
                    VStack(alignment: .trailing, spacing: 1) {
                        HStack(spacing: 5) {
                            if let planned = headline.planned {
                                Text(planned, format: .dateTime.hour().minute()).strikethrough().foregroundStyle(.secondary)
                            }
                            if let time = headline.time { Text(time) }
                        }
                        if let detail = headline.detail { Text(detail).foregroundStyle(headline.detailTone.color) }
                    }
                    .font(.callout)
                    .monospacedDigit()
                    .fixedSize()
                }
            }
            ForEach(headline.notes, id: \.text) { note in
                Label(note.text, systemImage: note.icon)
                    .font(.callout)
                    .foregroundStyle(note.tone.color)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .help(note.help ?? "")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}
