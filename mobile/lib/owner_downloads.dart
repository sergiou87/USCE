import 'dart:async';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import 'catalog.dart';
import 'owner_api.dart';
import 'owner_catalog_account.dart';
import 'server.dart' show DownloadJob, torrentLimit;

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
      if (!mounted) return;
      setState(() {
        _available = data.available;
        _jobs = data.jobs;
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
        builder: (_) => _OwnerCatalog(onTorrent: _submit),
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
                  onPressed: canStart ? _openCatalog : null,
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
                if (_jobs.isEmpty)
                  const ListTile(title: Text('No recent downloads.')),
                for (final job in _jobs)
                  ListTile(
                    title: Text(job.name),
                    subtitle: Text(_status(job)),
                    trailing: job.canCancel
                        ? IconButton(
                            tooltip: 'Cancel download',
                            icon: const Icon(Icons.close),
                            onPressed: _working
                                ? null
                                : () => _run(() async {
                                    await widget.api.cancelDownload(job.id);
                                    await _refresh();
                                  }),
                          )
                        : null,
                  ),
              ],
            ),
    );
  }
}

class _OwnerCatalog extends StatefulWidget {
  const _OwnerCatalog({required this.onTorrent});

  final Future<void> Function(Uint8List) onTorrent;

  @override
  State<_OwnerCatalog> createState() => _OwnerCatalogState();
}

class _OwnerCatalogState extends State<_OwnerCatalog> {
  final _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('UltraStar España')),
    body: CatalogPage(
      onTorrent: widget.onTorrent,
      scrollController: _scroll,
      active: true,
    ),
  );
}
