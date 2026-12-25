import 'dart:async';
import 'dart:convert';
// Keep compatibility with Flutter releases that ship Material in the SDK.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:url_launcher/url_launcher.dart';

import 'catalog_covers.dart';
import 'server.dart';
import 'song_details.dart';
import 'song_search_field.dart';
import 'song_thumbnail.dart';

final _catalog = Uri.parse('https://ultrastar-es.org/es/canciones');
final _google = Uri.https('google.com', '/');
final _googleResults = Uri.https('www.google.com', '/search', {
  'q': 'UltraStar España site:ultrastar-es.org',
});
final _googleLucky = _googleResults.replace(
  queryParameters: {..._googleResults.queryParameters, 'btnI': '1'},
);
const _officialHosts = {'ultrastar-es.org', 'www.ultrastar-es.org'};
final _catalogPath = RegExp(r'^/(es|en)/canciones/?$');
final _torrentPath = RegExp(
  r'^/(es|en)/canciones/descargar/torrent/(?:[A-Za-z0-9_+=/-]|%2[BbFf]|%3[Dd])+$',
);

bool _isWebUrl(Uri? uri) =>
    uri != null &&
    (uri.scheme == 'https' || uri.scheme == 'http') &&
    uri.host.isNotEmpty;

bool _official(Uri? uri) =>
    uri != null &&
    uri.scheme == 'https' &&
    uri.port == 443 &&
    uri.userInfo.isEmpty &&
    _officialHosts.contains(uri.host);

bool _challengeResponse(Map<String, String>? headers) =>
    headers?.entries.any(
      (header) =>
          header.key.toLowerCase() == 'cf-mitigated' &&
          header.value.trim().toLowerCase() == 'challenge',
    ) ??
    false;

Uri? _readLink(Object? value, Uri page, RegExp path) {
  final uri = value is String ? Uri.tryParse(value) : null;
  if (!_official(uri) ||
      uri!.origin != page.origin ||
      !path.hasMatch(uri.path)) {
    return null;
  }
  return uri;
}

ImageProvider? _readArtwork(Object? value) {
  if (value is! String || value.length > 128 * 1024) return null;
  const jpeg = 'data:image/jpeg;base64,';
  if (value.startsWith(jpeg)) {
    try {
      return MemoryImage(base64Decode(value.substring(jpeg.length)));
    } on FormatException {
      return null;
    }
  }
  final uri = Uri.tryParse(value);
  if (uri == null ||
      uri.scheme != 'https' ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty ||
      isCatalogCover(uri) ||
      _officialHosts.contains(uri.host)) {
    return null;
  }
  return NetworkImage(uri.toString());
}

typedef _Song = ({
  String title,
  String artist,
  Uri? torrent,
  ImageProvider? thumbnail,
  Uri? protectedCover,
});

enum _Access { login, verification }

enum _Verification { browser, returning }

enum _CatalogRequest { page, torrent }

class CatalogPage extends StatefulWidget {
  const CatalogPage({
    super.key,
    required this.onTorrent,
    required this.scrollController,
    required this.active,
  });

  final Future<void> Function(Uint8List) onTorrent;
  final ScrollController scrollController;
  final bool active;

  @override
  State<CatalogPage> createState() => _CatalogPageState();
}

class _CatalogPageState extends State<CatalogPage> with WidgetsBindingObserver {
  final _query = TextEditingController();
  final _accessScript = rootBundle.loadString('assets/catalog_access.js');
  final _extractor = rootBundle.loadString('assets/catalog.js');
  final _reader = rootBundle.loadString('assets/torrent.js');
  final _covers = CatalogCovers();
  final _coverImages = <Uri, Future<Uint8List?>>{};
  String? _coverUserAgent;
  final _clock = Stopwatch()..start();
  final _blockedAttempts = <_CatalogRequest, int>{};
  Duration _retryAfter = Duration.zero;
  InAppWebViewController? _web;
  InAppWebViewController? _browserWeb;
  Uri _catalogUrl = _catalog;
  List<_Song> _songs = [];
  Uri? _previous;
  Uri? _next;
  int _page = 1;
  int _navigation = 0;
  int? _blockedNavigation;
  int? _challengeNavigation;
  _Verification? _verification;
  Timer? _verificationTimer;
  int _browserNavigation = 0;
  String? _blockedBrowserPage;
  bool _loading = true;
  bool _hasResults = false;
  bool _signedIn = false;
  URLRequest? _browserRequest;
  _Access? _access;
  Uri? _sending;
  String _field = 'cancion';
  String? _notice;

  Uri get _login => _catalogUrl.resolve('/foro/ucp.php?mode=login');

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void handleStatusBarTap() {
    if (!widget.active) return;
    final visibleWeb = _browserRequest != null
        ? _browserWeb
        : (_access != null ? _web : null);
    if (visibleWeb != null) {
      unawaited(visibleWeb.scrollTo(x: 0, y: 0, animated: true));
    }
  }

  void _backOff(_CatalogRequest request) {
    final attempts = _blockedAttempts[request] ?? 0;
    final deadline = _clock.elapsed + Duration(seconds: 5 << attempts);
    if (deadline > _retryAfter) _retryAfter = deadline;
    if (attempts < 4) _blockedAttempts[request] = attempts + 1;
  }

  bool _canRequest() {
    final remaining = _retryAfter - _clock.elapsed;
    if (remaining <= Duration.zero) return true;
    final seconds = (remaining.inMilliseconds / 1000).ceil();
    setState(() => _notice = 'Espera $seconds s antes de volver a intentarlo.');
    return false;
  }

  void _recordBlockedNavigation() {
    if (_blockedNavigation == _navigation) return;
    _blockedNavigation = _navigation;
    _backOff(_CatalogRequest.page);
  }

  void _checkPageResponse(
    WebUri? url,
    int? status,
    Map<String, String>? headers,
  ) {
    if (!mounted ||
        _browserRequest != null ||
        !_official(Uri.tryParse(url?.toString() ?? ''))) {
      return;
    }
    final challenge = _challengeResponse(headers);
    if (!challenge && status != 403) return;
    _recordBlockedNavigation();
    if (challenge) {
      _challengeNavigation = _navigation;
      setState(() => _access = _Access.verification);
    }
  }

  void _afterBackoff(VoidCallback action) {
    _verificationTimer?.cancel();
    final delay = _retryAfter - _clock.elapsed;
    _verificationTimer = Timer(delay, action);
  }

  void _openVerification(Uri googleUrl) {
    _verification = _Verification.browser;
    _browse(URLRequest(url: WebUri(googleUrl.toString())));
  }

  void _findVerificationPage() {
    final navigation = _navigation;
    _afterBackoff(() {
      if (!mounted ||
          navigation != _navigation ||
          _loading ||
          _browserRequest != null ||
          _access != _Access.verification) {
        return;
      }
      _openVerification(_googleLucky);
    });
  }

  void _showVerification() {
    _recordBlockedNavigation();
    final needsBrowser = _verification == null;
    setState(() {
      _access = _Access.verification;
      _loading = false;
      _notice = needsBrowser ? 'Buscando UltraStar España en Google…' : null;
    });
    if (needsBrowser) _findVerificationPage();
  }

  void _startLoad({Uri? catalog, _Access? access}) {
    _verificationTimer?.cancel();
    if (access != _Access.verification) _verification = null;
    _navigation++;
    setState(() {
      if (catalog != null) _catalogUrl = catalog;
      _access = access;
      _loading = true;
      _notice = null;
      _hasResults = false;
      _signedIn = false;
      _songs = [];
      _previous = null;
      _next = null;
    });
  }

  Future<void> _open(
    Uri url, {
    _Access? access,
    bool replacePendingSearch = false,
  }) async {
    final controller = _web;
    if (controller == null ||
        (_loading && (!replacePendingSearch || url == _catalogUrl)) ||
        _sending != null ||
        !_canRequest()) {
      return;
    }
    final catalog = _catalogPath.hasMatch(url.path) ? url : null;
    _startLoad(catalog: catalog, access: access);
    final navigation = _navigation;
    try {
      await controller.loadUrl(
        urlRequest: URLRequest(url: WebUri(url.toString())),
      );
    } on PlatformException {
      if (mounted && navigation == _navigation) {
        _loadError('No se pudo abrir UltraStar España.');
      }
    }
  }

  void _loadError(String message) {
    _navigation++;
    setState(() {
      _loading = false;
      _signedIn = false;
      _notice = message;
    });
  }

  void _browse(URLRequest request) {
    _verificationTimer?.cancel();
    _navigation++;
    _browserNavigation++;
    _browserWeb = null;
    _blockedBrowserPage = null;
    setState(() {
      _browserRequest = request;
      _loading = false;
      _signedIn = false;
      _notice = null;
    });
  }

  Future<void> _readPage(InAppWebViewController controller, WebUri? url) async {
    if (!mounted || _browserRequest != null) return;
    final loaded = Uri.tryParse(url?.toString() ?? '');
    if (loaded == null || !_official(loaded)) return;
    final navigation = _navigation;
    try {
      final result = await controller
          .callAsyncJavaScript(
            functionBody: '${await _accessScript}\n${await _extractor}',
          )
          .timeout(const Duration(seconds: 10));
      final page = Uri.tryParse((await controller.getUrl())?.toString() ?? '');
      // Cloudflare can update the query string without starting a navigation.
      if (!mounted ||
          navigation != _navigation ||
          page == null ||
          page.origin != loaded.origin ||
          page.path != loaded.path) {
        return;
      }
      final data = result?.value;
      if (_challengeNavigation == navigation ||
          (data is Map && data['state'] == 'verification')) {
        _showVerification();
        return;
      }
      if (_blockedNavigation == navigation) {
        setState(() {
          _loading = false;
          _notice = 'UltraStar España bloqueó la solicitud.';
        });
        return;
      }
      if (data is Map &&
          data['state'] == 'catalogue' &&
          data['songs'] is List) {
        final songs = <_Song>[];
        for (final item in data['songs'] as List) {
          if (item is Map &&
              item['title'] is String &&
              item['artist'] is String) {
            final thumbnail = item['thumbnail'];
            final imageUrl = thumbnail is String
                ? Uri.tryParse(thumbnail)
                : null;
            songs.add((
              title: item['title'] as String,
              artist: item['artist'] as String,
              torrent: _readLink(item['torrent'], page, _torrentPath),
              thumbnail: _readArtwork(thumbnail),
              protectedCover: imageUrl != null && isCatalogCover(imageUrl)
                  ? imageUrl
                  : null,
            ));
          }
        }
        if (widget.scrollController.hasClients) {
          widget.scrollController.jumpTo(0);
        }
        _verificationTimer?.cancel();
        _verification = null;
        _blockedAttempts.remove(_CatalogRequest.page);
        setState(() {
          final userAgent = data['userAgent'];
          _coverUserAgent = userAgent is String && userAgent.isNotEmpty
              ? userAgent
              : null;
          _coverImages.clear();
          _catalogUrl = page;
          _songs = songs;
          _page = data['page'] is num ? (data['page'] as num).toInt() : 1;
          _previous = _readLink(data['previous'], page, _catalogPath);
          _next = _readLink(data['next'], page, _catalogPath);
          _hasResults = true;
          _signedIn = data['signedIn'] == true;
          _loading = false;
          _access = null;
          _notice = null;
        });
      } else if (_access != null || (data is Map && data['state'] == 'login')) {
        final login = data is Map && data['state'] == 'login';
        if (login) _blockedAttempts.remove(_CatalogRequest.page);
        setState(() {
          if (login) _access = _Access.login;
          _loading = false;
        });
      } else {
        _loadError('No se pudieron leer los resultados de UltraStar España.');
      }
    } on Exception {
      if (mounted && navigation == _navigation) {
        if (_challengeNavigation == navigation) {
          _showVerification();
        } else {
          _loadError('No se pudo leer la página de UltraStar España.');
        }
      }
    }
  }

  Future<void> _send(InAppWebViewController controller, Uri url) async {
    if (!mounted || _sending != null || _loading) return;
    if (!_signedIn) {
      _showLoginRequired();
      return;
    }
    if (!_canRequest()) return;
    final navigation = _navigation;
    setState(() {
      _sending = url;
      _notice = null;
    });
    try {
      final current = Uri.tryParse((await controller.getUrl()).toString());
      if (!_official(current) ||
          !_official(url) ||
          current!.origin != url.origin) {
        throw const ServerError(
          'Vuelve al catálogo oficial e inténtalo de nuevo.',
        );
      }
      final result = await controller
          .callAsyncJavaScript(
            functionBody: '${await _accessScript}\n${await _reader}',
            arguments: {'downloadUrl': url.toString(), 'limit': torrentLimit},
          )
          .timeout(const Duration(seconds: 20));
      final payload = result?.value;
      if (!mounted || navigation != _navigation) return;
      if (payload is Map && payload['loginRequired'] == true) {
        _showLoginRequired();
        return;
      }
      if (payload is Map && payload['blocked'] == true) {
        _backOff(_CatalogRequest.torrent);
        if (payload['challenge'] == true) {
          setState(() {
            _access = _Access.verification;
            _signedIn = false;
            _notice = 'Buscando UltraStar España en Google…';
          });
          _findVerificationPage();
          return;
        }
        throw const ServerError(
          'UltraStar España bloqueó la descarga. Comprueba la sesión o abre '
          'la web en el navegador e importa el torrent desde Descargas.',
        );
      }
      if (payload is! Map || payload['data'] is! String) {
        throw ServerError(
          payload is Map && payload['error'] is String
              ? payload['error'] as String
              : 'No se recibió el torrent. Puedes importarlo desde Descargas.',
        );
      }
      final encoded = payload['data'] as String;
      if (encoded.length > ((torrentLimit + 2) ~/ 3) * 4) {
        throw const ServerError('El archivo .torrent supera los 2 MB.');
      }
      final bytes = base64Decode(encoded);
      _blockedAttempts.remove(_CatalogRequest.torrent);
      await widget.onTorrent(bytes);
    } on ServerError catch (error) {
      if (mounted) setState(() => _notice = error.message);
    } on Exception {
      if (mounted) {
        setState(
          () => _notice =
              'No se pudo obtener el torrent. Puedes importarlo desde Descargas.',
        );
      }
    } finally {
      if (mounted) setState(() => _sending = null);
    }
  }

  void _showLoginRequired() {
    if (_signedIn) setState(() => _signedIn = false);
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: const Text(
            'Necesitas iniciar sesión en UltraStar España para descargar canciones.',
          ),
          action: SnackBarAction(
            label: 'Iniciar sesión',
            onPressed: () => _open(_login, access: _Access.login),
          ),
        ),
      );
  }

  void _search(String input, {bool dismissKeyboard = true}) {
    if (dismissKeyboard) FocusScope.of(context).unfocus();
    final query = input.trim();
    unawaited(
      _open(
        _catalogUrl.replace(
          queryParameters: {if (query.isNotEmpty) _field: query},
        ),
        replacePendingSearch: true,
      ),
    );
  }

  Future<void> _openExternal() async {
    if (!await launchUrl(_catalogUrl, mode: LaunchMode.externalApplication) &&
        mounted) {
      setState(() => _notice = 'No se pudo abrir el navegador del móvil.');
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _verificationTimer?.cancel();
    _covers.close();
    _query.dispose();
    super.dispose();
  }

  VoidCallback? _downloadAction(_Song song) {
    if (_sending != null || _loading) return null;
    if (!_signedIn) return _showLoginRequired;
    final web = _web;
    final torrent = song.torrent;
    if (web == null || torrent == null) return null;
    return () => unawaited(_send(web, torrent));
  }

  Future<void> _openSong(_Song song) async {
    FocusScope.of(context).unfocus();
    final navigation = _navigation;
    final install = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => SongDetailsPage(
          title: song.title,
          artist: song.artist,
          source: 'Catálogo · UltraStar España',
          cover: _thumbnail(song, size: 240),
          canInstall: _downloadAction(song) != null,
        ),
      ),
    );
    if (install == true && mounted && navigation == _navigation) {
      _downloadAction(song)?.call();
    }
  }

  Widget _thumbnail(_Song song, {double size = 48}) {
    final url = song.protectedCover;
    final userAgent = _coverUserAgent;
    if (url == null || userAgent == null) {
      return SongThumbnail(image: song.thumbnail, size: size);
    }
    final navigation = _navigation;
    final cover = _coverImages.putIfAbsent(
      url,
      () => _covers.load(
        url: url,
        page: _catalogUrl,
        userAgent: userAgent,
        isCurrent: () => mounted && navigation == _navigation,
      ),
    );
    return FutureBuilder<Uint8List?>(
      key: ValueKey(url),
      future: cover,
      builder: (_, snapshot) {
        final bytes = snapshot.data;
        return SongThumbnail(
          image: bytes == null ? null : MemoryImage(bytes),
          size: size,
        );
      },
    );
  }

  Widget _searchBar() => Padding(
    padding: const EdgeInsets.fromLTRB(16, 8, 8, 4),
    child: Row(
      children: [
        Expanded(
          child: SongSearchField(
            controller: _query,
            enabled: _sending == null,
            onSubmitted: _search,
            onClear: () => _search('', dismissKeyboard: false),
            label: _field == 'cancion'
                ? 'Buscar por título'
                : 'Buscar por artista',
          ),
        ),
        PopupMenuButton<String>(
          tooltip: 'Opciones del catálogo',
          enabled: _sending == null,
          onSelected: (action) {
            switch (action) {
              case 'login':
                if (!_signedIn && !_loading) {
                  unawaited(_open(_login, access: _Access.login));
                }
              case 'external':
                unawaited(_openExternal());
              case 'reload':
                unawaited(_open(_catalogUrl));
            }
          },
          itemBuilder: (_) => [
            if (!_signedIn && !_loading)
              const PopupMenuItem(
                value: 'login',
                child: Text('Iniciar sesión en UltraStar España'),
              ),
            const PopupMenuItem(
              value: 'reload',
              child: Text('Recargar catálogo'),
            ),
            const PopupMenuItem(
              value: 'external',
              child: Text('Abrir en navegador externo'),
            ),
          ],
        ),
      ],
    ),
  );

  Widget _results(BuildContext context) => Column(
    children: [
      _searchBar(),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
        child: Align(
          alignment: AlignmentDirectional.centerStart,
          child: SegmentedButton<String>(
            showSelectedIcon: false,
            segments: const [
              ButtonSegment(value: 'cancion', label: Text('Título')),
              ButtonSegment(value: 'artista', label: Text('Artista')),
            ],
            selected: {_field},
            onSelectionChanged: _sending == null
                ? (selection) {
                    setState(() => _field = selection.single);
                    if (_query.text.trim().isNotEmpty) _search(_query.text);
                  }
                : null,
          ),
        ),
      ),
      if (_loading || _sending != null) const LinearProgressIndicator(),
      if (_notice case final notice?)
        MaterialBanner(
          content: Text(notice),
          actions: [
            if (!_hasResults)
              TextButton(
                onPressed: () => _open(_catalogUrl),
                child: const Text('Reintentar'),
              ),
            if (_hasResults)
              TextButton(
                onPressed: () => setState(() => _notice = null),
                child: const Text('Cerrar'),
              ),
          ],
        ),
      if (_hasResults && _songs.isNotEmpty)
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
          child: Align(
            alignment: AlignmentDirectional.centerStart,
            child: Text(
              '${_songs.length} ${_songs.length == 1 ? 'canción' : 'canciones'} en esta página',
              style: Theme.of(context).textTheme.labelLarge,
            ),
          ),
        ),
      Expanded(
        child: _songs.isEmpty
            ? Center(
                child: Text(
                  _loading
                      ? 'Cargando UltraStar España…'
                      : _hasResults
                      ? 'No se encontraron canciones.'
                      : 'Catálogo de UltraStar España',
                ),
              )
            : ListView.builder(
                controller: widget.scrollController,
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
                itemCount: _songs.length,
                itemBuilder: (_, index) {
                  final song = _songs[index];
                  final torrent = song.torrent;
                  return Card(
                    child: ListTile(
                      onTap: () => unawaited(_openSong(song)),
                      leading: _thumbnail(song),
                      title: Text(song.title),
                      subtitle: Text(song.artist),
                      trailing: IconButton(
                        tooltip: 'Instalar en UltraStar',
                        onPressed: _downloadAction(song),
                        icon: _sending != null && _sending == torrent
                            ? const SizedBox.square(
                                dimension: 20,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : const Icon(Icons.download_outlined),
                      ),
                    ),
                  );
                },
              ),
      ),
      if (_previous != null || _next != null)
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceEvenly,
          children: [
            IconButton(
              tooltip: 'Página anterior',
              onPressed: _previous == null || _sending != null
                  ? null
                  : () => _open(_previous!),
              icon: const Icon(Icons.chevron_left),
            ),
            Text('Página $_page'),
            IconButton(
              tooltip: 'Página siguiente',
              onPressed: _next == null || _sending != null
                  ? null
                  : () => _open(_next!),
              icon: const Icon(Icons.chevron_right),
            ),
          ],
        ),
    ],
  );

  Widget _webView() => InAppWebView(
    initialUrlRequest: URLRequest(url: WebUri(_catalog.toString())),
    initialSettings: InAppWebViewSettings(
      // On iOS these select WKWebsiteDataStore.default(). Catalogue requests
      // and the torrent fetch use this view's own cookies and User-Agent.
      incognito: false,
      cacheEnabled: true,
      useShouldOverrideUrlLoading: true,
      useOnNavigationResponse: true,
      scrollsToTop: false,
      allowFileAccess: false,
      allowContentAccess: false,
      javaScriptBridgeForMainFrameOnly: true,
    ),
    onWebViewCreated: (controller) => _web = controller,
    onLoadStart: (_, url) {
      if (!mounted || _browserRequest != null) return;
      _navigation++;
      setState(() {
        _loading = true;
        _signedIn = false;
      });
    },
    onLoadStop: _readPage,
    onReceivedHttpError: (_, request, response) {
      if (request.isForMainFrame == true) {
        _checkPageResponse(request.url, response.statusCode, response.headers);
      }
    },
    onNavigationResponse: (_, navigation) async {
      final response = navigation.response;
      if (navigation.isForMainFrame && response != null) {
        _checkPageResponse(response.url, response.statusCode, response.headers);
      }
      return NavigationResponseAction.ALLOW;
    },
    onReceivedError: (_, request, error) {
      if (request.isForMainFrame == true &&
          mounted &&
          _browserRequest == null &&
          error.type != WebResourceErrorType.CANCELLED) {
        _loadError('No se pudo abrir UltraStar España: ${error.description}');
      }
    },
    shouldOverrideUrlLoading: (controller, action) async {
      if (action.isForMainFrame != true) return NavigationActionPolicy.ALLOW;
      final url = Uri.tryParse(action.request.url?.toString() ?? '');
      if (!_official(url)) {
        if (mounted && _browserRequest == null && _isWebUrl(url)) {
          _browse(action.request);
        }
        return NavigationActionPolicy.CANCEL;
      }
      if (_torrentPath.hasMatch(url!.path)) {
        if (action.hasGesture == true ||
            action.navigationType == NavigationType.LINK_ACTIVATED) {
          unawaited(_send(controller, url));
        }
        return NavigationActionPolicy.CANCEL;
      }
      return NavigationActionPolicy.ALLOW;
    },
  );

  String? _browserPageKey(Uri? page) =>
      _official(page) ? '${page!.origin}${page.path}' : null;

  void _checkBrowserResponse(
    WebUri? url,
    int? status,
    Map<String, String>? headers,
  ) {
    final key = _browserPageKey(Uri.tryParse(url?.toString() ?? ''));
    if (key == null) return;
    if ((status != null && status >= 400) || _challengeResponse(headers)) {
      _blockedBrowserPage = key;
    } else if (status != null &&
        status >= 200 &&
        status < 300 &&
        _blockedBrowserPage == key) {
      _blockedBrowserPage = null;
    }
  }

  // The plugin can wrap the same platform controller in different Dart objects.
  bool _isCurrentBrowser(InAppWebViewController controller) =>
      mounted && identical(_browserWeb?.platform, controller.platform);

  bool _isVerifyingInBrowser(
    InAppWebViewController controller,
    int navigation,
  ) =>
      _isCurrentBrowser(controller) &&
      navigation == _browserNavigation &&
      _verification == _Verification.browser;

  Future<void> _readBrowserVerification(
    InAppWebViewController controller,
    WebUri? url,
  ) async {
    final navigation = _browserNavigation;
    if (!_isVerifyingInBrowser(controller, navigation)) return;
    try {
      final current = await controller.getUrl() ?? url;
      final key = _browserPageKey(Uri.tryParse(current?.toString() ?? ''));
      if (key == null ||
          key == _blockedBrowserPage ||
          !_isVerifyingInBrowser(controller, navigation)) {
        return;
      }
      final script = await _accessScript;
      final state = await controller.evaluateJavascript(
        source: '(function () { $script\nreturn catalogAccess(); })()',
      );
      if ((state != 'catalogue' && state != 'website') ||
          key == _blockedBrowserPage ||
          !_isVerifyingInBrowser(controller, navigation)) {
        return;
      }
      setState(
        () => _notice = 'Verificación completada. Abriendo el catálogo…',
      );
      _afterBackoff(() {
        if (key != _blockedBrowserPage &&
            _isVerifyingInBrowser(controller, navigation)) {
          unawaited(_returnFromVerification());
        }
      });
    } on PlatformException {
      // The WebView may have been closed while the check was in progress.
    }
  }

  Future<void> _returnFromVerification() async {
    _verification = _Verification.returning;
    _browserWeb = null;
    setState(() {
      _browserRequest = null;
      _loading = false;
    });
    await _open(_catalogUrl, access: _Access.verification);
  }

  // Keep the catalogue's bridge and download handler out of general browsing.
  Widget _browserView(URLRequest request) => InAppWebView(
    key: ObjectKey(request),
    initialUrlRequest: request,
    initialSettings: InAppWebViewSettings(
      useShouldOverrideUrlLoading: true,
      useOnNavigationResponse: true,
      allowFileAccess: false,
      allowContentAccess: false,
      allowsLinkPreview: false,
      javaScriptBridgeEnabled: false,
      scrollsToTop: false,
    ),
    onWebViewCreated: (controller) => _browserWeb = controller,
    onLoadStart: (controller, _) {
      if (!_isCurrentBrowser(controller)) return;
      _browserNavigation++;
      _blockedBrowserPage = null;
    },
    onLoadStop: _readBrowserVerification,
    onReceivedHttpError: (controller, request, response) {
      if (_isCurrentBrowser(controller) && request.isForMainFrame == true) {
        _checkBrowserResponse(
          request.url,
          response.statusCode,
          response.headers,
        );
      }
    },
    onNavigationResponse: (controller, navigation) async {
      final response = navigation.response;
      if (_isCurrentBrowser(controller) &&
          navigation.isForMainFrame &&
          response != null) {
        _checkBrowserResponse(
          response.url,
          response.statusCode,
          response.headers,
        );
      }
      return NavigationResponseAction.ALLOW;
    },
    // The iOS plugin loads links targeting a new window in this view by default.
    shouldOverrideUrlLoading: (_, action) async {
      final url = Uri.tryParse(action.request.url?.toString() ?? '');
      return !action.isForMainFrame || _isWebUrl(url)
          ? NavigationActionPolicy.ALLOW
          : NavigationActionPolicy.CANCEL;
    },
  );

  Future<void> _reloadCatalog() async {
    if (_access == _Access.verification) {
      if (_loading || !_canRequest()) return;
      if (_browserRequest != null) {
        await _returnFromVerification();
      } else {
        _openVerification(_googleLucky);
      }
      return;
    }
    if (_browserRequest != null) {
      _browserWeb = null;
      setState(() => _browserRequest = null);
    }
    await _open(_catalogUrl);
  }

  @override
  Widget build(BuildContext context) {
    final browserRequest = _browserRequest;
    final browsing = browserRequest != null;
    final verifying = _access == _Access.verification;
    return Column(
      children: [
        if (browsing || _access != null)
          ListTile(
            title: Text(switch ((browsing, _access)) {
              (_, _Access.verification) => 'Verificación de Cloudflare',
              (true, _) => 'Navegación web',
              (false, _Access.login) => 'Sesión de UltraStar España',
              _ => 'UltraStar España',
            }),
            subtitle: browsing && !verifying
                ? null
                : Text(
                    _access == _Access.login
                        ? 'Identifícate en la web y vuelve al catálogo.'
                        : 'Si Google muestra un aviso de redirección, toca el enlace de UltraStar España y completa la comprobación.',
                  ),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (!browsing || verifying)
                  IconButton(
                    tooltip: verifying
                        ? 'Ver resultados de Google'
                        : 'Ir a Google',
                    onPressed: verifying
                        ? () => _openVerification(_googleResults)
                        : () => _browse(
                            URLRequest(url: WebUri(_google.toString())),
                          ),
                    icon: const Icon(Icons.language),
                  ),
                IconButton(
                  tooltip: browsing && verifying
                      ? 'Volver al catálogo'
                      : 'Recargar UltraStar España',
                  onPressed: browsing || (!_loading && _sending == null)
                      ? _reloadCatalog
                      : null,
                  icon: const Icon(Icons.refresh),
                ),
              ],
            ),
          ),
        if (!browsing && _access != null && _loading)
          const LinearProgressIndicator(),
        if (_notice case final String notice
            when _access != null && (!browsing || verifying))
          Padding(padding: const EdgeInsets.all(8), child: Text(notice)),
        Expanded(
          child: Stack(
            fit: StackFit.expand,
            children: [
              Offstage(
                offstage: browsing || _access == null,
                child: ExcludeFocus(
                  excluding: browsing || _access == null,
                  child: _webView(),
                ),
              ),
              if (browserRequest != null)
                _browserView(browserRequest)
              else if (_access == null)
                _results(context),
            ],
          ),
        ),
      ],
    );
  }
}
