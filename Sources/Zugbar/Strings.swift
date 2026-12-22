import SwiftUI
import ZugbarCore

enum AppLanguage: String, CaseIterable, Identifiable {
    case system, english, german

    var id: String { rawValue }

    var isGerman: Bool {
        switch self {
        case .system: Locale.preferredLanguages.first?.hasPrefix("de") ?? false
        case .english: false
        case .german: true
        }
    }

    /// Keeps the user's region (24h clock etc.) and only swaps the language.
    var locale: Locale {
        switch self {
        case .system: .current
        case .english: Self.locale(.english)
        case .german: Self.locale(.german)
        }
    }

    private static func locale(_ language: Locale.LanguageCode) -> Locale {
        var components = Locale.Components(languageCode: language, languageRegion: Locale.current.region)
        components.hourCycle = Locale.current.hourCycle
        return Locale(components: components)
    }
}

/// Two languages don't justify a string catalog, and catalogs need Xcode to compile.
struct Strings {
    let de: Bool

    init(_ language: AppLanguage) {
        de = language.isGerman
    }

    private func t(_ en: String, _ de: String) -> String { self.de ? de : en }

    // Panel
    func to(_ destination: String) -> String { t("to \(destination)", "nach \(destination)") }
    var noGPS: String { t("No GPS fix", "Kein GPS-Signal") }
    var speedOnlyOnBoard: String { t("Live speed is only available on board", "Live-Geschwindigkeit nur im Zug-WLAN") }
    func top(_ speed: Int) -> String { t("Top \(speed) km/h", "Max. \(speed) km/h") }
    var estimated: String { t("estimated", "geschätzt") }
    func estimateLabel(_ source: SpeedEstimator.Source) -> String {
        switch source {
        case .basic: estimated
        case .learned: t("estimated · from your trips", "geschätzt · aus deinen Fahrten")
        case .trackProfile: estimatedFromProfile
        }
    }
    func estimateHelp(_ source: SpeedEstimator.Source) -> String {
        switch source {
        case .basic: estimatedHelp
        case .learned: learnSpeedsHint
        case .trackProfile: trackProfilesHint
        }
    }
    var learnSpeeds: String { t("Learn from trips", "Aus Fahrten lernen") }
    var learnHint: String { t("Speed and Wi-Fi along the way. Stays on this Mac.", "Tempo und WLAN unterwegs. Bleibt auf diesem Mac.") }
    var learnSpeedsHint: String {
        t("On board, Zugbar notes how fast the train really is on each stretch and uses that for estimates. Stays on this Mac.",
          "Im Zug-WLAN merkt sich Zugbar, wie schnell der Zug auf jedem Streckenstück wirklich fährt, und nutzt das für Schätzungen. Bleibt auf diesem Mac.")
    }
    func learnedSpeeds(_ count: Int) -> String {
        count == 1
            ? t("Learned speeds (1 stretch)", "Gelernte Geschwindigkeiten (1 Streckenstück)")
            : t("Learned speeds (\(count) stretches)", "Gelernte Geschwindigkeiten (\(count) Streckenstücke)")
    }
    func learnedWiFi(_ count: Int) -> String {
        count == 1
            ? t("Learned Wi-Fi (1 stretch)", "Gelerntes WLAN (1 Streckenstück)")
            : t("Learned Wi-Fi (\(count) stretches)", "Gelerntes WLAN (\(count) Streckenstücke)")
    }
    var estimatedFromProfile: String { t("estimated · track profile", "geschätzt · Streckenprofil") }
    var trackProfiles: String { t("Track profile (experimental)", "Streckenprofil (experimentell)") }
    var trackProfilesHint: String { t("Speed limits from OpenStreetMap", "Tempolimits aus OpenStreetMap") }
    func profileStateName(_ state: SpeedEstimator.ProfileState) -> String {
        switch state {
        case .off: t("not used", "nicht aktiv")
        case .loading: t("loading…", "lädt…")
        case .ready: t("ready", "bereit")
        case .unavailable: t("no data for this section", "keine Daten für diesen Abschnitt")
        case .serverDown: t("OpenStreetMap unreachable, retrying", "OpenStreetMap nicht erreichbar, neuer Versuch läuft")
        }
    }
    var estimatedSpeedSetting: String { t("Estimate speed", "Tempo schätzen") }
    var estimatedHelp: String { t("For trains followed online, from the timetable", "Bei online verfolgten Zügen, aus dem Fahrplan") }
    var topHelp: String { t("Highest speed this trip", "Höchstgeschwindigkeit dieser Fahrt") }
    var nowAt: String { t("Now at", "Aktuell in") }
    var nextStop: String { t("Next stop", "Nächster Halt") }
    var now: String { t("now", "jetzt") }
    func departs(_ time: String) -> String { t("departs \(time)", "ab \(time)") }
    func track(_ track: String) -> String { t("Track \(track)", "Gleis \(track)") }
    /// "Track 7", or "Track 7 instead of 5" when it differs from the timetable.
    func track(of stop: Stop) -> String? {
        guard let track = stop.track else { return nil }
        guard stop.trackChanged, let scheduled = stop.scheduledTrack else { return self.track(track) }
        return t("Track \(track) instead of \(scheduled)", "Gleis \(track) statt \(scheduled)")
    }
    func quality(_ quality: Internet.Quality) -> String {
        switch quality {
        case .good: t("good", "gut")
        case .weak: t("weak", "schwach")
        case .none: t("offline", "kein Netz")
        }
    }
    /// "Wi-Fi slow" or "Wi-Fi patchy" rather than just "weak" when Zugbar measured it.
    func wifi(_ quality: Internet.Quality, measured: LinkProbe.Reading? = nil) -> String {
        switch quality {
        case .good: t("Wi-Fi good", "WLAN gut")
        case .weak where measured?.isSlow == true: t("Wi-Fi slow", "WLAN langsam")
        case .weak where measured != nil: t("Wi-Fi patchy", "WLAN wackelig")
        case .weak: t("Wi-Fi weak", "WLAN schwach")
        case .none: t("No internet", "Kein Internet")
        }
    }
    /// Nothing while it's fine and stays so: only what's wrong, and what changes soon.
    func wifiNews(_ internet: Internet, measured: LinkProbe.Reading? = nil, now: Date) -> String? {
        var change: (to: Internet.Quality, minutes: Int)?
        if let next = internet.next, next != internet.current, let date = internet.nextChange, date > now {
            change = (next, max(1, Int((date.timeIntervalSince(now) / 60).rounded())))
        }
        guard internet.current == .good else {
            let current = wifi(internet.current, measured: measured)
            return change.map { t("\(current) · \(quality($0.to)) in \($0.minutes) min", "\(current) · in \($0.minutes) Min. \(quality($0.to))") } ?? current
        }
        return change.flatMap { change in
            guard change.minutes <= 10 else { return nil }
            return change.to == .none ? t("No Wi-Fi in \(change.minutes) min", "In \(change.minutes) Min. kein WLAN")
                : t("Wi-Fi weak in \(change.minutes) min", "In \(change.minutes) Min. WLAN schwach")
        }
    }
    /// e.g. "Measured: answers in 1.2 s, 2 of 8 requests unanswered in the last 2 min"
    func wifiMeasured(_ reading: LinkProbe.Reading) -> String {
        let window = Int(LinkProbe.window / 60)
        var parts: [String] = []
        if let latency = reading.latency {
            let time = latency < 1 ? "\(Int((latency * 1000).rounded())) ms"
                : (latency.formatted(.number.precision(.fractionLength(1)).locale(Locale(identifier: de ? "de_DE" : "en_US")))) + " s"
            parts.append(t("answers in \(time)", "Antwort nach \(time)"))
        }
        if reading.lost > 0 {
            parts.append(t("\(reading.lost) of \(reading.sent) requests unanswered", "\(reading.lost) von \(reading.sent) Anfragen ohne Antwort"))
        }
        return t("Measured: ", "Gemessen: ") + parts.joined(separator: ", ") + t(" in the last \(window) min", " in den letzten \(window) Min.")
    }
    var wifiForecastHelp: String {
        t("Forecast from your earlier trips on this line", "Vorhersage aus deinen früheren Fahrten auf dieser Strecke")
    }
    func wifiGap(in seconds: TimeInterval, lasting duration: TimeInterval) -> (String, String) {
        let minutes = max(1, Int((seconds / 60).rounded())), length = max(1, Int((duration / 60).rounded()))
        return (t("Wi-Fi offline in \(minutes) min", "In \(minutes) Min. kein WLAN"),
                t("About \(length) min, going by earlier trips", "Etwa \(length) Min., nach früheren Fahrten"))
    }
    var wifiAlerts: String { t("Wi-Fi gaps", "WLAN-Lücken") }
    var wifiAlertsHint: String { t("Needs “Learn from trips”", "Braucht „Aus Fahrten lernen“") }
    func title(of link: TrainLink.Kind) -> String {
        switch link {
        case .portal(let name): name
        case .bahnExpert: "bahn.expert"
        case .zugfinder: "Zugfinder"
        }
    }

    // Situations
    func name(of situation: Situation) -> String {
        switch situation {
        case .planning: t("Plan", "Planen")
        case .waiting: t("Wait", "Warten")
        case .onBoard: t("On board", "An Bord")
        case .transfer: t("Change", "Umsteigen")
        case .pickUp: t("Pick up", "Abholen")
        }
    }
    func name(of module: PanelModule) -> String {
        switch module {
        case .speed: t("Speed", "Tempo")
        case .topSpeed: t("Top speed", "Höchsttempo")
        case .track: t("Track", "Gleis")
        case .coach: t("Coach", "Wagen")
        case .sector: t("Sector", "Abschnitt")
        case .wifi: t("Wi-Fi", "WLAN")
        case .stopsLeft: t("Stops left", "Halte bis Ziel")
        case .coaches: t("Coaches", "Wagenreihung")
        case .approach: t("Distance", "Entfernung")
        case .stops: t("Stops", "Halte")
        case .connection: t("Connection", "Anschluss")
        case .charts: t("Chart", "Verlauf")
        case .vehicle: t("Train type", "Zugtyp")
        case .data: t("Data limit", "Datenlimit")
        case .saved: t("Saved", "Gemerkt")
        case .recent: t("Recent", "Zuletzt")
        case .live: t("Live", "Live")
        }
    }
    func name(of part: MenuPart) -> String {
        switch part {
        case .speed: t("Speed", "Tempo")
        case .train: t("Train", "Zug")
        case .station: t("Station", "Halt")
        case .time: t("Time", "Uhrzeit")
        case .countdown: t("Countdown", "Countdown")
        case .delay: t("Delay", "Verspätung")
        case .track: t("Track", "Gleis")
        }
    }
    var customize: String { t("Customize", "Anpassen") }
    var appearance: String { t("View", "Ansicht") }
    var options: String { t("Options", "Optionen") }
    var modules: String { t("Modules", "Module") }
    var done: String { t("Done", "Fertig") }

    // Headline
    func departureIn(_ stop: String) -> String { t("Leaves \(stop) in", "Abfahrt \(stop) in") }
    func arrivalIn(_ stop: String) -> String { t("Arrives \(stop) in", "Ankunft \(stop) in") }
    func arrival(_ stop: String) -> String { t("Arrives \(stop)", "Ankunft \(stop)") }
    func changeTo(_ train: String) -> String { t("Time to change to \(train)", "Umstieg in \(train)") }
    func leavesIn(_ train: String) -> String { t("\(train) leaves in", "Abfahrt \(train) in") }
    var missed: String { t("Missed", "Verpasst") }
    var onTime: String { t("on time", "pünktlich") }
    var timetable: String { t("timetable", "Fahrplan") }
    /// The time the operator gives, next to Zugbar's own.
    func reported(_ time: String) -> String { t("reported \(time)", "gemeldet \(time)") }
    func left(_ interval: TimeInterval) -> String { t("in \(span(interval))", "in \(span(interval))") }
    /// "12 min", "1 h 04"; the last minute in seconds.
    func span(_ interval: TimeInterval, roundingUp: Bool = true) -> String {
        guard interval > 0 else { return now }
        if interval < 60, !roundingUp { return "\(Int(interval)) s" }
        let minutes = Int((interval / 60).rounded(roundingUp ? .up : .down))
        return minutes < 60 ? "\(minutes) \(minutesShort)" : "\(minutes / 60) h \(String(format: "%02d", minutes % 60))"
    }

    // Figures
    var topCaption: String { t("km/h top", "km/h max.") }
    var trackCaption: String { t("track", "Gleis") }
    func trackInstead(_ track: String) -> String { t("track, not \(track)", "Gleis, statt \(track)") }
    func shortTrack(_ track: String) -> String { t("Pl. \(track)", "Gl. \(track)") }
    func coach(_ number: String) -> String { t("Coach \(number)", "Wagen \(number)") }
    func coachWithSeat(_ seat: String) -> String { t("coach, seat \(seat)", "Wagen, Platz \(seat)") }
    var sectorCaption: String { t("sector", "Abschnitt") }
    func stopsCaption(_ count: Int) -> String { count == 1 ? t("stop", "Halt") : t("stops", "Halte") }
    func moreStops(_ count: Int) -> String {
        count == 1 ? t("1 more stop", "1 weiterer Halt") : t("\(count) more stops", "\(count) weitere Halte")
    }
    var destinationShort: String { t("Your stop", "Ziel") }
    var boardingShort: String { t("You get on", "Einstieg") }
    var trainIsHere: String { t("Train is here", "Zug ist hier") }
    var nextStopShort: String { t("next stop", "nächster Halt") }
    func kilometersLeft(_ km: Int) -> String { t("\(km) km to go", "noch \(km) km") }

    // Coaches
    func name(of feature: CoachSequence.Feature) -> String {
        switch feature {
        case .restaurant: t("Restaurant", "Bordrestaurant")
        case .quiet: t("Quiet zone", "Ruhebereich")
        case .family: t("Family zone", "Familienbereich")
        case .infants: t("Toddler compartment", "Kleinkindabteil")
        case .bikes: t("Bicycles", "Fahrräder")
        case .wheelchair: t("Wheelchair spaces", "Rollstuhlplätze")
        case .comfort: t("BahnBonus seats", "BahnBonus-Plätze")
        }
    }
    var firstClass: String { t("1st class", "1. Klasse") }
    var secondClass: String { t("2nd class", "2. Klasse") }
    var bothClasses: String { t("1st and 2nd class", "1. und 2. Klasse") }
    func trainSplits(_ goals: [String]) -> String {
        t("Splits up: \(goals.joined(separator: ", "))", "Zug wird geteilt: \(goals.joined(separator: ", "))")
    }
    var openTicket: String { t("Open ticket…", "Ticket öffnen…") }
    var openTicketHint: String { t("Ticket or booking as PDF", "Ticket oder Buchung als PDF") }

    // Actions
    func take(_ time: String) -> String { t("Take the \(time)", "\(time) nehmen") }
    var iRide: String { t("I'm on it", "Ich fahre mit") }
    var iPickUp: String { t("I'm picking someone up", "Ich hole jemanden ab") }
    var transferTitle: String { t("Change", "Umstieg") }

    // Planner
    var fromPlaceholder: String { t("From, or a train", "Von, oder ein Zug") }
    var toPlaceholder: String { t("To", "Nach") }
    var swapDirection: String { t("Swap", "Tauschen") }
    var departAt: String { t("Leave", "Ab") }
    var arriveBy: String { t("Arrive", "An") }
    var departure: String { t("Leave", "Abfahrt") }
    var arrivalTime: String { t("Arrive", "Ankunft") }
    var searchOptions: String { t("Time and trains", "Zeit und Züge") }
    var withoutRegional: String { t("No regional trains", "Ohne Regionalzüge") }
    func transferFrom(_ minutes: Int) -> String { t("\(minutes)+ min to change", "Umstieg ab \(minutes) Min.") }
    var direct: String { t("direct", "direkt") }
    var keep: String { t("Save", "Merken") }
    var kept: String { t("Saved", "Gemerkt") }
    var unkeep: String { t("Remove from saved", "Nicht mehr merken") }
    private var dayLocale: Locale { Locale(identifier: de ? "de" : "en") }
    func day(_ date: Date) -> String {
        if Calendar.current.isDateInToday(date) { return t("Today", "Heute") }
        if Calendar.current.isDateInTomorrow(date) { return t("Tomorrow", "Morgen") }
        return date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).locale(dayLocale))
    }
    func dayAndTime(_ date: Date) -> String {
        let time = date.formatted(.dateTime.hour().minute())
        return Calendar.current.isDateInToday(date) ? time : day(date) + ", " + time
    }

    // Window
    var liveMap: String { t("Live", "Live") }
    var saved: String { t("Saved", "Gemerkt") }
    var trainPanel: String { t("Train", "Zug") }
    var searchTrains: String { t("Train or station", "Zug oder Bahnhof") }
    func stopsBetween(_ count: Int) -> String { count == 1 ? t("1 stop between", "1 Zwischenhalt") : t("\(count) stops between", "\(count) Zwischenhalte") }
    var allTrains: String { t("All", "Alle") }
    var lateTrains: String { t("Late", "Verspätet") }
    var fastTrains: String { t("Over 200 km/h", "Über 200 km/h") }
    func between(_ from: String, _ to: String) -> String { "\(from) → \(to)" }
    var demoSituation: String { t("Situation", "Situation") }
    var automatic: String { t("Automatic", "Automatisch") }

    // Picker
    var followButton: String { t("Track", "Verfolgen") }
    var forYou: String { t("For you", "Für dich") }
    var forget: String { t("Forget", "Vergessen") }
    func averageSpeed(_ speed: Int) -> String { "⌀ \(speed) km/h" }
    func delay(_ minutes: Int) -> String { "+\(minutes) min" }
    var fastestHelp: String { t("Fastest between two stops right now", "Gerade am schnellsten zwischen zwei Halten") }
    var delayedHelp: String { t("Most delayed right now", "Gerade am stärksten verspätet") }
    var surpriseMe: String { t("Surprise me", "Überrasch mich") }
    var allLines: String { t("All", "Alle") }
    func departedAgo(_ minutes: Int) -> String {
        minutes < 1 ? t("just left", "gerade abgefahren") : t("left \(minutes) min ago", "vor \(minutes) Min. abgefahren")
    }
    var likelyYours: String { t("probably yours", "vermutlich deiner") }
    func follow(_ name: String) -> String { t("Follow \(name)", "\(name) verfolgen") }

    func message(_ message: TrainMonitor.LookupMessage) -> String {
        switch message {
        case .lookingUp(let train): t("Looking up \(train)…", "Suche \(train)…")
        case .notRunning(let train): t("\(train) isn't running right now.", "\(train) fährt gerade nicht.")
        case .tripEnded: t("This trip has ended.", "Diese Fahrt ist beendet.")
        case .unreachable: t("Couldn't reach Transitous.", "Transitous ist nicht erreichbar.")
        }
    }

    func message(_ message: PickerMessage) -> String {
        switch message {
        case .noStation: t("No station found.", "Kein Bahnhof gefunden.")
        case .loadingDepartures: t("Loading departures…", "Lade Abfahrten…")
        case .noDepartures: t("No trains leaving soon.", "In Kürze keine Abfahrten.")
        case .failed: t("Couldn't load data.", "Daten konnten nicht geladen werden.")
        case .noConnection: t("No connection found.", "Keine Verbindung gefunden.")
        case .regionalOff: t("No long-distance connection.", "Keine Fernverkehrsverbindung.")
        }
    }

    // Journey
    var getOffHere: String { t("Get off here", "Hier aussteigen") }
    var removeDestination: String { t("Remove destination", "Ziel entfernen") }
    var getOnHere: String { t("Get on here", "Hier einsteigen") }
    var removeBoarding: String { t("Remove boarding stop", "Einstieg entfernen") }
    var yourDestination: String { t("Your destination", "Dein Ziel") }
    func onOtherTrain(_ name: String) -> String { t("You're on \(name)", "Du bist im \(name)") }
    func planMoved(from old: String, to destination: String) -> String {
        t("SBB Wi-Fi: following it instead of \(old), to \(destination).", "SBB-WLAN: Zugbar folgt ihm statt \(old), bis \(destination).")
    }
    func offlineSince(_ time: String) -> String { t("No connection · as of \(time)", "Keine Verbindung · Stand \(time)") }
    var trainAtPlatform: String { t("Train is at the platform", "Zug steht am Gleis") }
    func trainArrives(_ countdown: String) -> String { t("Train arrives in \(countdown)", "Zug fährt ein in \(countdown)") }
    func stopsBefore(_ count: Int) -> String {
        count == 1 ? t("1 stop before yours", "Noch 1 Halt vor deinem") : t("\(count) stops before yours", "Noch \(count) Halte vor deinem")
    }
    func lastStop(_ name: String) -> String { t("last \(name)", "zuletzt \(name)") }
    var addCoach: String { t("Add your coach…", "Wagen eintragen…") }
    var coachField: String { t("Coach", "Wagen") }
    var seatField: String { t("Seat", "Platz") }
    var save: String { t("Save", "Sichern") }
    var changeCoach: String { t("Change coach", "Wagen ändern") }
    var removeCoach: String { t("Remove coach", "Wagen entfernen") }
    var coachHint: String { t("From DB, a few hours before departure", "Von der DB, einige Stunden vor Abfahrt") }
    /// "Coach 8 · seat 42"
    func seat(_ seat: Seat) -> String {
        var text = t("Coach \(seat.coach)", "Wagen \(seat.coach)")
        if let number = seat.number { text += t(" · seat \(number)", " · Platz \(number)") }
        return text
    }
    func sector(_ sector: String) -> String { t("sector \(sector)", "Abschnitt \(sector)") }
    var coachMissing: String { t("not in today's train", "fährt heute nicht mit") }
    var coachClosed: String { t("closed today", "heute gesperrt") }
    var addConnection: String { t("Add connection…", "Anschluss hinzufügen…") }
    var calendarJourney: String { t("Journey from calendar", "Reise aus dem Kalender") }
    var calendarJourneyHint: String { t("Stays on this Mac", "Bleibt auf diesem Mac") }
    func calendarSuggestion(_ suggestion: CalendarJourney.Suggestion) -> String {
        let rest = suggestion.rest
        // One more train by its name; a longer journey by where it ends and how often to change on the way.
        let onward = rest.last.map { last in
            rest.count == 1 ? t("continue with \(last.train) → \(last.to)", "weiter mit \(last.train) → \(last.to)")
                : t("\(rest.count) changes to \(last.to)", "\(rest.count) Umstiege bis \(last.to)")
        }
        // The stop is already set: only the trains after it are new.
        guard suggestion.setsStop else { return t("Calendar: \(onward ?? "")", "Kalender: \(onward ?? "")") }
        guard let onward else { return t("Calendar: get off at \(suggestion.stopName)", "Kalender: Ausstieg \(suggestion.stopName)") }
        return t("Calendar: get off at \(suggestion.stopName), \(onward)", "Kalender: Ausstieg \(suggestion.stopName), \(onward)")
    }
    var takeSuggestion: String { t("Use", "Übernehmen") }
    var dismissSuggestion: String { t("Not this", "Verwerfen") }
    var continueTo: String { t("Continue to, e.g. Springfield", "Weiter nach, z. B. Musterstadt") }
    var connection: String { t("Connection", "Anschluss") }
    var enableRegional: String { t("Include regional trains", "Regionalzüge einschalten") }
    func arrives(_ time: String) -> String { t("arr. \(time)", "an \(time)") }
    func transfer(_ transfer: Connection.Transfer) -> String {
        switch transfer {
        case .comfortable(let minutes): t("\(minutes) min to change", "\(minutes) Min. Umstieg")
        case .tight(let minutes): t("Tight: \(minutes) min", "Knapp: \(minutes) Min.")
        case .atRisk: t("Connection at risk", "Anschluss gefährdet")
        case .cancelled: t("Cancelled", "Fällt aus")
        }
    }
    var reload: String { t("Reload train data", "Zugdaten neu laden") }
    var takeNextTrain: String { t("Take the next train", "Nächsten Zug nehmen") }
    var connectionMissed: String { t("Connection missed", "Anschluss verpasst") }
    var connectionCancelled: String { t("Connection cancelled", "Anschluss fällt aus") }
    var nextTrainTitle: String { t("Next train", "Nächster Zug") }
    func nextTrain(_ connection: Connection) -> String {
        var text = connection.name
        if let departure = connection.departure {
            let time = departure.formatted(.dateTime.hour().minute())
            text += t(" at \(time)", " um \(time)")
        }
        if let track = connection.track { text += ", " + self.track(track) }
        if let final = connection.finalStop { text += t(" to \(final)", " nach \(final)") }
        return text
    }
    /// "RE 1 at 19:15, Track 12 to Bstadt, then RB 2 to Cstadt"
    func nextRoute(_ route: [Connection]) -> String {
        guard let first = route.first else { return "" }
        return ([nextTrain(first)] + route.dropFirst().map { leg in
            t("then \(leg.name)", "dann \(leg.name)") + (leg.finalStop.map { t(" to \($0)", " nach \($0)") } ?? "")
        }).joined(separator: ", ")
    }
    var noNextTrain: String { t("No later train found.", "Kein späterer Zug gefunden.") }
    func changes(_ count: Int) -> String {
        count == 1 ? t("1 change", "1 Umstieg") : t("\(count) changes", "\(count) Umstiege")
    }
    var timetableOnly: String { t("No live data", "Keine Live-Daten") }
    var timetableOnlyHelp: String {
        t("No live data for this train: delays and track changes won't show.",
          "Keine Live-Daten für diesen Zug: Verspätungen und Gleiswechsel werden nicht angezeigt.")
    }
    var laterConnections: String { t("Later", "Später") }
    var minTransfer: String { t("Time to change trains", "Umstiegszeit") }
    func minTransferChoice(_ minutes: Int) -> String {
        minutes == 0 ? t("As the timetable allows", "Wie im Fahrplan") : t("At least \(minutes) min", "Mindestens \(minutes) Min.")
    }
    var pasteShared: String { t("Paste from DB Navigator", "Aus dem DB Navigator einfügen") }
    /// What became of pasted text: the connection taken, or why it wasn't.
    func sharedNotice(_ result: TrainMonitor.SharedResult) -> String {
        switch result {
        case .taken(let from, let to, let trains):
            t("Connection taken: \(from) → \(to), ", "Verbindung übernommen: \(from) → \(to), ")
                + (trains == 1 ? t("1 train", "1 Zug") : t("\(trains) trains", "\(trains) Züge"))
        case .notAConnection:
            t("No connection or reservation for this train found.", "Keine Verbindung und keine Reservierung für diesen Zug gefunden.")
        case .over: t("That connection's last train has already arrived.", "Der letzte Zug dieser Verbindung ist schon angekommen.")
        case .seat(let seat): t("From the ticket: \(self.seat(seat))", "Aus dem Ticket: \(self.seat(seat))")
        case .otherTrain(let name): t("\(name) isn't part of that connection.", "\(name) gehört nicht zu dieser Verbindung.")
        }
    }
    var cancelled: String { t("Cancelled", "Fällt aus") }
    var noStopHere: String { t("The train no longer stops here.", "Der Zug hält hier nicht mehr.") }
    var notifications: String { t("Notifications", "Benachrichtigungen") }

    func notification(_ event: JourneyEvent) -> (String, String?) {
        func trackText(_ track: String?) -> String? { track.map { self.track($0) } }
        switch event {
        case .arrivingSoon(let stop, let minutes, let track):
            return (t("\(stop) in \(minutes) min", "In \(minutes) Min. in \(stop)"), trackText(track))
        case .departingSoon(let stop, let minutes, let track):
            return (t("Departs \(stop) in \(minutes) min", "Abfahrt in \(stop) in \(minutes) Min."), trackText(track))
        case .stopCancelled(let stop):
            return (t("No stop at \(stop)", "Kein Halt in \(stop)"), t("The train no longer stops there.", "Der Zug hält dort nicht mehr."))
        case .trainCancelled(let name):
            return (t("\(name) is cancelled", "\(name) fällt aus"), nil)
        case .delayChanged(let stop, let from, let to):
            return (t("\(stop): now \(signed(to)) min", "\(stop): jetzt \(signed(to)) Min."), t("Was \(signed(from)) min", "Vorher \(signed(from)) Min."))
        case .trackChanged(let stop, let from, let to):
            return (t("Track change at \(stop)", "Gleiswechsel in \(stop)"), t("Now track \(to) instead of \(from)", "Jetzt Gleis \(to) statt \(from)"))
        case .connectionDelayChanged(let name, let from, let to):
            return (t("\(name): now \(signed(to)) min", "\(name): jetzt \(signed(to)) Min."), t("Was \(signed(from)) min", "Vorher \(signed(from)) Min."))
        case .connectionTrackChanged(let name, let from, let to):
            return (t("\(name) now leaves from track \(to)", "\(name) fährt jetzt von Gleis \(to)"), t("Instead of track \(from)", "Statt Gleis \(from)"))
        case .transferChanged(let name, .comfortable(let minutes)):
            return (t("\(name): connection reachable again", "\(name): Anschluss wieder erreichbar"),
                    self.transfer(.comfortable(minutes: minutes)))
        case .transferChanged(let name, let transfer):
            return ("\(name): \(self.transfer(transfer))", nil)
        }
    }

    /// "arr. 14:31 · departs 14:33 · Track 5": the user's arrival, then the connection's departure, to judge the change by.
    func transferDetails(_ connection: Connection, arrival: Date?) -> String {
        var parts: [String] = []
        if let arrival { parts.append(arrives(arrival.formatted(.dateTime.hour().minute()))) }
        if let departure = connection.departure { parts.append(departs(departure.formatted(.dateTime.hour().minute()))) }
        if let track = connection.track { parts.append(self.track(track)) }
        return parts.joined(separator: " · ")
    }

    /// "then RE 1 at 19:15 from track 12 (10 min to change)"
    func connectionSummary(_ connection: Connection, arrival: Date?) -> String {
        var text = t("then \(connection.name)", "weiter mit \(connection.name)")
        if let departure = connection.departure {
            text += t(" at ", " um ") + departure.formatted(.dateTime.hour().minute())
        }
        if let track = connection.track {
            text += t(" from track \(track)", " von Gleis \(track)")
        }
        if let transfer = connection.transfer(after: arrival) {
            text += " (\(self.transfer(transfer)))"
        }
        return text
    }

    private func signed(_ minutes: Int) -> String { minutes > 0 ? "+\(minutes)" : "\(minutes)" }

    // Tracking, map, share, window
    var endTracking: String { t("Stop tracking", "Tracking beenden") }
    /// Not "Beenden", which on a Mac means quitting the app.
    var stop: String { t("Stop", "Stopp") }
    var map: String { t("Map", "Karte") }
    var followTrain: String { t("Follow train", "Zug folgen") }
    var headingUp: String { t("Turn map with the train", "Karte in Fahrtrichtung drehen") }
    var stopFollowingTrain: String { t("Stop following the train", "Zug nicht mehr folgen") }
    var zoomIn: String { t("Zoom in", "Vergrößern") }
    var zoomOut: String { t("Zoom out", "Verkleinern") }
    var wholeRoute: String { t("Whole route", "Ganze Strecke") }
    func trackSpeeds(shown: Bool) -> String {
        shown ? t("Hide track speeds", "Streckengeschwindigkeit ausblenden") : t("Show track speeds", "Streckengeschwindigkeit zeigen")
    }
    var trackSpeedsLegend: String { t("Blue up to 120 km/h, red above 250", "Blau bis 120 km/h, Rot über 250") }
    /// The line under the map: "Musterbergtunnel · 2,4 km", "Musterbrücke · Rhein". OpenStreetMap's names as they are.
    func landmark(_ landmark: Landmark) -> String {
        func mentions(_ name: String, _ words: [String]) -> Bool { words.contains { name.localizedCaseInsensitiveContains($0) } }
        switch landmark.kind {
        case .tunnel:
            let name = landmark.name ?? ""
            var parts = [mentions(name, ["tunnel"]) ? name : "Tunnel \(name)".trimmingCharacters(in: .whitespaces)]
            if let length = landmark.length, length > 0 {
                let kilometers = (Double(length) / 1000).formatted(.number.precision(.fractionLength(1)).locale(Locale(identifier: de ? "de" : "en")))
                parts.append(length < 1000 ? "\(length) m" : "\(kilometers) km")
            }
            return parts.joined(separator: " · ")
        case .bridge:
            guard let river = landmark.river else { return landmark.name ?? "" }
            guard let name = landmark.name else { return t("River bridge", "Flussbrücke") + " · " + river }
            // "Rheinbrücke" already says which river.
            return mentions(name, [river]) ? name : name + " · " + river
        }
    }
    var landmarks: String { t("Tunnels and bridges", "Tunnel und Brücken") }
    func passedStops(_ count: Int) -> String {
        count == 1 ? t("1 passed stop", "1 vergangener Halt") : t("\(count) passed stops", "\(count) vergangene Halte")
    }
    var rideLegend: String { t("km/h · delay at the next stop", "km/h · Verspätung am nächsten Halt") }
    var time: String { t("Time", "Zeit") }
    var delayAtNextStop: String { t("Delay", "Verspätung") }
    /// "14:32 · 212 km/h · +3 min · 120 km", what the charts show where the pointer is.
    func rideReadout(_ sample: RideSample, at time: Date) -> String {
        var parts = [time.formatted(.dateTime.hour().minute())]
        if let speed = sample.speed { parts.append("\(speed) km/h") }
        if let delay = sample.delay { parts.append(delay == 0 ? t("on time", "pünktlich") : delay > 0 ? "+\(delay) min" : "\(delay) min") }
        parts.append("\(Int(sample.distance.rounded()).formatted()) km")
        return parts.joined(separator: " · ")
    }
    var share: String { t("Share trip", "Fahrt teilen") }
    var copy: String { t("Copy", "Kopieren") }
    var openWindow: String { t("Open window", "Fenster öffnen") }
    var alwaysOnTop: String { t("Keep on top", "Immer im Vordergrund") }
    var moreOptions: String { t("More", "Mehr") }
    var removeConnection: String { t("Remove connection", "Anschluss entfernen") }
    var cancel: String { t("Cancel", "Abbrechen") }

    // VoiceOver: whole sentences instead of the panel's separate bits
    func spokenDelay(_ minutes: Int) -> String {
        minutes > 0 ? t("\(minutes) min late", "\(minutes) Min. später") : t("\(-minutes) min early", "\(-minutes) Min. früher")
    }
    func spokenSpeed(_ speed: Int) -> String { t("\(speed) km/h", "\(speed) km/h") }
    func spokenEstimate(_ speed: Int, source: String) -> String { t("about \(speed) km/h, \(source)", "etwa \(speed) km/h, \(source)") }
    /// What the GPS says about a reported arrival, e.g. "GPS: more likely 18:31–18:35".
    func arrivalCheck(_ estimate: ArrivalEstimate, _ verdict: ArrivalEstimate.Verdict) -> String {
        let time = Date.FormatStyle.dateTime.hour().minute()
        let range = "\(estimate.earliest.formatted(time))–\(estimate.latest.formatted(time))"
        return switch verdict {
        case .fits: t("GPS: reported time is realistic", "Laut GPS realistisch")
        case .later: t("GPS: more likely \(range)", "Laut GPS eher \(range)")
        case .outOfReach: t("GPS: more likely \(range)", "Laut GPS eher \(range)")
        case .earlier: t("GPS: maybe earlier, \(range)", "Laut GPS evtl. früher, \(range)")
        }
    }
    var arrivalCheckHelp: String { t("Estimated from position and line", "Geschätzt aus Position und Strecke") }
    func spokenArrival(_ estimate: ArrivalEstimate) -> String {
        t("estimated \(estimate.arrival.formatted(.dateTime.hour().minute()))", "geschätzt \(estimate.arrival.formatted(.dateTime.hour().minute()))")
    }

    func spokenStop(_ stop: Stop, isHere: Bool, isNext: Bool, isDestination: Bool, isBoarding: Bool, estimate: ArrivalEstimate? = nil) -> String {
        var parts = [stop.name]
        // The same time as shown.
        if let time = isBoarding ? stop.departure ?? stop.arrival : stop.arrival ?? stop.departure { parts.append(time.formatted(.dateTime.hour().minute())) }
        if let estimate { parts.append(spokenArrival(estimate)) }
        if stop.cancelled {
            parts.append(cancelled)
        } else if let delay = isBoarding ? stop.departureDelayMinutes : stop.delayMinutes, delay != 0 {
            parts.append(spokenDelay(delay))
        }
        if !stop.cancelled, let track = track(of: stop) { parts.append(track) }
        if isHere { parts.append(trainIsHere) }
        if isDestination { parts.append(yourDestination) }
        if isBoarding { parts.append(t("your boarding stop", "dein Einstieg")) }
        if isNext { parts.append(nextStop) }
        if stop.passed { parts.append(t("passed", "passiert")) }
        return parts.joined(separator: ", ")
    }
    var settings: String { t("Settings…", "Einstellungen…") }
    // Main menu: never shown for a menu bar app, but its shortcuts work in text fields and windows.
    var menuEdit: String { t("Edit", "Bearbeiten") }
    var menuUndo: String { t("Undo", "Widerrufen") }
    var menuRedo: String { t("Redo", "Wiederholen") }
    var menuCut: String { t("Cut", "Ausschneiden") }
    var menuPaste: String { t("Paste", "Einsetzen") }
    var menuSelectAll: String { t("Select All", "Alles auswählen") }
    var menuWindow: String { t("Window", "Fenster") }
    var menuView: String { t("View", "Darstellung") }
    var menuMinimize: String { t("Minimize", "Im Dock ablegen") }
    var menuClose: String { t("Close", "Schließen") }
    /// The menu bar text for VoiceOver, e.g. "248 km/h, Oberwald, in 7 min": it would read the countdown as a time of
    /// day, and "+4" as a sum.
    func spokenMenuText(_ text: MenuText) -> String? {
        var parts: [String] = switch text.mark {
        case .waiting: [name(of: Situation.waiting)]
        case .transfer: [name(of: Situation.transfer)]
        case .topSpeed, nil: []
        }
        for part in text.parts {
            switch part.part {
            case .delay:
                parts.append(Int(part.text.replacingOccurrences(of: "+", with: "")).map(spokenDelay) ?? part.text)
            case .countdown:
                let digits = part.text.split { !$0.isNumber }.compactMap { Int($0) }
                // "1:04:10", "25:00" or "25′": hours, minutes and seconds from the right.
                guard let first = digits.first else { parts.append(part.text); continue }
                let minutes = digits.count >= 3 ? first * 60 + digits[1] : first
                parts.append(t("in \(minutes) min", "in \(minutes) Min."))
            case .speed, .train, .station, .time, .track: parts.append(part.text)
            }
        }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }
    var settingsTitle: String { t("Zugbar Settings", "Zugbar-Einstellungen") }

    /// `waitingAt`: the stop the user is still waiting at for the train, whose departure matters more then.
    func shareText(_ status: TrainStatus, destination: Stop?, connection: Connection?, waitingAt boarding: Stop? = nil,
                   pickingUp: Bool = false) -> String {
        if pickingUp, let destination, let arrival = destination.arrival {
            let time = arrival.formatted(.dateTime.hour().minute()), train = status.trainName ?? t("The train", "Der Zug")
            var text = t("\(train) arrives at \(destination.name) at \(time)", "\(train) kommt um \(time) in \(destination.name) an")
            var extras: [String] = []
            if let delay = destination.delayMinutes, delay > 0 { extras.append("+\(delay)") }
            if let track = destination.track { extras.append(t("track \(track)", "Gleis \(track)")) }
            if !extras.isEmpty { text += " (" + extras.joined(separator: ", ") + ")" }
            text += "."
            if let link = status.links.first(where: { $0.kind == .bahnExpert }) { text += "\n\(link.url.absoluteString)" }
            return text
        }
        var text = t("I'm on \(status.trainName ?? "the train")", "Ich sitze im \(status.trainName ?? "Zug")")
        if let boarding, !boarding.cancelled, let departure = boarding.departure {
            let time = departure.formatted(.dateTime.hour().minute())
            let train = status.trainName ?? t("the train", "dem Zug")
            text = t("I'm taking \(train) from \(boarding.name) at \(time)", "Ich fahre um \(time) mit \(train) ab \(boarding.name)")
            var extras: [String] = []
            if let delay = boarding.departureDelayMinutes, delay > 0 { extras.append("+\(delay)") }
            if let track = boarding.track { extras.append(t("track \(track)", "Gleis \(track)")) }
            if !extras.isEmpty { text += " (" + extras.joined(separator: ", ") + ")" }
        }
        if let destination, let arrival = destination.arrival {
            let time = arrival.formatted(.dateTime.hour().minute())
            text += t(", arriving at \(destination.name) at \(time)", " und komme um \(time) in \(destination.name) an")
            if let delay = destination.delayMinutes, delay > 0 { text += " (+\(delay))" }
        } else if let to = status.destination, !to.isEmpty {
            text += t(" to \(to)", " nach \(to)")
        }
        text += "."
        if let connection, let departure = connection.departure {
            let time = departure.formatted(.dateTime.hour().minute())
            text += t(" Then \(connection.name) at \(time).", " Weiter mit \(connection.name) um \(time).")
        }
        if let link = status.links.first(where: { $0.kind == .bahnExpert }) { text += "\n\(link.url.absoluteString)" }
        return text
    }

    // Notification permission
    var notificationsOff: String { t("Notifications are off", "Benachrichtigungen sind aus") }
    var allow: String { t("Allow", "Erlauben") }
    var openSystemSettings: String { t("Open System Settings", "Systemeinstellungen öffnen") }
    var notificationsUnavailable: String { t("Only in the installed app", "Nur in der installierten App") }

    // Settings window
    var general: String { t("General", "Allgemein") }
    var arrivalReminders: String { t("Before arrival", "Vor Ankunft") }
    var departureReminders: String { t("Before departure", "Vor Abfahrt") }
    var departureRemindersHint: String { t("Once you've picked where you get on", "Sobald ein Einstieg gewählt ist") }
    func minutesBefore(_ minutes: Int) -> String { t("\(minutes) min", "\(minutes) Min.") }
    var delayThreshold: String { t("Delay from", "Verspätung ab") }
    var trackChanges: String { t("Track changes", "Gleiswechsel") }
    var connectionAlerts: String { t("Connection", "Anschluss") }
    var passengerRightsHint: String { t("Refund", "Erstattung") }

    // Passenger rights: a possibility, never a promise. The app knows neither the ticket nor where the journey ended.
    /// `observed`: the train was seen arriving; otherwise the delay is the last one known before.
    func arrivedLate(_ minutes: Int, at stop: String, observed: Bool) -> String {
        observed
            ? t("\(stop): arrived \(minutes) min late", "\(stop): \(minutes) Min. verspätet angekommen")
            : t("\(stop): was about \(minutes) min late", "\(stop): zuletzt etwa \(minutes) Min. verspätet")
    }
    func refundPossible(_ percent: Int) -> String {
        t("Perhaps \(percent) % of the fare back, if your ticket ends here", "Womöglich \(percent) % des Fahrpreises zurück, falls deine Fahrkarte hier endet")
    }
    func refundMarker(_ minutes: Int, percent: Int) -> String {
        t("\(minutes) min late. ", "\(minutes) Min. verspätet. ") + refundPossible(percent)
    }
    var passengerRights: String { t("Passenger rights", "Fahrgastrechte") }
    /// Deutsche Bahn's passenger-rights page, where a claim starts.
    var passengerRightsURL: URL {
        URL(string: t("https://int.bahn.de/en/booking-information/passenger-rights",
                      "https://www.bahn.de/service/informationen-buchung/fahrgastrechte"))!
    }
    var debug: String { "Debug" }
    var trips: String { t("Trips", "Fahrten") }
    // Year review: the figure is the value, these are the captions under it.
    func reviewTrips(_ count: Int) -> String { count == 1 ? t("trip", "Fahrt") : t("trips", "Fahrten") }
    var reviewDistance: String { t("travelled", "gefahren") }
    var reviewDuration: String { t("on trains", "im Zug") }
    /// German sets a space before the sign, one that doesn't break.
    func reviewPercent(_ percent: Int) -> String { t("\(percent)%", "\(percent)\u{00A0}%") }
    /// Short enough for a third of the pane at caption size, also with three-digit counts.
    func reviewOnTime(of count: Int) -> String { t("of \(count) on time", "von \(count) pünktlich") }
    var reviewOnTimeHelp: String { t("Less than 6 min late", "Unter 6 Min. Verspätung") }
    var reviewDelay: String { t("delay", "Verspätung") }
    func reviewFastest(_ train: String) -> String { t("top speed · \(train)", "Spitze · \(train)") }
    func reviewMostRidden(_ count: Int) -> String { t("most ridden · \(count)×", "am häufigsten · \(count)×") }
    var earlierYear: String { t("Earlier year", "Früheres Jahr") }
    var laterYear: String { t("Later year", "Späteres Jahr") }
    var noTrips: String { t("No trips yet", "Noch keine Fahrten") }
    var travelledMap: String { t("Map of your trips", "Karte deiner Fahrten") }
    var exportCSV: String { t("Export…", "Exportieren…") }
    var deleteTrip: String { t("Delete trip", "Fahrt löschen") }
    var testNotifications: String { t("Test notifications", "Testbenachrichtigungen") }
    var planDemoJourney: String { t("Set destination and connection", "Ziel und Anschluss setzen") }
    var addDelay: String { t("+5 min delay", "+5 Min. Verspätung") }
    var changeTrack: String { t("Change track", "Gleis ändern") }
    var skipAhead: String { t("Skip 5 min ahead", "5 Min. vorspulen") }
    var resetDemo: String { t("Reset", "Zurücksetzen") }
    var state: String { t("State", "Zustand") }
    var source: String { t("Source", "Quelle") }
    var lastUpdate: String { t("Last update", "Letzte Daten") }
    var lastError: String { t("Last error", "Letzter Fehler") }
    var permission: String { t("Notification permission", "Benachrichtigungsrecht") }
    func permissionName(_ permission: Notifier.Permission?) -> String {
        switch permission {
        case .allowed: t("allowed", "erlaubt")
        case .denied: t("denied", "abgelehnt")
        case .notAsked: t("not asked yet", "noch nicht gefragt")
        case .unavailable: t("unavailable (not bundled)", "nicht verfügbar (kein App-Bundle)")
        case nil: "–"
        }
    }
    var reset: String { t("Reset", "Zurücksetzen") }
    var none: String { t("none", "keine") }
    var design: String { "Design" }
    var recordPortals: String { t("Record portal data", "Portaldaten aufzeichnen") }
    var recordPortalsHint: String { t("Stays on this Mac", "Bleibt auf diesem Mac") }
    var showRecordings: String { t("Show recordings in Finder", "Aufzeichnungen im Finder zeigen") }
    var send: String { t("Send", "Senden") }
    var trains: String { t("Trains", "Züge") }
    var journey: String { t("Journey", "Reise") }
    var onTheWay: String { t("On the way", "Unterwegs") }
    var storedData: String { t("Stored data", "Gespeicherte Daten") }
    var reminders: String { t("Reminders", "Erinnerungen") }
    var changes: String { t("Changes", "Änderungen") }
    var minutesShort: String { t("min", "Min.") }
    var phone: String { t("Phone", "Handy") }
    var bluetoothOff: String { t("Bluetooth is off for Zugbar", "Bluetooth ist für Zugbar aus") }
    var pairPhone: String { t("Pair a phone", "Handy koppeln") }
    var pairPhoneHint: String { t("With Zugbar for Android", "Mit Zugbar für Android") }
    var pair: String { t("Pair", "Koppeln") }
    var unpair: String { t("Unpair", "Entkoppeln") }
    var scanWithPhone: String { t("Scan with Zugbar on the phone", "Mit Zugbar auf dem Handy scannen") }
    var phoneConnected: String { t("Connected", "Verbunden") }
    var phoneNotConnected: String { t("Not connected", "Nicht verbunden") }
    var dataSaving: String { t("Save data", "Daten sparen") }
    var dataSavingHint: String { t("Automatic: on Wi-Fi with a data limit or in Low Data Mode", "Automatisch: im WLAN mit Datenlimit oder im Datensparmodus") }
    func name(of saving: DataSaving) -> String {
        switch saving {
        case .automatic: t("Automatic", "Automatisch")
        case .always: t("Always", "Immer")
        case .off: t("Off", "Aus")
        }
    }
    /// Operators' "100 MB" are 100 × 1024 × 1024 bytes.
    private static let megabyte = 1_048_576.0
    private func megabytes(_ bytes: Int64) -> String {
        "\(Int((Double(bytes) / Self.megabyte).rounded())) MB"
    }
    /// e.g. "62 of 100 MB left, then 64 kbit/s"
    func allowanceLeft(_ allowance: DataAllowance) -> String {
        let limit = Int((Double(allowance.limit) / Self.megabyte).rounded())
        let left = Int((Double(allowance.remaining) / Self.megabyte).rounded())
        var text = t("\(left) of \(limit) MB left", "\(left) von \(limit) MB übrig")
        if let rate = allowance.throttledTo {
            let speed = rate >= 1_000_000 ? "\(rate / 1_000_000) Mbit/s" : "\(rate / 1000) kbit/s"
            text += t(", then \(speed)", ", dann \(speed)")
        }
        return text
    }
    var savingData: String { t("Saving data", "Spart Daten") }
    func allowanceWarning(_ allowance: DataAllowance) -> (String, String) {
        (t("Wi-Fi data almost used up", "WLAN-Datenvolumen fast aufgebraucht"),
         t("\(megabytes(allowance.remaining)) left", "Noch \(megabytes(allowance.remaining))"))
    }
    var clear: String { t("Clear", "Löschen") }
    var suggestionHistory: String { t("Suggestion history", "Verlauf der Vorschläge") }
    var destinationAndConnection: String { t("Destination and connection", "Ziel und Anschluss") }
    var showUnit: String { t("Unit (km/h)", "Einheit (km/h)") }
    var minutesOnly: String { t("Minutes only", "Nur Minuten") }
    var classicDesign: String { t("Classic design", "Klassisches Design") }

    // Settings menu
    var menuBar: String { t("Menu bar", "Menüleiste") }
    var speed: String { t("Speed", "Geschwindigkeit") }
    var countdown: String { t("Countdown", "Countdown") }
    var regionalTrains: String { t("Regional trains", "Regionalzüge") }
    var language: String { t("Language", "Sprache") }
    func name(of language: AppLanguage) -> String {
        switch language {
        case .system: t("System", "System")
        case .english: "English"
        case .german: "Deutsch"
        }
    }
    var demoMode: String { t("Demo mode", "Demo-Modus") }
    var launchAtLogin: String { t("Launch at login", "Beim Anmelden starten") }
    var checkForUpdates: String { t("Check for updates", "Nach Updates suchen") }
    func updateAvailable(_ version: String) -> String { t("Update available: \(version)", "Update verfügbar: \(version)") }
    func updateNotification(_ version: String) -> (String, String) {
        (t("Zugbar \(version) is available", "Zugbar \(version) ist verfügbar"), t("What's new", "Neuerungen ansehen"))
    }
    var quit: String { t("Quit Zugbar", "Zugbar beenden") }
}

private struct StringsKey: EnvironmentKey {
    static let defaultValue = Strings(.system)
}

extension EnvironmentValues {
    var strings: Strings {
        get { self[StringsKey.self] }
        set { self[StringsKey.self] = newValue }
    }
}
