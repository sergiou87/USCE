import AppKit
import CryptoKit
import ImageIO
import os
import WebKit

struct AccountRequest: Decodable {
    let action: String
    var username: String?
    var password: String?
    var query: String? = nil
    var field: String? = nil
    var page: Int? = nil
    var id: String? = nil
    var download: String? = nil
}

let catalog = URL(string: "https://ultrastar-es.org/es/canciones")!
let login = URL(string: "https://ultrastar-es.org/foro/ucp.php?mode=login")!
private let log = Logger(subsystem: "org.ultrastar.usce", category: "catalog-account")

func official(_ url: URL?) -> Bool {
    guard let url, let host = url.host else { return false }
    return url.scheme == "https" && ["ultrastar-es.org", "www.ultrastar-es.org"].contains(host)
        && (url.port == nil || url.port == 443) && url.user == nil && url.password == nil
}

private func isCatalogCover(_ url: URL?) -> Bool {
    guard let url, let host = url.host, url.scheme == "https", url.user == nil,
          url.password == nil, url.port == nil || url.port == 443 else { return false }
    return official(url) || host.range(of: #"^img[0-9]+\.ultrastar-es\.org$"#, options: .regularExpression) != nil
}

private final class CoverRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(isCatalogCover(request.url) && request.url?.host == task.originalRequest?.url?.host ? request : nil)
    }
}

private func catalogCover(_ address: String, origin: URL, session: URLSession, userAgent: String,
                          clearance: [HTTPCookie]) async -> String {
    guard let url = URL(string: address), isCatalogCover(url) else { return "" }
    var request = URLRequest(url: url, timeoutInterval: 2)
    request.setValue(origin.absoluteString, forHTTPHeaderField: "Referer")
    request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
    let cookies = clearance.filter { cookie in
        guard let host = url.host else { return false }
        let domain = cookie.domain.lowercased()
        guard host == domain || (domain.hasPrefix(".") && host.hasSuffix(domain)) else { return false }
        return url.path == cookie.path || url.path.hasPrefix(cookie.path.hasSuffix("/") ? cookie.path : cookie.path + "/")
    }
    request.setValue(HTTPCookie.requestHeaderFields(with: cookies)["Cookie"], forHTTPHeaderField: "Cookie")
    do {
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              http.mimeType?.hasPrefix("image/") == true, http.expectedContentLength <= 512 * 1024 else { return "" }
        var data = Data()
        for try await byte in bytes {
            guard data.count < 512 * 1024 else { return "" }
            data.append(byte)
        }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                       kCGImageSourceCreateThumbnailWithTransform: true,
                                       kCGImageSourceThumbnailMaxPixelSize: 240]
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return "" }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, "public.jpeg" as CFString, 1, nil) else { return "" }
        CGImageDestinationAddImage(destination, thumbnail, [kCGImageDestinationLossyCompressionQuality: 0.65] as CFDictionary)
        guard CGImageDestinationFinalize(destination), output.length <= 32768 else { return "" }
        return (output as Data).base64EncodedString()
    } catch { return "" }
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
    private var torrents: [String: URL] = [:]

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
                      ["status", "sign_in", "sign_out", "verify", "search", "install"].contains(request.action) else {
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
        let seconds: TimeInterval = interactive ? 120 : request.action == "install" ? 22 : 15
        deadline = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { [weak self] _ in
            guard let self else { return }
            self.finish(self.challenge || interactive ? "verification_required" : "site_unavailable")
        }
        if interactive { showVerificationWindow() }
        if resumeLogin {
            inspectPage()
            return
        }
        if request.action == "search" {
            var url = URLComponents(url: catalog, resolvingAgainstBaseURL: false)!
            let query = request.query ?? ""
            url.queryItems = [URLQueryItem(name: "pagina", value: String(request.page ?? 1))]
            if !query.isEmpty {
                url.queryItems?.append(URLQueryItem(name: request.field == "artist" ? "artista" : "cancion", value: query))
            }
            view.load(URLRequest(url: url.url!))
        } else if request.action == "install" {
            let torrent = request.download.flatMap(URL.init(string:)) ?? request.id.flatMap { torrents[$0] }
            guard let torrent, official(torrent) else { finish("catalog_song_unavailable"); return }
            if torrent.host == view.url?.host {
                Task { await fetchTorrent(torrent) }
            } else {
                view.load(URLRequest(url: URL(string: "/es/canciones", relativeTo: torrent)!.absoluteURL))
            }
        } else if request.action == "sign_in" || interactive { openLogin() }
        else { view.load(URLRequest(url: catalog)) }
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
        view.load(URLRequest(url: login, cachePolicy: .reloadIgnoringLocalCacheData))
    }

    func windowWillClose(_ notification: Notification) {
        if request.action == "verify" { finish("verification_required") }
    }

    private func finish(_ state: String) {
        log.info("Finished account action: \(state, privacy: .public)")
        canResumeLoginPage = request.action == "sign_in"
            && (state == "login_failed" || state == "login_form_invalid" || state == "verification_required" || state == "unexpected_page")
        navigation += 1
        if state == "signed_out" || state == "catalog_login_required" { torrents.removeAll() }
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
        // The result line contains only a fixed status code.
        print(state)
        fflush(stdout)
        receive()
    }

    private func finishSignedIn(onCatalog: Bool) async {
        if !onCatalog {
            view.load(URLRequest(url: catalog))
            return
        }
        let step = navigation
        let response = try? await view.callAsyncJavaScript("""
            const songs = [];
            for (const heading of document.querySelectorAll('h2,h3,h4')) {
              const artists = [...heading.querySelectorAll('a[href]')].filter(link => {
                try {
                  const url = new URL(link.href);
                  return url.origin === location.origin && /^\\/(es|en)\\/canciones\\/?$/.test(url.pathname) &&
                    url.searchParams.has('artista') && !url.searchParams.has('cancion');
                } catch { return false; }
              });
              if (!artists.length) continue;
              const range = document.createRange();
              range.selectNodeContents(heading);
              range.setStartAfter(artists[artists.length - 1]);
              const title = range.toString().replace(/\\s+/g, ' ').trim().replace(/^[-–—:·|]\\s*/, '');
              const artist = artists.map(link => link.textContent.trim()).join(', ');
              const row = heading.closest('li,article,tr,.card');
              const images = [...(row?.querySelectorAll('img') || [])];
              const image = images.find(item => item.naturalWidth >= 64 && item.naturalHeight >= 64)
                || images.find(item => !item.width || !item.height || (item.width >= 48 && item.height >= 48));
              const source = image?.dataset.src || image?.dataset.lazySrc || image?.currentSrc || image?.getAttribute('src')
                || (row?.querySelector('[style*="background-image"]')?.style.backgroundImage || row?.style.backgroundImage)
                  ?.match(/^url\\(["']?(.*?)["']?\\)$/)?.[1];
              let cover = '';
              try { if (source) cover = new URL(source, location.href).href; } catch {}
              const links = [...(row?.querySelectorAll('a[href*="/canciones/descargar/torrent/"]') || [])];
              const torrents = [...new Set(links.flatMap(link => {
                try {
                  const url = new URL(link.href);
                  return url.origin === location.origin && /^\\/(es|en)\\/canciones\\/descargar\\/torrent\\//.test(url.pathname)
                    ? [url.href] : [];
                } catch { return []; }
              }))];
              if (title && artist) songs.push({title: title.slice(0, 180), artist: artist.slice(0, 180),
                torrent: torrents.length === 1 ? torrents[0] : '', cover});
              if (songs.length === 30) break;
            }
            const current = new URL(location.href);
            const page = Number(current.searchParams.get('pagina') || 1);
            current.searchParams.delete('pagina');
            current.searchParams.sort();
            const next = [...document.querySelectorAll('a[href]')].some(link => {
              try {
                const target = new URL(link.href);
                if (target.origin !== current.origin || target.pathname !== current.pathname ||
                    Number(target.searchParams.get('pagina')) !== page + 1) return false;
                target.searchParams.delete('pagina');
                target.searchParams.sort();
                return target.search === current.search;
              } catch { return false; }
            });
            return {songs, page, next, userAgent: navigator.userAgent};
            """, contentWorld: .defaultClient) as? [String: Any]
        guard step == navigation else { return }
        if let response, let songs = response["songs"] as? [[String: String]],
           let host = view.url?.host, let origin = URL(string: "https://\(host)/") {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.httpShouldSetCookies = false
            configuration.timeoutIntervalForResource = 3
            let session = URLSession(configuration: configuration, delegate: CoverRedirects(), delegateQueue: nil)
            let userAgent = response["userAgent"] as? String ?? ""
            let clearance = await view.configuration.websiteDataStore.httpCookieStore.allCookies().filter { $0.name == "cf_clearance" }
            let covers = await withTaskGroup(of: (Int, String).self) { group in
                for (index, song) in songs.enumerated() {
                    let address = song["cover"] ?? ""
                    group.addTask { (index, await catalogCover(address, origin: origin, session: session,
                                                               userAgent: userAgent, clearance: clearance)) }
                }
                var result: [Int: String] = [:]
                for await (index, cover) in group where !cover.isEmpty { result[index] = cover }
                return result
            }
            session.finishTasksAndInvalidate()
            guard step == navigation else { return }
            if torrents.count > 256 { torrents.removeAll(keepingCapacity: true) }
            let rows = songs.enumerated().map { index, song -> [String: String] in
                var row = ["title": song["title"] ?? "", "artist": song["artist"] ?? ""]
                if let cover = covers[index] { row["cover"] = cover }
                if let link = song["torrent"], let url = URL(string: link), official(url), url.host == view.url?.host {
                    let id = SHA256.hash(data: Data(url.absoluteString.utf8)).map { String(format: "%02x", $0) }.joined()
                    torrents[id] = url
                    row["id"] = id
                    row["download"] = url.absoluteString
                }
                return row
            }
            let output: [String: Any] = ["songs": rows, "page": response["page"] ?? 1, "next": response["next"] ?? false]
            guard let payload = try? JSONSerialization.data(withJSONObject: output), payload.count <= 1536 * 1024 else {
                finish("unexpected_page"); return
            }
            print("catalog:" + String(decoding: payload, as: UTF8.self))
            log.info("Read \(songs.count) catalog songs and \(covers.count) covers from the signed-in site")
        } else {
            finish("unexpected_page"); return
        }
        finish("signed_in")
    }

    private func fetchTorrent(_ url: URL) async {
        let step = navigation
        let response = try? await view.callAsyncJavaScript("""
            const target = new URL(address);
            if (target.origin !== location.origin || !/^\\/(es|en)\\/canciones\\/descargar\\/torrent\\/(?:[A-Za-z0-9_+=/-]|%2[BbFf]|%3[Dd])+$/.test(target.pathname)) return {};
            const timeout = new AbortController();
            const timer = setTimeout(() => timeout.abort(), 15000);
            try {
              const result = await fetch(target, {mode: 'same-origin', credentials: 'same-origin', signal: timeout.signal});
              if (result.headers.get('cf-mitigated')?.toLowerCase() === 'challenge') return {state: 'verification_required'};
              const final = new URL(result.url || target.href);
              if (result.status === 401 || (final.pathname === '/foro/ucp.php' && final.searchParams.get('mode') === 'login'))
                return {state: 'catalog_login_required'};
              if (!result.ok || !result.body || /text\\/html|application\\/xhtml/i.test(result.headers.get('content-type') || '')) return {};
              const limit = 2 * 1024 * 1024;
              const reader = result.body.getReader();
              const parts = [];
              let length = 0;
              for (;;) {
                const {value, done} = await reader.read();
                if (done) break;
                length += value.length;
                if (length > limit) { await reader.cancel(); return {}; }
                for (let offset = 0; offset < value.length; offset += 8192)
                  parts.push(String.fromCharCode(...value.subarray(offset, offset + 8192)));
              }
              if (!parts[0]?.startsWith('d')) return {};
              return {data: btoa(parts.join(''))};
            } catch { return {}; }
            finally { clearTimeout(timer); }
            """, arguments: ["address": url.absoluteString], contentWorld: .defaultClient) as? [String: String]
        guard step == navigation else { return }
        if let data = response?["data"], data.utf8.count <= ((2 * 1024 * 1024 + 2) / 3) * 4 {
            print("torrent:" + data)
            finish("torrent_ready")
        } else {
            finish(response?["state"] ?? "catalog_download_failed")
        }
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
                const login = location.pathname === '/foro/ucp.php' && !!document.querySelector('input[type=password]');
                if (login && rememberLogin) {
                  const form = document.querySelector('input[type=password][name=password]')?.form;
                  const remember = form?.querySelector('input[type=checkbox][name=autologin]');
                  if (remember && !remember.checked && !remember.matches(':disabled')) remember.click();
                }
                const pageText = login ? document.body?.innerText || '' : '';
                return {
                  logout,
                  login,
                  invalidForm: /el formulario enviado no era válido|the submitted form was invalid/i.test(pageText),
                  incorrectPassword: /ha especificado una contraseña incorrecta|you have specified an incorrect password/i.test(pageText),
                  catalog: /^\\/(es|en)\\/canciones\\/?$/.test(location.pathname)
                };
                """, arguments: ["rememberLogin": request.action == "verify"], contentWorld: .defaultClient) as? [String: Any]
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
                if signedIn { await finishSignedIn(onCatalog: onCatalog); return }
                if attempted {
                    if result["invalidForm"] as? Bool == true { finish("login_form_invalid"); return }
                    if result["incorrectPassword"] as? Bool == true { finish("password_rejected"); return }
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
                if confirmingVerification && onCatalog {
                    if signedIn { await finishSignedIn(onCatalog: true) }
                    else { finish("signed_out") }
                }
            case "search":
                if signedIn && onCatalog { await finishSignedIn(onCatalog: true) }
                else { finish("catalog_login_required") }
            case "install":
                let torrent = request.download.flatMap(URL.init(string:)) ?? request.id.flatMap { self.torrents[$0] }
                if signedIn, onCatalog, let torrent, official(torrent), torrent.host == view.url?.host {
                    await fetchTorrent(torrent)
                } else { finish("catalog_login_required") }
            default:
                if signedIn { await finishSignedIn(onCatalog: onCatalog) }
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
        // Let the forum's form token age past phpBB's minimum submission time.
        // The website still performs the usual token and credential checks.
        try? await Task.sleep(nanoseconds: 3_000_000_000)
        guard step == navigation else { return }
        let submitted = try? await view.callAsyncJavaScript("""
            if (location.protocol !== 'https:' || !['ultrastar-es.org', 'www.ultrastar-es.org'].includes(location.hostname) ||
                (location.port && location.port !== '443') || location.pathname !== '/foro/ucp.php') return false;
            const verification = () => document.querySelector(
              '#challenge-form, #cf-challenge-running, #challenge-stage, .cf-turnstile');
            const ready = element => element && element.getClientRects().length > 0 &&
              getComputedStyle(element).visibility === 'visible' && !element.matches(':disabled');
            const fields = () => {
              for (const pass of document.querySelectorAll('input[type=password][name=password]')) {
                const form = pass.form;
                if (!form || form.method.toLowerCase() !== 'post') continue;
                const action = new URL(form.action);
                if (action.origin !== location.origin || action.pathname !== '/foro/ucp.php' ||
                    action.searchParams.get('mode') !== 'login') continue;
                const user = form.querySelector('input[name=username]');
                const remember = form.querySelector('input[type=checkbox][name=autologin]');
                const submit = form.querySelector('input[type=submit][name=login], button[type=submit][name=login]');
                if (ready(user) && ready(pass) && ready(submit) && !user.readOnly && !pass.readOnly &&
                    !submit.hasAttribute('formaction') && !submit.hasAttribute('formmethod') &&
                    !submit.hasAttribute('formtarget')) return { user, pass, remember, submit };
              }
              return null;
            };
            const until = performance.now() + 4000;
            do {
              if (verification()) return 'verification';
              const form = fields();
              if (form) {
                const { user, pass, remember, submit } = form;
                const fill = (field, value) => {
                  field.focus();
                  field.value = value;
                  field.dispatchEvent(new Event('input', { bubbles: true }));
                  field.dispatchEvent(new Event('change', { bubbles: true }));
                };
                try {
                  fill(user, username);
                  fill(pass, password);
                  if (remember && !remember.checked && !remember.matches(':disabled')) remember.click();
                  submit.focus();
                  if (verification()) return 'verification';
                  if (fields()?.submit !== submit) return false;
                  submit.click();
                  return true;
                } finally { pass.value = ''; }
              }
              await new Promise(resolve => setTimeout(resolve, 150));
            } while (performance.now() < until);
            return false;
            """, arguments: ["username": username, "password": password], contentWorld: .defaultClient)
        guard step == navigation else { return }
        if submitted as? String == "verification" { finish("verification_required") }
        else if submitted as? Bool == false { finish("unexpected_page") }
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
