import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import 'owner_actions.dart';
import 'owner_api.dart';
import 'owner_session.dart';
import 'room_widgets.dart';
import 'server.dart' show torrentLimit;
import 'song_thumbnail.dart';
import 'song_details.dart';

class OwnerDownloadsPage extends StatelessWidget {
  const OwnerDownloadsPage({super.key, required this.session});

  final OwnerSession session;

  Future<Uint8List?> _pick() async {
    final selection = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['torrent'],
      withReadStream: true,
    );
    if (selection == null) return null;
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
    if (torrent.isEmpty) throw const OwnerApiException('invalid_torrent_size');
    return torrent.takeBytes();
  }

  Future<void> _import(BuildContext context) =>
      runOwnerAction(context, () async {
        final torrent = await _pick();
        if (torrent == null) return;
        await session.runInstall((api) => api.download(torrent));
        if (context.mounted) showRoomMessage(context, 'Download added.');
      });

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Downloads')),
    body: SafeArea(
      child: RoomColumn(
        child: ListenableBuilder(
          listenable: session,
          builder: (context, _) => ListView(
            padding: roomPadding,
            children: [
              if (session.downloadsFailed)
                const RoomNotice('Could not reach the download service.'),
              if (session.downloadsLoaded && !session.canInstall)
                const RoomNotice(
                  'Song installation is unavailable on the UltraStar computer.',
                ),
              if (!session.downloadsLoaded && !session.downloadsFailed)
                const LinearProgressIndicator(),
              if (session.downloadsLoaded && session.jobs.isEmpty)
                const RoomEmpty(
                  icon: Icons.download_done_rounded,
                  title: 'No recent downloads',
                  hint: 'Songs you install or move to trash appear here.',
                ),
              for (final (index, job) in session.jobs.indexed)
                SongRow(
                  key: ValueKey(job.id),
                  cover: SongCover(bytes: job.cover, title: job.name),
                  title: job.name,
                  subtitle: job.state == 'queued' && index > 0
                      ? 'Waiting · $index in queue'
                      : job.status,
                  onTap: () => openOwnerPage(
                    context,
                    SongDetailsPage(
                      title: job.name,
                      artist: '',
                      source: 'Downloads',
                      details: job.status,
                      cover: SongCover(
                        bytes: job.cover,
                        title: job.name,
                        size: 240,
                      ),
                    ),
                  ),
                  progress: job.state == 'downloading'
                      ? job.progress.clamp(0, 100) / 100
                      : null,
                  actions: [
                    if (job.canCancel)
                      TextButton(
                        onPressed: () => runOwnerAction(context, () async {
                          await session.api?.cancelDownload(job.id);
                          await session.refreshDownloads();
                        }),
                        child: const Text('Cancel'),
                      ),
                  ],
                ),
              const RoomHeading(
                'Add from a file',
                hint: 'Install a song from a .torrent file on this phone.',
              ),
              const SizedBox(height: 8),
              FilledButton.tonalIcon(
                onPressed: session.canQueueDownload
                    ? () => _import(context)
                    : null,
                icon: const Icon(Icons.file_open_outlined),
                label: const Text('Import .torrent'),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}
