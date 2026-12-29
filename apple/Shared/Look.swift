// Cromatica on a phone: its colours, letters and shapes. The numbers come from
// the design kit (GEO-01, GEO-03 and "Cromatica on a phone").
import SwiftUI

extension Color {
    /// A colour for light mode and one for dark, and stronger ones for people who
    /// turned on Increase Contrast.
    init(_ light: UInt32, _ dark: UInt32, strong: (UInt32, UInt32)? = nil) {
        func c(_ v: UInt32) -> UIColor {
            UIColor(red: CGFloat((v >> 16) & 255) / 255, green: CGFloat((v >> 8) & 255) / 255,
                    blue: CGFloat(v & 255) / 255, alpha: 1)
        }
        self.init(uiColor: UIColor {
            let (l, d) = $0.accessibilityContrast == .high ? strong ?? (light, dark) : (light, dark)
            return $0.userInterfaceStyle == .dark ? c(d) : c(l)
        })
    }
}

enum Look {
    static let ink = Color(0x172C30, 0xF1EDE4)
    // A shade darker than the kit's, which has only 4.33:1 on a band.
    static let quiet = Color(0x536063, 0xA9B2B2, strong: (0x172C30, 0xF1EDE4))
    static let on = Color(0xFFFDF6, 0xFFFDF6)
    static let canvas = Color(0xF1EDE4, 0x1C2427)
    static let band = Color(0xE3DDCF, 0x252E31)
    static let row = Color(0xFFFFFF, 0x121A1C)
    static let field = Color(0xF7F4EC, 0x1C2427)
    static let rule = Color(0xE4DFD3, 0x2B3538, strong: (0x172C30, 0xF1EDE4))
    static let focus = Color(0x163E45, 0x7FC4D0, strong: (0x000000, 0xFFFFFF))

    static func text(_ size: CGFloat, _ weight: Font.Weight = .regular,
                     _ style: Font.TextStyle = .body) -> Font {
        .custom(weight == .regular ? "CromaticaSans-Regular" : weight == .medium
            ? "CromaticaSans-Medium" : "CromaticaSans-Bold", size: size, relativeTo: style)
    }

    /// Moves things into place, or puts them there for people who turned on
    /// Reduce Motion.
    @MainActor static func moving(_ change: () -> Void) {
        if UIAccessibility.isReduceMotionEnabled { change() } else { withAnimation(.snappy(duration: 0.2), change) }
    }
}

/// A family of the kit: the satin from its top to its bottom, or one flat tone
/// with Increase Contrast.
enum Family {
    case petrol, olive, saffron, aubergine, cinnabar, ivory

    var satin: LinearGradient {
        let tones: [(UInt32, UInt32)] = switch self {
        case .petrol: [(0x1F7182, 0x2C8496), (0x195D6C, 0x226F80), (0x154C58, 0x1B5A68)]
        case .olive: [(0x4E7A36, 0x5E8D45), (0x3E6528, 0x4D7736), (0x325221, 0x3F632B)]
        case .saffron: [(0xDD9904, 0xE6A620), (0xCD8502, 0xD69110), (0xB06F02, 0xBB7A08)]
        case .aubergine: [(0x6C4566, 0x7D5477), (0x623E5B, 0x704A69), (0x51334C, 0x5D3D57)]
        case .cinnabar: [(0xC0301A, 0xCB3D27), (0xA42314, 0xB32D1D), (0x8C1D10, 0x981F12)]
        case .ivory: [(0xF9F1E5, 0x465154), (0xF2E6D5, 0x3A4447), (0xE4D6C2, 0x2E3739)]
        }
        return LinearGradient(colors: tones.map { Color($0.0, $0.1, strong: tones[1]) }, startPoint: .top, endPoint: .bottom)
    }
    var ink: Color { self == .ivory ? Look.ink : self == .saffron ? Color(0x172C30, 0x172C30) : Look.on }
}

extension VKKind {
    var family: Family {
        switch self {
        case .login: .petrol
        case .wiFi: .olive
        case .card: .saffron
        default: .aubergine
        }
    }
    var symbol: String {
        switch self {
        case .login: "key.fill"
        case .wiFi: "wifi"
        case .card: "creditcard.fill"
        default: "note.text"
        }
    }
    /// The word over a list of them.
    var plural: String {
        switch self {
        case .login: "Logins"
        case .wiFi: "Wi-Fi"
        case .card: "Cards"
        default: "Notes"
        }
    }
}

/// GEO-01: large curves at the top leading and bottom trailing corners.
struct Silhouette: Shape {
    func path(in r: CGRect) -> Path {
        let w = r.width, h = r.height, k = 1 - 0.5522847498
        let tl = CGSize(width: min(0.62 * h, 0.30 * w), height: min(0.56 * h, 0.45 * w))
        let br = CGSize(width: min(0.50 * h, 0.30 * w), height: min(0.48 * h, 0.45 * w))
        let s = min(2.2, w / 4, h / 4)
        var p = Path()

        p.move(to: CGPoint(x: tl.width, y: 0))
        p.addLine(to: CGPoint(x: w - s, y: 0))
        p.addQuadCurve(to: CGPoint(x: w, y: s), control: CGPoint(x: w, y: 0))
        p.addLine(to: CGPoint(x: w, y: h - br.height))
        p.addCurve(to: CGPoint(x: w - br.width, y: h), control1: CGPoint(x: w, y: h - br.height * k),
                   control2: CGPoint(x: w - br.width * k, y: h))
        p.addLine(to: CGPoint(x: s, y: h))
        p.addQuadCurve(to: CGPoint(x: 0, y: h - s), control: CGPoint(x: 0, y: h))
        p.addLine(to: CGPoint(x: 0, y: tl.height))
        p.addCurve(to: CGPoint(x: tl.width, y: 0), control1: CGPoint(x: 0, y: tl.height * k),
                   control2: CGPoint(x: tl.width * k, y: 0))
        p.closeSubpath()
        return p.offsetBy(dx: r.minX, dy: r.minY)
    }
}

/// GEO-03: one region of a junction group, between the seams at its sides.
/// Regions share the same curve, so there is never a gap or an overlap.
struct Region: Shape {
    var first = false, last = false

    static func lean(_ h: CGFloat) -> CGFloat { min(0.4 * h, 18) }

    func path(in r: CGRect) -> Path {
        let a = Region.lean(r.height), h = r.height, w = r.width
        var p = Path()

        p.move(to: CGPoint(x: first ? 0 : a, y: 0))
        p.addLine(to: CGPoint(x: last ? w : w + a, y: 0))
        if last {
            p.addLine(to: CGPoint(x: w, y: h))
        } else {
            p.addCurve(to: CGPoint(x: w - a, y: h), control1: CGPoint(x: w + a, y: 0.33 * h),
                       control2: CGPoint(x: w - a, y: 0.67 * h))
        }
        p.addLine(to: CGPoint(x: first ? 0 : -a, y: h))
        if !first {
            p.addCurve(to: CGPoint(x: a, y: 0), control1: CGPoint(x: -a, y: 0.67 * h),
                       control2: CGPoint(x: a, y: 0.33 * h))
        }
        p.closeSubpath()
        return p.offsetBy(dx: r.minX, dy: r.minY)
    }
}

/// The plane behind an entry's name: straight but for one curve.
struct TitlePlane: Shape {
    func path(in r: CGRect) -> Path {
        let c = CGSize(width: min(0.50 * r.height, 0.30 * r.width), height: min(0.48 * r.height, 0.45 * r.width))
        var p = Path()

        p.move(to: r.origin)
        p.addLine(to: CGPoint(x: r.maxX, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.maxY - c.height))
        p.addCurve(to: CGPoint(x: r.maxX - c.width, y: r.maxY),
                   control1: CGPoint(x: r.maxX, y: r.maxY - c.height * 0.45),
                   control2: CGPoint(x: r.maxX - c.width * 0.45, y: r.maxY))
        p.addLine(to: CGPoint(x: r.minX, y: r.maxY))
        p.closeSubpath()
        return p
    }
}

/// The light upper edge and the dark lower one that every control has.
private struct Satin<S: Shape>: ViewModifier {
    let shape: S
    let family: Family
    let pressed: Bool
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        content
            .background { shape.fill(family.satin) }
            .overlay {
                shape.stroke(LinearGradient(colors: [.white.opacity(0.4), .clear, .black.opacity(0.18)],
                                            startPoint: .top, endPoint: .bottom), lineWidth: 1)
                    .clipShape(shape)
            }
            .overlay { if contrast == .increased { shape.stroke(Look.ink, lineWidth: 1.5) } }
            .overlay { if pressed { shape.fill(.black.opacity(0.14)) } }
            .shadow(color: .black.opacity(pressed ? 0.08 : 0.22), radius: pressed ? 0.5 : 2, y: pressed ? 0 : 1.5)
    }
}

struct CroButton: ButtonStyle {
    var family = Family.ivory
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration c: Configuration) -> some View {
        c.label
            .font(Look.text(16, .medium))
            .foregroundStyle(family.ink)
            .padding(.horizontal, 17).padding(.vertical, 8)
            .frame(minWidth: 44, minHeight: 44)
            .modifier(Satin(shape: Silhouette(), family: family, pressed: c.isPressed))
            .opacity(enabled ? 1 : 0.5)
            .contentShape(Rectangle())
    }
}

/// Buttons that belong together: one silhouette, cut by seams.
struct Junction: View {
    struct Part {
        let symbol: String, says: String, family: Family, action: () -> Void
    }
    let parts: [Part]
    @Environment(\.colorSchemeContrast) private var contrast
    @ScaledMetric private var width: CGFloat = 54
    @ScaledMetric private var glyph: CGFloat = 16

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(parts.enumerated()), id: \.offset) { i, p in
                let shape = Region(first: i == 0, last: i == parts.count - 1)
                Button(action: p.action) {
                    Image(systemName: p.symbol).font(.system(size: glyph, weight: .medium))
                        .foregroundStyle(p.family.ink)
                        .frame(width: width).frame(minHeight: 44)
                        .background { shape.fill(p.family.satin) }
                        .contentShape(shape)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(p.says)
            }
        }
        .clipShape(Silhouette())
        .overlay {
            Silhouette().stroke(LinearGradient(colors: [.white.opacity(0.4), .clear, .black.opacity(0.2)],
                                               startPoint: .top, endPoint: .bottom), lineWidth: 1)
                .allowsHitTesting(false)
            if contrast == .increased { Silhouette().stroke(Look.ink, lineWidth: 1.5).allowsHitTesting(false) }
        }
        .shadow(color: .black.opacity(0.2), radius: 2, y: 1.5)
        .fixedSize(horizontal: true, vertical: false)
    }
}

struct Tile: View {
    let kind: VKKind
    @ScaledMetric private var size: CGFloat = 30

    var body: some View {
        Image(systemName: kind.symbol)
            .font(.system(size: size * 0.45, weight: .medium))
            .foregroundStyle(kind.family.ink)
            .frame(width: size, height: size)
            .background(kind.family.satin, in: RoundedRectangle(cornerRadius: 7))
            .accessibilityHidden(true)
    }
}

/// "Reused" or "Weak".
struct Badge: View {
    let words: String, family: Family

    var body: some View {
        Text(words).font(Look.text(13, .medium, .caption)).foregroundStyle(family.ink)
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(family.satin, in: RoundedRectangle(cornerRadius: 3))
    }
}

/// The top of every screen: the app's plane and the toolbar's, with one seam.
struct Header<Actions: View>: View {
    let title: String
    var under = ""
    var back: (() -> Void)?
    @ViewBuilder var actions: Actions

    var body: some View {
        HStack(alignment: .center, spacing: 0) {
            name
                .padding(.leading, back == nil ? 20 : 8).padding(.trailing, 26)
                .frame(minWidth: 124, minHeight: 60, alignment: .leading)
                .background { plane.ignoresSafeArea(edges: .top) }
            Spacer(minLength: 8)
            actions.padding(.trailing, 14)
        }
        .background { Rectangle().fill(Family.ivory.satin).ignoresSafeArea(edges: .top) }
        .overlay(alignment: .bottom) { Look.rule.frame(height: 0.5) }
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
    }

    private var plane: some View {
        Region(first: true).fill(Family.aubergine.satin)
            .overlay { Region(first: true).stroke(.white.opacity(0.25), lineWidth: 0.5) }
    }

    @ViewBuilder private var name: some View {
        if let back {
            Button(action: back) {
                HStack(spacing: 5) {
                    Image(systemName: "chevron.backward").font(.system(size: 15, weight: .semibold))
                    Text(title).font(Look.text(22, .medium, .title3)).lineLimit(1)
                }
                .foregroundStyle(Look.on).frame(minHeight: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Back to \(title)")
            .accessibilityIdentifier("back")
        } else {
            VStack(alignment: .leading, spacing: 0) {
                Text(title).font(Look.text(26, .medium, .title2)).lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                if !under.isEmpty {
                    Text(under).font(Look.text(14, .regular, .footnote)).opacity(0.86).lineLimit(1)
                }
            }
            .foregroundStyle(Look.on)
        }
    }
}

struct SectionLabel: View {
    let words: String
    var count: Int?
    var kind: VKKind?

    var body: some View {
        HStack(spacing: 8) {
            if let kind {
                Rectangle().fill(kind.family.satin).frame(width: 8, height: 8).accessibilityHidden(true)
            }
            Text(words).font(Look.text(15, .medium, .subheadline))
            if let count { Text("\(count)").font(Look.text(14, .regular, .footnote)) }
            Spacer()
        }
        .foregroundStyle(Look.quiet)
        .padding(.horizontal, 16).padding(.vertical, 8)
        .background(Look.canvas)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

extension View {
    /// A row of a list, edge to edge.
    func plainRow(_ background: Color = Look.row) -> some View {
        listRowInsets(EdgeInsets()).listRowBackground(background).listRowSeparatorTint(Look.rule)
    }

    /// Typing that the keyboard must not learn, correct or suggest from.
    func secretTyping() -> some View {
        autocorrectionDisabled().textInputAutocapitalization(.never).keyboardType(.asciiCapable)
    }

    /// A square field on its own ground, with the ring while it has the keyboard.
    func croField(focused: Bool) -> some View { modifier(CroField(focused: focused)) }

    /// How a field looks, for what only shows something.
    func croBox(focused: Bool = false) -> some View {
        font(Look.text(17))
            .foregroundStyle(Look.ink)
            .padding(.horizontal, 12).padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .background { (focused ? Look.row : Look.field).allowsHitTesting(false) }
            .overlay { Rectangle().stroke(focused ? Look.focus : Look.rule, lineWidth: focused ? 2 : 1).allowsHitTesting(false) }
    }
}

/// The field itself is only as high as its line of text. A tap anywhere else in
/// the box means it too.
private struct CroField: ViewModifier {
    let focused: Bool
    @FocusState private var mine: Bool

    func body(content: Content) -> some View {
        content.focused($mine).croBox(focused: focused)
            .background {
                Color.clear.contentShape(Rectangle()).onTapGesture { mine = true }.accessibilityHidden(true)
            }
    }
}

/// A row that also has a menu: only a tap opens it, so a long touch is the menu's.
struct RowTap: PrimitiveButtonStyle {
    func makeBody(configuration c: Configuration) -> some View {
        c.label.contentShape(Rectangle()).onTapGesture { c.trigger() }
    }
}

struct RowPress: ButtonStyle {
    func makeBody(configuration c: Configuration) -> some View {
        c.label.background(c.isPressed ? Look.band : .clear)
    }
}

struct RowView: View {
    let title: String, under: String
    var kind: VKKind?
    var badge: Badge?
    var lines: Int? = 2

    var body: some View {
        HStack(spacing: 12) {
            if let kind { Tile(kind: kind) }
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(Look.text(17)).foregroundStyle(Look.ink)
                if !under.isEmpty {
                    Text(under).font(Look.text(14, .regular, .footnote)).foregroundStyle(Look.quiet)
                }
            }
            .lineLimit(lines)
            Spacer(minLength: 8)
            badge
        }
        .padding(.horizontal, 16).padding(.vertical, 7)
        .frame(maxWidth: .infinity, minHeight: 58, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}
