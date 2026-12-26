import AppKit
import WebKit

struct AccountRequest: Decodable {
    let action: String
    var username: String?
    var password: String?
}

let catalog = URL(string: "https://ultrastar-es.org/es/canciones")!
let login = URL(string: "https://ultrastar-es.org/foro/ucp.php?mode=login")!

func official(_ url: URL?) -> Bool {
    guard let url, let host = url.host else { return false }
    return url.scheme == "https" && ["ultrastar-es.org", "www.ultrastar-es.org"].contains(host)
        && (url.port == nil || url.port == 443) && url.user == nil && url.password == nil
}

final class AccountBrowser: NSObject, NSApplicationDelegate, WKNavigationDelegate {
    private var request = AccountRequest(action: "", username: nil, password: nil)
    private let view: WKWebView
    private var deadline: Timer?
    private var attempted = false
    private var challenge = false
    private var navigation = 0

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
                      ["status", "sign_in", "sign_out"].contains(request.action) else {
                    self.finish("unexpected_request")
                    return
                }
                self.start(request)
            }
        }
    }

    private func start(_ request: AccountRequest) {
        self.request = request
        attempted = false
        challenge = false
        deadline = Timer.scheduledTimer(withTimeInterval: 30, repeats: false) { [weak self] _ in
            guard let self else { return }
            self.finish(self.challenge ? "verification_required" : "site_unavailable")
        }
        view.load(URLRequest(url: request.action == "sign_in" ? login : catalog))
    }

    private func finish(_ state: String) {
        navigation += 1
        deadline?.invalidate()
        deadline = nil
        request = AccountRequest(action: "", username: nil, password: nil)
        view.stopLoading()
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
            if !official(http.url) { decisionHandler(.cancel); return }
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation: WKNavigation!) {
        navigation += 1
    }

    func webView(_ webView: WKWebView, didFinish: WKNavigation!) {
        guard deadline != nil, official(view.url) else { return }
        let step = navigation
        Task { @MainActor [weak self] in
            guard let self else { return }
            let result = try? await view.callAsyncJavaScript("""
                const challenge = document.querySelector('#challenge-form, #cf-challenge-running, #challenge-stage, .cf-turnstile');
                if (challenge || /^(just a moment|un momento|attention required)/i.test(document.title)) {
                  return { verification: true };
                }
                const urls = Array.from(document.links, link => new URL(link.href));
                const logout = urls.find(url => url.origin === location.origin &&
                  url.pathname === '/foro/ucp.php' && url.searchParams.get('mode') === 'logout');
                return {
                  logout: logout?.href || '',
                  login: location.pathname === '/foro/ucp.php' && !!document.querySelector('input[type=password]'),
                  catalog: /^\\/(es|en)\\/canciones\\/?$/.test(location.pathname)
                };
                """, contentWorld: .defaultClient) as? [String: Any]
            guard step == navigation else { return }
            guard let result else { finish("unexpected_page"); return }
            if challenge || result["verification"] as? Bool == true {
                challenge = true // Allow WebKit's normal page navigation to finish, or time out.
                return
            }
            let logout = URL(string: result["logout"] as? String ?? "")
            let signedIn = official(logout)
            let loginForm = result["login"] as? Bool == true
            let onCatalog = result["catalog"] as? Bool == true

            switch request.action {
            case "sign_in":
                if signedIn { finish("signed_in"); return }
                if loginForm {
                    if attempted { finish("login_failed"); return }
                    await submitLogin()
                } else if attempted && !onCatalog {
                    view.load(URLRequest(url: catalog))
                } else { finish(attempted ? "login_failed" : "unexpected_page") }
            case "sign_out":
                if let logout, signedIn {
                    if attempted { finish("logout_failed"); return }
                    attempted = true
                    view.load(URLRequest(url: logout))
                } else if onCatalog || loginForm { finish("signed_out") }
                else { view.load(URLRequest(url: catalog)) }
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
                (location.port && location.port !== '443') || location.pathname !== '/foro/ucp.php' ||
                new URL(location.href).searchParams.get('mode') !== 'login') return false;
            const user = document.querySelector('input[name=username]');
            const pass = document.querySelector('input[type=password][name=password]');
            const form = pass?.form;
            if (!form || user?.form !== form || form.method.toLowerCase() !== 'post') return false;
            const action = new URL(form.action);
            if (action.origin !== location.origin || action.pathname !== '/foro/ucp.php') return false;
            const submit = form.querySelector('input[type=submit][name=login], button[type=submit][name=login]');
            if (!submit || submit.hasAttribute('formaction') || submit.hasAttribute('formmethod')) return false;
            user.value = username;
            pass.value = password;
            form.requestSubmit(submit);
            return true;
            """, arguments: ["username": username, "password": password], contentWorld: .defaultClient)
        if step == navigation && submitted as? Bool == false { finish("unexpected_page") }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation: WKNavigation!, withError error: Error) {
        let error = error as NSError
        if deadline != nil && (error.domain != NSURLErrorDomain || error.code != NSURLErrorCancelled) {
            finish("site_unavailable")
        }
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
let browser = AccountBrowser()
app.delegate = browser
withExtendedLifetime(browser) { app.run() }
