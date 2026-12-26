import 'dart:async';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import 'owner_api.dart';
import 'owner_catalog_account.dart';
import 'owner_espana_catalog.dart';
import 'server.dart' show DownloadJob, torrentLimit;
import 'song_thumbnail.dart';

class OwnerDownloadsPage extends StatefulWidget {
  const OwnerDownloadsPage({super.key, required this.api});

  final OwnerApi api;

  @override
  State<OwnerDownloadsPage> createState() => _OwnerDownloadsPageState();
}

class _OwnerDownloadsPageState extends State<OwnerDownloadsPage> {
  Timer? _timer;
  bool _loading = true;
  bool _available = false;
  bool _refreshing = false;
  bool _working = false;
  String? _message;
  List<DownloadJob> _jobs = [];
  List<EspanaSong> _requests = [];

  @override
  void initState() {
    super.initState();
    unawaited(_refresh());
    _timer = Timer.periodic(
      const Duration(seconds: 2),
      (_) => unawaited(_refresh()),
    );
  }

  Future<void> _refresh() async {
    if (_refreshing) return;
    _refreshing = true;
    try {
      final data = await widget.api.downloads();
      final requests = await widget.api
          .downloadRequests()
          .onError<OwnerApiException>(
            (error, stack) =>
                error.code == 'not_found' ? <EspanaSong>[] : throw error,
          );
      if (!mounted) return;
      setState(() {
        _available = data.available;
        _jobs = data.jobs;
        _requests = requests;
      });
    } on Exception {
      if (mounted) {
        setState(() => _message = 'Could not reach the download service.');
      }
    } finally {
      _refreshing = false;
      if (mounted && _loading) setState(() => _loading = false);
    }
  }

  Future<void> _submit(Uint8List torrent) async {
    if (torrent.isEmpty || torrent.length > torrentLimit) {
      throw const OwnerApiException('invalid_torrent_size');
    }
    await widget.api.download(torrent);
    if (mounted) setState(() => _message = 'Download started.');
    await _refresh();
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_working) return;
    setState(() {
      _working = true;
      _message = null;
    });
    try {
      await action();
    } on Exception catch (error) {
      if (!mounted) return;
      setState(
        () => _message = switch (error) {
          OwnerApiException(code: 'invalid_torrent_size') =>
            'Choose a torrent file up to 2 MiB.',
          OwnerApiException(code: 'download_busy') =>
            'Another download is already active.',
          OwnerApiException(code: 'download_helper_unavailable') =>
            'The song helper is unavailable.',
          OwnerApiException(code: 'catalog_login_required') =>
            'Sign in on the UltraStar computer before approving this request.',
          OwnerApiException(code: 'verification_required') =>
            'UltraStar España needs a browser check. Open the account screen to continue.',
          _ => 'Could not complete that download request.',
        },
      );
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  Future<void> _pick() => _run(() async {
    final selection = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['torrent'],
      withReadStream: true,
    );
    if (selection == null || !mounted) return;
    final file = selection.files.single;
    final stream = file.readStream;
    if (stream == null || file.size < 1 || file.size > torrentLimit) {
      throw const OwnerApiException('invalid_torrent_size');
    }
    final torrent = BytesBuilder(copy: false);
    await for (final chunk in stream) {
      if (torrent.length + chunk.length > torrentLimit) {
        throw const OwnerApiException('invalid_torrent_size');
      }
      torrent.add(chunk);
    }
    if (mounted) await _submit(torrent.takeBytes());
  });

  Future<void> _openCatalog() async {
    await Navigator.push<void>(
      context,
      MaterialPageRoute<void>(
        builder: (_) =>
            OwnerEspanaCatalog(api: widget.api, canInstall: _available),
      ),
    );
    if (mounted) await _refresh();
  }

  String _status(DownloadJob job) => switch (job.state) {
    'queued' => 'Queued',
    'connecting' => 'Opening torrent',
    'downloading' => 'Downloading · ${job.progress}%',
    'installing' => 'Installing',
    'cancelling' => 'Cancelling',
    'cancelled' => 'Cancelled',
    'refreshing' => job.message,
    'done' => job.kind == 'trash' ? 'Moved to trash' : 'Installed',
    'error' => job.message,
    _ => job.state,
  };

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final canStart =
        _available &&
        !_working &&
        !_jobs.any((job) => job.active || job.state == 'refreshing');
    return Scaffold(
      appBar: AppBar(title: const Text('Song downloads')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                if (!_available)
                  const Text(
                    'Song installation is unavailable on this USCE installation.',
                  ),
                if (_message != null) Text(_message!),
                OutlinedButton.icon(
                  onPressed: () => Navigator.push<void>(
                    context,
                    MaterialPageRoute<void>(
                      builder: (_) => OwnerCatalogAccountPage(api: widget.api),
                    ),
                  ),
                  icon: const Icon(Icons.person_outline),
                  label: const Text('UltraStar España account'),
                ),
                const SizedBox(height: 12),
                FilledButton.icon(
                  onPressed: _working ? null : _openCatalog,
                  icon: const Icon(Icons.travel_explore),
                  label: const Text('Browse UltraStar España'),
                ),
                const SizedBox(height: 12),
                OutlinedButton.icon(
                  onPressed: canStart ? _pick : null,
                  icon: const Icon(Icons.file_open_outlined),
                  label: const Text('Import .torrent'),
                ),
                const SizedBox(height: 16),
                if (_requests.isNotEmpty) ...[
                  Text(
                    'Guest download requests',
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                  for (final song in _requests)
                    ListTile(
                      leading: SongThumbnail(
                        image: song.cover == null
                            ? null
                            : MemoryImage(song.cover!),
                      ),
                      title: Text(song.title),
                      subtitle: Text(song.artist),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                            tooltip: 'Approve download',
                            onPressed: !canStart
                                ? null
                                : () => _run(() async {
                                    final status = await widget.api
                                        .runEspanaCatalogAction(
                                          'install_request',
                                          {'id': song.id},
                                        );
                                    if (status != 'install_queued') {
                                      throw OwnerApiException(status);
                                    }
                                    await _refresh();
                                  }),
                            icon: const Icon(Icons.download_outlined),
                          ),
                          IconButton(
                            tooltip: 'Dismiss download request',
                            onPressed: _working
                                ? null
                                : () => _run(() async {
                                    await widget.api.dismissDownloadRequest(
                                      song.id,
                                    );
                                    await _refresh();
                                  }),
                            icon: const Icon(Icons.close),
                          ),
                        ],
                      ),
                    ),
                  const SizedBox(height: 16),
                ],
                if (_jobs.isEmpty)
                  const ListTile(title: Text('No recent downloads.')),
                for (final job in _jobs)
                  ListTile(
                    leading: SongThumbnail(
                      image: job.cover == null ? null : MemoryImage(job.cover!),
                    ),
                    title: Text(job.name),
                    subtitle: Text(_status(job)),
                    trailing: job.canCancel
                        ? Tooltip(
                            message: 'Cancel download',
                            child: TextButton(
                              onPressed: _working
                                  ? null
                                  : () => _run(() async {
                                      await widget.api.cancelDownload(job.id);
                                      await _refresh();
                                    }),
                              child: const Text('Cancel'),
                            ),
                          )
                        : null,
                  ),
              ],
            ),
    );
  }
}
