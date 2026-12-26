import 'dart:async';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import 'owner_actions.dart';
import 'owner_api.dart';
import 'owner_session.dart';
import 'room_theme.dart';
import 'room_widgets.dart';
import 'song_details.dart';
import 'song_search_field.dart';

class OwnerLibraryView extends StatefulWidget {
  const OwnerLibraryView({
    super.key,
    required this.session,
    required this.active,
    required this.search,
    required this.controller,
    required this.header,
    required this.onBrowseCatalog,
  });

  final OwnerSession session;
  final bool active;
  final TextEditingController search;
  final ScrollController controller;
  final Widget header;
  final VoidCallback onBrowseCatalog;

  @override
  State<OwnerLibraryView> createState() => _OwnerLibraryViewState();
}

class _OwnerLibraryViewState extends State<OwnerLibraryView> {
  Timer? _debounce;
  int _request = 0;
  String? _query;
  int _revision = 0;
  String _snapshot = '';
  List<OwnerSong> _songs = [];
  int _total = 0;
  bool _loading = false;
  bool _failed = false;
  bool _removing = false;

  @override
  void initState() {
    super.initState();
    _loadIfStale();
  }

  @override
  void didUpdateWidget(OwnerLibraryView oldWidget) {
    super.didUpdateWidget(oldWidget);
    _loadIfStale();
  }

  void _loadIfStale() {
    if (!widget.active || (_debounce?.isActive ?? false)) return;
    if (_query != widget.search.text.trim() ||
        _revision != widget.session.libraryRevision) {
      unawaited(_load(reset: true));
    }
  }

  Future<void> _load({required bool reset}) async {
    final api = widget.session.api;
    if (api == null) return;
    final request = ++_request;
    final query = widget.search.text.trim();
    setState(() {
      _query = query;
      _revision = widget.session.libraryRevision;
      _loading = true;
      _failed = false;
    });
    try {
      var restart = reset;
      late final ({String snapshotId, int total, List<OwnerSong> songs}) data;
      try {
        data = await api.library(
          query: query,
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
        data = await api.library(query: query, offset: 0, snapshotId: '');
      }
      if (!mounted || request != _request) return;
      setState(() {
        _snapshot = data.snapshotId;
        _total = data.total;
        _songs = restart ? data.songs : [..._songs, ...data.songs];
      });
    } on Exception {
      if (mounted && request == _request) setState(() => _failed = true);
    } finally {
      if (mounted && request == _request) setState(() => _loading = false);
    }
  }

  void _searchChanged(String _) {
    _debounce?.cancel();
    _request++;
    _debounce = Timer(
      const Duration(milliseconds: 220),
      () => _load(reset: true),
    );
  }

  Future<bool> _remove(OwnerSong song) async {
    final api = widget.session.api;
    if (api == null || _removing) return false;
    final confirmed = await confirmRoomAction(
      context,
      title: 'Move song to trash?',
      message:
          '“${song.title}” will move to recoverable trash on the UltraStar computer.',
      action: 'Move to trash',
    );
    if (!confirmed || !mounted) return false;
    setState(() => _removing = true);
    var removed = false;
    try {
      await runOwnerAction(
        context,
        () async {
          await api.trash(song);
          removed = true;
        },
        success: 'Moving to trash. Check Downloads for its status.',
        unavailable:
            'Return UltraStar to its main menu before removing a song.',
      );
      if (removed) {
        unawaited(widget.session.refreshDownloads());
        if (mounted) await _load(reset: true);
      }
    } finally {
      if (mounted) setState(() => _removing = false);
    }
    return removed;
  }

  void _details(OwnerSong song) {
    FocusScope.of(context).unfocus();
    openOwnerPage(
      context,
      SongDetailsPage(
        title: song.title,
        artist: song.artist,
        source: 'Installed',
        cover: _cover(song, size: 240),
        onDelete: _removing || song.revision.isEmpty
            ? null
            : () => _remove(song),
      ),
    );
  }

  Widget _cover(OwnerSong song, {double size = 48}) => OwnerSongCover(
    session: widget.session,
    catalogKey: song.hasCover ? song.catalogKey : '',
    title: song.title,
    size: size,
  );

  @override
  void dispose() {
    _debounce?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final searching = widget.search.text.trim().isNotEmpty;
    return RefreshIndicator(
      onRefresh: () => _load(reset: true),
      child: ListView.builder(
        controller: widget.controller,
        physics: const AlwaysScrollableScrollPhysics(),
        padding: roomPadding,
        itemCount: _songs.length + 2,
        itemBuilder: (context, index) {
          if (index == 0) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                widget.header,
                const SizedBox(height: 12),
                SongSearchField(
                  controller: widget.search,
                  onChanged: _searchChanged,
                ),
                const SizedBox(height: 14),
                Text(
                  _loading && _songs.isEmpty
                      ? 'Finding songs…'
                      : '$_total ${_total == 1 ? 'song' : 'songs'}',
                  style: const TextStyle(
                    color: roomMuted,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                SizedBox(
                  height: 6,
                  child: _loading
                      ? const LinearProgressIndicator(minHeight: 2)
                      : null,
                ),
              ],
            );
          }
          if (index <= _songs.length) {
            final song = _songs[index - 1];
            return SongRow(
              key: ValueKey(song.catalogKey),
              onTap: () => _details(song),
              cover: _cover(song),
              title: song.title,
              subtitle: song.artist,
              actions: [
                const Icon(Icons.chevron_right_rounded, color: roomMuted),
              ],
            );
          }
          if (_failed) {
            return RoomNotice(
              'Could not load the installed songs.',
              action: 'Try again',
              onAction: () => _load(reset: _songs.isEmpty),
            );
          }
          if (_songs.isEmpty && !_loading) {
            return RoomEmpty(
              icon: Icons.music_note_rounded,
              title: searching ? 'No songs found' : 'No installed songs',
              hint: searching
                  ? 'This song may be available to install.'
                  : 'Install songs from UltraStar España or a .torrent file.',
              action: searching
                  ? 'Search UltraStar España'
                  : 'Browse UltraStar España',
              onAction: widget.onBrowseCatalog,
            );
          }
          if (_songs.length >= _total) return const SizedBox.shrink();
          return Padding(
            padding: const EdgeInsets.only(top: 16),
            child: FilledButton.tonal(
              onPressed: _loading ? null : () => _load(reset: false),
              child: const Text('Load more songs'),
            ),
          );
        },
      ),
    );
  }
}
