import 'dart:async';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import 'owner_api.dart';

class OwnerLibraryPage extends StatefulWidget {
  const OwnerLibraryPage({super.key, required this.api});

  final OwnerApi api;

  @override
  State<OwnerLibraryPage> createState() => _OwnerLibraryPageState();
}

class _OwnerLibraryPageState extends State<OwnerLibraryPage> {
  final _search = TextEditingController();
  Timer? _debounce;
  int _request = 0;
  String _snapshot = '';
  List<OwnerSong> _songs = [];
  int _total = 0;
  bool _loading = true;
  bool _removing = false;
  String? _message;

  @override
  void initState() {
    super.initState();
    unawaited(_load(reset: true));
  }

  Future<void> _load({required bool reset}) async {
    final request = ++_request;
    setState(() => _loading = true);
    try {
      var restart = reset;
      late final ({String snapshotId, int total, List<OwnerSong> songs}) data;
      try {
        data = await widget.api.library(
          query: _search.text.trim(),
          offset: reset ? 0 : _songs.length,
          snapshotId: reset ? '' : _snapshot,
        );
      } on OwnerApiException catch (error) {
        if (error.code != 'snapshot_changed' ||
            !mounted ||
            request != _request) {
          rethrow;
        }
        restart = true;
        data = await widget.api.library(
          query: _search.text.trim(),
          offset: 0,
          snapshotId: '',
        );
      }
      if (!mounted || request != _request) return;
      setState(() {
        _snapshot = data.snapshotId;
        _total = data.total;
        _songs = restart ? data.songs : [..._songs, ...data.songs];
      });
    } on Exception {
      if (mounted && request == _request) {
        setState(() => _message = 'Could not load the library.');
      }
    } finally {
      if (mounted && request == _request) setState(() => _loading = false);
    }
  }

  Future<void> _remove(OwnerSong song) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Move song to trash?'),
        content: Text(
          '“${song.title}” will move to recoverable trash on the UltraStar computer.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Move to trash'),
          ),
        ],
      ),
    );
    if (confirm != true || !mounted) return;
    setState(() {
      _removing = true;
      _message = null;
    });
    try {
      await widget.api.trash(song);
      if (!mounted) return;
      setState(
        () =>
            _message = 'Removal queued. Check Song management for its status.',
      );
      await _load(reset: true);
    } on OwnerApiException catch (error) {
      if (!mounted) return;
      setState(
        () => _message = switch (error.code) {
          'song_changed' =>
            'The song changed. Refresh the library and try again.',
          'game_unavailable' =>
            'Return UltraStar to its main menu before removing a song.',
          'download_helper_unavailable' =>
            'Song management is unavailable on this computer.',
          'download_busy' => 'Wait for the current song job to finish.',
          _ => 'Could not remove this song.',
        },
      );
    } on Exception {
      if (mounted) setState(() => _message = 'Could not reach UltraStar.');
    } finally {
      if (mounted) setState(() => _removing = false);
    }
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('Installed songs'),
      actions: [
        IconButton(
          onPressed: () => _load(reset: true),
          tooltip: 'Refresh',
          icon: const Icon(Icons.refresh),
        ),
      ],
    ),
    body: Column(
      children: [
        Padding(
          padding: const EdgeInsets.all(16),
          child: TextField(
            controller: _search,
            maxLength: 96,
            decoration: const InputDecoration(
              prefixIcon: Icon(Icons.search),
              labelText: 'Search by title or artist',
              counterText: '',
            ),
            onChanged: (_) {
              _debounce?.cancel();
              _request++;
              _debounce = Timer(
                const Duration(milliseconds: 220),
                () => _load(reset: true),
              );
            },
          ),
        ),
        if (_message != null) Text(_message!),
        if (_loading) const LinearProgressIndicator(),
        Expanded(
          child: ListView.builder(
            itemCount: _songs.length + 1,
            itemBuilder: (context, index) {
              if (index == _songs.length) {
                if (_songs.length < _total) {
                  return TextButton(
                    onPressed: _loading ? null : () => _load(reset: false),
                    child: const Text('Load more'),
                  );
                }
                return _songs.isEmpty && !_loading
                    ? const ListTile(title: Text('No songs found.'))
                    : const SizedBox.shrink();
              }
              final song = _songs[index];
              return ListTile(
                title: Text(song.title),
                subtitle: Text(song.artist),
                trailing: IconButton(
                  tooltip: 'Move to trash',
                  onPressed: _removing || song.revision.isEmpty
                      ? null
                      : () => _remove(song),
                  icon: const Icon(Icons.delete_outline),
                ),
              );
            },
          ),
        ),
      ],
    ),
  );
}
