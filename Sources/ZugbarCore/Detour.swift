import Foundation

/// The quickest way along the bundled tracks, for a train that left the line its timetable has: diverted, it can be
/// kilometers off, and only the tracks tell how far it still has to go.
enum Detour {
    /// Meters around a track's end where another track counts as joined to it.
    private static let joint = 12.0
    /// Trains don't turn on the spot: degrees between one track and the next.
    private static let sharpestTurn = 40.0

    /// To within a few hundred meters of `to`, going `heading` if known. `nil` when the tracks don't lead there.
    static func find(from: Coordinate, heading: Double?, to: Coordinate, in bundle: TrackBundle) -> Route? {
        let apart = from.distance(to: to)
        guard apart >= 1, apart <= 250 else { return nil }
        // Tracks bend away from the straight line; far out they don't lead anywhere useful.
        let margin = 10 + apart * 0.25
        let dLat = margin / 111, dLon = margin / (111 * cos(from.latitude * .pi / 180))
        let tracks = bundle.tracks(
            south: min(from.latitude, to.latitude) - dLat, west: min(from.longitude, to.longitude) - dLon,
            north: max(from.latitude, to.latitude) + dLat, east: max(from.longitude, to.longitude) + dLon
        )
        return Net(tracks)?.quickest(from: from, heading: heading, to: to)
    }

    /// The tracks of an area with their nodes in meters around its corner. A piece of track goes by its first node.
    private struct Net {
        /// On a track at `node`, going up or down its nodes.
        struct State: Hashable {
            var node: Int
            var up: Bool
        }

        /// Onto another track, along `piece` from `start` to `end`, 0...1.
        struct Link {
            let state: State
            let meters: Double
            let piece: Int
            let start, end: Double
        }

        struct Cell: Hashable { let x, y: Int }

        private var coordinates: [Coordinate] = []
        private var trackOf: [Int] = []
        /// m/s per track.
        private let speeds: [Double]
        private let origin: Coordinate
        private let scaleX: Double
        private var x: [Double] = [], y: [Double] = []
        /// Pieces in cells of a kilometer.
        private var cells: [Cell: [Int]] = [:]
        private var links: [State: [Link]] = [:]

        init?(_ tracks: [TrackLimit]) {
            guard let origin = tracks.first?.nodes.first else { return nil }
            self.origin = origin
            scaleX = 111_320 * cos(origin.latitude * .pi / 180)
            speeds = tracks.map { Double(min(max($0.maxspeed, 30), 250)) / 3.6 }
            var ends: [(end: Int, inner: Int)] = []
            for (index, track) in tracks.enumerated() where track.nodes.count >= 2 {
                let first = coordinates.count
                coordinates += track.nodes
                trackOf += Array(repeating: index, count: track.nodes.count)
                ends += [(first, first + 1), (coordinates.count - 1, coordinates.count - 2)]
            }
            for coordinate in coordinates {
                let point = flat(coordinate)
                x.append(point.x)
                y.append(point.y)
            }
            for a in coordinates.indices.dropLast() where trackOf[a] == trackOf[a + 1] {
                let steps = Int(max(abs(x[a + 1] - x[a]), abs(y[a + 1] - y[a])) / 500) + 1
                let passed = Set((0...steps).map { step in
                    let t = Double(step) / Double(steps)
                    return cell(x[a] + (x[a + 1] - x[a]) * t, y[a] + (y[a + 1] - y[a]) * t)
                })
                for cell in passed { cells[cell, default: []].append(a) }
            }
            for (end, inner) in ends { join(end, inner: inner) }
        }

        private func flat(_ coordinate: Coordinate) -> (x: Double, y: Double) {
            ((coordinate.longitude - origin.longitude) * scaleX, (coordinate.latitude - origin.latitude) * 111_200)
        }

        private func cell(_ x: Double, _ y: Double) -> Cell {
            Cell(x: Int((x / 1000).rounded(.down)), y: Int((y / 1000).rounded(.down)))
        }

        private func near(_ point: (x: Double, y: Double), reach: Double) -> Set<Int> {
            var found = Set<Int>()
            for dx in -1...1 {
                for dy in -1...1 { found.formUnion(cells[cell(point.x + Double(dx) * reach, point.y + Double(dy) * reach)] ?? []) }
            }
            return found
        }

        /// Where a point lies along a piece, 0...1, and how many meters off it.
        private func project(_ point: (x: Double, y: Double), on a: Int) -> (t: Double, offset: Double) {
            let dx = x[a + 1] - x[a], dy = y[a + 1] - y[a]
            let length = dx * dx + dy * dy
            let t = length > 0 ? min(max(((point.x - x[a]) * dx + (point.y - y[a]) * dy) / length, 0), 1) : 0
            let ox = point.x - x[a] - dx * t, oy = point.y - y[a] - dy * t
            return (t, (ox * ox + oy * oy).squareRoot())
        }

        private func bearing(_ a: Int, _ b: Int) -> Double { atan2(x[b] - x[a], y[b] - y[a]) * 180 / .pi }

        private func meters(_ a: Int, _ b: Int) -> Double {
            ((x[a] - x[b]) * (x[a] - x[b]) + (y[a] - y[b]) * (y[a] - y[b])).squareRoot()
        }

        /// Joins a track's end to the tracks it touches, both ways: a switch often lies in the middle of the other track.
        private mutating func join(_ end: Int, inner: Int) {
            let out = bearing(inner, end)
            // Leaving this track it goes on in the direction it came; coming in, the other way around.
            let leaving = State(node: end, up: end > inner), entering = State(node: end, up: end < inner)
            for a in near((x[end], y[end]), reach: joint) where trackOf[a] != trackOf[end] {
                let (t, offset) = project((x[end], y[end]), on: a)
                guard offset <= joint else { continue }
                let piece = meters(a, a + 1)
                if Heading.angle(between: out, and: bearing(a, a + 1)) < sharpestTurn {
                    links[leaving, default: []].append(Link(state: State(node: a + 1, up: true), meters: piece * (1 - t), piece: a, start: t, end: 1))
                    links[State(node: a + 1, up: false), default: []].append(Link(state: entering, meters: piece * (1 - t), piece: a, start: 1, end: t))
                }
                if Heading.angle(between: out, and: bearing(a + 1, a)) < sharpestTurn {
                    links[leaving, default: []].append(Link(state: State(node: a, up: false), meters: piece * t, piece: a, start: t, end: 0))
                    links[State(node: a, up: true), default: []].append(Link(state: entering, meters: piece * t, piece: a, start: 0, end: t))
                }
            }
        }

        func quickest(from: Coordinate, heading: Double?, to: Coordinate) -> Route? {
            let start = flat(from), target = flat(to)
            var best: [State: Double] = [:]
            var before: [State: State] = [:]
            var done = Set<State>()
            var queue = Heap()
            func reach(_ state: State, _ time: Double, from previous: State?) {
                guard time < best[state] ?? .infinity else { return }
                best[state] = time
                before[state] = previous
                let dx = x[state.node] - target.x, dy = y[state.node] - target.y
                queue.push(state, time + (dx * dx + dy * dy).squareRoot() / (250 / 3.6))
            }
            for a in near(start, reach: 200) {
                let (t, offset) = project(start, on: a)
                guard offset <= 200 else { continue }
                let piece = meters(a, a + 1), speed = speeds[trackOf[a]]
                // Parallel tracks are all possible; the closest one a little more so.
                let doubt = offset / 10
                if heading.map({ Heading.angle(between: $0, and: bearing(a, a + 1)) < 60 }) ?? true {
                    reach(State(node: a + 1, up: true), piece * (1 - t) / speed + doubt, from: nil)
                }
                if heading.map({ Heading.angle(between: $0, and: bearing(a + 1, a)) < 60 }) ?? true {
                    reach(State(node: a, up: false), piece * t / speed + doubt, from: nil)
                }
            }
            while let state = queue.pop() {
                guard done.insert(state).inserted, let time = best[state] else { continue }
                let track = trackOf[state.node]
                let next = state.node + (state.up ? 1 : -1)
                if trackOf.indices.contains(next), trackOf[next] == track {
                    let piece = min(state.node, next)
                    if let t = passes(target, piece, from: 0, to: 1) { return route(from: from, to: state, before, piece, t) }
                    reach(State(node: next, up: state.up), time + meters(state.node, next) / speeds[track], from: state)
                }
                for link in links[state] ?? [] {
                    if let t = passes(target, link.piece, from: link.start, to: link.end) { return route(from: from, to: state, before, link.piece, t) }
                    reach(link.state, time + link.meters / speeds[trackOf[link.piece]], from: state)
                }
            }
            return nil
        }

        /// Where a stop lies on a stretch of a piece, if it does. Station coordinates are often at the building.
        private func passes(_ point: (x: Double, y: Double), _ piece: Int, from start: Double, to end: Double) -> Double? {
            let (t, offset) = project(point, on: piece)
            return offset < 250 && t >= min(start, end) && t <= max(start, end) ? t : nil
        }

        private func route(from: Coordinate, to last: State, _ before: [State: State], _ piece: Int, _ t: Double) -> Route? {
            let path = sequence(first: last) { before[$0] }.map { coordinates[$0.node] }.reversed()
            let a = coordinates[piece], b = coordinates[piece + 1]
            let end = Coordinate(latitude: a.latitude + (b.latitude - a.latitude) * t, longitude: a.longitude + (b.longitude - a.longitude) * t)
            let route = Route(points: [from] + path + [end])
            return route.length > 0 ? route : nil
        }
    }

    /// The states to look at next, soonest first.
    private struct Heap {
        private var items: [(state: Net.State, time: Double)] = []

        mutating func push(_ state: Net.State, _ time: Double) {
            items.append((state, time))
            var child = items.count - 1
            while child > 0, items[child].time < items[(child - 1) / 2].time {
                items.swapAt(child, (child - 1) / 2)
                child = (child - 1) / 2
            }
        }

        mutating func pop() -> Net.State? {
            guard let first = items.first else { return nil }
            items.swapAt(0, items.count - 1)
            items.removeLast()
            var parent = 0
            while true {
                let left = 2 * parent + 1
                guard left < items.count else { break }
                let child = left + 1 < items.count && items[left + 1].time < items[left].time ? left + 1 : left
                guard items[child].time < items[parent].time else { break }
                items.swapAt(parent, child)
                parent = child
            }
            return first.state
        }
    }
}
