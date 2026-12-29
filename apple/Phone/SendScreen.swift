// Send to computer: one password shown on a computer that isn't this person's.
// And the picture that lets a guest's phone join a Wi-Fi network.
import AVFoundation
import CoreImage.CIFilterBuiltins
import SwiftUI
import UserNotifications

/// What the sheet starts with: an entry that was open, a code that the Camera
/// app found, or both.
///
/// Also what the sheet is at: iOS can make a sheet anew when something behind it
/// changes, and one that forgot would look the page up again after sending.
final class Sending: ObservableObject, Identifiable {
    enum Step {
        case scan, looking
        case choose(VKServer, VKWaitingPage)
        case sending, sent, large
    }

    @Published var key: String?
    let code: String?
    var begun = false
    @Published var step: Step
    /// After a link that didn't work, the reason is read before the camera asks.
    @Published var scans: Bool
    @Published var address = ""
    @Published var words = ""
    @Published var wanted = ""

    /// A link of ours, as in format/SERVER.md. The part after its # says
    /// everything, and the core reads that.
    init?(link: URL, open: String?) {
        guard let part = link.fragment, part.contains("."), part.contains("/") else { return nil }
        key = open
        // A code that's here already needs no camera, nor its question.
        code = link.absoluteString
        step = .looking
        scans = false
    }
    init(key: String) { self.key = key; code = nil; step = .scan; scans = true }
}

struct SendSheet: View {
    @ObservedObject var sending: Sending
    @EnvironmentObject private var model: Model
    @Environment(\.dismiss) private var dismiss

    private var key: String? { get { sending.key } nonmutating set { sending.key = newValue } }
    private var step: Sending.Step { get { sending.step } nonmutating set { sending.step = newValue } }
    private var scans: Bool { get { sending.scans } nonmutating set { sending.scans = newValue } }
    private var address: String { get { sending.address } nonmutating set { sending.address = newValue } }
    private var words: String { get { sending.words } nonmutating set { sending.words = newValue } }
    private var wanted: String { get { sending.wanted } nonmutating set { sending.wanted = newValue } }

    private var vault: VKVault { model.vault }
    private var title: String { key.flatMap { vault.entry($0)?.title } ?? "" }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .firstTextBaseline) {
                    Text(heading).font(Look.text(24, .medium, .title2)).accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("send-title")
                    Spacer()
                    Button(isSent ? "Done" : "Cancel") { dismiss() }.buttonStyle(CroButton())
                }
                if !words.isEmpty {
                    Text(words).font(Look.text(16, .medium)).padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color(0xFBEBCB, 0x4A3A14)).accessibilityIdentifier("send-problem")
                }
                switch step {
                case .scan: scan
                case .looking: wait("Looking at that page…")
                case .choose(let s, let p): if key == nil { choose(s) } else { confirm(s, p) }
                case .sending: wait("Sending…")
                case .sent: sent
                case .large: large
                }
            }
            .foregroundStyle(Look.ink).padding(20)
        }
        .background(Look.canvas)
        .onAppear(perform: begin)
        .onChange(of: model.isOpen) { _, open in if !open { dismiss() } }
    }

    private var isSent: Bool { if case .sent = step { true } else { false } }

    private var heading: String {
        switch step {
        case .large: title
        case .sent: "Sent"
        case .choose where key == nil: "Which password?"
        default: "Send to computer"
        }
    }

    private func wait(_ words: String) -> some View {
        HStack(spacing: 10) { ProgressView(); Text(words).font(Look.text(17)) }.frame(minHeight: 60)
    }

    private func quiet(_ words: String) -> some View {
        Text(words).font(Look.text(16)).foregroundStyle(Look.quiet)
    }

    // MARK: The steps

    private func begin() {
        if sending.begun { return }
        sending.begun = true
        if let c = sending.code { step = .scan; look(c) } else { findPage() }
    }

    private func findPage() {
        guard let key, let s = vault.server(of: key) else { return }
        s.page { at, why in if let at { address = at } else { words = why } }
    }

    @ViewBuilder private var scan: some View {
        if let key, vault.server(of: key) == nil {
            quiet("Sending needs a server, and “\(title)” is on this iPhone only. You can read it from here and type it there.")
        } else {
            if key == nil { quiet("On the computer, load your server’s page again.") } else { VStack(alignment: .leading, spacing: 4) {
                quiet("On the computer, open this address in a browser:")
                Text(address.isEmpty ? " " : address).font(Look.text(22, .medium, .title3))
                    .textSelection(.enabled).accessibilityIdentifier("send-address")
            } }
            quiet("Then point this iPhone at the code it shows.")
            if scans {
                Scanner { look($0) }
                    .frame(maxWidth: .infinity).aspectRatio(1, contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
            } else {
                Button("Scan the code") { scans = true }.buttonStyle(CroButton(family: .petrol))
            }
        }
        typeInstead
    }

    @ViewBuilder private var typeInstead: some View {
        if key != nil {
            HStack(spacing: 12) {
                Button("Type it instead") { words = ""; step = .large }.buttonStyle(CroButton())
                if let key, vault.server(of: key) != nil {
                    Text("For a computer with no internet").font(Look.text(14, .regular, .footnote)).foregroundStyle(Look.quiet)
                }
            }
        }
    }

    private func look(_ code: String) {
        if case .looking = step { return }
        words = ""
        step = .looking
        vault.page(code: code) { s, p, why in
            guard vault.isUnlocked else { return }
            guard let s, let p else { words = why; step = .scan; findPage(); return }
            // Only what's on that server may go through it.
            if let k = key, vault.server(of: k)?.key != s.key || vault.entry(k)?.has(.password) != true { key = nil }
            step = .choose(s, p)
        }
    }

    @ViewBuilder private func choose(_ s: VKServer) -> some View {
        let all = vault.toSend(on: s, search: wanted)

        TextField("Search", text: $sending.wanted, prompt: Text("Search").foregroundStyle(Look.quiet)).autocorrectionDisabled()
            .textInputAutocapitalization(.never).croField(focused: false).accessibilityIdentifier("send-search")
        if all.isEmpty { quiet("No password on \(s.title) matches.") }
        LazyVStack(spacing: 0) {
            ForEach(all, id: \.key) { r in
                Button { key = r.key } label: { RowView(title: r.title, under: r.subtitle, kind: r.kind) }
                    .buttonStyle(.plain).accessibilityIdentifier("send-\(r.title)")
                Look.rule.frame(height: 1)
            }
        }
        .background(Look.row)
    }

    @ViewBuilder private func confirm(_ s: VKServer, _ p: VKWaitingPage) -> some View {
        let e = key.flatMap { vault.entry($0) }

        RowView(title: title, under: e?.text(.username) ?? "", kind: e?.kind ?? .login).background(Look.row)
        VStack(alignment: .leading, spacing: 4) {
            quiet("The computer must show these words too:")
            Text(p.words).font(Look.text(34, .medium, .largeTitle)).accessibilityIdentifier("send-words")
            quiet("At \(p.address)")
        }
        Text("Stop if you can’t see that computer yourself. Someone may have sent you the code to get this password.")
            .font(Look.text(16, .medium))
        HStack {
            Button("Another password") { key = nil }.buttonStyle(CroButton())
            Spacer()
            Button("Send") { send(s, p) }.buttonStyle(CroButton(family: .petrol)).accessibilityIdentifier("send-go")
        }
    }

    private func send(_ s: VKServer, _ p: VKWaitingPage) {
        guard let key else { return }
        step = .sending
        s.send(key, to: p) { why in
            guard vault.isUnlocked else { return }
            if why.isEmpty { step = .sent } else { words = why; step = .scan; findPage() }
        }
    }

    @ViewBuilder private var sent: some View {
        Text("The computer shows it for 60 seconds.").font(Look.text(17))
        quiet("That computer has now seen the password of “\(title)”. If it isn’t one you trust, change the password when you can.")
        Button("Remind me tomorrow") { Reminder.set { words = $0 } }.buttonStyle(CroButton())
    }

    // MARK: Type it instead

    @ViewBuilder private var large: some View {
        if let key, let e = vault.entry(key) {
            if !e.text(.username).isEmpty {
                quiet("Sign-in name")
                Text(e.text(.username)).font(.system(.title2, design: .monospaced))
            }
            quiet("Password")
            if e.choices(.password).count > 1 {
                Sentence("Two of your devices changed it at the same time, and this may be the wrong one. Choose first, in the entry.")
            }
            Large(text: e.text(.password))
            quiet("Digits are coloured, and ␣ is a space.")
            quiet("Close this when you’re done. Anyone who sees the screen can read it.")
        }
    }
}

/// Letters that can be read from an arm's length: words by themselves, and
/// anything else in groups of four.
private struct Large: View {
    let text: String
    @ScaledMetric(relativeTo: .largeTitle) private var size: CGFloat = 36

    var body: some View {
        let all = Array(text)
        let words = text.split(separator: "-", omittingEmptySubsequences: false)
        let inWords = words.count > 2 && words.allSatisfy { (1...9).contains($0.count) }
        let groups = inWords
            ? words.indices.map { Array(words[$0]) + ($0 + 1 < words.count ? ["-"] : []) }
            : stride(from: 0, to: all.count, by: 4).map { Array(all[$0..<min($0 + 4, all.count)]) }

        LazyVGrid(columns: [GridItem(.adaptive(minimum: size * (inWords ? 5 : 2.7)), spacing: 12, alignment: .leading)], alignment: .leading, spacing: 10) {
            ForEach(groups.indices, id: \.self) { i in
                groups[i].reduce(Text("")) { t, c in
                    Text("\(t)\(Text(c == " " ? "␣" : String(c)).foregroundStyle(c.isNumber ? Color(0xB8431F, 0xFF9B6B) : Look.ink))")
                }
                .font(.system(size: size, weight: .medium, design: .monospaced)).lineLimit(1).minimumScaleFactor(0.5)
            }
        }
        .padding(14).background(Look.row)
        .accessibilityElement().accessibilityLabel(text).accessibilityIdentifier("send-large")
        .speechSpellsOutCharacters()
    }
}

/// A reminder that names nothing: anyone can read a locked phone's screen.
private enum Reminder {
    @MainActor static func set(_ say: @escaping (String) -> Void) {
        Task {
            let center = UNUserNotificationCenter.current()
            guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else {
                say("Notifications are off for Vault. You can turn them on in the iPhone’s Settings.")
                return
            }
            let what = UNMutableNotificationContent()
            what.title = "A password to change"
            what.body = "Yesterday you sent one to a computer that isn’t yours."
            what.sound = .default
            let r = UNNotificationRequest(identifier: UUID().uuidString, content: what,
                                          trigger: UNTimeIntervalNotificationTrigger(timeInterval: 86400, repeats: false))
            do {
                try await center.add(r)
                say("You’ll be reminded tomorrow.")
            } catch { say("The iPhone didn’t take the reminder.") }
        }
    }
}

// MARK: The camera

/// Finds one code, and then stops looking.
struct Scanner: View {
    let found: (String) -> Void
    @State private var allowed: Bool?

    var body: some View {
        ZStack {
            Color.black
            if allowed == true {
                Camera(found: found)
            } else if allowed == false {
                Text("Vault may not use the camera. You can allow it in the iPhone’s Settings.")
                    .font(Look.text(16)).foregroundStyle(.white).multilineTextAlignment(.center).padding(20)
            }
        }
        .accessibilityElement(children: .combine).accessibilityLabel(allowed == false ? "The camera is off for Vault" : "Camera")
        .task {
            #if DEBUG
            // The simulator has no camera, so the tests give it a picture.
            if let at = ProcessInfo.processInfo.environment["VAULT_SCAN"] {
                for _ in 0..<60 where !Task.isCancelled {
                    if let i = CIImage(contentsOf: URL(fileURLWithPath: at)), let c = Codes.read(i) { found(c); return }
                    try? await Task.sleep(for: .seconds(0.5))
                }
                return
            }
            #endif
            allowed = await AVCaptureDevice.requestAccess(for: .video) && AVCaptureDevice.default(for: .video) != nil
        }
    }
}

enum Codes {
    static func read(_ image: CIImage) -> String? {
        let d = CIDetector(ofType: CIDetectorTypeQRCode, context: nil, options: [CIDetectorAccuracy: CIDetectorAccuracyHigh])
        return d?.features(in: image).compactMap { ($0 as? CIQRCodeFeature)?.messageString }.first
    }

    /// Everything the codes in a picture say, one on each line.
    static func all(_ image: CIImage) -> String {
        let d = CIDetector(ofType: CIDetectorTypeQRCode, context: nil, options: [CIDetectorAccuracy: CIDetectorAccuracyHigh])
        return (d?.features(in: image) ?? []).compactMap { ($0 as? CIQRCodeFeature)?.messageString }.joined(separator: "\n")
    }

    static func draw(_ text: String) -> CGImage? {
        let f = CIFilter.qrCodeGenerator()
        f.message = Data(text.utf8)
        f.correctionLevel = "M"
        guard let i = f.outputImage?.transformed(by: .init(scaleX: 12, y: 12)) else { return nil }
        return CIContext().createCGImage(i, from: i.extent)
    }
}

private struct Camera: UIViewRepresentable {
    let found: (String) -> Void

    func makeUIView(context: Context) -> Finder { Finder(found: found) }
    func updateUIView(_ v: Finder, context: Context) {}
    static func dismantleUIView(_ v: Finder, coordinator: ()) { v.stop() }

    final class Finder: UIView, AVCaptureMetadataOutputObjectsDelegate {
        private let session = AVCaptureSession()
        private let found: (String) -> Void
        private var done = false

        init(found: @escaping (String) -> Void) {
            self.found = found
            super.init(frame: .zero)
            let out = AVCaptureMetadataOutput()
            guard let camera = AVCaptureDevice.default(for: .video), let from = try? AVCaptureDeviceInput(device: camera),
                  session.canAddInput(from), session.canAddOutput(out) else { return }
            session.addInput(from)
            session.addOutput(out)
            out.setMetadataObjectsDelegate(self, queue: .main)
            if out.availableMetadataObjectTypes.contains(.qr) { out.metadataObjectTypes = [.qr] }
            preview.session = session
            preview.videoGravity = .resizeAspectFill
            let s = session
            DispatchQueue.global(qos: .userInitiated).async { s.startRunning() }
        }

        required init?(coder: NSCoder) { nil }
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        private var preview: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }

        func stop() {
            let s = session
            DispatchQueue.global(qos: .userInitiated).async { s.stopRunning() }
        }

        func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput all: [AVMetadataObject], from c: AVCaptureConnection) {
            guard !done, let text = all.compactMap({ ($0 as? AVMetadataMachineReadableCodeObject)?.stringValue }).first else { return }
            done = true
            stop()
            found(text)
        }
    }
}

// MARK: A guest's phone

struct GuestSheet: View {
    let key: String
    @EnvironmentObject private var model: Model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Join \(model.vault.entry(key)?.text(.network) ?? "")").font(Look.text(24, .medium, .title2))
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    Button("Done") { dismiss() }.buttonStyle(CroButton())
                }
                if let text = model.vault.guestCode(key), let i = Codes.draw(text) {
                    Image(decorative: i, scale: 1).interpolation(.none).resizable().scaledToFit()
                        .padding(16).background(.white, in: RoundedRectangle(cornerRadius: 10))
                        .accessibilityElement().accessibilityLabel("Code for the network").accessibilityIdentifier("guest-code")
                }
                Text("Point your guest’s phone’s camera at this. Their phone gets the network’s password and can show it to others.")
                    .font(Look.text(16)).foregroundStyle(Look.quiet).frame(maxWidth: .infinity, alignment: .leading)
            }
            .foregroundStyle(Look.ink).padding(20)
        }
        .background(Look.canvas)
        .onChange(of: model.isOpen) { _, open in if !open { dismiss() } }
    }
}
