import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'server.dart' show DownloadJob;

class OwnerApiException implements Exception {
  const OwnerApiException(this.code);

  final String code;
}

class OwnerInvitation {
  const OwnerInvitation(this.address, this.fingerprint, this.code);

  factory OwnerInvitation.parse(String input) {
    final uri = Uri.tryParse(input.trim());
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.host.isEmpty ||
        !uri.hasPort ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        !{'', '/'}.contains(uri.path)) {
      throw const OwnerApiException('invalid_invitation');
    }
    final values = Uri.splitQueryString(uri.fragment);
    final fingerprint = values['pin']?.toLowerCase();
    final code = values['code']?.toUpperCase();
    if (fingerprint == null ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(fingerprint) ||
        code == null ||
        !RegExp(r'^[A-F0-9]{16}$').hasMatch(code)) {
      throw const OwnerApiException('invalid_invitation');
    }
    return OwnerInvitation(uri.removeFragment(), fingerprint, code);
  }

  final Uri address;
  final String fingerprint;
  final String code;
}

typedef OwnerRoom = ({
  ({String title, String artist})? playing,
  List<OwnerRequest> requests,
});

typedef GuestAccess = ({
  int id,
  bool controller,
  bool playSong,
  bool random,
  bool present,
});

GuestAccess _guestAccess(Map<String, dynamic> data) => (
  id: data['id'] as int,
  controller: data['controller'] as bool,
  playSong: data['playSong'] as bool,
  random: data['random'] as bool,
  present: data['present'] as bool? ?? false,
);

typedef EspanaSong = ({
  String id,
  String title,
  String artist,
  Uint8List? cover,
});

EspanaSong _espanaSong(Map<String, dynamic> song) => (
  id: song['id'] as String? ?? '',
  title: song['title'] as String,
  artist: song['artist'] as String,
  cover: switch (song['cover']) {
    final String data => base64Decode(data),
    _ => null,
  },
);

class OwnerApi {
  OwnerApi(this.address, this.fingerprint, {this.token})
    : _client = HttpClient(context: SecurityContext(withTrustedRoots: false)) {
    _client.connectionTimeout = _timeout;
    _client.findProxy = (_) => 'DIRECT';
    _client.badCertificateCallback = (certificate, host, port) =>
        host == address.host &&
        port == address.port &&
        sha256.convert(certificate.der).toString() == fingerprint;
  }

  static const _timeout = Duration(seconds: 5);
  final Uri address;
  final String fingerprint;
  final HttpClient _client;
  String? token;

  Future<Map<String, dynamic>> _post(
    String route, [
    Map<String, Object> values = const {},
  ]) => _send(route, 'application/json', utf8.encode(jsonEncode(values)));

  Future<Map<String, dynamic>> _send(
    String route,
    String contentType,
    List<int> bytes,
  ) async {
    final request = await _client
        .postUrl(address.replace(path: '/api/v1/owner/$route'))
        .timeout(_timeout);
    request.followRedirects = false;
    request.headers.set(HttpHeaders.contentTypeHeader, contentType);
    request.contentLength = bytes.length;
    final session = token;
    if (session != null) {
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $session');
    }
    request.add(bytes);
    final response = await request.close().timeout(_timeout);
    final text = await response
        .transform(utf8.decoder)
        .join()
        .timeout(_timeout);
    final body = jsonDecode(text) as Map<String, dynamic>;
    if (response.statusCode >= 300 || body['error'] != null) {
      throw OwnerApiException(body['error'] as String? ?? 'request_failed');
    }
    return body;
  }

  Future<String> claim(String code) async =>
      (await _post('pair', {'code': code}))['claim'] as String;

  Future<bool> completePairing(String claim) async {
    final data = await _post('complete', {'claim': claim});
    token = data['token'] as String?;
    return token != null;
  }

  Future<OwnerRoom> room() async {
    final data = await _post('room');
    return (
      playing: switch (data['playing']) {
        final Map<String, dynamic> song => (
          title: song['title'] as String,
          artist: song['artist'] as String? ?? '',
        ),
        _ => null,
      },
      requests: (data['requests'] as List<dynamic>)
          .map((value) => OwnerRequest.fromJson(value as Map<String, dynamic>))
          .toList(growable: false),
    );
  }

  Future<List<OwnerRequest>> requests() async => (await room()).requests;

  Future<void> approve(int id) async => _post('approve', {'id': id});

  Future<void> dismiss(int id) async => _post('dismiss', {'id': id});

  Future<void> move(int id, int direction) async =>
      _post('move', {'id': id, 'direction': direction});

  Future<({bool available, List<DownloadJob> jobs})> downloads() async {
    final data = await _post('downloads');
    return (
      available: data['available'] as bool,
      jobs: (data['jobs'] as List<dynamic>)
          .map((job) => DownloadJob.fromJson(job as Map<String, dynamic>))
          .toList(growable: false),
    );
  }

  Future<void> download(Uint8List torrent) async =>
      _send('download', 'application/x-bittorrent', torrent);

  Future<void> cancelDownload(String id) async =>
      _post('cancelDownload', {'id': id});

  Future<int> musicVolume() async =>
      (await _post('settings'))['musicVolume'] as int;

  Future<void> setMusicVolume(int volume) =>
      _command('musicVolume', {'volume': volume});

  Future<({String snapshotId, int total, List<OwnerSong> songs})> library({
    required String query,
    required int offset,
    required String snapshotId,
  }) async {
    final data = await _post('library', {
      'query': query,
      'offset': offset,
      'snapshotId': snapshotId,
    });
    return (
      snapshotId: data['snapshotId'] as String,
      total: data['total'] as int,
      songs: (data['songs'] as List<dynamic>)
          .map((song) => OwnerSong.fromJson(song as Map<String, dynamic>))
          .toList(growable: false),
    );
  }

  Future<void> trash(OwnerSong song) => _command('trash', {
    'catalogKey': song.catalogKey,
    'revision': song.revision,
  });

  Future<void> start(int id) => _command('start', {'id': id});

  Future<void> invitePlayers() => _command('invitePlayers', {});

  Future<void> presentSong(String key) =>
      _command('presentSong', {'catalogKey': key});

  Future<void> playSong(String key) =>
      _command('playSong', {'catalogKey': key});

  Future<List<GuestAccess>> guests() async => [
    for (final guest in (await _post('guests'))['guests'] as List<dynamic>)
      _guestAccess(guest as Map<String, dynamic>),
  ];

  Future<GuestAccess> setGuestAccess(GuestAccess access) async => _guestAccess(
    await _post('guestPermissions', {
      'id': access.id,
      'controller': access.controller,
      'playSong': access.playSong,
      'random': access.random,
      'present': access.present,
    }),
  );

  Future<String> catalogAccount() async =>
      (await _post('catalogAccount'))['state'] as String;

  Future<Uint8List> songCover(String key) async => base64Decode(
    (await _post('songCover', {'catalogKey': key}))['cover'] as String,
  );

  Future<List<EspanaSong>> downloadRequests() async => [
    for (final song
        in (await _post('downloadRequests'))['requests'] as List<dynamic>)
      _espanaSong(song as Map<String, dynamic>),
  ];

  Future<void> dismissDownloadRequest(String id) async =>
      _post('dismissDownloadRequest', {'id': id});

  Future<({int page, bool next, List<EspanaSong> songs})>
  espanaCatalog() async {
    final result = await _post('espanaCatalog');
    return (
      page: result['page'] as int? ?? 1,
      next: result['next'] as bool? ?? false,
      songs: [
        for (final song in result['songs'] as List<dynamic>)
          _espanaSong(song as Map<String, dynamic>),
      ],
    );
  }

  Future<String> runEspanaCatalogAction(
    String action,
    Map<String, Object> values,
  ) async {
    await _post('catalogAccountAction', {'action': action, ...values});
    final timer = Stopwatch()..start();
    while (timer.elapsed < const Duration(seconds: 40)) {
      final state = await catalogAccount();
      if (state != 'working') return state;
      await Future<void>.delayed(const Duration(milliseconds: 500));
    }
    return 'site_unavailable';
  }

  Future<void> catalogAccountAction(
    String action, {
    String? username,
    String? password,
  }) async => _post('catalogAccountAction', {
    'action': action,
    'username': ?username,
    'password': ?password,
  });

  Future<void> control(String command) =>
      _command('control', {'command': command});

  Future<void> _command(String route, Map<String, Object> args) async {
    final queued = await _post(route, args);
    final desktopSongAction = const {
      'presentSong',
      'playSong',
      'trash',
    }.contains(route);
    final timer = Stopwatch()..start();
    for (
      var attempt = 0;
      desktopSongAction
          ? timer.elapsed < const Duration(seconds: 22)
          : attempt < (args['command'] == 'song.random' ? 34 : 10);
      attempt++
    ) {
      final result = await _post('command', {'id': queued['id'] as int});
      final status = result['status'] as String;
      if (status == 'accepted') return;
      if (status != 'queued' && status != 'executing') {
        throw OwnerApiException(status);
      }
      await Future<void>.delayed(
        Duration(milliseconds: desktopSongAction ? 250 : 120),
      );
    }
    throw const OwnerApiException('command_timeout');
  }

  void close() => _client.close(force: true);
}

class OwnerRequest {
  const OwnerRequest(
    this.id,
    this.title,
    this.votes,
    this.approved,
    this.available, [
    this.catalogKey = '',
    this.artist = '',
  ]);

  factory OwnerRequest.fromJson(Map<String, dynamic> json) => OwnerRequest(
    json['id'] as int,
    json['title'] as String,
    json['votes'] as int,
    json['approved'] as bool,
    json['available'] as bool,
    json['catalogKey'] as String? ?? '',
    json['artist'] as String? ?? '',
  );

  final int id;
  final String title;
  final int votes;
  final bool approved;
  final bool available;
  final String catalogKey;
  final String artist;
}

class OwnerSong {
  const OwnerSong(
    this.catalogKey,
    this.title,
    this.artist,
    this.revision, [
    this.hasCover = false,
  ]);

  factory OwnerSong.fromJson(Map<String, dynamic> json) => OwnerSong(
    json['catalogKey'] as String,
    json['title'] as String,
    json['artist'] as String,
    json['revision'] as String? ?? '',
    json['hasCover'] as bool? ?? false,
  );

  final String catalogKey;
  final String title;
  final String artist;
  final String revision;
  final bool hasCover;
}
