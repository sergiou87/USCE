using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Security.Cryptography;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading.Tasks;
using System.Web.Script.Serialization;
using System.Windows.Forms;
using Microsoft.Web.WebView2.Core;
using Microsoft.Web.WebView2.WinForms;

sealed class CatalogAccount : Form
{
    const string CatalogSite = "https://ultrastar-es.org";
    const string GoogleOrigin = "https://www.google.com";
    const string Search = GoogleOrigin + "/search?q=UltraStar+Espa%C3%B1a";
    const string Forum = CatalogSite + "/foro/ucp.php?mode=login";
    const string Catalog = CatalogSite + "/es/canciones";
    readonly WebView2 browser = new WebView2 { Dock = DockStyle.Fill };
    readonly JavaScriptSerializer json = new JavaScriptSerializer { MaxJsonLength = 4 * 1024 * 1024 };
    readonly Dictionary<string, Task<string>> coverResponses =
        new Dictionary<string, Task<string>>(StringComparer.Ordinal);
    readonly string scripts;
    CoreWebView2 web;
    ulong navigationId;
    bool pageLoaded;
    bool loadingCatalog;
    bool entryStarted;
    bool searchResultClicked;
    bool siteVerified;
    bool showingVerification;
    bool pendingVerification;
    Stopwatch requestTime;

    CatalogAccount()
    {
        using (var stream = typeof(CatalogAccount).Assembly.GetManifestResourceStream("catalog_account.js"))
        using (var reader = new StreamReader(stream))
            scripts = reader.ReadToEnd().Trim();
        ShowInTaskbar = false;
        Opacity = 0;
        Text = "UltraStar España verification";
        Width = 1000;
        Height = 740;
        Controls.Add(browser);
        Shown += async (_, args) => await Run();
        FormClosing += (_, args) => {
            if (!pendingVerification || args.CloseReason != CloseReason.UserClosing) return;
            args.Cancel = true;
            Opacity = 0;
        };
    }

    [STAThread]
    static void Main()
    {
        Console.InputEncoding = new UTF8Encoding(false);
        Console.OutputEncoding = new UTF8Encoding(false);
        Application.EnableVisualStyles();
        Application.Run(new CatalogAccount());
    }

    async Task Run()
    {
        try
        {
            while (true)
            {
                string line = await Task.Run(() => Console.ReadLine());
                if (line == null) break;
                requestTime = Stopwatch.StartNew();
                var action = HandleRequest(line);
                if (await Task.WhenAny(action, Task.Delay(30000)) != action)
                {
                    Console.WriteLine(showingVerification ? "verification_required" : "site_unavailable");
                    break;
                }
                Console.WriteLine(await action);
            }
        }
        catch (Exception)
        {
            Console.WriteLine("site_unavailable");
        }
        finally { pendingVerification = false; Close(); }
    }

    async Task Initialize()
    {
        if (web != null) return;
        var profile = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
            "usce", "CatalogAccount");
        var environment = await CoreWebView2Environment.CreateAsync(userDataFolder: profile);
        await browser.EnsureCoreWebView2Async(environment);
        web = browser.CoreWebView2;
        web.Settings.AreDevToolsEnabled = false;
        web.Settings.IsPasswordAutosaveEnabled = false;
        web.Settings.IsGeneralAutofillEnabled = false;
        web.Settings.IsWebMessageEnabled = false;
        web.NavigationStarting += (_, args) => {
            navigationId = args.NavigationId;
            pageLoaded = false;
            var target = Official(args.Uri);
            loadingCatalog = target != null &&
                Regex.IsMatch(target.AbsolutePath, @"^/(es|en)/canciones/?$");
            coverResponses.Clear();
        };
        web.NavigationCompleted += (_, args) => {
            if (args.NavigationId == navigationId)
                pageLoaded = args.IsSuccess && args.HttpStatusCode >= 200 && args.HttpStatusCode < 300;
        };
        web.WebResourceResponseReceived += (_, args) => {
            Uri url;
            if (loadingCatalog && coverResponses.Count < 128 && Uri.TryCreate(args.Request.Uri, UriKind.Absolute, out url) &&
                url.Scheme == "https" && url.Port == 443 && url.UserInfo == "" &&
                Regex.IsMatch(url.Host, @"^img[0-9]+\.ultrastar-es\.org$") && args.Response.StatusCode == 200)
                coverResponses[url.AbsoluteUri] = ReadCover(args.Response);
        };
        web.DownloadStarting += (_, args) => { args.Cancel = true; };
        web.PermissionRequested += (_, args) => { args.State = CoreWebView2PermissionState.Deny; };
    }

    static Uri Official(string address)
    {
        Uri url;
        return Uri.TryCreate(address, UriKind.Absolute, out url) && url.Scheme == "https" &&
            url.Port == 443 && url.UserInfo == "" &&
            (url.Host == "ultrastar-es.org" || url.Host == "www.ultrastar-es.org") ? url : null;
    }

    async Task<bool> Navigate(Func<Task<bool>> start)
    {
        var completion = new TaskCompletionSource<bool>();
        EventHandler<CoreWebView2NavigationCompletedEventArgs> completed =
            (_, args) => completion.TrySetResult(args.IsSuccess || args.HttpStatusCode >= 400);
        web.NavigationCompleted += completed;
        try { return await start() && await completion.Task; }
        finally { web.NavigationCompleted -= completed; }
    }

    Task<bool> Open(string address)
    {
        return Navigate(() => {
            web.Navigate(address);
            return Task.FromResult(true);
        });
    }

    async Task<object> Evaluate(string method, params object[] arguments)
    {
        if (Official(web.Source) == null) throw new InvalidOperationException();
        return await EvaluateOnPage("location.origin === 'https://ultrastar-es.org' || " +
            "location.origin === 'https://www.ultrastar-es.org'", method, arguments);
    }

    async Task<object> EvaluateOnPage(string condition, string method, params object[] arguments)
    {
        var result = json.Deserialize<Dictionary<string, object>>(await web.CallDevToolsProtocolMethodAsync(
            "Runtime.evaluate", json.Serialize(new {
                expression = "(" + condition + ") ? " + scripts + "." + method + "(..." +
                    json.Serialize(arguments) + ") : undefined",
                returnByValue = true, awaitPromise = true })));
        object value;
        if (result.ContainsKey("exceptionDetails") ||
            !((Dictionary<string, object>)result["result"]).TryGetValue("value", out value))
            throw new InvalidOperationException();
        return value;
    }

    static string StringField(Dictionary<string, object> obj, string key)
    {
        object value;
        return obj.TryGetValue(key, out value) ? value as string ?? "" : "";
    }

    static bool Flag(Dictionary<string, object> obj, string key)
    {
        object value;
        return obj.TryGetValue(key, out value) && Equals(value, true);
    }

    async Task<bool> CheckSiteEntry()
    {
        var address = new Uri(web.Source);
        if (pageLoaded && !searchResultClicked && address.GetLeftPart(UriPartial.Authority) == GoogleOrigin &&
            address.AbsolutePath == "/search")
        {
            await Navigate(async () => {
                searchResultClicked = Equals(await EvaluateOnPage(
                    "location.origin === 'https://www.google.com' && location.pathname === '/search'",
                    "openSearchResult"), true);
                return searchResultClicked;
            });
        }

        if (!pageLoaded || Official(web.Source) == null) return false;
        var checkedNavigation = navigationId;
        var challenge = await Evaluate("needsVerification");
        return Equals(challenge, false) && pageLoaded && navigationId == checkedNavigation;
    }

    async Task<Dictionary<string, object>> InspectCurrentPage(bool enteringSite)
    {
        if (enteringSite)
            return new Dictionary<string, object> { { "verification", !await CheckSiteEntry() } };
        // Redirects can leave the catalog site. Show the page for manual completion.
        if (Official(web.Source) == null)
            return new Dictionary<string, object> { { "verification", true } };
        return (Dictionary<string, object>)await Evaluate("inspect");
    }

    async Task<Dictionary<string, object>> Inspect(bool enteringSite = false)
    {
        var page = await InspectCurrentPage(enteringSite);
        pendingVerification = Flag(page, "verification");
        if (!pendingVerification) return page;
        showingVerification = true;
        Opacity = 1;
        Activate();
        try
        {
            // Let the official page run its normal check or ask the user to complete it.
            while (Flag(page, "verification") && requestTime.ElapsedMilliseconds < 24000)
            {
                await Task.Delay(500);
                try { page = await InspectCurrentPage(enteringSite); }
                catch (InvalidOperationException) { /* The site may be navigating. */ }
            }
            pendingVerification = Flag(page, "verification");
            return page;
        }
        finally
        {
            if (!IsDisposed && !pendingVerification) Opacity = 0;
            showingVerification = false;
        }
    }

    static string LoginFailure(Dictionary<string, object> page)
    {
        if (Flag(page, "invalidForm")) return "login_form_invalid";
        if (Flag(page, "incorrectPassword")) return "password_rejected";
        return "login_failed";
    }

    static async Task<string> ReadCover(CoreWebView2WebResourceResponseView response)
    {
        try
        {
            using (var content = await response.GetContentAsync())
            using (var output = new MemoryStream())
            {
                if (content == null) return "";
                const int maxCoverBytes = 32768;
                var buffer = new byte[8192];
                int count;
                // WebView2's stream only supports reads at buffer offset zero.
                while ((count = await content.ReadAsync(buffer, 0, buffer.Length)) != 0)
                {
                    if (output.Length + count > maxCoverBytes) return "";
                    output.Write(buffer, 0, count);
                }
                var bytes = output.GetBuffer();
                if (output.Length >= 3 && bytes[0] == 0xff && bytes[1] == 0xd8 && bytes[2] == 0xff)
                    return Convert.ToBase64String(bytes, 0, (int)output.Length);
            }
        }
        catch (Exception) { /* An unavailable cover should not hide the song. */ }
        return "";
    }

    async Task AddCover(Dictionary<string, object> song)
    {
        var source = StringField(song, "coverSource");
        song.Remove("coverSource");
        Task<string> response;
        if (!coverResponses.TryGetValue(source, out response)) return;
        string cover = await response;
        if (cover != "") song["cover"] = cover;
    }

    async Task<string> HandleRequest(string line)
    {
        if (Encoding.UTF8.GetByteCount(line) > 2048) return "unexpected_page";
        var request = json.Deserialize<Dictionary<string, object>>(line);
        string action = StringField(request, "action");
        if (action != "status" && action != "sign_in" && action != "sign_out" &&
            action != "search" && action != "install") return "unexpected_page";
        await Initialize();
        if (!siteVerified)
        {
            if (!entryStarted)
            {
                if (!await Open(Search)) return "site_unavailable";
                entryStarted = true;
            }
            if (Flag(await Inspect(enteringSite: true), "verification")) return "verification_required";
            siteVerified = true;
        }
        Dictionary<string, object> page = null;
        if (pendingVerification)
        {
            var resumed = await Inspect();
            if (Flag(resumed, "verification")) return "verification_required";
            var address = Official(web.Source);
            if (address != null && address.AbsolutePath == "/foro/ucp.php") page = resumed;
        }
        if (page == null)
        {
            if (!await Open(Forum)) return "site_unavailable";
            page = await Inspect();
        }
        if (Flag(page, "verification")) return "verification_required";
        Uri logout = Official(StringField(page, "logout"));

        if (action == "sign_in" && logout == null)
        {
            if (!Flag(page, "login")) return "unexpected_page";
            await Task.Delay(3000); // Allow the forum's ordinary form token to become valid.
            if (Flag(await Inspect(), "verification")) return "verification_required";
            bool submitted = await Navigate(async () => Equals(await Evaluate("submit",
                StringField(request, "username"), StringField(request, "password")), true));
            request.Remove("username");
            request.Remove("password");
            if (!submitted) return "login_failed";
            page = await Inspect();
            if (Flag(page, "verification")) return "verification_required";
            logout = Official(StringField(page, "logout"));
            if (logout == null && Flag(page, "login")) return LoginFailure(page);
        }
        else if (logout == null)
        {
            if (!Flag(page, "login")) return "unexpected_page";
            return action == "status" || action == "sign_out" ? "signed_out" : "catalog_login_required";
        }

        if (action == "sign_out")
        {
            if (logout.AbsolutePath != "/foro/ucp.php" || !await Open(logout.AbsoluteUri)) return "logout_failed";
            page = await Inspect();
            if (Flag(page, "verification")) return "verification_required";
            if (!await Open(Forum)) return "site_unavailable";
            page = await Inspect();
            if (Flag(page, "verification")) return "verification_required";
            return Official(StringField(page, "logout")) == null && Flag(page, "login") ? "signed_out" : "logout_failed";
        }

        Uri download = null;
        string target = Catalog;
        if (action == "search")
        {
            object number;
            int currentPage = request.TryGetValue("page", out number) && number is int ? (int)number : 1;
            string field;
            switch (StringField(request, "field"))
            {
                case "artist": field = "artista"; break;
                case "all": field = "busqueda"; break;
                default: field = "cancion"; break;
            }
            string query = StringField(request, "query");
            target += "?pagina=" + currentPage;
            if (query != "") target += "&" + field + "=" + Uri.EscapeDataString(query);
        }
        else if (action == "install")
        {
            download = Official(StringField(request, "download"));
            if (download == null) return "catalog_song_unavailable";
            target = new Uri(download, "/es/canciones").AbsoluteUri;
        }
        if (!await Open(target)) return "site_unavailable";
        page = await Inspect();
        if (Flag(page, "verification")) return "verification_required";
        if (Official(StringField(page, "logout")) == null)
            return action == "sign_in" ? LoginFailure(page) : action == "status" ? "signed_out" : "catalog_login_required";
        if (!Flag(page, "catalog")) return "unexpected_page";

        if (download != null)
        {
            var result = (Dictionary<string, object>)await Evaluate("torrent", download.AbsoluteUri);
            string data = StringField(result, "data");
            if (data.Length > 0)
            {
                Console.WriteLine("torrent:" + data);
                return "torrent_ready";
            }
            string state = StringField(result, "state");
            return state == "" ? "catalog_download_failed" : state;
        }

        var catalog = (Dictionary<string, object>)await Evaluate("catalog");
        var covers = new List<Task>();
        using (var sha = SHA256.Create())
        {
            foreach (Dictionary<string, object> song in (System.Collections.IEnumerable)catalog["songs"])
            {
                covers.Add(AddCover(song));
                string url = StringField(song, "download");
                if (Official(url) == null) { song.Remove("download"); continue; }
                song["id"] = BitConverter.ToString(sha.ComputeHash(Encoding.UTF8.GetBytes(url))).Replace("-", "").ToLowerInvariant();
            }
        }
        await Task.WhenAll(covers);
        Console.WriteLine("catalog:" + json.Serialize(catalog));
        return "signed_in";
    }
}
