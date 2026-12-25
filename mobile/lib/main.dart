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

import 'catalog.dart';
import 'owner_page.dart';
import 'server.dart';
import 'server_discovery.dart';
import 'song_details.dart';
import 'song_search_field.dart';
import 'song_thumbnail.dart';

void main() => runApp(const UltraStarApp());

class UltraStarApp extends StatelessWidget {
  const UltraStarApp({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'UltraStar Owner Remote',
    debugShowCheckedModeBanner: false,
    theme: ThemeData(
      brightness: Brightness.dark,
      colorSchemeSeed: const Color(0xffb9dc62),
      inputDecorationTheme: const InputDecorationTheme(
        border: OutlineInputBorder(),
      ),
    ),
    home: OwnerPage(legacyFinder: (_) => const _Home()),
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
  final _catalogScroll = ScrollController();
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
  bool _catalogOpened = false;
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

  String _message(Object error) => error is ServerError
      ? error.message
      : 'No se pudo completar la operación.';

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

  Future<bool> _confirmAction({
    required String title,
    required String message,
    required String action,
  }) async =>
      await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(title),
          content: Text(message),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Volver'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(action),
            ),
          ],
        ),
      ) ??
      false;

  Future<bool> _trashSong(Song song) async {
    final server = _server;
    final id = song.id;
    if (server == null || id == null || _removingSongs.contains(id)) {
      return false;
    }
    final confirmed = await _confirmAction(
      title: '¿Borrar «${song.title}»?',
      message:
          'La canción y los archivos que no comparta con otras canciones se moverán a la papelera del servidor.',
      action: 'Borrar canción',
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
    final confirmed = await _confirmAction(
      title: cancel ? '¿Cancelar la descarga?' : '¿Borrar del historial?',
      message: cancel
          ? 'Se detendrá la descarga de «${job.name}» y se descartarán los archivos parciales.'
          : 'Se quitará «${job.name}» del historial. Las canciones instaladas seguirán en la biblioteca.',
      action: cancel ? 'Cancelar descarga' : 'Borrar del historial',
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

  void _showActionError(Object error) => ScaffoldMessenger.of(
    context,
  ).showSnackBar(SnackBar(content: Text(_message(error))));

  Future<void> _install(Uint8List data) async {
    final server = _server;
    if (server == null) {
      throw const ServerError('Conecta la app al servidor primero.');
    }
    await server.install(data);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Torrent añadido a la cola de descargas.')),
    );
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
        throw const ServerError(
          'Selecciona un archivo .torrent de hasta 2 MB.',
        );
      }
      final stream = await File(path).open();
      try {
        await _install(await stream.read(torrentLimit + 1));
      } finally {
        await stream.close();
      }
    } on Exception catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(_message(error))));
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
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(_message(error))));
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
    _catalogScroll.dispose();
    _downloadsScroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_restoring) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    if (_server == null || _changingServer) return _connectionPage(context);
    final active = _jobs.where((job) => job.active).length;
    return PrimaryScrollController(
      controller: switch (_tab) {
        1 => _catalogScroll,
        2 => _downloadsScroll,
        _ => _libraryScroll,
      },
      child: Scaffold(
        appBar: AppBar(
          title: const Text('UltraStar'),
          actions: [
            PopupMenuButton<String>(
              tooltip: 'Ajustes',
              onSelected: (option) {
                if (option == 'folder') {
                  unawaited(_editFolder());
                } else {
                  setState(() => _changingServer = true);
                }
              },
              itemBuilder: (_) => const [
                PopupMenuItem(
                  value: 'folder',
                  child: Text('Carpeta de canciones'),
                ),
                PopupMenuItem(value: 'server', child: Text('Cambiar servidor')),
              ],
            ),
          ],
        ),
        body: SafeArea(
          child: IndexedStack(
            index: _tab,
            children: [
              _libraryPage(),
              if (_catalogOpened)
                CatalogPage(
                  onTorrent: _install,
                  scrollController: _catalogScroll,
                  active: _tab == 1,
                )
              else
                const SizedBox.shrink(),
              _downloadsPage(),
            ],
          ),
        ),
        bottomNavigationBar: NavigationBar(
          selectedIndex: _tab,
          onDestinationSelected: (index) {
            setState(() {
              _tab = index;
              if (index == 1) _catalogOpened = true;
            });
            if (index == 0) unawaited(_loadSongs());
            if (index == 2) unawaited(_loadJobs());
          },
          destinations: [
            const NavigationDestination(
              icon: Icon(Icons.library_music_outlined),
              label: 'Biblioteca',
            ),
            const NavigationDestination(
              icon: Icon(Icons.travel_explore),
              label: 'Catálogo',
            ),
            NavigationDestination(
              icon: Badge(
                isLabelVisible: active > 0,
                label: Text('$active'),
                child: const Icon(Icons.download_outlined),
              ),
              label: 'Descargas',
            ),
          ],
        ),
      ),
    );
  }

  Widget _connectionPage(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Conectar con UltraStar')),
    body: SafeArea(
      child: ListView(
        padding: const EdgeInsets.all(24),
        children: [
          const Icon(Icons.dns_outlined, size: 48),
          const SizedBox(height: 16),
          const Text(
            'Conecta el móvil y el servidor a la misma red y selecciona tu servidor.',
          ),
          ServerDiscovery(
            enabled: !_connecting,
            onSelected: (service) => unawaited(_connect(discovered: service)),
          ),
          const SizedBox(height: 24),
          const Text('O introduce la dirección manualmente:'),
          const SizedBox(height: 8),
          TextField(
            controller: _address,
            enabled: !_connecting,
            keyboardType: TextInputType.url,
            textInputAction: TextInputAction.go,
            autocorrect: false,
            onSubmitted: (_) => _connect(),
            decoration: const InputDecoration(
              labelText: 'Dirección del servidor',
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
            child: Text(_connecting ? 'Conectando…' : 'Conectar'),
          ),
          if (_changingServer)
            TextButton(
              onPressed: _connecting
                  ? null
                  : () => setState(() => _changingServer = false),
              child: const Text('Cancelar'),
            ),
        ],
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
            label: 'Filtrar por título o artista',
            onChanged: (value) =>
                setState(() => _filter = value.trim().toLowerCase()),
            onClear: () => setState(() => _filter = ''),
          ),
        ),
        ListTile(
          title: Text('${_songs.length} canciones instaladas'),
          trailing: IconButton(
            tooltip: 'Actualizar biblioteca',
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
              itemCount: songs.isEmpty ? 1 : songs.length,
              itemBuilder: (_, index) {
                if (songs.isEmpty) {
                  return ListTile(
                    title: Text(
                      _filter.isEmpty
                          ? 'No hay canciones que mostrar.'
                          : 'No hay resultados para este filtro.',
                    ),
                  );
                }
                final song = songs[index];
                final cover = song.cover;
                final image = cover == null
                    ? null
                    : NetworkImage(cover.toString());
                final canDelete = song.id != null && song.revision != null;
                return ListTile(
                  onTap: () {
                    FocusScope.of(context).unfocus();
                    Navigator.of(context).push<void>(
                      MaterialPageRoute(
                        builder: (_) => SongDetailsPage(
                          title: song.title,
                          artist: song.artist,
                          source: 'Biblioteca · Instalada',
                          details: song.details,
                          cover: SongThumbnail(image: image, size: 240),
                          onDelete: canDelete ? () => _trashSong(song) : null,
                        ),
                      ),
                    );
                  },
                  leading: SongThumbnail(image: image),
                  title: Text(song.title),
                  trailing: canDelete
                      ? IconButton(
                          tooltip: 'Borrar canción',
                          onPressed: _removingSongs.contains(song.id)
                              ? null
                              : () => _trashSong(song),
                          icon: const Icon(Icons.delete_outline),
                        )
                      : null,
                  subtitle: Text(
                    [
                      song.artist,
                      song.details,
                    ].where((value) => value.isNotEmpty).join(' · '),
                  ),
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
      ListTile(
        title: const Text('Descargas en el servidor'),
        trailing: IconButton(
          tooltip: 'Actualizar descargas',
          onPressed: _loadJobs,
          icon: const Icon(Icons.refresh),
        ),
      ),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: OutlinedButton.icon(
          onPressed: _importTorrent,
          icon: const Icon(Icons.upload_file),
          label: const Text('Importar archivo .torrent'),
        ),
      ),
      if (_jobsError case final error?)
        ListTile(leading: const Icon(Icons.info_outline), title: Text(error)),
      Expanded(
        child: ListView.builder(
          controller: _downloadsScroll,
          itemCount: _jobs.isEmpty ? 1 : _jobs.length,
          itemBuilder: (_, index) {
            if (_jobs.isEmpty) {
              return const ListTile(title: Text('Todavía no hay descargas.'));
            }
            final job = _jobs[index];
            return ListTile(
              leading: Icon(
                job.state == 'done'
                    ? Icons.check_circle_outline
                    : job.state == 'cancelled' || job.state == 'cancelling'
                    ? Icons.cancel_outlined
                    : job.state == 'error'
                    ? Icons.error_outline
                    : Icons.downloading,
              ),
              title: Text(job.name),
              trailing: job.canCancel || !job.active
                  ? IconButton(
                      tooltip: job.canCancel
                          ? 'Cancelar descarga'
                          : 'Borrar del historial',
                      onPressed: _changingJobs.contains(job.id)
                          ? null
                          : () => _changeDownload(job),
                      icon: Icon(
                        job.canCancel ? Icons.close : Icons.delete_outline,
                      ),
                    )
                  : null,
              subtitle: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(job.status),
                  if (job.state == 'downloading')
                    LinearProgressIndicator(
                      value: job.progress.clamp(0, 100) / 100,
                    ),
                ],
              ),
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
    title: const Text('Carpeta en el servidor'),
    content: TextField(
      controller: _folder,
      autocorrect: false,
      decoration: const InputDecoration(labelText: 'Ruta absoluta'),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancelar'),
      ),
      FilledButton(
        onPressed: () => Navigator.pop(context, _folder.text.trim()),
        child: const Text('Guardar'),
      ),
    ],
  );
}
