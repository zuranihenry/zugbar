import Foundation
import Testing
@testable import ZugbarCore

struct TransitousTests {
    @Test func matchesTrainNames() throws {
        let data = try fixture("transitous_map_trips")
        let id = "20260615_18:16_de-DELFI_3426062749"
        #expect(try Transitous.matchTrip(in: data, query: "ICE 1777")?.tripID == id)
        #expect(try Transitous.matchTrip(in: data, query: "ice1777")?.tripID == id)
        #expect(try Transitous.matchTrip(in: data, query: "1777") == .init(tripID: id, ambiguous: false))
        #expect(try Transitous.matchTrip(in: data, query: "ICE 123") == nil)
        #expect(try Transitous.matchTrip(in: data, query: "CAG-POZ") == nil)
    }

    /// "1356" is both a Swedish train and ICE 1356; the ICE should win even when only the Swedish one is moving yet.
    @Test func prefersLongDistanceForBareNumbers() async throws {
        let swedish = #"[{"mode":"LONG_DISTANCE","trips":[{"tripId":"se-1072","displayName":"1356"}]}]"#
        let german = #"[{"mode":"HIGHSPEED_RAIL","trips":[{"tripId":"de-1072","displayName":"ICE 1356"}]}]"#
        let loader: DataLoader = { url in
            let isCoreArea = url.query?.contains("min=45.5") == true
            return Data((isCoreArea ? german : swedish).utf8)
        }
        let now = Date()
        #expect(try await Transitous(query: "1356", loader: loader).findTrip(named: "1356", now: now) == "de-1072")
        #expect(try await Transitous(query: "1356", loader: { _ in Data(swedish.utf8) }).findTrip(named: "1356", now: now) == "se-1072")
        #expect(try Transitous.matchTrip(in: Data(swedish.utf8), query: "1356")?.ambiguous == true)
        #expect(try Transitous.matchTrip(in: Data(swedish.utf8), query: "ICE 1356") == nil)
    }

    @Test func parsesTrip() throws {
        let status = try Transitous.parse(trip: fixture("transitous_trip"), now: utc("2026-06-15T19:00:00Z"))
        #expect(status.trainName == "ICE 1777")
        #expect(status.destination == "Oberwald (Main) Hbf")
        #expect(status.speed == nil)
        #expect(status.stops.count == 8)
        #expect(status.stops.first?.delayMinutes == 10)
        #expect(status.stops.first?.track == "3")
        let next = try #require(status.nextStop)
        #expect(status.stops.prefix { $0.passed }.count == status.stops.firstIndex(of: next))
        #expect(status.progress.map { $0 > 0 && $0 < 1 } == true)
    }

    @Test func keepsScheduledTrack() throws {
        let trip = Data(#"""
        {"legs":[{"mode":"HIGHSPEED_RAIL","displayName":"ICE 1",
          "from":{"name":"Ahornstadt Hbf","track":"3","scheduledTrack":"3"},
          "intermediateStops":[{"name":"Buchenweiler","track":"8","scheduledTrack":"6"}],
          "to":{"name":"Eibental","track":"1"}}]}
        """#.utf8)
        let stops = try Transitous.parse(trip: trip, now: utc("2099-01-01T00:00:00Z")).stops
        #expect(stops.map(\.track) == ["3", "8", "1"])
        #expect(stops.map(\.scheduledTrack) == ["3", "6", nil])
        #expect(stops.map(\.trackChanged) == [false, true, false])
    }

    /// Some timetables have "Gl. 1" where the live data says "1": the same track, with or without live data.
    @Test func aTrackIsItsNumber() throws {
        let trip = Data(#"""
        {"legs":[{"mode":"LONG_DISTANCE","displayName":"IC 1",
          "from":{"name":"Ahornstadt Hbf","track":"1","scheduledTrack":"Gl. 1"},
          "intermediateStops":[{"name":"Buchenweiler","track":"7","scheduledTrack":"Gl. 8"},{"name":"Dornheim","scheduledTrack":"Gl.11"},
            {"name":"Erlenau","track":"2","scheduledTrack":"Gleis 2"}],
          "to":{"name":"Eibental","track":"Fern 5","scheduledTrack":"Gleis"}}]}
        """#.utf8)
        let stops = try Transitous.parse(trip: trip, now: utc("2099-01-01T00:00:00Z")).stops
        #expect(stops.map(\.track) == ["1", "7", "11", "2", "Fern 5"])
        #expect(stops.map(\.scheduledTrack) == ["1", "8", "11", "2", "Gleis"])
        #expect(stops.dropLast().map(\.trackChanged) == [false, true, false, false])

        // On departure boards and as the train to change to, too.
        let board = Data(#"{"stopTimes":[{"mode":"REGIONAL_RAIL","tripId":"a","displayName":"RE 1","place":{"name":"Dornheim","scheduledTrack":"Gl. 3"}}]}"#.utf8)
        #expect(try TransitousClient.parseDepartures(board).map(\.track) == ["3"])
        let plan = Data(#"""
        {"itineraries":[{"legs":[{"mode":"REGIONAL_RAIL","tripId":"a","displayName":"RE 1",
          "from":{"name":"Dornheim","scheduledTrack":"Gleis 3"},"to":{"name":"Eibental"}}]}]}
        """#.utf8)
        #expect(try TransitousClient.parseRoutes(plan, station: "Dornheim").first?.map(\.track) == ["3"])
    }

    @Test func parsesDepartureBoard() throws {
        let departures = try TransitousClient.parseDepartures(fixture("transitous_stoptimes"))
        #expect(!departures.isEmpty)
        // DELFI and RBN both list Weidenhagen-region trains; each should appear once.
        let keys = departures.map { "\($0.line)|\($0.scheduled?.timeIntervalSince1970 ?? 0)" }
        #expect(Set(keys).count == keys.count)
    }

    @Test func filtersByLineOrNumber() {
        func departure(_ name: String) -> TransitousClient.Departure {
            .init(tripID: name, displayName: name, line: TransitousClient.lineName(from: name), headsign: nil,
                  scheduled: nil, expected: nil, track: nil, cancelled: false, realTime: true)
        }
        let board = [departure("RE80 (4711)"), departure("RE8 (1234)"), departure("S8"), departure("S80")]
        #expect(TransitousClient.filter(board, line: "re 80").map(\.displayName) == ["RE80 (4711)"])
        #expect(TransitousClient.filter(board, line: "S8").map(\.displayName) == ["S8"])
        #expect(TransitousClient.filter(board, line: "4711").map(\.displayName) == ["RE80 (4711)"])
        #expect(TransitousClient.filter(board, line: "").count == 4)
    }

    @Test func linesForChips() {
        func departure(_ line: String, regional: Bool = true) -> TransitousClient.Departure {
            .init(tripID: line, displayName: line, line: line, headsign: nil, scheduled: nil, expected: nil,
                  track: nil, cancelled: false, realTime: true, isRegional: regional)
        }
        let board = ["RE80", "S11", "ICE 649", "S4", "RB38", "S4", "RE2"].map { departure($0, regional: !$0.hasPrefix("ICE")) }
        #expect(TransitousClient.lines(in: board) == ["S4", "S11", "RB38", "RE2", "RE80"])
    }
}

struct MenuTitleTests {
    let now = Date(timeIntervalSince1970: 1_000_000)

    @Test func countdown() {
        #expect(MenuTitle.countdown(to: now.addingTimeInterval(402), from: now) == "6:42")
        #expect(MenuTitle.countdown(to: now.addingTimeInterval(3900), from: now) == "1h 05m")
        #expect(MenuTitle.countdown(to: now.addingTimeInterval(-5), from: now, nowLabel: "jetzt") == "jetzt")
    }

    @Test func title() {
        let stop = Stop(id: "a", name: "Augsburg Hbf", expectedArrival: now.addingTimeInterval(402))
        let status = TrainStatus(provider: "DB", stops: [stop], nextStopID: "a")
        let title = MenuTitle.make(status: status, displaySpeed: 248, isTopSpeed: true, now: now, options: .init())
        #expect(title == "🔥 248 km/h · → Augsburg Hbf 6:42")
    }

    /// Counts down to the estimate, in whole minutes, once the reported time doesn't fit the train's position.
    @Test func estimatedArrival() {
        func estimate(_ minutes: Double, for stopID: String = "a") -> ArrivalEstimate {
            let time = now.addingTimeInterval(minutes * 60)
            return ArrivalEstimate(stopID: stopID, arrival: time, earliest: time.addingTimeInterval(-60), latest: time.addingTimeInterval(120),
                                   fastest: time.addingTimeInterval(-90))
        }
        func title(due: TimeInterval, _ estimate: ArrivalEstimate?) -> String {
            let stop = Stop(id: "a", name: "Augsburg Hbf", expectedArrival: now.addingTimeInterval(due), expectedDeparture: now.addingTimeInterval(due + 120))
            let status = TrainStatus(provider: "DB", stops: [stop], nextStopID: "a")
            return MenuTitle.make(status: status, displaySpeed: 90, isTopSpeed: false, now: now, options: .init(), arrival: estimate)
        }
        #expect(title(due: 402, estimate(17)) == "90 km/h · → Augsburg Hbf ≈ 17′")
        #expect(title(due: 402, estimate(7)) == "90 km/h · → Augsburg Hbf 6:42")
        #expect(title(due: 402, estimate(17, for: "b")) == "90 km/h · → Augsburg Hbf 6:42")
        // Due already, but still on its way.
        #expect(title(due: -60, estimate(9)) == "90 km/h · → Augsburg Hbf ≈ 9′")
        #expect(title(due: -60, nil) == "90 km/h · ● Augsburg Hbf")
    }

    @Test func compactMenuBar() {
        let stop = Stop(id: "a", name: "Oberwald (Main) Flughafen Fernbahnhof", expectedArrival: now.addingTimeInterval(402))
        let status = TrainStatus(provider: "DB", stops: [stop], nextStopID: "a")
        let compact = MenuTitleOptions(stationStyle: .compact, showUnit: false, minutesOnly: true)
        #expect(MenuTitle.make(status: status, displaySpeed: 248, isTopSpeed: false, now: now, options: compact) == "248 · → Oberwald Flugh. 7′")
        #expect(MenuTitle.shorten("Mönchengladbach Hbf", style: .short) == "Mönchenglad…")
        #expect(MenuTitle.shorten("Ulm Hbf", style: .short) == "Ulm Hbf")
        // The ICE portal writes some names without spaces around the parentheses.
        #expect(MenuTitle.shorten("Oberwald(Main)Hbf", style: .compact) == "Oberwald Hbf")
        #expect(MenuTitle.shorten("Freiburg(Breisgau) Hbf", style: .compact) == "Freiburg Hbf")
        #expect(MenuTitle.shorten("Berlin Hauptbahnhof", style: .compact) == "Berlin Hbf")
    }

    @Test func automaticStationNamesShortenOnlyWhenTooWide() {
        let stop = Stop(id: "a", name: "Oberwald (Main) Flughafen Fernbahnhof", expectedArrival: now.addingTimeInterval(402))
        let status = TrainStatus(provider: "DB", stops: [stop], nextStopID: "a")
        // One point per character stands in for the menu bar's font.
        func fitted(_ style: MenuTitleOptions.StationStyle, maxWidth: Double) -> String {
            MenuTitle.fitted(MenuTitleOptions(stationStyle: style), maxWidth: maxWidth, width: { Double($0.count) }) {
                MenuTitle.make(status: status, displaySpeed: 248, isTopSpeed: false, now: now, options: $0)
            }
        }
        #expect(fitted(.automatic, maxWidth: 100) == "248 km/h · → Oberwald (Main) Flughafen Fernbahnhof 6:42")
        #expect(fitted(.automatic, maxWidth: 40) == "248 km/h · → Oberwald Flugh. 6:42")
        #expect(fitted(.automatic, maxWidth: 20) == "248 km/h · → Oberwald Fl… 6:42")
        // A chosen style stays as chosen.
        #expect(fitted(.full, maxWidth: 20) == "248 km/h · → Oberwald (Main) Flughafen Fernbahnhof 6:42")
        #expect(MenuTitle.shorten("Oberwald (Main)", style: .automatic) == "Oberwald (Main)")
    }

    @Test func standingAtStation() {
        let stop = Stop(id: "a", name: "Oberwald", expectedArrival: now.addingTimeInterval(-60), expectedDeparture: now.addingTimeInterval(60))
        let status = TrainStatus(provider: "DB", stops: [stop], nextStopID: "a")
        let title = MenuTitle.make(status: status, displaySpeed: 0, isTopSpeed: false, now: now, options: .init())
        #expect(title == "0 km/h · ● Oberwald")
    }
}

struct StationNameTests {
    @Test(arguments: [
        ("Oberwald (Main) Hauptbahnhof", "Oberwald (Main) Hbf"),
        ("Eschenbrück, Hauptbahnhof", "Eschenbrück Hbf"),
        ("Weidenhagen Hauptbahnhof/ZOB", "Weidenhagen Hbf/ZOB"),
        ("Haselwald-Weidenwald-Weidenwald Bahnhof", "Haselwald-Weidenwald-Weidenwald"),
        ("Groß-Sandheim, Bahnhof", "Groß-Sandheim"),
        ("Zedernhausen/Bahnhof", "Zedernhausen"),
        ("Quellbach, Bahnhof (Süd)", "Quellbach (Süd)"),
        ("Weidenhagen Bahnhof Eschenheim/Nesseltal", "Weidenhagen Eschenheim/Nesseltal"),
        ("Flughafen Gerstwald/Dornberg Bf", "Flughafen Gerstwald/Dornberg"),
        ("Oberwald (Main) Flughafen Fernbahnhof", "Oberwald (Main) Flughafen Fernbahnhof"),
        ("Bahnhof, Mohnstedt", "Bahnhof, Mohnstedt"),
        ("München Hbf", "München Hbf"),
        ("Bahnhof", "Bahnhof"),
    ])
    func tidy(raw: String, expected: String) {
        #expect(StationName.tidy(raw) == expected)
    }

    /// As the open timetable data spells them, and as DB does.
    @Test(arguments: [
        ("S+U Ahornstadt Hauptbahnhof", "Ahornstadt Hbf"),
        ("S Eichenau Bhf (Ahornstadt)", "Ahornstadt-Eichenau"),
        ("S+U Quellenbrunn (Ahornstadt)", "Ahornstadt Quellenbrunn"),
        ("S Buchenweiler Hauptbahnhof", "Buchenweiler Hbf"),
        ("Dornheim Bahnhof Schlosshöhe", "Dornheim-Schlosshöhe"),
        ("Oberwald (Main) Flughafen Fernbahnhof", "Oberwald(M) Flughafen Fernbf"),
        ("Oberwald (Main) Hauptbahnhof", "Oberwald(Main)Hbf"),
    ])
    func sameStation(a: String, b: String) {
        #expect(StationName.same(a, b) && StationName.same(b, a))
    }

    @Test(arguments: [
        ("S+U Ahornstadt Hauptbahnhof", "S Ostbahnhof (Ahornstadt)"),
        ("S Eichenau Bhf (Ahornstadt)", "Eichenau"),
        ("Oberwald (Main) Hbf", "Oberwald (Oder)"),
        ("Oberwald (Main) Flughafen Fernbahnhof", "Oberwald (Main) Flughafen Regionalbahnhof"),
        ("Oberwald (Main) Flughafen Fernbahnhof", "Oberwald(M) Flughafen Regionalbf"),
        // Names that only start with those letters.
        ("Sandheim Hbf", "andheim Hbf"),
        ("Ulmenau", "lmenau"),
    ])
    func otherStation(a: String, b: String) {
        #expect(!StationName.same(a, b))
    }
}

struct LinkTests {
    func links(_ name: String, provider: String = "Transitous") -> [String] {
        TrainStatus(provider: provider, trainName: name).links.map(\.url.absoluteString)
    }

    @Test func longDistance() {
        let urls = links("ICE 503")
        #expect(urls.count == 2)
        #expect(urls[0] == "https://bahn.expert/details/ICE%20503")
        #expect(urls[1] == "https://www.zugfinder.net/de/zug-ICE_503")
    }

    @Test func regionalUsesTrainNumber() {
        #expect(links("RE80 (4711)").first == "https://bahn.expert/details/RE%204711")
        #expect(links("S3").isEmpty)
    }

    @Test func portalComesFirstOnBoard() throws {
        let status = try ICEPortal.parse(status: DemoProvider.resource("demo_db_status"), trip: DemoProvider.resource("demo_db_trip"))
        #expect(status.links.first == TrainLink(kind: .portal("ICE Portal"), url: URL(string: "https://iceportal.de")!))
        #expect(status.links.count == 3)
    }
}

struct CityNameTests {
    @Test func detectsNamesWithoutCity() {
        #expect(StationName.lacksCity("Hauptbahnhof (oben)"))
        #expect(StationName.lacksCity("Hbf"))
        #expect(!StationName.lacksCity("Stuttgart Hbf"))
        #expect(!StationName.lacksCity("Bahnhofstraße"))
    }

    @Test func replacesWithNearbyStationName() async throws {
        let trip = Data(#"{"legs":[{"mode":"HIGHSPEED_RAIL","displayName":"ICE 619","from":{"name":"Fahrstedt Hbf","lat":49.47,"lon":8.46,"departure":"2099-10-06T10:00:00Z"},"to":{"name":"Hauptbahnhof (oben)","lat":48.784,"lon":9.1817,"arrival":"2099-10-06T11:00:00Z"}}]}"#.utf8)
        let geocode = Data(#"[{"name":"Stuttgart Hauptbahnhof"},{"name":"Staatsgalerie"}]"#.utf8)
        let loader: DataLoader = { url in url.path.contains("reverse-geocode") ? geocode : trip }
        let status = try await Transitous(tripID: "x", label: "ICE 619", loader: loader).fetch()
        #expect(status.stops.last?.name == "Stuttgart Hbf")
    }

    /// The shape is nearly all of a trip's data: fetched once, then left out of each update.
    @Test func fetchesTheShapeOnce() async throws {
        let stops = #""from":{"name":"Aheim","lat":50.0,"lon":9.0,"departure":"2099-10-06T10:00:00Z"},"to":{"name":"Beheim","lat":50.1,"lon":9.1,"arrival":"2099-10-06T11:00:00Z"}"#
        let full = Self.trip(points: 5)
        let light = Data(#"{"legs":[{"mode":"HIGHSPEED_RAIL","displayName":"ICE 9",\#(stops),"legGeometry":{"points":"","precision":6}}]}"#.utf8)
        let asked = Asked()
        let loader: DataLoader = { url in
            let shape = url.query?.contains("detailedLegs=false") != true
            await asked.append(shape)
            return shape ? full : light
        }
        let provider = Transitous(tripID: "shape-once", label: "ICE 9", loader: loader)
        let first = try await provider.fetch()
        let second = try await provider.fetch()
        // A new lookup after a network change doesn't need it again either.
        let third = try await Transitous(tripID: "shape-once", label: "ICE 9", loader: loader).fetch()
        #expect(await asked.shapes == [true, false, false])
        #expect(first.route != nil)
        #expect(second.route == first.route)
        #expect(third.route == first.route)
    }

    /// At times Transitous has no shape for a trip and sends a line from stop to stop; minutes later it has one.
    @Test func asksForTheShapeUntilThereIsOne() async throws {
        let asked = Asked()
        let provider = Transitous(tripID: "shape-later", label: "ICE 9") { url in
            await asked.append(url.query?.contains("detailedLegs=false") != true)
            return Self.trip(points: await asked.points)
        }
        for _ in 0..<2 { #expect(try await provider.fetch().route?.points.count == 2) }
        await asked.set(points: 21)
        for _ in 0..<2 { #expect(try await provider.fetch().route?.points.count == 21) }
        #expect(await asked.shapes == [true, true, true, false])
    }

    /// The line for a train read from its portal is looked up once, so it has to be the real one.
    @Test func aStraightLineIsNotATrack() async throws {
        let straight = Transitous(tripID: "track-straight", label: "ICE 9") { _ in Self.trip(points: 2) }
        #expect(try await straight.track() == nil)
        let shaped = Transitous(tripID: "track-shaped", label: "ICE 9") { _ in Self.trip(points: 21) }
        #expect(try await shaped.track()?.points.count == 21)
    }

    /// A trip between two stops, its line with this many points; 2 is straight from stop to stop.
    static func trip(points: Int) -> Data {
        let line = Route.encode((0..<points).map { index in
            let part = Double(index) / Double(points - 1) / 10
            return Coordinate(latitude: 50 + part, longitude: 9 + part)
        }).replacingOccurrences(of: #"\"#, with: #"\\"#)
        return Data(#"""
        {"legs":[{"mode":"HIGHSPEED_RAIL","displayName":"ICE 9",
          "from":{"name":"Aheim","lat":50.0,"lon":9.0,"departure":"2099-10-06T10:00:00Z"},
          "to":{"name":"Beheim","lat":50.1,"lon":9.1,"arrival":"2099-10-06T11:00:00Z"},
          "legGeometry":{"points":"\#(line)","precision":5}}]}
        """#.utf8)
    }

    @Test func connectionsRefreshWithoutTheShape() {
        #expect(Transitous.tripURL("t", shape: false).query?.contains("detailedLegs=false") == true)
        #expect(Transitous.tripURL("t", shape: true).query?.contains("detailedLegs") == false)
    }
}

private actor Asked {
    var shapes: [Bool] = []
    /// How many points the line has in the answers.
    var points = 2
    func append(_ shape: Bool) { shapes.append(shape) }
    func set(points: Int) { self.points = points }
}
