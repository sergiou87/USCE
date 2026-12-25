import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_inappwebview/flutter_inappwebview.dart' hide Cookie;

final _imageHost = RegExp(r'^img\d+\.ultrastar-es\.org$');

bool isCatalogCover(Uri url) =>
    url.scheme == 'https' &&
    url.port == 443 &&
    url.userInfo.isEmpty &&
    _imageHost.hasMatch(url.host);

class CatalogCovers {
  static const _timeout = Duration(seconds: 8);
  static const _sizeLimit = 512 * 1024;

  final _client = HttpClient()..connectionTimeout = _timeout;
  final _clock = Stopwatch()..start();
  Future<void> _queue = Future.value();
  Duration _retryAfter = Duration.zero;
  int _blocks = 0;

  Future<Uint8List?> load({
    required Uri url,
    required Uri page,
    required String userAgent,
    required bool Function() isCurrent,
  }) {
    final image = _queue.then((_) async {
      if (!isCurrent() ||
          _clock.elapsed < _retryAfter ||
          !isCatalogCover(url)) {
        return null;
      }
      try {
        final cookies = await CookieManager.instance()
            .getCookies(url: WebUri(url.toString()))
            .timeout(_timeout);
        if (!isCurrent()) return null;
        final request = await _client.getUrl(url).timeout(_timeout);
        request.followRedirects = false;
        request.headers.set(HttpHeaders.userAgentHeader, userAgent);
        request.headers.set(HttpHeaders.refererHeader, '${page.origin}/');
        for (final cookie in cookies) {
          final domain = cookie.domain?.toLowerCase();
          final path = cookie.path ?? '/';
          if (cookie.name == 'cf_clearance' &&
              (domain == null ||
                  domain == url.host ||
                  (domain.startsWith('.') && url.host.endsWith(domain))) &&
              (url.path == path ||
                  url.path.startsWith(path.endsWith('/') ? path : '$path/'))) {
            request.cookies.add(Cookie(cookie.name, cookie.value));
          }
        }
        final response = await request.close().timeout(
          _timeout,
          onTimeout: () {
            request.abort();
            throw TimeoutException('Catalog cover request timed out');
          },
        );
        if (response.statusCode == 403 ||
            response.headers.value('cf-mitigated')?.trim().toLowerCase() ==
                'challenge') {
          _retryAfter = _clock.elapsed + Duration(seconds: 5 << _blocks);
          if (_blocks < 4) _blocks++;
        }
        if (response.statusCode != 200 ||
            response.headers.contentType?.primaryType != 'image' ||
            response.contentLength > _sizeLimit) {
          await response.listen((_) {}).cancel();
          return null;
        }
        final bytes = BytesBuilder(copy: false);
        await for (final chunk in response.timeout(_timeout)) {
          if (!isCurrent() || bytes.length + chunk.length > _sizeLimit) {
            return null;
          }
          bytes.add(chunk);
        }
        _blocks = 0;
        return bytes.takeBytes();
      } on Exception {
        return null;
      }
    });
    _queue = image.then((_) {});
    return image;
  }

  void close() => _client.close(force: true);
}
