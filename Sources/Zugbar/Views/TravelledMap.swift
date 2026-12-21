import MapKit
import SwiftUI
import ZugbarCore

/// Every trip with a path as lines on one map, stronger where ridden more often. Fits all of them; the user can
/// pan and zoom from there.
struct TravelledMap: NSViewRepresentable {
    let network: TravelledNetwork
    /// What sheets cover along the edges.
    var covered = EdgeInsets()

    /// Ridden once, a few times, and often.
    static let looks: [(width: CGFloat, opacity: Double)] = [(2, 0.6), (3.5, 0.8), (5, 1)]

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> MKMapView {
        // A size from the start: fitting the lines needs one.
        let map = FittingMapView(frame: NSRect(x: 0, y: 0, width: 900, height: 640))
        let configuration = MKStandardMapConfiguration(emphasisStyle: .muted)
        configuration.pointOfInterestFilter = .excludingAll
        map.preferredConfiguration = configuration
        map.isPitchEnabled = false
        map.isRotateEnabled = false
        map.showsZoomControls = true
        map.delegate = context.coordinator
        map.resized = { [weak map, weak coordinator = context.coordinator] in if let map { coordinator?.fit(map) } }
        return map
    }

    func updateNSView(_ map: MKMapView, context: Context) {
        guard context.coordinator.shown != network || context.coordinator.covered != covered else { return }
        context.coordinator.covered = covered
        context.coordinator.shown = network
        map.removeOverlays(map.overlays)
        // One overlay per strength, weakest first so the often ridden lines end up on top.
        let overlays = network.lines.enumerated().compactMap { strength, lines -> MKMultiPolyline? in
            guard !lines.isEmpty else { return nil }
            let overlay = MKMultiPolyline(lines.map { line in
                MKPolyline(coordinates: line.map(CLLocationCoordinate2D.init), count: line.count)
            })
            overlay.title = String(strength)
            return overlay
        }
        map.addOverlays(overlays)
        context.coordinator.bounds = overlays.reduce(MKMapRect.null) { $0.union($1.boundingMapRect) }
        context.coordinator.fit(map)
    }

    @MainActor
    final class Coordinator: NSObject, MKMapViewDelegate {
        var shown: TravelledNetwork?
        var covered = EdgeInsets()
        var bounds = MKMapRect.null

        func fit(_ map: MKMapView) {
            guard !bounds.isNull else { return }
            map.setVisibleMapRect(bounds, edgePadding: map.padding(for: covered, margin: 32), animated: false)
        }

        func mapView(_ mapView: MKMapView, rendererFor overlay: any MKOverlay) -> MKOverlayRenderer {
            guard let lines = overlay as? MKMultiPolyline else { return MKOverlayRenderer(overlay: overlay) }
            let look = TravelledMap.looks[min(lines.title.flatMap(Int.init) ?? 0, 2)]
            let renderer = MKMultiPolylineRenderer(multiPolyline: lines)
            renderer.strokeColor = NSColor.controlAccentColor.withAlphaComponent(look.opacity)
            renderer.lineWidth = look.width
            renderer.lineJoin = .round
            renderer.lineCap = .round
            return renderer
        }
    }
}

/// Made-up trips for demo mode: the demo train's line, some of it ridden more than once.
enum DemoTrips {
    @MainActor static let log: TripLog = {
        guard let points = DemoProvider.route?.points, points.count > 10 else { return TripLog() }
        let start = Date(timeIntervalSince1970: 1_781_272_800)
        func trip(_ day: Int, _ train: String, _ from: String, _ to: String, _ part: ClosedRange<Double>, top: Int, delay: Int) -> Trip {
            let line = Array(points[Int(part.lowerBound * Double(points.count - 1))...Int(part.upperBound * Double(points.count - 1))])
            let distance = zip(line, line.dropFirst()).reduce(0) { $0 + $1.0.distance(to: $1.1) }
            let begin = start.addingTimeInterval(Double(day) * 86400)
            return Trip(train: train, from: from, to: to, start: begin, end: begin.addingTimeInterval(distance / 150 * 3600),
                        distance: distance, topSpeed: top, arrivalDelay: delay, path: TripPath(lines: [line]))
        }
        return TripLog(trips: [
            trip(0, "ICE 503", "Berlin Hbf", "München Hbf", 0...1, top: 283, delay: 3),
            trip(-9, "ICE 1001", "Berlin Hbf", "Nürnberg Hbf", 0...0.72, top: 297, delay: 0),
            trip(-16, "ICE 505", "Halle (Saale) Hbf", "Nürnberg Hbf", 0.28...0.72, top: 291, delay: 12),
            trip(-23, "ICE 1005", "Halle (Saale) Hbf", "Erfurt Hbf", 0.28...0.42, top: 268, delay: 1),
            trip(-30, "ICE 507", "Halle (Saale) Hbf", "Erfurt Hbf", 0.28...0.42, top: 271, delay: 0),
            trip(-37, "ICE 1003", "Halle (Saale) Hbf", "Erfurt Hbf", 0.28...0.42, top: 265, delay: 4),
            // Recorded before paths were kept: listed, but not on the map.
            Trip(train: "RE 1", from: "Nürnberg Hbf", to: "Regensburg Hbf", start: start.addingTimeInterval(-44 * 86400),
                 end: start.addingTimeInterval(-44 * 86400 + 3900), distance: 101, topSpeed: 158, arrivalDelay: 2),
        ])
    }()
}
