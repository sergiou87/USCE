import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:nsd/nsd.dart' show Service;

import 'owner_api.dart';
import 'server.dart' show DownloadJob;
import 'server_discovery.dart';

String describeOwnerError(
  Object error, {
  String unavailable = 'UltraStar cannot do that on the current screen.',
  String fallback =
      'Could not complete the request. Check the connection to UltraStar.',
}) => switch (error) {
  OwnerApiException(code: 'invalid_invitation') =>
    'Paste the owner pairing link from UltraStar.',
  OwnerApiException(code: 'pair_code_invalid' || 'claim_invalid') =>
    'The pairing link expired or was declined. Create a new one in UltraStar.',
  OwnerApiException(code: 'owner_pairing_required') =>
    'This phone is no longer paired with UltraStar.',
  OwnerApiException(code: 'game_unavailable') => unavailable,
  OwnerApiException(code: 'expired' || 'command_timeout') =>
    'UltraStar didn’t finish the action. Check the game screen and try again.',
  OwnerApiException(
    code: 'queue_changed' ||
        'no_available_approved_song' ||
        'request_unavailable',
  ) =>
    'The queue changed. Check it and try again.',
  OwnerApiException(code: 'song_changed') =>
    'The song changed. Refresh the songs and try again.',
  OwnerApiException(code: 'song_not_visible') =>
    'This song is outside the current category or filter in UltraStar.',
  OwnerApiException(code: 'song_unavailable') =>
    'This song is no longer installed.',
  OwnerApiException(code: 'invalid_torrent_size') =>
    'Choose a torrent file up to 2 MiB.',
  OwnerApiException(code: 'download_busy') =>
    'Another download is running. Try again when it finishes.',
  OwnerApiException(code: 'catalog_account_busy') =>
    'UltraStar España is busy with another request. Try again in a moment.',
  OwnerApiException(code: 'download_unavailable') =>
    'That download already finished.',
  OwnerApiException(code: 'download_helper_unavailable') =>
    'Song installation is unavailable on the UltraStar computer.',
  OwnerApiException(code: 'catalog_login_required' || 'signed_out') =>
    'Sign in to UltraStar España first.',
  OwnerApiException(code: 'verification_required') =>
    'UltraStar España did not complete its browser check. Try again later.',
  OwnerApiException(code: 'catalog_song_unavailable') =>
    'This result expired. Search again before installing it.',
  OwnerApiException(code: 'catalog_account_unavailable' || 'not_found') =>
    'The UltraStar computer does not provide this catalog.',
  OwnerApiException(code: 'catalog_download_failed') =>
    'UltraStar España did not provide a valid torrent for this song.',
  _ => fallback,
};

/// The paired connection and everything the owner's screens share.
class OwnerSession extends ChangeNotifier {
  static const _storage = FlutterSecureStorage(
    aOptions: AndroidOptions(encryptedSharedPreferences: true),
  );
  static const _storageKey = 'usce_owner_connection';

  OwnerApi? api;
  bool restoring = true;
  bool working = false;
  bool installing = false;
  bool unpaired = false;
  String? pairingMessage;
  String? connectionError;
  ({String title, String artist})? playing;
  List<OwnerRequest> pending = [];
  List<OwnerRequest> queue = [];
  bool downloadsLoaded = false;
  bool downloadsFailed = false;
  bool canInstall = false;
  List<DownloadJob> jobs = [];
  List<EspanaSong> downloadRequests = [];

  /// Changes whenever a finished job may have changed the installed songs.
  int libraryRevision = 0;

  final _covers = <String, Future<Uint8List?>>{};
  Timer? _timer;
  Future<void>? _roomRefresh;
  Future<void>? _downloadRefresh;
  bool _disposed = false;

  bool get downloadActive =>
      jobs.any((job) => job.active || job.state == 'refreshing');
  bool get canQueueDownload => canInstall && !installing;

  Future<void> restore() async {
    _timer = Timer.periodic(
      const Duration(seconds: 3),
      (_) => unawaited(refresh()),
    );
    try {
      final saved = await _storage.read(key: _storageKey);
      if (saved == null || _disposed) return;
      final data = jsonDecode(saved) as Map<String, dynamic>;
      api = OwnerApi(
        Uri.parse(data['address'] as String),
        data['pin'] as String,
        token: data['token'] as String,
      );
      await refresh();
    } on Exception {
      pairingMessage = 'The saved connection is unavailable. Pair again.';
    } finally {
      restoring = false;
      _changed();
    }
  }

  Future<void> _save(OwnerApi connection) => _storage.write(
    key: _storageKey,
    value: jsonEncode({
      'address': connection.address.toString(),
      'pin': connection.fingerprint,
      'token': connection.token,
    }),
  );

  Future<bool> pair(String invitation) async {
    if (working) return false;
    working = true;
    pairingMessage = null;
    _changed();
    OwnerApi? candidate;
    try {
      final invite = OwnerInvitation.parse(invitation);
      final connection = OwnerApi(invite.address, invite.fingerprint);
      candidate = connection;
      final claim = await connection.claim(invite.code);
      if (_disposed) return false;
      pairingMessage = 'Confirm owner pairing in UltraStar.';
      _changed();
      final wait = Stopwatch()..start();
      while (!_disposed && wait.elapsed < const Duration(minutes: 2)) {
        if (await connection.completePairing(claim)) break;
        await Future<void>.delayed(const Duration(seconds: 1));
      }
      if (_disposed) return false;
      if (connection.token == null) {
        throw const OwnerApiException('claim_invalid');
      }
      await _save(connection);
      if (_disposed) return false;
      _use(connection);
      candidate = null;
      pairingMessage = null;
      await refresh();
      return true;
    } on Exception catch (error) {
      pairingMessage = describeOwnerError(error);
      return false;
    } finally {
      candidate?.close();
      working = false;
      _changed();
    }
  }

  /// Discovery only locates candidates. Keep the pinned certificate and
  /// reconnect only to a candidate that proves the existing identity.
  Future<void> reconnect(Service service) async {
    final current = api;
    if (current == null || working) return;
    working = true;
    _changed();
    try {
      for (final address in await discoveredOwnerAddresses(service)) {
        if (_disposed || api != current) return;
        final candidate = OwnerApi(
          address,
          current.fingerprint,
          token: current.token,
        );
        var transferred = false;
        try {
          await candidate.room();
          if (_disposed || api != current) return;
          await _save(candidate);
          if (_disposed || api != current) return;
          transferred = true;
          _use(candidate);
          await refresh();
          return;
        } on Exception {
          // Try the next address advertised by this service.
        } finally {
          if (!transferred) candidate.close();
        }
      }
      throw const OwnerApiException('request_failed');
    } finally {
      working = false;
      _changed();
    }
  }

  Future<void> forget() async {
    await _storage.delete(key: _storageKey);
    if (_disposed) return;
    _use(null);
    pairingMessage = null;
    _changed();
  }

  void _use(OwnerApi? connection) {
    api?.close();
    api = connection;
    unpaired = false;
    connectionError = null;
    playing = null;
    pending = [];
    queue = [];
    downloadsLoaded = false;
    downloadsFailed = false;
    canInstall = false;
    jobs = [];
    downloadRequests = [];
    _roomRefresh = null;
    _downloadRefresh = null;
    _covers.clear();
  }

  Future<void> refresh() => Future.wait([refreshRoom(), refreshDownloads()]);

  Future<void> refreshRoom() => _roomRefresh ??= _track(
    _loadRoom,
    () => _roomRefresh,
    () => _roomRefresh = null,
  );

  Future<void> refreshDownloads() => _downloadRefresh ??= _track(
    _loadDownloads,
    () => _downloadRefresh,
    () => _downloadRefresh = null,
  );

  // A reconnect abandons the old refresh, so only its own entry is cleared.
  Future<void> _track(
    Future<void> Function() load,
    Future<void>? Function() active,
    void Function() clear,
  ) {
    late final Future<void> refresh;
    refresh = load().whenComplete(() {
      if (identical(active(), refresh)) clear();
    });
    return refresh;
  }

  Future<void> _loadRoom() async {
    final connection = api;
    if (connection == null) return;
    try {
      final room = await connection.room();
      if (api != connection) return;
      playing = room.playing;
      queue = room.requests.where((item) => item.approved).toList();
      pending = room.requests.where((item) => !item.approved).toList()
        ..sort((a, b) {
          final votes = b.votes.compareTo(a.votes);
          return votes == 0 ? a.id.compareTo(b.id) : votes;
        });
      connectionError = null;
      unpaired = false;
    } on Exception catch (error) {
      if (api != connection) return;
      unpaired =
          error is OwnerApiException && error.code == 'owner_pairing_required';
      connectionError = unpaired
          ? describeOwnerError(error)
          : 'Reconnecting to UltraStar…';
    }
    _changed();
  }

  Future<void> _loadDownloads() async {
    final connection = api;
    if (connection == null) return;
    try {
      final data = await connection.downloads();
      final requests = await connection
          .downloadRequests()
          .onError<OwnerApiException>(
            (error, stack) =>
                error.code == 'not_found' ? <EspanaSong>[] : throw error,
          );
      if (api != connection) return;
      final finished = jobs
          .where((job) => job.state == 'done')
          .map((job) => job.id)
          .toSet();
      if (downloadsLoaded &&
          data.jobs.any(
            (job) => job.state == 'done' && !finished.contains(job.id),
          )) {
        libraryRevision++;
        _covers.clear();
      }
      canInstall = data.available;
      jobs = data.jobs;
      downloadRequests = requests;
      downloadsLoaded = true;
      downloadsFailed = false;
    } on Exception {
      if (api != connection) return;
      downloadsFailed = true;
    }
    _changed();
  }

  /// Runs one room command at a time, then shows the resulting state.
  Future<void> run(Future<void> Function(OwnerApi api) command) async {
    final connection = api;
    if (connection == null || working) {
      throw const OwnerApiException('command_busy');
    }
    working = true;
    _changed();
    try {
      await command(connection);
      await _roomRefresh;
      await refreshRoom();
    } finally {
      working = false;
      _changed();
    }
  }

  /// Installs can wait on UltraStar España, so they do not block the room.
  Future<void> runInstall(Future<void> Function(OwnerApi api) command) async {
    final connection = api;
    if (connection == null || installing) {
      throw const OwnerApiException('download_busy');
    }
    installing = true;
    _changed();
    try {
      await command(connection);
      await _downloadRefresh;
      await refreshDownloads();
    } finally {
      installing = false;
      _changed();
    }
  }

  Future<void> installEspanaSong(String id, {bool requested = false}) =>
      runInstall((api) async {
        final state = await api.runEspanaCatalogAction(
          requested ? 'install_request' : 'install',
          {'id': id},
        );
        if (state != 'install_queued') throw OwnerApiException(state);
      });

  Future<Uint8List?> cover(String key) {
    final connection = api;
    if (connection == null || key.isEmpty) return Future.value();
    final cached = _covers.remove(key);
    if (cached == null && _covers.length >= 64) {
      _covers.remove(_covers.keys.first);
    }
    return _covers[key] =
        cached ??
        connection
            .songCover(key)
            .then<Uint8List?>((cover) => cover)
            .onError<Exception>((_, _) => null);
  }

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    api?.close();
    super.dispose();
  }
}
