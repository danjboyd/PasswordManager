// Every one-time code, with its time: a tap copies it. And adding one with the
// camera or from a picture.
import PhotosUI
import SwiftUI

struct CodesScreen: View {
    let top: Int
    let open: (String) -> Void
    @EnvironmentObject private var model: Model
    @State private var search = ""
    /// Read while the screen is first drawn, so that it's drawn once.
    private final class Codes { var all: [VKCode]? }
    @State private var held = Codes()
    @State private var turn = 0
    private var codes: [VKCode] {
        if let c = held.all { return c }
        guard one else { return [] }
        let c = vault.isUnlocked ? vault.codes(matching: search) : []
        held.all = c
        return c
    }
    private var one: Bool { V == "one" || V == "oneclock" }
    /// How many there's room for. The rest come as someone scrolls.
    @State private var room = CodesScreen.page
    private static let page = 24
    @State private var adding: Adding?
    @FocusState private var typing: Bool

    private var vault: VKVault { model.vault }

    var body: some View {
        let _ = turn
        ScrollViewReader { reader in
            Group {
                if V == "scroll" { ScrollView { LazyVStack(spacing: 0) { rows } } } else { List { rows } }
            }
            .listStyle(.plain).environment(\.defaultMinListRowHeight, 10)
            .scrollContentBackground(.hidden).background(Look.canvas)
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: top) { if let f = codes.first { Look.moving { reader.scrollTo(f.row.key, anchor: .bottom) } } }
            .safeAreaInset(edge: .top, spacing: 0) {
                VStack(spacing: 0) {
                    Header(title: "Codes") {
                        Button("Add") { adding = Adding() }.buttonStyle(CroButton(family: .cinnabar))
                            .accessibilityHint("Adds a one-time code with the camera or from a picture")
                    }
                    // With a few there's nothing to look for.
                    if codes.count > 6 || !search.isEmpty || typing { field }
                }
            }
        }
        .sheet(item: $adding) { AddCodes(now: $0).environmentObject(model) }
        .onAppear { if !one || turn > 0 { look() } else { turn = 1 } }
        .onChange(of: model.changes) { look() }
        .onChange(of: model.isOpen) { _, open in if !open { search = ""; held.all = []; turn += 1; room = Self.page } }
    }

    @ViewBuilder private var rows: some View {
        let more = codes.count > room ? codes[room - Self.page / 3].row.key : nil
        if V != "empty" {
            ForEach(codes.prefix(room), id: \.row.key) { c in
                row(c).onAppear { if c.row.key == more { room += Self.page } }
            }
        }
        if codes.isEmpty { nothing }
    }

    private func look() { held.all = vault.isUnlocked ? vault.codes(matching: search) : []; turn += 1 }

    @ViewBuilder private func row(_ c: VKCode) -> some View {
        switch V {
        case "o", "one": oldRow(c)
        case "text": Text(c.row.title).frame(height: 58).plainRow()
        case "bare": tap(c).plainRow()
        case "scroll": tap(c).contextMenu { Button("Open") { open(c.row.key) } }
        default:
            tap(c).plainRow()
                .accessibilityHint("Copies the code")
                .accessibilityAction(named: "Open") { open(c.row.key) }
                .swipeActions(edge: .trailing, allowsFullSwipe: false) { Button("Open") { open(c.row.key) }.tint(Color(0x195D6C, 0x226F80)) }
                .contextMenu { Button("Open", systemImage: "arrow.right") { open(c.row.key) } }
        }
    }

    private func tap(_ c: VKCode) -> some View {
        Button { _ = vault.copy(code: c) } label: { Ticking(code: c, under: vault.under(c.row)) }
            .buttonStyle(RowTap()).accessibilityIdentifier("code-\(c.row.title)")
    }

    private func oldRow(_ c: VKCode) -> some View {
        Button { if vault.copy(code: c) { UIImpactFeedbackGenerator(style: .light).impactOccurred() } } label: {
            TimelineView(.periodic(from: Date(timeIntervalSince1970: 0), by: 1)) { _ in CodeRow(code: c.now(), under: vault.under(c.row)) }
        }
        // No .id here either: see ListScreen.
        .buttonStyle(RowTap()).plainRow()
        .accessibilityIdentifier("code-\(c.row.title)")
        .accessibilityHint("Copies the code")
        .accessibilityAction(named: "Open") { open(c.row.key) }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) { Button("Open") { open(c.row.key) }.tint(Color(0x195D6C, 0x226F80)) }
        .contextMenu { Button("Open", systemImage: "arrow.right") { open(c.row.key) } }
    }

    private var field: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(Look.quiet).accessibilityHidden(true)
            TextField("Search the codes", text: Binding(get: { search }, set: { search = $0; room = Self.page; look(); vault.userIsHere() }), prompt: Text("Search the codes").foregroundStyle(Look.quiet))
                .focused($typing).secretTyping().submitLabel(.search).accessibilityIdentifier("code-search")
            if !search.isEmpty {
                Button { search = ""; look() } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Look.quiet) }
                    .buttonStyle(.plain).accessibilityLabel("Clear")
            }
        }
        .font(Look.text(17)).padding(.horizontal, 12).frame(minHeight: 40)
        .background(Look.row)
        .overlay { Rectangle().stroke(typing ? Look.focus : Look.rule, lineWidth: typing ? 2 : 1) }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .background(Look.band)
    }

    private var nothing: some View {
        Text(search.isEmpty ? "Codes from your logins show up here. Vault makes them itself, like Google Authenticator. Tap Add to scan the QR code a site shows."
             : "No code matches “\(search)”.")
            .font(Look.text(16)).foregroundStyle(Look.quiet).padding(24)
            .plainRow(Look.canvas).listRowSeparator(.hidden)
    }
}

private extension VKCode {
    func now() -> VKCode { refresh(); return self }
}

private struct CodeRow: View {
    let code: VKCode, under: String
    @Environment(\.dynamicTypeSize) private var letters
    @ScaledMetric private var size: CGFloat = 18

    var body: some View {
        // In the largest letters the code goes below the name.
        let beside = letters.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(spacing: 12))
        beside {
            VStack(alignment: .leading, spacing: 1) {
                Text(code.row.title).font(Look.text(17)).foregroundStyle(Look.ink)
                if !under.isEmpty { Text(under).font(Look.text(14, .regular, .footnote)).foregroundStyle(Look.quiet) }
            }
            .lineLimit(2)
            if !letters.isAccessibilitySize { Spacer(minLength: 8) }
            HStack(spacing: 8) {
                Text(code.text).font(Look.text(24, .medium, .title2)).monospacedDigit().foregroundStyle(Look.ink)
                    .lineLimit(1).minimumScaleFactor(0.6)
                if code.left > 0 {
                    Slice(part: code.part).fill(code.part > 0.2 ? Color(0x195D6C, 0x7FC4D0) : Color(0xA42314, 0xF08A7C))
                        .overlay { Circle().stroke(Look.quiet, lineWidth: 1) }.frame(width: size, height: size)
                    Text("\(code.left) s").font(Look.text(14, .regular, .footnote)).monospacedDigit().foregroundStyle(Look.quiet)
                        .frame(minWidth: size * 1.7, alignment: .trailing)
                }
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 7)
        .frame(maxWidth: .infinity, minHeight: 58, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(code.row.title)
        // Digit by digit, and without the seconds: they'd be read again and again.
        .accessibilityValue(code.text.first?.isNumber == true ? code.text.filter(\.isNumber).map(String.init).joined(separator: " ") : code.text)
    }
}

/// What's left of a code's time.
private struct Slice: Shape {
    let part: Double

    func path(in r: CGRect) -> Path {
        var p = Path()
        let mid = CGPoint(x: r.midX, y: r.midY)
        p.move(to: mid)
        p.addArc(center: mid, radius: r.width / 2, startAngle: .degrees(-90), endAngle: .degrees(-90 - 359.9 * min(1, max(0, part))), clockwise: true)
        p.closeSubpath()
        return p
    }
}

/// What the sheet below is at. A code that comes in changes the screen behind
/// it, and iOS then makes the sheet anew, with a scanner that sees the same
/// code again. So this belongs to the screen, and one scan counts until
/// someone asks for another.
private final class Adding: ObservableObject, Identifiable {
    @Published var said = ""
    @Published var turn = 0
    @Published var looks = true
    var busy = false
}

/// Scan one code after the other: Google Authenticator shows several when
/// there are many.
private struct AddCodes: View {
    @EnvironmentObject private var model: Model
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var now: Adding
    @State private var picked: PhotosPickerItem?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Add a one-time code").font(Look.text(24, .medium, .title2)).accessibilityAddTraits(.isHeader)
                    Spacer()
                    Button("Done") { dismiss() }.buttonStyle(CroButton())
                }
                if now.looks {
                    Scanner { if !now.busy { take($0) } }.id(now.turn).frame(height: 260).clipShape(RoundedRectangle(cornerRadius: 10))
                } else {
                    Text(now.said).font(Look.text(17)).accessibilityIdentifier("codes-report")
                    Button("Scan another") { now.said = ""; now.turn += 1; now.busy = false; now.looks = true }.buttonStyle(CroButton(family: .petrol))
                }
                PhotosPicker(selection: $picked, matching: .images) { Text("Use a picture") }.buttonStyle(CroButton())
                Text("Point the camera at the QR code a site shows when you turn on codes there.")
                Text("From Google Authenticator: choose Transfer accounts there, then Export, and scan each code. It has to be on another phone’s screen; from this one, use a picture. GNOME Authenticator’s backup comes in under Settings, Bring in a file.")
                Text(VKCodeAdvice)
            }
            .font(Look.text(16)).foregroundStyle(Look.ink).padding(20)
        }
        .background(Look.canvas)
        .onChange(of: picked) { _, p in
            guard let p else { return }
            picked = nil
            Task {
                let i = (try? await p.loadTransferable(type: Data.self)).flatMap { CIImage(data: $0) }
                let text = i.map { Codes.all($0) } ?? ""
                if text.isEmpty { say("There’s no QR code in that picture.") } else { take(text) }
            }
        }
        .onChange(of: model.isOpen) { _, open in if !open { dismiss() } }
    }

    private func say(_ words: String) { now.said = words; now.looks = false }

    private func take(_ text: String) {
        now.busy = true
        model.vault.userIsHere()
        model.vault.bringIn(codes: text) { say($0) }
    }
}

private let V = ProcessInfo.processInfo.environment["VAULT_V"] ?? "o"

@MainActor private final class Ticks: ObservableObject {
    static let all = Ticks()
    @Published var n = 0
    private init() { Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in MainActor.assumeIsolated { Ticks.all.n += 1 } } }
}

private struct Ticking: View {
    let code: VKCode, under: String
    @ObservedObject private var ticks = Ticks.all
    var body: some View { CodeRow(code: code.now(), under: under) }
}
