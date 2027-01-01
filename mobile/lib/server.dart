import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

const torrentLimit = 2 * 1024 * 1024;

class ServerError implements Exception {
  const ServerError(this.message);

  final String message;

  @override
  String toString() => message;
}

class Song {
  const Song({
    required this.title,
    required this.artist,
    required this.details,
    this.id,
    this.revision,
    this.cover,
  });

  factory Song.fromJson(Map<String, dynamic> json, Uri coverEndpoint) {
    final version = json['cover_version'];
    final id = json['id'];
    return Song(
      title: json['title'] as String,
      artist: json['artist'] as String,
      id: id is String ? id : null,
      revision: json['revision'] as String?,
      details: [
        json['year'] as String,
        json['language'] as String,
      ].where((value) => value.isNotEmpty).join(' · '),
      cover: id is String && version is String
          ? coverEndpoint.replace(queryParameters: {'id': id, 'v': version})
          : null,
    );
  }

  final String title;
  final String artist;
  final String details;
  final String? id;
  final String? revision;
  final Uri? cover;
}

class DownloadJob {
  const DownloadJob(
    this.id,
    this.name,
    this.state,
    this.progress,
    this.message, [
    this.kind = 'download',
    this.cover,
  ]);

  factory DownloadJob.fromJson(Map<String, dynamic> json) => DownloadJob(
    json['id'] as String,
    json['name'] as String,
    json['state'] as String,
    json['progress'] as int,
    json['message'] as String,
    json['kind'] as String? ?? 'download',
    switch (json['cover']) {
      final String data when data.isNotEmpty => base64Decode(data),
      _ => null,
    },
  );

  final String id;
  final String name;
  final String state;
  final int progress;
  final String message;
  final String kind;
  final Uint8List? cover;

  bool get canCancel => const {
    'queued',
    'connecting',
    'downloading',
    'waiting_to_install',
    'installing',
  }.contains(state);
  bool get active => canCancel || state == 'cancelling';

  String get status => switch (state) {
    'queued' => 'Queued',
    'connecting' => 'Opening torrent',
    'downloading' => 'Downloading · $progress%',
    'waiting_to_install' => 'Download complete · Waiting to install',
    'installing' => 'Installing',
    'cancelling' => 'Cancelling',
    'cancelled' => 'Cancelled',
    'done' => kind == 'trash' ? 'Moved to trash' : 'Installed',
    'refreshing' || 'error' => message,
    _ => state,
  };
}

class UltraStarServer {
  UltraStarServer(this.address);

  final Uri address;
  final _client = http.Client();

  Uri _endpoint(String path) => address.replace(path: '/api/$path');

  static Uri parseAddress(String input) {
    final trimmed = input.trim();
    final uri = Uri.tryParse(
      trimmed.contains('://') ? trimmed : 'http://$trimmed',
    );
    if (uri == null ||
        !{'http', 'https'}.contains(uri.scheme) ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment ||
        !{'', '/'}.contains(uri.path)) {
      throw const ServerError(
        'Enter the server address, for example 192.168.0.20:8765.',
      );
    }
    return uri;
  }

  Future<String> folder() async {
    final result = await _request(http.Request('GET', _endpoint('settings')));
    return (result as Map<String, dynamic>)['folder'] as String;
  }

  Future<void> verifyDiscoveredServer() async {
    final result = await _request(
      http.Request('GET', address.replace(path: '/')),
      timeout: const Duration(seconds: 3),
    );
    if (result is! Map ||
        result['service'] != 'UltraStar Songs Finder' ||
        result['api'] != 1) {
      throw const ServerError(
        'That computer did not respond as an UltraStar server.',
      );
    }
  }

  Future<void> saveFolder(String path) async {
    final request = http.Request('POST', _endpoint('settings'));
    request.bodyFields = {'folder': path};
    await _request(request);
  }

  Future<List<Song>> songs() async {
    final result = await _request(http.Request('GET', _endpoint('songs')));
    final coverEndpoint = _endpoint('songs/cover');
    return (result as List)
        .map(
          (song) => Song.fromJson(song as Map<String, dynamic>, coverEndpoint),
        )
        .toList();
  }

  Future<void> trashSong(Song song) async {
    final id = song.id;
    final revision = song.revision;
    if (id == null || revision == null) {
      throw const ServerError('Update the server and reload the songs.');
    }
    final url = _endpoint(
      'songs',
    ).replace(queryParameters: {'id': id, 'revision': revision});
    await _request(http.Request('DELETE', url));
  }

  Future<List<DownloadJob>> downloads() async {
    final result = await _request(http.Request('GET', _endpoint('downloads')));
    return (result as List)
        .map((job) => DownloadJob.fromJson(job as Map<String, dynamic>))
        .toList();
  }

  Future<void> cancelDownload(String id) async {
    await _request(http.Request('POST', _endpoint('downloads/$id/cancel')));
  }

  Future<void> deleteDownload(String id) async {
    await _request(http.Request('DELETE', _endpoint('downloads/$id')));
  }

  Future<void> install(Uint8List data) async {
    if (data.isEmpty || data.length > torrentLimit || data.first != 100) {
      throw const ServerError('Choose a valid .torrent file up to 2 MB.');
    }
    final request = http.MultipartRequest('POST', _endpoint('downloads'));
    request.files.add(
      http.MultipartFile.fromBytes(
        'torrent',
        data,
        filename: 'cancion.torrent',
      ),
    );
    await _request(request);
  }

  Future<dynamic> _request(
    http.BaseRequest request, {
    Duration timeout = const Duration(seconds: 12),
  }) async {
    request.followRedirects = false;
    try {
      final response = await _client
          .send(request)
          .then(http.Response.fromStream)
          .timeout(timeout);
      final result = jsonDecode(utf8.decode(response.bodyBytes));
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw ServerError(
          result is Map && result['error'] is String
              ? result['error'] as String
              : 'The server returned an error.',
        );
      }
      return result;
    } on TimeoutException {
      throw const ServerError(
        'The server is not responding. Check the address, Wi‑Fi and firewall.',
      );
    } on http.ClientException {
      throw const ServerError(
        'Could not connect to the server. Check that it is on and reachable over Wi‑Fi.',
      );
    } on FormatException {
      throw const ServerError(
        'That address did not return an UltraStar response.',
      );
    }
  }

  void close() => _client.close();
}
