import AppKit
import os
import WebKit

struct AccountRequest: Decodable {
    let action: String
    var username: String?
    var password: String?
}

let catalog = URL(string: "https://ultrastar-es.org/es/canciones")!
let login = URL(string: "https://ultrastar-es.org/foro/ucp.php?mode=login")!
private let log = Logger(subsystem: "org.ultrastar.usce", category: "catalog-account")

func official(_ url: URL?) -> Bool {
    guard let url, let host = url.host else { return false }
    return url.scheme == "https" && ["ultrastar-es.org", "www.ultrastar-es.org"].contains(host)
        && (url.port == nil || url.port == 443) && url.user == nil && url.password == nil
}

final class AccountBrowser: NSObject, NSApplicationDelegate, WKNavigationDelegate, NSWindowDelegate {
    private var request = AccountRequest(action: "", username: nil, password: nil)
    private let view: WKWebView
    private var deadline: Timer?
    private var attempted = false
    private var checkingLoginResult = false
    private var challenge = false
    private var navigation = 0
    private var window: NSWindow?
    private var confirmingVerification = false
    private var canResumeLoginPage = false

    override init() {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = WKWebsiteDataStore(
            forIdentifier: UUID(uuidString: "268BB488-E8B3-424D-B3E9-4A7452D6625B")!
        )
        view = WKWebView(frame: CGRect(x: 0, y: 0, width: 1000, height: 740), configuration: configuration)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        view.navigationDelegate = self
        receive()
    }

    private func receive() {
        DispatchQueue.global().async { [weak self] in
            let line = readLine()
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                guard let line else { NSApp.terminate(nil); return }
                guard line.utf8.count <= 2048,
                      let request = try? JSONDecoder().decode(AccountRequest.self, from: Data(line.utf8)),
                      ["status", "sign_in", "sign_out", "verify"].contains(request.action) else {
                    self.finish("unexpected_request")
                    return
                }
                self.start(request)
            }
        }
    }

    private func start(_ request: AccountRequest) {
        let resumeLogin = request.action == "verify" && canResumeLoginPage && official(view.url)
        self.request = request
        attempted = false
        checkingLoginResult = false
        challenge = false
        confirmingVerification = false
        canResumeLoginPage = false
        let interactive = request.action == "verify"
        log.info("Starting account action \(request.action, privacy: .public), resuming page: \(resumeLogin)")
        deadline = Timer.scheduledTimer(withTimeInterval: interactive ? 120 : 15, repeats: false) { [weak self] _ in
            guard let self else { return }
            self.finish(self.challenge || interactive ? "verification_required" : "site_unavailable")
        }
        if interactive { showVerificationWindow() }
        if resumeLogin {
            inspectPage()
            return
        }
        view.load(URLRequest(url: request.action == "sign_in" || interactive ? login : catalog))
    }

    private func showVerificationWindow() {
        NSApp.setActivationPolicy(.regular)
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 1000, height: 740),
            styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.title = "UltraStar España — sign in or verify"
        let toolbar = NSStackView(views: [
            NSButton(title: "Open login page", target: self, action: #selector(openLogin)),
            NSButton(title: "Check catalog", target: self, action: #selector(checkCatalog)),
        ])
        toolbar.edgeInsets = NSEdgeInsets(top: 8, left: 12, bottom: 8, right: 12)
        let content = NSView()
        window.contentView = content
        for child in [toolbar, view] {
            child.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(child)
        }
        NSLayoutConstraint.activate([
            toolbar.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            toolbar.topAnchor.constraint(equalTo: content.topAnchor),
            view.topAnchor.constraint(equalTo: toolbar.bottomAnchor),
            view.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            view.bottomAnchor.constraint(equalTo: content.bottomAnchor),
        ])
        self.window = window
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    @objc private func checkCatalog() {
        confirmingVerification = true
        view.load(URLRequest(url: catalog))
    }

    @objc private func openLogin() {
        confirmingVerification = false
        view.load(URLRequest(url: login))
    }

    func windowWillClose(_ notification: Notification) {
        if request.action == "verify" { finish("verification_required") }
    }

    private func finish(_ state: String) {
        log.info("Finished account action: \(state, privacy: .public)")
        canResumeLoginPage = request.action == "sign_in"
            && (state == "login_failed" || state == "verification_required" || state == "unexpected_page")
        navigation += 1
        deadline?.invalidate()
        deadline = nil
        request = AccountRequest(action: "", username: nil, password: nil)
        if !canResumeLoginPage { view.stopLoading() }
        if let window {
            window.delegate = nil
            view.removeFromSuperview()
            window.orderOut(nil)
            self.window = nil
            NSApp.setActivationPolicy(.prohibited)
        }
        // Only fixed result codes cross the private pipe.
        print(state)
        fflush(stdout)
        receive()
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        decisionHandler(action.targetFrame?.isMainFrame == false || official(action.request.url) ? .allow : .cancel)
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        if response.isForMainFrame, let http = response.response as? HTTPURLResponse {
            challenge = http.value(forHTTPHeaderField: "cf-mitigated")?.lowercased() == "challenge"
            log.info("Account page HTTP status: \(http.statusCode), browser check: \(self.challenge)")
            if !official(http.url) { decisionHandler(.cancel); return }
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation: WKNavigation!) {
        navigation += 1
    }

    func webView(_ webView: WKWebView, didFinish: WKNavigation!) {
        inspectPage()
    }

    private func inspectPage() {
        guard deadline != nil, official(view.url) else { return }
        let step = navigation
        Task { @MainActor [weak self] in
            guard let self else { return }
            let result = try? await view.callAsyncJavaScript("""
                const challenge = document.querySelector('#challenge-form, #cf-challenge-running, #challenge-stage, .cf-turnstile');
                if (challenge || /^(just a moment|un momento|attention required)/i.test(document.title)) {
                  return { verification: true };
                }
                let logout = '';
                for (const link of document.querySelectorAll('a[href]')) {
                  let url;
                  try { url = new URL(link.href); } catch { continue; }
                  if (url.origin === location.origin && url.pathname === '/foro/ucp.php' &&
                      url.searchParams.get('mode') === 'logout') {
                    logout = url.href;
                    break;
                  }
                }
                return {
                  logout,
                  login: location.pathname === '/foro/ucp.php' && !!document.querySelector('input[type=password]'),
                  catalog: /^\\/(es|en)\\/canciones\\/?$/.test(location.pathname)
                };
                """, contentWorld: .defaultClient) as? [String: Any]
            guard step == navigation else { return }
            guard let result else {
                log.info("Could not inspect the account page")
                if request.action != "verify" { finish("unexpected_page") }
                return
            }
            if challenge || result["verification"] as? Bool == true {
                challenge = true // Allow WebKit's normal page navigation to finish, or time out.
                return
            }
            let logout = URL(string: result["logout"] as? String ?? "")
            let signedIn = official(logout)
            let loginForm = result["login"] as? Bool == true
            let onCatalog = result["catalog"] as? Bool == true
            log.info("Account page: login form \(loginForm), catalog \(onCatalog), signed in \(signedIn)")

            switch request.action {
            case "sign_in":
                if signedIn { finish("signed_in"); return }
                if attempted {
                    if loginForm || checkingLoginResult || onCatalog { finish("login_failed"); return }
                    // phpBB may return a forum page before the catalog reflects the session.
                    checkingLoginResult = true
                    view.load(URLRequest(url: catalog))
                } else if loginForm {
                    await submitLogin()
                } else { finish("unexpected_page") }
            case "sign_out":
                if let logout, signedIn {
                    if attempted { finish("logout_failed"); return }
                    attempted = true
                    view.load(URLRequest(url: logout))
                } else if onCatalog || loginForm { finish("signed_out") }
                else { view.load(URLRequest(url: catalog)) }
            case "verify":
                if confirmingVerification && onCatalog { finish(signedIn ? "signed_in" : "signed_out") }
            default:
                if signedIn { finish("signed_in") }
                else { finish(onCatalog || loginForm ? "signed_out" : "unexpected_page") }
            }
        }
    }

    private func submitLogin() async {
        guard let username = request.username, let password = request.password else { finish("login_failed"); return }
        request.username = nil
        request.password = nil
        attempted = true
        let step = navigation
        let submitted = try? await view.callAsyncJavaScript("""
            if (location.protocol !== 'https:' || !['ultrastar-es.org', 'www.ultrastar-es.org'].includes(location.hostname) ||
                (location.port && location.port !== '443') || location.pathname !== '/foro/ucp.php') return false;
            const user = document.querySelector('input[name=username]');
            const pass = document.querySelector('input[type=password][name=password]');
            const form = pass?.form;
            if (!form || user?.form !== form || form.method.toLowerCase() !== 'post') return false;
            const action = new URL(form.action);
            if (action.origin !== location.origin || action.pathname !== '/foro/ucp.php' ||
                action.searchParams.get('mode') !== 'login') return false;
            const submit = form.querySelector('input[type=submit][name=login], button[type=submit][name=login]');
            if (!submit || submit.hasAttribute('formaction') || submit.hasAttribute('formmethod')) return false;
            user.value = username;
            pass.value = password;
            try { form.requestSubmit(submit); }
            finally { pass.value = ''; }
            return true;
            """, arguments: ["username": username, "password": password], contentWorld: .defaultClient)
        if step == navigation && submitted as? Bool == false { finish("unexpected_page") }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation: WKNavigation!, withError error: Error) {
        let error = error as NSError
        if deadline != nil && (error.domain != NSURLErrorDomain || error.code != NSURLErrorCancelled) {
            log.info("Account navigation failed with code \(error.code)")
            if request.action != "verify" { finish("site_unavailable") }
        }
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
let browser = AccountBrowser()
app.delegate = browser
withExtendedLifetime(browser) { app.run() }
