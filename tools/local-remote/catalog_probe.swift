import AppKit
import WebKit

// Run from the repository root. --interactive lets the owner sign in or
// complete a site prompt in the same webview used to read the catalog.
let website = URL(string: "https://ultrastar-es.org/es/canciones")!
let hosts: Set<String> = ["ultrastar-es.org", "www.ultrastar-es.org"]

func isOfficial(_ url: URL?) -> Bool {
    guard let url, let host = url.host else { return false }
    return url.scheme == "https" && hosts.contains(host) && (url.port == nil || url.port == 443)
        && url.user == nil && url.password == nil
}

final class CatalogProbe: NSObject, NSApplicationDelegate, WKNavigationDelegate, WKUIDelegate {
    private let interactive: Bool
    private let startAtLogin: Bool
    private let accessScript: String
    private let catalogScript: String
    private let webView: WKWebView
    private var window: NSWindow?
    private var deadline: Timer?
    private var state = "loading"
    private var httpStatus: Int?
    private var challenged = false
    private var navigation = 0

    init(interactive: Bool, startAtLogin: Bool, accessScript: String, catalogScript: String) {
        self.interactive = interactive
        self.startAtLogin = startAtLogin
        self.accessScript = accessScript
        self.catalogScript = catalogScript
        let configuration = WKWebViewConfiguration()
        // Keep this prototype's session separate from other WebKit tools.
        configuration.websiteDataStore = WKWebsiteDataStore(
            forIdentifier: UUID(uuidString: "268BB488-E8B3-424D-B3E9-4A7452D6625B")!
        )
        webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 1000, height: 740), configuration: configuration)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        webView.navigationDelegate = self
        webView.uiDelegate = self
        if interactive {
            let window = NSWindow(
                contentRect: webView.frame, styleMask: [.titled, .closable, .resizable, .miniaturizable],
                backing: .buffered, defer: false
            )
            window.isReleasedWhenClosed = false
            let toolbar = NSStackView(views: [
                NSButton(title: "Catalog", target: self, action: #selector(openCatalog)),
                NSButton(title: "Sign in", target: self, action: #selector(openLogin)),
            ])
            toolbar.edgeInsets = NSEdgeInsets(top: 8, left: 12, bottom: 8, right: 12)
            let content = NSView()
            window.contentView = content
            for view in [toolbar, webView] {
                view.translatesAutoresizingMaskIntoConstraints = false
                content.addSubview(view)
            }
            NSLayoutConstraint.activate([
                toolbar.leadingAnchor.constraint(equalTo: content.leadingAnchor),
                toolbar.topAnchor.constraint(equalTo: content.topAnchor),
                webView.topAnchor.constraint(equalTo: toolbar.bottomAnchor),
                webView.leadingAnchor.constraint(equalTo: content.leadingAnchor),
                webView.trailingAnchor.constraint(equalTo: content.trailingAnchor),
                webView.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            ])
            window.title = "UltraStar España catalog probe"
            window.center()
            window.makeKeyAndOrderFront(nil)
            self.window = window
            NSApp.activate()
        } else {
            deadline = Timer.scheduledTimer(withTimeInterval: 25, repeats: false) { [weak self] _ in
                guard let self else { return }
                self.report(state: self.challenged ? "verification" : self.state)
                NSApp.terminate(nil)
            }
        }
        if startAtLogin { openLogin() } else { openCatalog() }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    @objc private func openCatalog() { webView.load(URLRequest(url: website)) }

    @objc private func openLogin() {
        let base = webView.url.flatMap { isOfficial($0) ? $0 : nil } ?? website
        if let url = URL(string: "/foro/ucp.php?mode=login", relativeTo: base)?.absoluteURL {
            webView.load(URLRequest(url: url))
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if action.targetFrame?.isMainFrame == false || isOfficial(action.request.url) {
            decisionHandler(.allow)
        } else {
            decisionHandler(.cancel)
        }
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if action.targetFrame == nil, isOfficial(action.request.url) { webView.load(action.request) }
        return nil
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        if response.isForMainFrame, let http = response.response as? HTTPURLResponse {
            httpStatus = http.statusCode
            challenged = http.value(forHTTPHeaderField: "cf-mitigated")?.lowercased() == "challenge"
            if !isOfficial(http.url) { decisionHandler(.cancel); return }
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation: WKNavigation!) {
        navigation += 1
        state = "loading"
    }

    func webView(_ webView: WKWebView, didFinish: WKNavigation!) {
        guard isOfficial(webView.url) else { return }
        let step = navigation
        // Reuse the Flutter parser, but export only bounded title/artist metadata.
        // No cookies, account information, download links or artwork leave the view.
        let script = """
        \(accessScript)
        const access = catalogAccess();
        if (access !== 'catalogue') return { state: access };
        const page = await (async () => { \(catalogScript) })();
        return {
          state: page.state, signedIn: page.signedIn === true,
          songs: (page.songs || []).slice(0, 30).map(({title, artist}) => ({
            title: Array.from(title).slice(0, 200).join(''),
            artist: Array.from(artist).slice(0, 200).join('')
          }))
        };
        """
        Task { @MainActor [weak self] in
            guard let self else { return }
            let value = try? await webView.callAsyncJavaScript(script, contentWorld: .defaultClient)
            guard step == self.navigation, isOfficial(webView.url) else { return }
            guard let data = value as? [String: Any], let page = data["state"] as? String else {
                self.report(state: "inspection_failed")
                return
            }
            self.state = self.challenged ? "verification" : page
            self.report(state: self.state, data: self.challenged ? [:] : data)
            if !self.interactive && (self.state == "catalogue" || self.state == "login") {
                self.deadline?.invalidate()
                NSApp.terminate(nil)
            }
        }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation: WKNavigation!, withError error: Error) {
        let error = error as NSError
        guard !(error.domain == NSURLErrorDomain && error.code == NSURLErrorCancelled) else { return }
        report(state: "navigation_failed", data: ["errorCode": error.code])
        if !interactive { exit(1) }
    }

    private func report(state: String, data: [String: Any] = [:]) {
        var output = data
        output["state"] = state
        if let httpStatus { output["httpStatus"] = httpStatus }
        if let json = try? JSONSerialization.data(withJSONObject: output, options: [.sortedKeys]) {
            print(String(decoding: json, as: UTF8.self))
            fflush(stdout)
        }
        window?.title = "UltraStar España catalog probe — \(state)"
    }
}

let args = Array(CommandLine.arguments.dropFirst())
guard Set(args).isSubset(of: ["--interactive", "--login"]), Set(args).count == args.count else {
    fputs("Usage: swift tools/local-remote/catalog_probe.swift [--interactive] [--login]\n", stderr)
    exit(2)
}
let interactive = args.contains("--interactive")
let assets = URL(fileURLWithPath: "mobile/assets", isDirectory: true)
do {
    let access = try String(contentsOf: assets.appendingPathComponent("catalog_access.js"), encoding: .utf8)
    let catalog = try String(contentsOf: assets.appendingPathComponent("catalog.js"), encoding: .utf8)
    let app = NSApplication.shared
    app.setActivationPolicy(interactive ? .regular : .prohibited)
    let probe = CatalogProbe(
        interactive: interactive, startAtLogin: args.contains("--login"),
        accessScript: access, catalogScript: catalog
    )
    app.delegate = probe
    withExtendedLifetime(probe) { app.run() }
} catch {
    fputs("Run the probe from the USCE repository root: \(error.localizedDescription)\n", stderr)
    exit(2)
}
