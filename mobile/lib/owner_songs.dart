// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import 'owner_espana_catalog.dart';
import 'owner_library.dart';
import 'owner_session.dart';

enum SongSource { installed, espana }

/// One place to find songs, whether or not they are installed. Both sources
/// share the search text so a missing song can be looked up in the catalog.
class OwnerSongsPage extends StatefulWidget {
  const OwnerSongsPage({
    super.key,
    required this.session,
    required this.active,
    required this.source,
    required this.onSource,
    required this.installedScroll,
    required this.espanaScroll,
  });

  final OwnerSession session;
  final bool active;
  final SongSource source;
  final ValueChanged<SongSource> onSource;
  final ScrollController installedScroll;
  final ScrollController espanaScroll;

  @override
  State<OwnerSongsPage> createState() => _OwnerSongsPageState();
}

class _OwnerSongsPageState extends State<OwnerSongsPage> {
  final _search = TextEditingController();

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  void _select(SongSource source) {
    FocusScope.of(context).unfocus();
    widget.onSource(source);
  }

  @override
  Widget build(BuildContext context) {
    final sources = SizedBox(
      width: double.infinity,
      child: SegmentedButton<SongSource>(
        showSelectedIcon: false,
        segments: const [
          ButtonSegment(value: SongSource.installed, label: Text('Installed')),
          ButtonSegment(
            value: SongSource.espana,
            label: Text('UltraStar España'),
          ),
        ],
        selected: {widget.source},
        onSelectionChanged: (value) => _select(value.single),
      ),
    );
    return IndexedStack(
      index: widget.source.index,
      children: [
        OwnerLibraryView(
          session: widget.session,
          active: widget.active && widget.source == SongSource.installed,
          search: _search,
          controller: widget.installedScroll,
          header: sources,
          onBrowseCatalog: () => _select(SongSource.espana),
        ),
        OwnerEspanaCatalog(
          session: widget.session,
          active: widget.active && widget.source == SongSource.espana,
          search: _search,
          controller: widget.espanaScroll,
          header: sources,
        ),
      ],
    );
  }
}
