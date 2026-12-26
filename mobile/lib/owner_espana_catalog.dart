// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import 'owner_api.dart';
import 'owner_catalog_account.dart';
import 'song_details.dart';
import 'song_thumbnail.dart';

class OwnerEspanaCatalog extends StatefulWidget {
  const OwnerEspanaCatalog({
    super.key,
    required this.api,
    required this.canInstall,
  });

  final OwnerApi api;
  final bool canInstall;

  @override
  State<OwnerEspanaCatalog> createState() => _OwnerEspanaCatalogState();
}

class _OwnerEspanaCatalogState extends State<OwnerEspanaCatalog> {
  final _search = TextEditingController();
  final _scroll = ScrollController();
  List<EspanaSong> _songs = [];
  String _field = 'title';
  String _query = '';
  String? _message;
  int _page = 1;
  bool _next = false;
  bool _working = false;

  @override
  void initState() {
    super.initState();
    _load(1);
  }

  @override
  void dispose() {
    _search.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _load(int page, {bool newQuery = false}) => _run(() async {
    final query = newQuery ? _search.text.trim() : _query;
    final state = await widget.api.runEspanaCatalogAction('search', {
      'query': query,
      'field': _field,
      'page': page,
    });
    if (state != 'signed_in') throw OwnerApiException(state);
    final data = await widget.api.espanaCatalog();
    if (!mounted) return;
    setState(() {
      _query = query;
      _songs = data.songs;
      _page = data.page;
      _next = data.next;
    });
    if (_scroll.hasClients) _scroll.jumpTo(0);
  });

  Future<void> _install(String id) => _run(() async {
    final state = await widget.api.runEspanaCatalogAction('install', {
      'id': id,
    });
    if (state != 'install_queued') throw OwnerApiException(state);
    if (mounted) {
      setState(
        () => _message = 'Install queued. Check Song management for progress.',
      );
    }
  });

  Widget _cover(EspanaSong song, {double size = 48}) {
    final cover = song.cover;
    return SongThumbnail(
      image: cover == null ? null : MemoryImage(cover),
      size: size,
    );
  }

  Future<void> _details(EspanaSong song) async {
    FocusScope.of(context).unfocus();
    final install = await Navigator.push<bool>(
      context,
      MaterialPageRoute<bool>(
        builder: (_) => SongDetailsPage(
          title: song.title,
          artist: song.artist,
          source: 'Catalog · UltraStar España',
          cover: _cover(song, size: 240),
          canInstall: song.id.isNotEmpty && widget.canInstall,
        ),
      ),
    );
    if (install == true && mounted) await _install(song.id);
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
          OwnerApiException(code: 'catalog_login_required' || 'signed_out') =>
            'Sign in on the USCE computer first.',
          OwnerApiException(code: 'verification_required') =>
            'UltraStar España needs a browser check. Open the account screen to continue.',
          OwnerApiException(code: 'catalog_song_unavailable') =>
            'This result expired. Search again before installing it.',
          OwnerApiException(code: 'download_busy' || 'catalog_account_busy') =>
            'Another operation is running. Try again when it finishes.',
          OwnerApiException(
            code: 'catalog_account_unavailable' || 'not_found',
          ) =>
            'This USCE server does not provide the catalog.',
          OwnerApiException(code: 'download_helper_unavailable') =>
            'The song installation helper is unavailable.',
          OwnerApiException(code: 'catalog_download_failed') =>
            'UltraStar España did not provide a valid torrent for this song.',
          _ => 'Could not load the UltraStar España catalog. Try again.',
        },
      );
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  Future<void> _account() async {
    await Navigator.push<void>(
      context,
      MaterialPageRoute<void>(
        builder: (_) => OwnerCatalogAccountPage(api: widget.api),
      ),
    );
    if (mounted) await _load(_page);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('UltraStar España'),
      actions: [
        IconButton(
          onPressed: _working ? null : _account,
          tooltip: 'UltraStar España account',
          icon: const Icon(Icons.person_outline),
        ),
      ],
    ),
    body: SafeArea(
      child: ListView(
        controller: _scroll,
        padding: const EdgeInsets.all(16),
        children: [
          TextField(
            controller: _search,
            enabled: !_working,
            maxLength: 96,
            textInputAction: TextInputAction.search,
            decoration: InputDecoration(
              labelText: _field == 'artist'
                  ? 'Search by artist'
                  : 'Search by title',
              counterText: '',
              suffixIcon: IconButton(
                onPressed: _working ? null : () => _load(1, newQuery: true),
                tooltip: 'Search',
                icon: const Icon(Icons.search),
              ),
            ),
            onSubmitted: (_) => _load(1, newQuery: true),
          ),
          const SizedBox(height: 12),
          SegmentedButton<String>(
            segments: const [
              ButtonSegment(value: 'title', label: Text('Title')),
              ButtonSegment(value: 'artist', label: Text('Artist')),
            ],
            selected: {_field},
            onSelectionChanged: _working
                ? null
                : (value) {
                    setState(() => _field = value.single);
                    _load(1, newQuery: true);
                  },
          ),
          const SizedBox(height: 16),
          if (_working) const LinearProgressIndicator(),
          if (_message != null)
            Semantics(liveRegion: true, child: Text(_message!)),
          if (!_working && _message == null && _songs.isEmpty)
            const Text('No songs found.'),
          for (final song in _songs)
            ListTile(
              onTap: _working ? null : () => _details(song),
              leading: _cover(song),
              title: Text(song.title),
              subtitle: Text(song.artist),
              trailing: song.id.isEmpty
                  ? null
                  : IconButton(
                      tooltip: 'Install ${song.title}',
                      onPressed: _working || !widget.canInstall
                          ? null
                          : () => _install(song.id),
                      icon: const Icon(Icons.download_outlined),
                    ),
            ),
          if (_page > 1 || _next)
            Wrap(
              alignment: WrapAlignment.center,
              spacing: 12,
              children: [
                TextButton(
                  onPressed: _working || _page <= 1
                      ? null
                      : () => _load(_page - 1),
                  child: const Text('Previous'),
                ),
                TextButton(
                  onPressed: _working || !_next ? null : () => _load(_page + 1),
                  child: const Text('Next'),
                ),
              ],
            ),
        ],
      ),
    ),
  );
}
