// The filling extension. It opens the app's vault only to read it.
import AuthenticationServices
import SwiftUI

final class FillController: ASCredentialProviderViewController {
    private let vault = VKVault.phone(path: Keeper.path, name: "", copier: { _ in false })

    override func prepareCredentialList(for sites: [ASCredentialServiceIdentifier]) {
        show(FillScreen(vault: vault, pages: sites.map(\.identifier), wants: .password, wanted: nil, done: give))
    }

    override func prepareOneTimeCodeCredentialList(for sites: [ASCredentialServiceIdentifier]) {
        show(FillScreen(vault: vault, pages: sites.map(\.identifier), wants: .oneTimeCode, wanted: nil, done: give))
    }

    /// There's always a face to check first.
    override func provideCredentialWithoutUserInteraction(for request: any ASCredentialRequest) {
        stop(.userInteractionRequired)
    }

    override func prepareInterfaceToProvideCredential(for request: any ASCredentialRequest) {
        show(FillScreen(vault: vault, pages: [request.credentialIdentity.serviceIdentifier.identifier],
                        wants: request.type == .oneTimeCode ? .oneTimeCode : .password,
                        wanted: request.credentialIdentity.recordIdentifier, done: give))
    }

    private func show(_ screen: FillScreen) {
        let host = UIHostingController(rootView: screen)
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)
    }

    private func give(_ g: Given) {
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
        vault.lock()
        extensionContext.cancelRequest(withError: NSError(domain: ASExtensionErrorDomain, code: why.rawValue))
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        vault.lock()
    }
}
