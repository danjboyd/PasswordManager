// Questions with something to type, questions to say yes to, and a sign-in at
// work. Every screen of the settings asks them the same way.
import AuthenticationServices
import SwiftUI

/// Something to type in a sheet.
struct Typing: Identifiable {
    struct Field {
        var label: String, text = "", secret = false, capitals = false
        /// Someone's code, which the camera can read from their screen.
        var scans = false
    }
    let id = UUID()
    /// What's typed belongs to the question. The sheet can be made anew when the
    /// screen behind it changes, and would forget it.
    let typed = Typed()
    var title: String, text = ""
    var fields: [Field]
    /// Two choices, with the first one chosen.
    var either: [String] = []
    var go: String
    var action: ([String], Int) -> Void
}

final class Typed: ObservableObject {
    @Published var texts: [String] = []
    @Published var choice = 0
}

/// Something to say yes to.
struct Sure {
    var title: String, text: String, go: String
    var destroys = false
    var action: () -> Void
}

struct Asks: ViewModifier {
    @Binding var form: Typing?
    @Binding var sure: Sure?
    @Binding var words: String
    /// What to do once the sheet is really gone: the system drops a question
    /// that's asked while one is still on its way out.
    @State private var next: (() -> Void)?

    func body(content: Content) -> some View {
        content
            .alert(words, isPresented: Binding(get: { !words.isEmpty }, set: { if !$0 { words = "" } })) {}
            .sheet(item: $form, onDismiss: { let n = next; next = nil; n?() }) { f in
                FormSheet(form: f) { typed in next = typed; form = nil }
            }
            // Not a confirmation dialog: those show no way back on iOS 26.
            .alert(sure?.title ?? "", isPresented: Binding(get: { sure != nil }, set: { if !$0 { sure = nil } }), presenting: sure) { s in
                Button(s.go, role: s.destroys ? .destructive : nil) { s.action() }
                Button("Cancel", role: .cancel) {}
            } message: { Text($0.text) }
    }
}

extension View {
    func asks(_ form: Binding<Typing?>, _ sure: Binding<Sure?>, _ words: Binding<String>) -> some View {
        modifier(Asks(form: form, sure: sure, words: words))
    }
}

private struct FormSheet: View {
    let form: Typing, close: ((() -> Void)?) -> Void
    @ObservedObject private var typed: Typed
    @State private var camera: Int?
    @State private var problem = ""
    @FocusState private var focus: Int?

    init(form: Typing, close: @escaping ((() -> Void)?) -> Void) {
        self.form = form
        self.close = close
        typed = form.typed
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(form.title).font(Look.text(22, .medium, .title3)).accessibilityAddTraits(.isHeader)
                if !form.text.isEmpty { Text(form.text).font(Look.text(16)).foregroundStyle(Look.quiet) }
                if typed.texts.count == form.fields.count {
                    ForEach(form.fields.indices, id: \.self) { field($0) }
                }
                if !form.either.isEmpty {
                    Picker("Which", selection: $typed.choice) {
                        ForEach(form.either.indices, id: \.self) { Text(form.either[$0]).tag($0) }
                    }
                    .pickerStyle(.segmented)
                }
                HStack {
                    Button("Cancel") { close(nil) }.buttonStyle(CroButton())
                    Spacer()
                    Button(form.go) {
                        // What was typed is trimmed, unless it's a secret.
                        let all = zip(form.fields, typed.texts).map { $0.secret ? $1 : $1.trimmingCharacters(in: .whitespacesAndNewlines) }
                        if let empty = all.firstIndex(of: "") { focus = empty; return }
                        let (act, which) = (form.action, typed.choice)
                        close { act(all, which) }
                    }
                    .buttonStyle(CroButton(family: .petrol)).accessibilityIdentifier("form-go")
                }
            }
            .foregroundStyle(Look.ink).padding(20)
        }
        .background(Look.canvas).presentationBackground(Look.canvas)
        .presentationDetents([.medium, .large])
        .onAppear {
            // iOS can say this again, and by then something may be typed.
            if typed.texts.isEmpty { typed.texts = form.fields.map(\.text); focus = 0 }
        }
    }

    private func field(_ i: Int) -> some View {
        let f = form.fields[i]

        return VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .lastTextBaseline) {
                Text(f.label).font(Look.text(15, .regular, .subheadline)).foregroundStyle(Look.quiet)
                if f.scans {
                    Spacer()
                    Button(camera == i ? "Type it" : "Scan it") {
                        problem = ""
                        camera = camera == i ? nil : i
                        focus = camera == nil ? i : nil
                    }
                    .buttonStyle(CroButton())
                }
            }
            if camera == i {
                Scanner { scanned($0, i) }.frame(height: 220).clipShape(RoundedRectangle(cornerRadius: 10))
            } else if f.secret {
                SecureField(f.label, text: $typed.texts[i], prompt: Text("")).accessibilityLabel(f.label)
                    .accessibilityIdentifier("form-\(i)").focused($focus, equals: i).croField(focused: focus == i)
            } else {
                TextField(f.label, text: $typed.texts[i], prompt: Text(""), axis: .vertical).accessibilityLabel(f.label)
                    .autocorrectionDisabled().textInputAutocapitalization(f.capitals ? .words : .never)
                    .accessibilityIdentifier("form-\(i)").focused($focus, equals: i).croField(focused: focus == i)
            }
            if f.scans, !problem.isEmpty { Text(problem).font(Look.text(15)).foregroundStyle(Look.ink) }
        }
    }

    /// Only a person's code goes into the field. It's compared by the scan, so
    /// what's left is their name.
    private func scanned(_ text: String, _ i: Int) {
        camera = nil
        if text.range(of: "^[0-9A-Z]{4}(-[0-9A-Z]{4}){4}$", options: .regularExpression) != nil {
            typed.texts[i] = text
            focus = i + 1 < form.fields.count ? i + 1 : nil
        } else {
            problem = "That isn’t somebody’s sharing code. They find theirs under Vaults."
        }
    }
}

/// This person's code, for someone else to scan or to hear.
struct PersonSheet: View {
    let code: String
    @EnvironmentObject private var model: Model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Your sharing code").font(Look.text(24, .medium, .title2)).accessibilityAddTraits(.isHeader)
                    Spacer()
                    Button("Done") { dismiss() }.buttonStyle(CroButton())
                }
                if let i = Codes.draw(code) {
                    Image(decorative: i, scale: 1).interpolation(.none).resizable().scaledToFit()
                        .padding(16).background(.white, in: RoundedRectangle(cornerRadius: 10)).frame(maxWidth: 300)
                        .accessibilityElement().accessibilityLabel("Your sharing code as a QR code").accessibilityIdentifier("person-code")
                }
                Text(code).font(.system(.title3, design: .monospaced)).textSelection(.enabled)
                Text("Someone who wants to share with you scans it with their iPhone, or you read it out to them. It isn’t secret.")
                    .font(Look.text(16)).foregroundStyle(Look.quiet).frame(maxWidth: .infinity, alignment: .leading)
            }
            .foregroundStyle(Look.ink).padding(20)
        }
        .background(Look.canvas).presentationBackground(Look.canvas)
        .onChange(of: model.isOpen) { _, open in if !open { dismiss() } }
    }
}

extension View {
    func showsCode(_ code: Binding<String?>) -> some View {
        sheet(isPresented: Binding(get: { code.wrappedValue != nil }, set: { if !$0 { code.wrappedValue = nil } })) {
            PersonSheet(code: code.wrappedValue ?? "")
        }
    }
}

/// A sign-in at work, in the system's own sheet with a browser. The app has to
/// stay in front meanwhile: the page comes back to an address on this phone,
/// where only a running app can hear it.
@MainActor
final class WorkPage: NSObject, ASWebAuthenticationPresentationContextProviding {
    static let shared = WorkPage()
    private var session: ASWebAuthenticationSession?

    func open(_ page: String, for vault: VKVault) {
        guard let url = URL(string: page) else { vault.stopSignIn(); return }
        // No page ever goes to this scheme: VaultKit hears that it's done.
        let s = ASWebAuthenticationSession(url: url, callback: .customScheme("vault-is-not-used")) { [weak self, weak vault] _, _ in
            Task { @MainActor in
                guard let self, self.session != nil else { return }
                self.session = nil
                vault?.stopSignIn()
            }
        }
        s.presentationContextProvider = self
        session = s
        if !s.start() { session = nil; vault.stopSignIn() }
    }

    func close() {
        let s = session
        session = nil
        s?.cancel()
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.flatMap(\.windows).first(where: \.isKeyWindow) ?? ASPresentationAnchor()
    }
}

/// What every one of these screens can do with a server.
@MainActor
struct Reach {
    let vault: VKVault
    let sure: (Sure) -> Void, say: (String) -> Void

    /// Look at it first. Someone compares its certificate if it's its own.
    func meet(_ address: String, _ words: String, then: @escaping (String) -> Void) {
        vault.meet(address: address) { print, why in
            guard let print else { say(why); return }
            if print.isEmpty { then(print); return }
            sure(Sure(title: "Is this your server?", text: "Its certificate is its own, so compare it. \(words):\n\n\(grouped(print))",
                      go: "They match") { then(print) })
        }
    }

    private func grouped(_ print: String) -> String {
        stride(from: 0, to: print.count, by: 4).map { i in
            let a = print.index(print.startIndex, offsetBy: i)
            return String(print[a..<(print.index(a, offsetBy: 4, limitedBy: print.endIndex) ?? print.endIndex)])
        }
        .joined(separator: " ")
    }

    /// Sign in to the work account again.
    func signIn(_ s: VKServer) {
        s.signIn(address: nil, print: "", page: { WorkPage.shared.open($0, for: vault) }) { why in
            WorkPage.shared.close()
            say(why.isEmpty ? "Signed in." : why)
        }
    }
}
