import AppKit
import SwiftUI
import ZugbarCore

/// All trains on the move in one view over the map. As annotations, more than a thousand of them,
/// MapKit got so busy that the map itself stayed empty.
final class TrainsView: NSView {
    /// Where a place is in this view, and how large the picture under it is.
    var point: (Coordinate) -> NSPoint = { _ in .zero }
    var metersPerPoint: () -> Double? = { nil }
    var select: (LiveTrain?) -> Void = { _ in }
    var trains: [LiveTrain] = [] { didSet { place(); schedule() } }
    var chosen: LiveTrain.ID? { didSet { if chosen != oldValue { place() } } }
    private var places: [(train: LiveTrain, place: Coordinate)] = []
    private var timer: Timer?

    override var isFlipped: Bool { true }

    // MARK: Moving

    /// As often as a fast train crosses about a point: once a second up close, seldom from far away.
    func schedule() {
        timer?.invalidate()
        timer = nil
        guard !trains.isEmpty, let metersPerPoint = metersPerPoint() else { return }
        let interval = min(max(metersPerPoint / 60, 1), 10)
        timer = .scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.window?.occlusionState.contains(.visible) == true else { return }
                self.place()
            }
        }
        timer?.tolerance = interval / 4
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { timer?.invalidate() } else { schedule() }
    }

    /// Where each is by now.
    private func place() {
        let now = Date()
        places = trains.compactMap { train in train.position(at: now).map { (train, $0) } }
            // Late ones on top of the others.
            .sorted { $0.train.delayMinutes < $1.train.delayMinutes }
        needsDisplay = true
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard !places.isEmpty else { return }
        let area = bounds.insetBy(dx: -60, dy: -20)
        // Close enough for the names to have room.
        let showsNames = metersPerPoint().map { $0 < 220 } ?? false
        var last: (train: LiveTrain, point: NSPoint)?
        for (train, place) in places {
            let point = point(place)
            guard area.contains(point) else { continue }
            if train.id == chosen { last = (train, point); continue }
            showsNames ? drawName(train, at: point, isChosen: false) : drawDot(train, at: point, radius: 4.5)
        }
        // Its name beside it, clear of the line it's on.
        if let last {
            drawDot(last.train, at: last.point, radius: 7)
            drawName(last.train, at: NSPoint(x: last.point.x, y: last.point.y - (last.point.y < 40 ? -20 : 20)), isChosen: true)
        }
    }

    private func color(_ train: LiveTrain) -> NSColor {
        switch Tone.delay(train.delayMinutes) {
        case .bad: .systemRed
        case .warning: .systemOrange
        default: .controlAccentColor
        }
    }

    private func drawDot(_ train: LiveTrain, at point: NSPoint, radius: CGFloat) {
        let box = NSRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2)
        NSColor.white.setFill()
        NSBezierPath(ovalIn: box).fill()
        color(train).setFill()
        let ring = radius < 5 ? 1.0 : 2
        NSBezierPath(ovalIn: box.insetBy(dx: ring, dy: ring)).fill()
    }

    private func drawName(_ train: LiveTrain, at point: NSPoint, isChosen: Bool) {
        let text = NSAttributedString(string: train.name, attributes: [
            .font: NSFont.systemFont(ofSize: isChosen ? 12 : 10, weight: .semibold), .foregroundColor: NSColor.white,
        ])
        let size = text.size(), box = NSRect(x: point.x - size.width / 2 - 7, y: point.y - size.height / 2 - 3, width: size.width + 14, height: size.height + 6)
        NSColor.white.setFill()
        NSBezierPath(roundedRect: box, xRadius: box.height / 2, yRadius: box.height / 2).fill()
        color(train).setFill()
        let inner = box.insetBy(dx: isChosen ? 2 : 1, dy: isChosen ? 2 : 1)
        NSBezierPath(roundedRect: inner, xRadius: inner.height / 2, yRadius: inner.height / 2).fill()
        text.draw(at: NSPoint(x: box.minX + 7, y: box.minY + 3))
    }

    // MARK: Clicking

    private func train(at spot: NSPoint) -> LiveTrain? {
        let near = places.map { (train: $0.train, distance: { hypot($0.x - spot.x, $0.y - spot.y) }(point($0.place))) }.min { $0.distance < $1.distance }
        return near.flatMap { $0.distance < 13 ? $0.train : nil }
    }

    /// Everything but a click on a train is for what's under it.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let kind = NSApp.currentEvent?.type, kind == .leftMouseDown || kind == .leftMouseUp, let superview else { return nil }
        return train(at: convert(point, from: superview)) == nil ? nil : self
    }

    override func mouseDown(with event: NSEvent) {
        let train = train(at: convert(event.locationInWindow, from: nil))
        select(train?.id == chosen ? nil : train)
    }
}
