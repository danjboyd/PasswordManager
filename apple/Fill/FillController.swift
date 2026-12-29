// The filling extension. It opens the app's vault only to read it.
import AuthenticationServices
import SwiftUI

final class FillController: ASCredentialProviderViewController {
    private let vault = VKVault.phone(path: Keeper.path, name: "", copier: { _ in false })

    private var isOver = false

    override func viewDidLoad() {
        super.viewDidLoad()
        LastText.follow()
        NotificationCenter.default.addObserver(self, selector: #selector(away), name: .NSExtensionHostDidEnterBackground, object: nil)
    }

    @objc private func away() { vault.lock() }

    override func prepareCredentialList(for sites: [ASCredentialServiceIdentifier]) {
        show(FillScreen(vault: vault, pages: pages(sites), wants: .password, wanted: nil, isOver: { [weak self] in self?.isOver ?? true }, done: give))
    }

    override func prepareOneTimeCodeCredentialList(for sites: [ASCredentialServiceIdentifier]) {
        show(FillScreen(vault: vault, pages: pages(sites), wants: .oneTimeCode, wanted: nil, isOver: { [weak self] in self?.isOver ?? true }, done: give))
    }

    /// There's always a face to check first.
    override func provideCredentialWithoutUserInteraction(for request: any ASCredentialRequest) {
        stop(.userInteractionRequired)
    }

    override func prepareInterfaceToProvideCredential(for request: any ASCredentialRequest) {
        show(FillScreen(vault: vault, pages: pages([request.credentialIdentity.serviceIdentifier]),
                        wants: request.type == .oneTimeCode ? .oneTimeCode : .password,
                        wanted: request.credentialIdentity.recordIdentifier, isOver: { [weak self] in self?.isOver ?? true }, done: give))
    }

    /// Sites only: an app's own name could be mistaken for one.
    private func pages(_ all: [ASCredentialServiceIdentifier]) -> [String] {
        all.filter { $0.type == .domain || $0.type == .URL }.map(\.identifier)
    }

    private var waiting: FillScreen?

    /// Only once it's in front: it asks for the face as soon as it's there.
    private func show(_ screen: FillScreen) { waiting = screen }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard let screen = waiting else { return }
        waiting = nil
        let host = UIHostingController(rootView: screen)
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)
    }

    private func give(_ g: Given) {
        isOver = true
        vault.lock()
        switch g {
        case .password(let user, let password):
            extensionContext.completeRequest(withSelectedCredential: ASPasswordCredential(user: user, password: password))
        case .code(let code):
            extensionContext.completeOneTimeCodeRequest(using: ASOneTimeCodeCredential(code: code))
        case .nothing:
            stop(.userCanceled)
        }
    }

    private func stop(_ why: ASExtensionError.Code) {
        isOver = true
        vault.lock()
        extensionContext.cancelRequest(withError: NSError(domain: ASExtensionErrorDomain, code: why.rawValue))
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        isOver = true
        vault.lock()
    }
}
