import 'dart:async';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import 'owner_actions.dart';
import 'owner_controls.dart';
import 'owner_downloads.dart';
import 'owner_pairing.dart';
import 'owner_queue.dart';
import 'owner_requests.dart';
import 'owner_session.dart';
import 'owner_settings.dart';
import 'owner_songs.dart';
import 'room_theme.dart';
import 'room_widgets.dart';

enum OwnerTab {
  songs('Songs', Icons.music_note_outlined),
  requests('Requests', Icons.inbox_outlined),
  queue('Queue', Icons.queue_music_rounded),
  remote('Remote', Icons.gamepad_outlined);

  const OwnerTab(this.label, this.icon);

  final String label;
  final IconData icon;
}

class OwnerPage extends StatefulWidget {
  const OwnerPage({super.key, required this.legacyFinder});

  final WidgetBuilder legacyFinder;

  @override
  State<OwnerPage> createState() => _OwnerPageState();
}

class _OwnerPageState extends State<OwnerPage> {
  // The queue holds the owner's main task: starting the next song.
  static const _home = OwnerTab.queue;

  final _session = OwnerSession();
  final _installedScroll = ScrollController();
  final _espanaScroll = ScrollController();
  final _requestsScroll = ScrollController();
  final _queueScroll = ScrollController();
  OwnerTab _tab = _home;
  SongSource _source = SongSource.installed;

  @override
  void initState() {
    super.initState();
    unawaited(_session.restore());
  }

  @override
  void dispose() {
    _session.dispose();
    _installedScroll.dispose();
    _espanaScroll.dispose();
    _requestsScroll.dispose();
    _queueScroll.dispose();
    super.dispose();
  }

  ScrollController? get _scroll => switch (_tab) {
    OwnerTab.songs =>
      _source == SongSource.installed ? _installedScroll : _espanaScroll,
    OwnerTab.requests => _requestsScroll,
    OwnerTab.queue => _queueScroll,
    OwnerTab.remote => null,
  };

  void _select(OwnerTab tab) {
    FocusScope.of(context).unfocus();
    if (tab != _tab) {
      setState(() => _tab = tab);
      return;
    }
    final scroll = _scroll;
    if (scroll == null || !scroll.hasClients) return;
    unawaited(
      scroll.animateTo(
        0,
        duration: const Duration(milliseconds: 250),
        curve: Curves.easeOut,
      ),
    );
  }

  Widget _icon(OwnerTab tab) {
    final (count, color) = switch (tab) {
      OwnerTab.requests => (
        _session.pending.length + _session.downloadRequests.length,
        roomCoral,
      ),
      OwnerTab.queue => (_session.queue.length, roomMint),
      _ => (0, roomCoral),
    };
    return Badge.count(
      count: count,
      isLabelVisible: count > 0,
      backgroundColor: color,
      textColor: roomBackground,
      child: Icon(tab.icon),
    );
  }

  Widget _tabAction() => switch (_tab) {
    OwnerTab.songs => IconButton(
      tooltip: 'Downloads',
      onPressed: () =>
          openOwnerPage(context, OwnerDownloadsPage(session: _session)),
      icon: Badge(
        isLabelVisible: _session.downloadActive,
        backgroundColor: roomMint,
        child: const Icon(Icons.download_rounded),
      ),
    ),
    OwnerTab.requests || OwnerTab.queue => IconButton(
      tooltip: 'Invite players',
      onPressed: _session.working
          ? null
          : () => invitePlayers(context, _session),
      icon: const Icon(Icons.qr_code_rounded),
    ),
    OwnerTab.remote => IconButton(
      tooltip: 'Music volume',
      onPressed: _session.working
          ? null
          : () => changeVolume(context, _session),
      icon: const Icon(Icons.volume_up_outlined),
    ),
  };

  Future<void> _pairAgain() async {
    final confirmed = await confirmRoomAction(
      context,
      title: 'Pair again?',
      message:
          'This phone forgets the old connection and shows the pairing screen.',
      action: 'Pair again',
    );
    if (confirmed) await _session.forget();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _session,
    builder: (context, _) {
      if (_session.restoring) {
        return const Scaffold(body: Center(child: CircularProgressIndicator()));
      }
      final api = _session.api;
      if (api == null) {
        _tab = _home;
        _source = SongSource.installed;
        return OwnerPairingPage(
          session: _session,
          legacyFinder: widget.legacyFinder,
        );
      }
      return _room(context);
    },
  );

  Widget _room(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width >= 680;
    final tabs = IndexedStack(
      index: _tab.index,
      children: [
        OwnerSongsPage(
          key: ObjectKey(_session.api),
          session: _session,
          active: _tab == OwnerTab.songs,
          source: _source,
          onSource: (source) => setState(() => _source = source),
          installedScroll: _installedScroll,
          espanaScroll: _espanaScroll,
        ),
        OwnerRequestsPage(session: _session, controller: _requestsScroll),
        OwnerQueuePage(
          session: _session,
          controller: _queueScroll,
          onSelect: _select,
        ),
        OwnerControlsPage(session: _session),
      ],
    );
    // The remote reports connection problems without moving its buttons.
    final notice = _tab == OwnerTab.remote ? null : _session.connectionError;
    final page = Scaffold(
      appBar: AppBar(
        title: RoomTitle(_tab.label),
        actions: [
          _tabAction(),
          IconButton(
            tooltip: 'Settings',
            onPressed: () => openOwnerPage(
              context,
              OwnerSettingsPage(
                session: _session,
                legacyFinder: widget.legacyFinder,
              ),
            ),
            icon: const Icon(Icons.settings_outlined),
          ),
          const SizedBox(width: 4),
        ],
      ),
      bottomNavigationBar: wide
          ? null
          : NavigationBar(
              selectedIndex: _tab.index,
              onDestinationSelected: (index) => _select(OwnerTab.values[index]),
              destinations: [
                for (final tab in OwnerTab.values)
                  NavigationDestination(icon: _icon(tab), label: tab.label),
              ],
            ),
      body: SafeArea(
        child: Row(
          children: [
            if (wide) _rail(),
            Expanded(
              child: RoomColumn(
                child: Column(
                  children: [
                    if (notice != null)
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        child: RoomNotice(
                          notice,
                          busy: !_session.unpaired,
                          action: _session.unpaired
                              ? 'Pair again'
                              : 'Find again',
                          onAction: _session.working
                              ? null
                              : _session.unpaired
                              ? _pairAgain
                              : () => findUltraStar(context, _session),
                        ),
                      ),
                    Expanded(child: tabs),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
    return PopScope(
      canPop: _tab == _home,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) _select(_home);
      },
      child: PrimaryScrollController(
        controller: _scroll ?? _queueScroll,
        child: page,
      ),
    );
  }

  Widget _rail() => LayoutBuilder(
    builder: (_, bounds) => SingleChildScrollView(
      primary: false,
      child: ConstrainedBox(
        constraints: BoxConstraints(minHeight: bounds.maxHeight),
        child: IntrinsicHeight(
          child: NavigationRail(
            labelType: NavigationRailLabelType.all,
            groupAlignment: 0,
            selectedIndex: _tab.index,
            onDestinationSelected: (index) => _select(OwnerTab.values[index]),
            destinations: [
              for (final tab in OwnerTab.values)
                NavigationRailDestination(
                  icon: _icon(tab),
                  label: Text(tab.label),
                ),
            ],
          ),
        ),
      ),
    ),
  );
}
