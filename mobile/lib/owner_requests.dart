// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import 'owner_actions.dart';
import 'owner_session.dart';
import 'room_widgets.dart';
import 'song_thumbnail.dart';
import 'song_details.dart';

/// Everything that waits for the owner's approval.
class OwnerRequestsPage extends StatelessWidget {
  const OwnerRequestsPage({
    super.key,
    required this.session,
    required this.controller,
  });

  final OwnerSession session;
  final ScrollController controller;

  List<Widget> _decide({
    required String title,
    required VoidCallback? approve,
    required VoidCallback? dismiss,
  }) => [
    IconButton(
      tooltip: 'Dismiss $title',
      onPressed: dismiss,
      icon: const Icon(Icons.close_rounded),
    ),
    IconButton.filled(
      tooltip: 'Approve $title',
      onPressed: approve,
      icon: const Icon(Icons.check_rounded),
    ),
  ];

  @override
  Widget build(BuildContext context) {
    final songs = session.pending;
    final downloads = session.downloadRequests;
    return RefreshIndicator(
      onRefresh: session.refresh,
      child: ListView(
        controller: controller,
        physics: const AlwaysScrollableScrollPhysics(),
        padding: roomPadding.copyWith(top: 0),
        children: [
          if (songs.isEmpty && downloads.isEmpty)
            RoomEmpty(
              icon: Icons.inbox_outlined,
              title: 'No requests yet',
              hint: 'Players request songs and vote from their phones.',
              action: 'Invite players',
              onAction: session.working
                  ? null
                  : () => invitePlayers(context, session),
            ),
          if (songs.isNotEmpty)
            const RoomHeading(
              'Song requests',
              hint: 'Approve a song to add it to the queue.',
            ),
          for (final item in songs)
            SongRow(
              key: ValueKey(('song', item.id)),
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
              subtitle: '${item.votes} ${item.votes == 1 ? 'vote' : 'votes'}',
              actions: _decide(
                title: item.available ? item.title : 'unavailable song',
                dismiss: session.working
                    ? null
                    : () => runOwnerAction(
                        context,
                        () => session.run((api) => api.dismiss(item.id)),
                      ),
                approve: session.working || !item.available
                    ? null
                    : () => runOwnerAction(
                        context,
                        () => session.run((api) => api.approve(item.id)),
                        success: 'Added to the queue.',
                      ),
              ),
            ),
          if (downloads.isNotEmpty) ...[
            RoomHeading(
              'Download requests',
              hint: !session.canInstall
                  ? 'Song installation is unavailable on the UltraStar computer.'
                  : session.downloadActive
                  ? 'You can approve another when the current download finishes.'
                  : 'Approve a song to install it from UltraStar España.',
            ),
            if (session.installing) const LinearProgressIndicator(),
          ],
          for (final song in downloads)
            SongRow(
              key: ValueKey(('download', song.id)),
              cover: SongCover(bytes: song.cover, title: song.title),
              title: song.title,
              subtitle: song.artist,
              onTap: () => openOwnerPage(
                context,
                SongDetailsPage(
                  title: song.title,
                  artist: song.artist,
                  source: 'UltraStar España · Download request',
                  cover: SongCover(
                    bytes: song.cover,
                    title: song.title,
                    size: 240,
                  ),
                ),
              ),
              actions: _decide(
                title: song.title,
                dismiss: session.installing
                    ? null
                    : () => runOwnerAction(
                        context,
                        () => session.runInstall(
                          (api) => api.dismissDownloadRequest(song.id),
                        ),
                      ),
                approve: session.canStartDownload
                    ? () => runOwnerAction(
                        context,
                        () =>
                            session.installEspanaSong(song.id, requested: true),
                        success:
                            'Download started. Follow it in Songs, Downloads.',
                      )
                    : null,
              ),
            ),
        ],
      ),
    );
  }
}
