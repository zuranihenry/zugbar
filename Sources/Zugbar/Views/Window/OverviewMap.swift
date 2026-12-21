import MapKit
import SwiftUI
import ZugbarCore

/// A map for looking around: a planned way with its stops, or every train on the move. Fits what it's given once;
/// from there it's the user's to pan and zoom.
struct OverviewMap: NSViewRepresentable {
    struct Place: Equatable {
        var name: String
        var coordinate: Coordinate
        /// Where the way starts, ends or changes trains.
        var isMain: Bool
    }

    var lines: [[Coordinate]] = []
    var places: [Place] = []
    var trains: [LiveTrain] = []
    var selected: LiveTrain?
    var covered = EdgeInsets()
    var select: (LiveTrain?) -> Void = { _ in }

    /// Germany and a little around it, for when there's nothing to fit.
    fileprivate static let start = MKMapRect(Coordinate(latitude: 55, longitude: 5.5), Coordinate(latitude: 47.2, longitude: 15.2))

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> MKMapView {
        // A size from the start: fitting needs one.
        let map = FittingMapView(frame: NSRect(x: 0, y: 0, width: 900, height: 640))
        let configuration = MKStandardMapConfiguration(emphasisStyle: .muted)
        configuration.pointOfInterestFilter = .excludingAll
        map.preferredConfiguration = configuration
        map.isPitchEnabled = false
        map.isRotateEnabled = false
        map.delegate = context.coordinator
        context.coordinator.map = map
        context.coordinator.addTrains(to: map)
        map.resized = { [weak coordinator = context.coordinator] in coordinator?.fit() }
        return map
    }

    static func dismantleNSView(_ map: MKMapView, coordinator: Coordinator) { coordinator.stop() }

    func updateNSView(_ map: MKMapView, context: Context) {
        let coordinator = context.coordinator
        coordinator.select = select
        let isResized = coordinator.covered != covered
        coordinator.covered = covered
        if coordinator.lines != lines || coordinator.places != places {
            coordinator.show(lines, places, on: map)
            coordinator.fits = false
        }
        coordinator.show(trains)
        coordinator.choose(selected, on: map)
        if !coordinator.fits || isResized { coordinator.fit() }
    }

    @MainActor
    final class Coordinator: NSObject, MKMapViewDelegate {
        fileprivate weak var map: MKMapView?
        fileprivate var lines: [[Coordinate]] = []
        fileprivate var places: [Place] = []
        fileprivate var covered = EdgeInsets()
        fileprivate var fits = false
        fileprivate var isTouched = false
        fileprivate var select: (LiveTrain?) -> Void = { _ in }
        private var isFitting = false
        private let trains = TrainsView()
        private var chosenLine: MKPolyline?
        private var chosenStretch: [Coordinate]?

        /// Everything given in what isn't covered, unless the user has moved the map since.
        fileprivate func fit() {
            guard let map, map.bounds.width > 100, !isTouched || !fits else { return }
            fits = true
            isTouched = false
            isFitting = true
            defer { isFitting = false }
            let points = lines.flatMap { $0 } + places.map(\.coordinate)
            let rect = points.reduce(MKMapRect.null) { $0.union(MKMapRect($1, $1)) }
            map.setVisibleMapRect(rect.isNull ? OverviewMap.start : rect, edgePadding: map.padding(for: covered, margin: 40), animated: false)
        }

        fileprivate func addTrains(to map: MKMapView) {
            trains.frame = map.bounds
            trains.autoresizingMask = [.width, .height]
            // The map's own conversion: its visible rect leaves out what the column covers.
            trains.point = { [weak map] in map?.convert(CLLocationCoordinate2D($0), toPointTo: map) ?? .zero }
            trains.metersPerPoint = { [weak map] in
                guard let map, map.bounds.width > 0 else { return nil }
                return map.visibleMapRect.width / map.bounds.width / MKMapPointsPerMeterAtLatitude(map.region.center.latitude)
            }
            trains.select = { [weak self] in self?.select($0) }
            map.addSubview(trains)
        }

        fileprivate func stop() { trains.trains = [] }

        fileprivate func show(_ lines: [[Coordinate]], _ places: [Place], on map: MKMapView) {
            self.lines = lines
            self.places = places
            isTouched = false
            map.removeOverlays(map.overlays.filter { $0 !== chosenLine })
            map.removeAnnotations(map.annotations.filter { $0 is PlaceMarker })
            map.addOverlays(lines.map { MKPolyline(coordinates: $0.map(CLLocationCoordinate2D.init), count: $0.count) })
            map.addAnnotations(places.map(PlaceMarker.init))
        }

        fileprivate func show(_ trains: [LiveTrain]) {
            if trains != self.trains.trains { self.trains.trains = trains }
        }

        fileprivate func choose(_ train: LiveTrain?, on map: MKMapView) {
            let isNew = train?.id != trains.chosen, stretch = train?.stretch?.points
            // The same train between its next two stops still needs its new line.
            guard isNew || stretch != chosenStretch else { return }
            trains.chosen = train?.id
            chosenStretch = stretch
            if let chosenLine { map.removeOverlay(chosenLine) }
            chosenLine = stretch.map { MKPolyline(coordinates: $0.map(CLLocationCoordinate2D.init), count: $0.count) }
            if let chosenLine { map.addOverlay(chosenLine) }
            // Chosen from the list, it may be anywhere.
            guard isNew, let position = train?.position(at: Date()) else { return }
            let point = map.convert(CLLocationCoordinate2D(position), toPointTo: map)
            let free = NSRect(x: covered.leading, y: map.isFlipped ? covered.top : covered.bottom,
                              width: map.bounds.width - covered.leading - covered.trailing,
                              height: map.bounds.height - covered.top - covered.bottom).insetBy(dx: 30, dy: 30)
            if !free.contains(point) { map.setCenter(CLLocationCoordinate2D(position), animated: true) }
        }

        func mapViewDidChangeVisibleRegion(_ mapView: MKMapView) { trains.needsDisplay = true }

        func mapView(_ mapView: MKMapView, regionDidChangeAnimated animated: Bool) {
            if !isFitting, !mapView.inLiveResize, NSApp.currentEvent.map({ [.leftMouseDragged, .leftMouseUp, .scrollWheel, .magnify].contains($0.type) }) == true { isTouched = true }
            trains.schedule()
        }

        // MARK: Drawing

        func mapView(_ mapView: MKMapView, rendererFor overlay: any MKOverlay) -> MKOverlayRenderer {
            guard let line = overlay as? MKPolyline else { return MKOverlayRenderer(overlay: overlay) }
            let renderer = MKPolylineRenderer(polyline: line)
            renderer.strokeColor = .controlAccentColor
            renderer.lineWidth = line === chosenLine ? 3 : 5
            renderer.lineCap = .round
            renderer.lineJoin = .round
            return renderer
        }

        func mapView(_ mapView: MKMapView, viewFor annotation: any MKAnnotation) -> MKAnnotationView? {
            guard let place = annotation as? PlaceMarker else { return nil }
            let view = MKAnnotationView(annotation: annotation, reuseIdentifier: nil)
            let size: CGFloat = place.isMain ? 13 : 8
            view.image = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
                NSColor.controlAccentColor.setFill()
                NSBezierPath(ovalIn: rect).fill()
                NSColor.white.setFill()
                NSBezierPath(ovalIn: rect.insetBy(dx: size * 0.24, dy: size * 0.24)).fill()
                return true
            }
            view.toolTip = place.title
            view.displayPriority = .required
            view.collisionMode = .none
            if place.isMain, let name = place.title { view.addSubview(PlaceLabel(name, above: size)) }
            return view
        }

    }
}

/// Tells when there's another amount of room for what it shows, by its size or by what lies over its edges.
final class FittingMapView: MKMapView {
    var resized: () -> Void = {}
    private var room: (size: NSSize, insets: NSEdgeInsets)?

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        check()
    }

    override func layout() {
        super.layout()
        check()
    }

    private func check() {
        let now = (size: frame.size, insets: safeAreaInsets)
        guard now.size.width > 0, now.size.height > 0 else { return }
        if let room, room.size == now.size, NSEdgeInsetsEqual(room.insets, now.insets) { return }
        room = now
        DispatchQueue.main.async { [weak self] in self?.resized() }
    }
}

extension MKMapView {
    /// Moves up the map's own logo, which would otherwise stick out from under what lies over the lower edge.
    func keepsClear(of covered: EdgeInsets) {
        let inherited = safeAreaInsets.bottom - additionalSafeAreaInsets.bottom
        additionalSafeAreaInsets.bottom = max(covered.bottom - inherited, 0)
    }

    /// The padding that keeps something clear of what covers the map. The map stays clear of its safe area by itself.
    func padding(for covered: EdgeInsets, margin: CGFloat = 0) -> NSEdgeInsets {
        let own = safeAreaInsets
        return NSEdgeInsets(top: max(covered.top - own.top, 0) + margin, left: max(covered.leading - own.left, 0) + margin,
                            bottom: max(covered.bottom - own.bottom, 0) + margin, right: max(covered.trailing - own.right, 0) + margin)
    }
}

private extension MKMapRect {
    init(_ a: Coordinate, _ b: Coordinate) {
        let (a, b) = (MKMapPoint(CLLocationCoordinate2D(a)), MKMapPoint(CLLocationCoordinate2D(b)))
        self.init(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
    }
}

private final class PlaceMarker: NSObject, MKAnnotation {
    let coordinate: CLLocationCoordinate2D
    let title: String?
    let isMain: Bool

    init(_ place: OverviewMap.Place) {
        coordinate = CLLocationCoordinate2D(place.coordinate)
        title = place.name
        isMain = place.isMain
    }
}

/// A station's name on a small plate over its dot.
private final class PlaceLabel: NSView {
    init(_ name: String, above size: CGFloat) {
        let label = NSTextField(labelWithString: name)
        label.font = .systemFont(ofSize: 11, weight: .semibold)
        label.sizeToFit()
        let width = label.frame.width + 12, height: CGFloat = 19
        super.init(frame: NSRect(x: (size - width) / 2, y: size + 3, width: width, height: height))
        wantsLayer = true
        layer?.cornerRadius = height / 2
        label.setFrameOrigin(NSPoint(x: 6, y: (height - label.frame.height) / 2))
        addSubview(label)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func updateLayer() { layer?.backgroundColor = NSColor.windowBackgroundColor.withAlphaComponent(0.88).cgColor }
    override var wantsUpdateLayer: Bool { true }
}
