// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import 'owner_actions.dart';
import 'owner_api.dart';
import 'owner_page.dart' show OwnerTab;
import 'owner_session.dart';
import 'room_widgets.dart';

class OwnerQueuePage extends StatelessWidget {
  const OwnerQueuePage({
    super.key,
    required this.session,
    required this.controller,
    required this.onSelect,
  });

  final OwnerSession session;
  final ScrollController controller;
  final ValueChanged<OwnerTab> onSelect;

  Widget _stage(BuildContext context) {
    final playing = session.playing;
    final next = session.queue.firstOrNull;
    final waiting = session.pending.length;
    if (playing != null) {
      return StageMessage(
        label: 'Now playing',
        title: playing.title,
        detail: playing.artist,
        action: FilledButton.icon(
          onPressed: () => onSelect(OwnerTab.remote),
          icon: const Icon(Icons.gamepad_outlined),
          label: const Text('Open remote'),
        ),
      );
    }
    if (next != null) {
      return StageMessage(
        label: 'Up next',
        title: next.available ? next.title : 'Song unavailable',
        detail: next.available ? '' : 'Remove it to start the following song.',
        action: _start(context, next, primary: true),
      );
    }
    return StageMessage(
      label: 'Karaoke room',
      title: 'Nothing queued yet',
      detail: waiting > 0
          ? '$waiting ${waiting == 1 ? 'song is' : 'songs are'} waiting for your approval.'
          : 'Invite players to request songs from their phones.',
      action: waiting > 0
          ? FilledButton.icon(
              onPressed: () => onSelect(OwnerTab.requests),
              icon: const Icon(Icons.inbox_outlined),
              label: const Text('Review requests'),
            )
          : FilledButton.icon(
              onPressed: session.working
                  ? null
                  : () => invitePlayers(context, session),
              icon: const Icon(Icons.qr_code_rounded),
              label: const Text('Invite players'),
            ),
    );
  }

  Widget _start(
    BuildContext context,
    OwnerRequest next, {
    required bool primary,
  }) {
    final onPressed = session.working || !next.available
        ? null
        : () => runOwnerAction(
            context,
            () => session.run((api) => api.start(next.id)),
          );
    const icon = Icon(Icons.play_arrow_rounded);
    const label = Text('Start next song');
    return primary
        ? FilledButton.icon(onPressed: onPressed, icon: icon, label: label)
        : FilledButton.tonalIcon(
            onPressed: onPressed,
            icon: icon,
            label: label,
          );
  }

  @override
  Widget build(BuildContext context) {
    final queue = session.queue;
    return RefreshIndicator(
      onRefresh: session.refresh,
      child: ListView(
        controller: controller,
        physics: const AlwaysScrollableScrollPhysics(),
        padding: roomPadding,
        children: [
          _stage(context),
          if (queue.isNotEmpty || session.playing != null)
            const RoomHeading('Up next'),
          if (session.playing != null) ...[
            if (queue.isEmpty)
              RoomEmpty(
                icon: Icons.queue_music_rounded,
                title: 'The queue is empty',
                hint: 'Approve a request to add it here.',
                action: 'Review requests',
                onAction: () => onSelect(OwnerTab.requests),
              )
            else
              _start(context, queue.first, primary: false),
          ],
          for (final (index, item) in queue.indexed)
            SongRow(
              key: ValueKey(item.id),
              position: index + 1,
              cover: OwnerSongCover(
                session: session,
                catalogKey: item.available ? item.catalogKey : '',
                title: item.title,
              ),
              title: item.available ? item.title : 'Song unavailable',
              onTap: () => openInstalledSongDetails(
                context,
                session,
                key: item.available ? item.catalogKey : '',
                title: item.title,
                artist: item.artist,
              ),
              actions: [
                PopupMenuButton<Future<void> Function(OwnerApi)>(
                  tooltip: 'Queue options',
                  enabled: !session.working,
                  icon: const Icon(Icons.more_vert),
                  onSelected: (command) =>
                      runOwnerAction(context, () => session.run(command)),
                  itemBuilder: (_) => [
                    for (final (icon, label, enabled, command)
                        in <
                          (
                            IconData,
                            String,
                            bool,
                            Future<void> Function(OwnerApi),
                          )
                        >[
                          (
                            Icons.arrow_upward_rounded,
                            'Move earlier',
                            index > 0,
                            (api) => api.move(item.id, -1),
                          ),
                          (
                            Icons.arrow_downward_rounded,
                            'Move later',
                            index + 1 < queue.length,
                            (api) => api.move(item.id, 1),
                          ),
                          (
                            Icons.close_rounded,
                            'Remove from queue',
                            true,
                            (api) => api.dismiss(item.id),
                          ),
                        ])
                      PopupMenuItem(
                        value: command,
                        enabled: enabled,
                        child: Row(
                          children: [
                            Icon(icon),
                            const SizedBox(width: 12),
                            Flexible(child: Text(label)),
                          ],
                        ),
                      ),
                  ],
                ),
              ],
            ),
        ],
      ),
    );
  }
}
