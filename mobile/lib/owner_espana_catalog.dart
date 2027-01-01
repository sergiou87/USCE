import 'dart:async';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import 'owner_actions.dart';
import 'owner_api.dart';
import 'owner_catalog_account.dart';
import 'owner_session.dart';
import 'room_theme.dart';
import 'room_widgets.dart';
import 'song_details.dart';
import 'song_search_field.dart';
import 'song_thumbnail.dart';

class OwnerEspanaCatalog extends StatefulWidget {
  const OwnerEspanaCatalog({
    super.key,
    required this.session,
    required this.active,
    required this.search,
    required this.controller,
    required this.header,
  });

  final OwnerSession session;
  final bool active;
  final TextEditingController search;
  final ScrollController controller;
  final Widget header;

  @override
  State<OwnerEspanaCatalog> createState() => _OwnerEspanaCatalogState();
}

class _OwnerEspanaCatalogState extends State<OwnerEspanaCatalog> {
  List<EspanaSong> _songs = [];
  String _field = 'all';
  String? _query;
  Object? _error;
  int _page = 1;
  bool _next = false;
  bool _loading = false;

  @override
  void initState() {
    super.initState();
    if (widget.active) unawaited(_load(1, newQuery: true));
  }

  @override
  void didUpdateWidget(OwnerEspanaCatalog oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!oldWidget.active &&
        widget.active &&
        !_loading &&
        _query != widget.search.text.trim()) {
      unawaited(_load(1, newQuery: true));
    }
  }

  Future<void> _load(int page, {bool newQuery = false}) async {
    final api = widget.session.api;
    if (_loading || api == null) return;
    final query = newQuery ? widget.search.text.trim() : _query ?? '';
    setState(() {
      _query = query;
      _page = page;
      _loading = true;
      _error = null;
    });
    try {
      final state = await api.runEspanaCatalogAction('search', {
        'query': query,
        'field': _field,
        'page': page,
      });
      if (state != 'signed_in') throw OwnerApiException(state);
      final data = await api.espanaCatalog();
      if (!mounted) return;
      setState(() {
        _songs = data.songs;
        _page = data.page;
        _next = data.next;
      });
      if (widget.controller.hasClients) widget.controller.jumpTo(0);
    } on Exception catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error;
        _songs = [];
        _next = false;
      });
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _install(EspanaSong song) => runOwnerAction(
    context,
    () => widget.session.installEspanaSong(song.id),
    success: 'Download added. Follow it in Downloads.',
  );

  Future<void> _details(EspanaSong song) async {
    FocusScope.of(context).unfocus();
    final install = await Navigator.push<bool>(
      context,
      MaterialPageRoute<bool>(
        builder: (_) => SongDetailsPage(
          title: song.title,
          artist: song.artist,
          source: 'UltraStar España',
          cover: SongCover(bytes: song.cover, title: song.title, size: 240),
          canInstall: song.id.isNotEmpty && widget.session.canQueueDownload,
        ),
      ),
    );
    if (install == true && mounted) await _install(song);
  }

  Future<void> _account() async {
    await Navigator.push<void>(
      context,
      MaterialPageRoute<void>(
        builder: (_) => OwnerCatalogAccountPage(api: widget.session.api!),
      ),
    );
    if (mounted) await _load(_page);
  }

  Widget _problem(Object error) {
    final signIn =
        error is OwnerApiException &&
        const {'catalog_login_required', 'signed_out'}.contains(error.code);
    return RoomEmpty(
      icon: signIn ? Icons.person_outline : Icons.cloud_off_outlined,
      title: signIn ? 'Sign in to browse' : 'Catalog unavailable',
      hint: signIn
          ? 'Use your UltraStar España account to search and install songs.'
          : describeOwnerError(
              error,
              fallback:
                  'Could not load the UltraStar España catalog. Try again.',
            ),
      action: signIn ? 'Sign in' : 'Try again',
      onAction: signIn ? _account : () => _load(_page),
    );
  }

  @override
  Widget build(BuildContext context) => ListView(
    controller: widget.controller,
    padding: roomPadding,
    children: [
      widget.header,
      const SizedBox(height: 12),
      SongSearchField(
        controller: widget.search,
        label: _field == 'all'
            ? 'Search by title, artist or comment'
            : 'Search by $_field',
        enabled: !_loading,
        onSubmitted: (_) => _load(1, newQuery: true),
      ),
      const SizedBox(height: 12),
      SegmentedButton<String>(
        showSelectedIcon: false,
        segments: const [
          ButtonSegment(value: 'title', label: Text('Title')),
          ButtonSegment(value: 'artist', label: Text('Artist')),
          ButtonSegment(value: 'all', label: Text('All fields')),
        ],
        selected: {_field},
        onSelectionChanged: _loading
            ? null
            : (value) {
                setState(() => _field = value.single);
                unawaited(_load(1, newQuery: true));
              },
      ),
      const SizedBox(height: 14),
      Text(
        _loading
            ? 'Searching UltraStar España…'
            : _songs.isEmpty
            ? ''
            : !widget.session.canInstall
            ? 'Song installation is unavailable on the UltraStar computer.'
            : 'Page $_page',
        style: const TextStyle(color: roomMuted, fontWeight: FontWeight.w600),
      ),
      SizedBox(
        height: 6,
        child: _loading || widget.session.installing
            ? const LinearProgressIndicator(minHeight: 2)
            : null,
      ),
      if (_error case final error?) _problem(error),
      if (!_loading && _error == null && _query != null && _songs.isEmpty)
        const RoomEmpty(
          icon: Icons.search_off_rounded,
          title: 'No songs found',
          hint: 'Try a different search term or search mode.',
        ),
      for (final (index, song) in _songs.indexed)
        SongRow(
          key: ValueKey((_page, index, song.id)),
          onTap: _loading ? null : () => _details(song),
          cover: SongCover(bytes: song.cover, title: song.title),
          title: song.title,
          subtitle: song.artist,
          actions: [
            if (song.id.isNotEmpty)
              IconButton.filledTonal(
                tooltip: 'Install ${song.title}',
                onPressed: _loading || !widget.session.canQueueDownload
                    ? null
                    : () => _install(song),
                icon: const Icon(Icons.download_rounded),
              ),
          ],
        ),
      if (_songs.isNotEmpty && (_page > 1 || _next))
        Padding(
          padding: const EdgeInsets.only(top: 16),
          child: Row(
            spacing: 12,
            children: [
              if (_page > 1)
                Expanded(
                  child: FilledButton.tonal(
                    onPressed: _loading ? null : () => _load(_page - 1),
                    child: const Text('Previous page'),
                  ),
                ),
              if (_next)
                Expanded(
                  child: FilledButton.tonal(
                    onPressed: _loading ? null : () => _load(_page + 1),
                    child: const Text('Next page'),
                  ),
                ),
            ],
          ),
        ),
    ],
  );
}
