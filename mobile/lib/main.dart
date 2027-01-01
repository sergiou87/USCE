import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
// Keep compatibility with Flutter releases that ship Material in the SDK.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:nsd/nsd.dart' show Service;

import 'owner_controls.dart';
import 'owner_page.dart';
import 'owner_session.dart';
import 'room_theme.dart';
import 'room_widgets.dart';
import 'server.dart';
import 'server_discovery.dart';
import 'song_details.dart';
import 'song_search_field.dart';
import 'song_thumbnail.dart';

void main() => runApp(const UltraStarApp());

class UltraStarApp extends StatefulWidget {
  const UltraStarApp({super.key});

  @override
  State<UltraStarApp> createState() => _UltraStarAppState();
}

class _UltraStarAppState extends State<UltraStarApp> {
  final _session = OwnerSession();
  final _navigator = GlobalKey<NavigatorState>();

  @override
  void initState() {
    super.initState();
    unawaited(_session.restore());
  }

  @override
  void dispose() {
    _session.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'UltraStar Owner',
    debugShowCheckedModeBanner: false,
    theme: roomTheme(),
    navigatorKey: _navigator,
    home: OwnerPage(session: _session, legacyFinder: (_) => const _Home()),
    builder: (context, navigator) => ListenableBuilder(
      listenable: _session,
      child: navigator,
      builder: (context, navigator) {
        final paired = _session.api != null;
        return Column(
          children: [
            if (paired)
              Material(
                color: roomSurface,
                child: SafeArea(
                  bottom: false,
                  child: Align(
                    alignment: AlignmentDirectional.centerEnd,
                    child: OwnerControllerButton(
                      session: _session,
                      navigator: _navigator,
                    ),
                  ),
                ),
              ),
            Expanded(
              child: MediaQuery.removePadding(
                context: context,
                removeTop: paired,
                child: navigator!,
              ),
            ),
          ],
        );
      },
    ),
  );
}

class _Home extends StatefulWidget {
  const _Home();

  @override
  State<_Home> createState() => _HomeState();
}

class _HomeState extends State<_Home> {
  static const _storage = FlutterSecureStorage(
    aOptions: AndroidOptions(encryptedSharedPreferences: true),
  );
  static const _connectionKey = 'ultrastar_connection';
  final _address = TextEditingController(
    text: const String.fromEnvironment('ULTRASTAR_SERVER'),
  );
  final _libraryQuery = TextEditingController();
  final _libraryScroll = ScrollController();
  final _downloadsScroll = ScrollController();
  UltraStarServer? _server;
  Timer? _timer;
  bool _restoring = true;
  bool _connecting = false;
  bool _changingServer = false;
  bool _songsLoading = false;
  int _songRequest = 0;
  int _jobRequest = 0;
  bool _jobsLoading = false;
  final _removingSongs = <String>{};
  final _changingJobs = <String>{};
  String? _connectionError;
  String? _songsError;
  String? _jobsError;
  String _filter = '';
  int _tab = 0;
  List<Song> _songs = [];
  List<DownloadJob> _jobs = [];

  @override
  void initState() {
    super.initState();
    unawaited(_restore());
    _timer = Timer.periodic(
      const Duration(seconds: 4),
      (_) => unawaited(_loadJobs()),
    );
  }

  Future<void> _restore() async {
    try {
      final saved = await _storage.read(key: _connectionKey);
      if (saved == null || !mounted) return;
      final values = jsonDecode(saved) as Map<String, dynamic>;
      _address.text = values['address'] as String;
      final address = UltraStarServer.parseAddress(_address.text);
      _server = UltraStarServer(address);
      unawaited(_loadSongs());
      unawaited(_loadJobs());
      if (values.containsKey('code')) await _saveAddress(address);
    } on Exception {
      // Stale storage must not prevent entering a new server address.
    } finally {
      if (mounted) setState(() => _restoring = false);
    }
  }

  Future<void> _saveAddress(Uri address) => _storage.write(
    key: _connectionKey,
    value: jsonEncode({'address': address.toString()}),
  );

  Future<void> _connect({Service? discovered}) async {
    if (_connecting) return;
    setState(() {
      _connecting = true;
      _connectionError = null;
    });
    UltraStarServer? candidate;
    try {
      candidate = discovered == null
          ? UltraStarServer(UltraStarServer.parseAddress(_address.text))
          : await connectDiscoveredServer(discovered);
      if (!mounted) return;
      final address = candidate.address;
      await candidate.folder();
      await _saveAddress(address);
      if (!mounted) return;
      _server?.close();
      setState(() {
        if (discovered != null) _address.text = address.toString();
        _server = candidate;
        _changingServer = false;
        _songs = [];
        _jobs = [];
        _removingSongs.clear();
        _changingJobs.clear();
        _songsLoading = false;
        _jobsLoading = false;
        _songsError = null;
        _jobsError = null;
      });
      candidate = null;
      unawaited(_loadSongs());
      unawaited(_loadJobs());
    } on Exception catch (error) {
      if (mounted) setState(() => _connectionError = _message(error));
    } finally {
      candidate?.close();
      if (mounted) setState(() => _connecting = false);
    }
  }

  String _message(Object error) =>
      error is ServerError ? error.message : 'Could not complete that action.';

  Future<void> _loadSongs({bool force = false}) async {
    final server = _server;
    if (server == null || (_songsLoading && !force)) return;
    final request = ++_songRequest;
    bool isCurrent() => mounted && server == _server && request == _songRequest;
    setState(() {
      _songsLoading = true;
      _songsError = null;
    });
    try {
      final songs = await server.songs();
      if (isCurrent()) setState(() => _songs = songs);
    } on Exception catch (error) {
      if (isCurrent()) setState(() => _songsError = _message(error));
    } finally {
      if (isCurrent()) setState(() => _songsLoading = false);
    }
  }

  Future<void> _loadJobs({bool force = false}) async {
    final server = _server;
    if (server == null || (_jobsLoading && !force)) return;
    final request = ++_jobRequest;
    bool isCurrent() => mounted && server == _server && request == _jobRequest;
    _jobsLoading = true;
    try {
      final jobs = await server.downloads();
      if (!isCurrent()) return;
      final previous = _jobs
          .where((job) => job.state == 'done')
          .map((job) => job.id)
          .toSet();
      final installed = jobs.any(
        (job) => job.state == 'done' && !previous.contains(job.id),
      );
      setState(() {
        _jobs = jobs;
        _jobsError = null;
      });
      if (installed) unawaited(_loadSongs(force: true));
    } on Exception catch (error) {
      if (isCurrent()) {
        setState(() => _jobsError = _message(error));
      }
    } finally {
      if (isCurrent()) _jobsLoading = false;
    }
  }

  Future<bool> _trashSong(Song song) async {
    final server = _server;
    final id = song.id;
    if (server == null || id == null || _removingSongs.contains(id)) {
      return false;
    }
    final confirmed = await confirmRoomAction(
      context,
      title: 'Move song to trash?',
      message:
          '“${song.title}” and any files it does not share with other songs will move to the server’s trash.',
      action: 'Move to trash',
    );
    if (!confirmed ||
        !mounted ||
        server != _server ||
        _removingSongs.contains(id)) {
      return false;
    }
    setState(() => _removingSongs.add(id));
    try {
      await server.trashSong(song);
      if (mounted && server == _server) {
        setState(() => _songs = _songs.where((item) => item.id != id).toList());
      }
      return true;
    } on Exception catch (error) {
      if (mounted && server == _server) _showActionError(error);
      return false;
    } finally {
      if (mounted && server == _server) {
        setState(() => _removingSongs.remove(id));
        await _loadSongs(force: true);
      }
    }
  }

  Future<void> _changeDownload(DownloadJob job) async {
    final server = _server;
    if (server == null) return;
    final cancel = job.canCancel;
    final confirmed = await confirmRoomAction(
      context,
      title: cancel ? 'Cancel download?' : 'Remove from history?',
      message: cancel
          ? '“${job.name}” will stop downloading and its partial files will be discarded.'
          : '“${job.name}” will leave this list. Installed songs stay in the library.',
      action: cancel ? 'Cancel download' : 'Remove',
    );
    if (!confirmed ||
        !mounted ||
        server != _server ||
        _changingJobs.contains(job.id)) {
      return;
    }
    setState(() => _changingJobs.add(job.id));
    try {
      if (cancel) {
        await server.cancelDownload(job.id);
      } else {
        await server.deleteDownload(job.id);
      }
    } on Exception catch (error) {
      if (mounted && server == _server) _showActionError(error);
    } finally {
      if (mounted && server == _server) {
        await _loadJobs(force: true);
        if (mounted && server == _server) {
          setState(() => _changingJobs.remove(job.id));
        }
      }
    }
  }

  void _showActionError(Object error) =>
      showRoomMessage(context, _message(error));

  Future<void> _install(Uint8List data) async {
    final server = _server;
    if (server == null) {
      throw const ServerError('Connect to a server first.');
    }
    await server.install(data);
    if (!mounted) return;
    showRoomMessage(context, 'Download started.');
    await _loadJobs();
  }

  Future<void> _importTorrent() async {
    try {
      final pick = await FilePicker.platform.pickFiles(type: FileType.any);
      if (pick == null || !mounted) return;
      final file = pick.files.single;
      final path = file.path;
      if (path == null ||
          !file.name.toLowerCase().endsWith('.torrent') ||
          file.size > torrentLimit) {
        throw const ServerError('Choose a .torrent file up to 2 MB.');
      }
      final stream = await File(path).open();
      try {
        await _install(await stream.read(torrentLimit + 1));
      } finally {
        await stream.close();
      }
    } on Exception catch (error) {
      if (mounted) {
        _showActionError(error);
      }
    }
  }

  Future<void> _editFolder() async {
    final server = _server;
    if (server == null) return;
    try {
      final folder = await server.folder();
      if (!mounted || server != _server) return;
      final path = await showDialog<String>(
        context: context,
        builder: (_) => _FolderDialog(folder: folder),
      );
      if (path == null || server != _server) return;
      await server.saveFolder(path);
      if (mounted && server == _server) await _loadSongs(force: true);
    } on Exception catch (error) {
      if (mounted) {
        _showActionError(error);
      }
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    _server?.close();
    _address.dispose();
    _libraryQuery.dispose();
    _libraryScroll.dispose();
    _downloadsScroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_restoring) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    if (_server == null || _changingServer) {
      return PopScope(
        canPop: !_changingServer,
        onPopInvokedWithResult: (popped, _) {
          if (!popped && !_connecting) setState(() => _changingServer = false);
        },
        child: _connectionPage(context),
      );
    }
    final active = _jobs.where((job) => job.active).length;
    return PrimaryScrollController(
      controller: switch (_tab) {
        1 => _downloadsScroll,
        _ => _libraryScroll,
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(_tab == 0 ? 'Songs Finder' : 'Downloads'),
          actions: [
            PopupMenuButton<String>(
              tooltip: 'Settings',
              icon: const Icon(Icons.settings_outlined),
              onSelected: (option) {
                if (option == 'folder') {
                  unawaited(_editFolder());
                } else {
                  setState(() => _changingServer = true);
                }
              },
              itemBuilder: (_) => const [
                PopupMenuItem(value: 'folder', child: Text('Song folder')),
                PopupMenuItem(value: 'server', child: Text('Change server')),
              ],
            ),
          ],
        ),
        body: SafeArea(
          child: IndexedStack(
            index: _tab,
            children: [_libraryPage(), _downloadsPage()],
          ),
        ),
        bottomNavigationBar: NavigationBar(
          selectedIndex: _tab,
          onDestinationSelected: (index) {
            setState(() => _tab = index);
            if (index == 0) unawaited(_loadSongs());
            if (index == 1) unawaited(_loadJobs());
          },
          destinations: [
            const NavigationDestination(
              icon: Icon(Icons.music_note_outlined),
              label: 'Songs',
            ),
            NavigationDestination(
              icon: Badge(
                isLabelVisible: active > 0,
                label: Text('$active'),
                child: const Icon(Icons.download_rounded),
              ),
              label: 'Downloads',
            ),
          ],
        ),
      ),
    );
  }

  Widget _connectionPage(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Songs Finder')),
    body: SafeArea(
      child: RoomColumn(
        child: ListView(
          padding: roomPadding,
          children: [
            const Text(
              'Join the same network as your Songs Finder server, then choose it here.',
              style: TextStyle(color: roomMuted),
            ),
            ServerDiscovery(
              enabled: !_connecting,
              onSelected: (service) => unawaited(_connect(discovered: service)),
            ),
            const SizedBox(height: 24),
            const Text('Or enter its address:'),
            const SizedBox(height: 8),
            TextField(
              controller: _address,
              enabled: !_connecting,
              keyboardType: TextInputType.url,
              textInputAction: TextInputAction.go,
              autocorrect: false,
              onSubmitted: (_) => _connect(),
              decoration: const InputDecoration(
                labelText: 'Server address',
                hintText: '192.168.0.20:8765',
              ),
            ),
            if (_connectionError case final error?)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Text(
                  error,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
            const SizedBox(height: 16),
            FilledButton(
              onPressed: _connecting ? null : _connect,
              child: Text(_connecting ? 'Connecting…' : 'Connect'),
            ),
            if (_changingServer)
              TextButton(
                onPressed: _connecting
                    ? null
                    : () => setState(() => _changingServer = false),
                child: const Text('Cancel'),
              ),
          ],
        ),
      ),
    ),
  );

  Widget _libraryPage() {
    final songs = _songs
        .where(
          (song) =>
              '${song.artist} ${song.title}'.toLowerCase().contains(_filter),
        )
        .toList();
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
          child: SongSearchField(
            controller: _libraryQuery,
            onChanged: (value) =>
                setState(() => _filter = value.trim().toLowerCase()),
          ),
        ),
        ListTile(
          title: Text(
            '${songs.length} ${songs.length == 1 ? 'song' : 'songs'}',
            style: const TextStyle(
              color: roomMuted,
              fontWeight: FontWeight.w600,
            ),
          ),
          trailing: IconButton(
            tooltip: 'Refresh songs',
            onPressed: _loadSongs,
            icon: const Icon(Icons.refresh),
          ),
        ),
        if (_songsLoading) const LinearProgressIndicator(),
        if (_songsError case final error?)
          ListTile(leading: const Icon(Icons.info_outline), title: Text(error)),
        Expanded(
          child: RefreshIndicator(
            onRefresh: _loadSongs,
            child: ListView.builder(
              controller: _libraryScroll,
              physics: const AlwaysScrollableScrollPhysics(),
              padding: roomPadding.copyWith(top: 0),
              itemCount: songs.isEmpty ? 1 : songs.length,
              itemBuilder: (_, index) {
                if (songs.isEmpty) {
                  if (_songsLoading) return const SizedBox.shrink();
                  return RoomEmpty(
                    icon: Icons.music_note_rounded,
                    title: _filter.isEmpty
                        ? 'No installed songs'
                        : 'No songs found',
                    hint: _filter.isEmpty
                        ? 'Import a .torrent file from Downloads.'
                        : 'Try a different title or artist.',
                  );
                }
                final song = songs[index];
                final cover = song.cover;
                final image = cover == null
                    ? null
                    : NetworkImage(cover.toString());
                final canDelete = song.id != null && song.revision != null;
                return SongRow(
                  onTap: () {
                    FocusScope.of(context).unfocus();
                    Navigator.of(context).push<void>(
                      MaterialPageRoute(
                        builder: (_) => SongDetailsPage(
                          title: song.title,
                          artist: song.artist,
                          source: 'Installed',
                          details: song.details,
                          cover: SongThumbnail(
                            image: image,
                            title: song.title,
                            size: 240,
                          ),
                          onDelete: canDelete ? () => _trashSong(song) : null,
                        ),
                      ),
                    );
                  },
                  cover: SongThumbnail(image: image, title: song.title),
                  title: song.title,
                  subtitle: [
                    song.artist,
                    song.details,
                  ].where((value) => value.isNotEmpty).join(' · '),
                  actions: const [
                    Icon(Icons.chevron_right_rounded, color: roomMuted),
                  ],
                );
              },
            ),
          ),
        ),
      ],
    );
  }

  Widget _downloadsPage() => Column(
    children: [
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: FilledButton.tonalIcon(
          onPressed: _importTorrent,
          icon: const Icon(Icons.file_open_outlined),
          label: const Text('Import .torrent'),
        ),
      ),
      if (_jobsError case final error?)
        ListTile(leading: const Icon(Icons.info_outline), title: Text(error)),
      Expanded(
        child: ListView.builder(
          controller: _downloadsScroll,
          padding: roomPadding.copyWith(top: 0),
          itemCount: _jobs.isEmpty ? 1 : _jobs.length,
          itemBuilder: (_, index) {
            if (_jobs.isEmpty) {
              return const RoomEmpty(
                icon: Icons.download_done_rounded,
                title: 'No recent downloads',
                hint: 'Songs you import appear here.',
              );
            }
            final job = _jobs[index];
            return SongRow(
              cover: SongCover(bytes: job.cover, title: job.name),
              title: job.name,
              subtitle: job.status,
              progress: job.state == 'downloading'
                  ? job.progress.clamp(0, 100) / 100
                  : null,
              actions: [
                if (job.canCancel || !job.active)
                  IconButton(
                    tooltip: job.canCancel
                        ? 'Cancel download'
                        : 'Remove from history',
                    onPressed: _changingJobs.contains(job.id)
                        ? null
                        : () => _changeDownload(job),
                    icon: Icon(
                      job.canCancel ? Icons.close : Icons.delete_outline,
                    ),
                  ),
              ],
            );
          },
        ),
      ),
    ],
  );
}

class _FolderDialog extends StatefulWidget {
  const _FolderDialog({required this.folder});
  final String folder;

  @override
  State<_FolderDialog> createState() => _FolderDialogState();
}

class _FolderDialogState extends State<_FolderDialog> {
  late final _folder = TextEditingController(text: widget.folder);

  @override
  void dispose() {
    _folder.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Song folder on the server'),
    content: TextField(
      controller: _folder,
      autocorrect: false,
      decoration: const InputDecoration(labelText: 'Absolute path'),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(
        onPressed: () => Navigator.pop(context, _folder.text.trim()),
        child: const Text('Save'),
      ),
    ],
  );
}
