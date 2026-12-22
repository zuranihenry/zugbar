import SwiftUI

/// Liquid Glass on macOS 26 and later, the regular look before.
/// Settings → Debug → "Classic design" forces the regular look for comparison.
private struct GlassStyle<S: Shape>: ViewModifier {
    let shape: S
    var tint: Color?
    var interactive = false
    var fallback = AnyShapeStyle(.regularMaterial)
    @AppStorage("classicDesign") private var classicDesign = false

    func body(content: Content) -> some View {
        #if compiler(>=6.2) // Liquid Glass needs the macOS 26 SDK (Xcode 26)
        if #available(macOS 26, *), !classicDesign {
            content.glassEffect(.regular.tint(tint).interactive(interactive), in: shape)
        } else {
            content.background(fallback, in: shape)
        }
        #else
        content.background(fallback, in: shape)
        #endif
    }
}

/// In classic mode the popover gets the vibrant material popovers had before macOS 26.
struct ClassicBackground: ViewModifier {
    @AppStorage("classicDesign") private var classicDesign = false
    /// Set by `--screenshots`: the material renders a flat gray offscreen, so use the window color instead.
    @AppStorage("solidBackground") private var solidBackground = false

    func body(content: Content) -> some View {
        if solidBackground {
            content.background(Color(nsColor: .windowBackgroundColor))
        } else if classicDesign {
            content.background(VisualEffect().ignoresSafeArea())
        } else {
            content
        }
    }
}

private struct VisualEffect: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .popover
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

extension View {
    /// Floats over a map or a window's content.
    func glass(in shape: some Shape, tint: Color? = nil, interactive: Bool = false) -> some View {
        modifier(GlassStyle(shape: shape, tint: tint, interactive: interactive))
    }

    /// A panel of glass, like the sheet over the map.
    func glassSheet(cornerRadius: CGFloat = 22) -> some View {
        // Toned down towards the window's color: a colorful map under it would leave small text without contrast.
        glass(in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous), tint: Color(nsColor: .windowBackgroundColor).opacity(0.4))
    }

    /// A segmented control as wide as there's room, which it was by itself before macOS 26.
    @ViewBuilder
    func fillsWidth() -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26, *) { buttonSizing(.flexible) } else { self }
        #else
        self
        #endif
    }

    /// Something to press on a sheet: a fill, since glass doesn't go on glass.
    func pressable(selected: Bool = false) -> some View {
        background(selected ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.quaternary), in: Capsule())
            .foregroundStyle(selected ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
            .contentShape(Capsule())
    }
}

/// The button with words, one size everywhere. In color only when there's something to decide.
struct TextButtonStyle: ButtonStyle {
    var isProminent = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let isTinted = isProminent && isEnabled
        configuration.label
            .fontWeight(.medium)
            .lineLimit(1)
            .padding(.horizontal, 14)
            .frame(height: 30)
            .foregroundStyle(isTinted ? AnyShapeStyle(.white) : isEnabled ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
            .background(isTinted ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.quaternary), in: Capsule())
            .opacity(configuration.isPressed ? 0.7 : 1)
            .contentShape(Capsule())
    }
}

/// Small choices in a row: times, lines, stations.
struct ChipStyle: ButtonStyle {
    var selected = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.callout.weight(.medium))
            .lineLimit(1)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .pressable(selected: selected)
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

/// Side by side, and on another line once there's no more room.
struct WrappingRow: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let places = places(in: proposal.width ?? .infinity, subviews)
        return CGSize(width: places.map(\.maxX).max() ?? 0, height: places.map(\.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, place) in zip(subviews, places(in: bounds.width, subviews)) {
            view.place(at: CGPoint(x: bounds.minX + place.minX, y: bounds.minY + place.minY), proposal: ProposedViewSize(place.size))
        }
    }

    private func places(in width: CGFloat, _ subviews: Subviews) -> [CGRect] {
        var places: [CGRect] = []
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            var origin = places.last.map { CGPoint(x: $0.maxX + spacing, y: $0.minY) } ?? .zero
            if origin.x > 0, origin.x + size.width > width { origin = CGPoint(x: 0, y: (places.map(\.maxY).max() ?? 0) + spacing) }
            places.append(CGRect(origin: origin, size: size))
        }
        return places
    }
}

/// Lights up under the pointer, and stays lit when it's the chosen one.
private struct HoverFill<S: Shape>: ViewModifier {
    let shape: S
    let isOn: Bool
    let outset: CGFloat
    /// A plain `State` value: the `@State` macro needs a plugin the Command Line Tools lack.
    private var isHovered = State(initialValue: false)
    @Environment(\.isEnabled) private var isEnabled

    init(shape: S, isOn: Bool = false, outset: CGFloat = 0) {
        self.shape = shape
        self.isOn = isOn
        self.outset = outset
    }

    func body(content: Content) -> some View {
        content
            .background {
                shape.fill(.primary.opacity(isOn ? 0.13 : isHovered.wrappedValue && isEnabled ? 0.07 : 0)).padding(.horizontal, -outset)
            }
            .onHover { isHovered.wrappedValue = $0 }
    }
}

/// Every row that does something when clicked.
struct RowButtonStyle: ButtonStyle {
    var isSelected = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .modifier(HoverFill(shape: .rect(cornerRadius: 8, style: .continuous), isOn: isSelected, outset: 8))
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

/// An icon to press.
struct ToolButton: View {
    let icon: String
    let help: String
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 14))
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 30, height: 30)
                .modifier(HoverFill(shape: Circle()))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
    }
}

/// The bar at the bottom, the same everywhere: what there is to do at the left, everything else in icons at the right.
struct BottomBar<Action: View, Tools: View>: View {
    @ViewBuilder let action: () -> Action
    @ViewBuilder let tools: () -> Tools

    var body: some View {
        HStack(spacing: 2) {
            action()
            Spacer(minLength: 6)
            tools()
        }
    }
}

/// The column of times in front of rows: wider where they say AM and PM.
enum TimeColumn {
    static let width: CGFloat = DateFormatter.dateFormat(fromTemplate: "j", options: 0, locale: .current)?.contains("a") == true ? 74 : 50
}

/// A row of a list on the sheet: a time or an icon, what it's about with a line under it, and something at the end.
struct SheetRow<Leading: View, Label: View, Trailing: View>: View {
    var leadingWidth = TimeColumn.width
    @ViewBuilder let leading: () -> Leading
    @ViewBuilder let label: () -> Label
    @ViewBuilder let trailing: () -> Trailing

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            // Keeps its place with nothing in it.
            ZStack { leading() }.lineLimit(1).frame(width: leadingWidth, alignment: .leading)
            VStack(alignment: .leading, spacing: 1) { label() }
            Spacer(minLength: 6)
            trailing().foregroundStyle(.secondary)
        }
        .padding(.vertical, 5)
        .contentShape(Rectangle())
    }
}

/// How something is going, as a color.
enum Tone {
    case plain, quiet, good, warning, bad, accent

    var color: Color {
        switch self {
        case .plain: .primary
        case .quiet: .secondary
        case .good: .green
        case .warning: .orange
        case .bad: .red
        case .accent: .accentColor
        }
    }

    /// Five minutes or more is red, as everywhere else in the app.
    static func delay(_ minutes: Int) -> Tone { minutes >= 5 ? .bad : minutes > 0 ? .warning : .good }
}

struct DelayBadge: View {
    let minutes: Int?

    var body: some View {
        if let minutes, minutes != 0 {
            Text(minutes > 0 ? "+\(minutes)" : "\(minutes)")
                .foregroundStyle(minutes < 0 ? AnyShapeStyle(.secondary) : AnyShapeStyle(Tone.delay(minutes).color))
                .fontWeight(.semibold)
                .monospacedDigit()
        }
    }
}
