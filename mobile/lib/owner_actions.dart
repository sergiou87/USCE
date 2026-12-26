import 'dart:async';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:nsd/nsd.dart' show Service;

import 'owner_session.dart';
import 'room_widgets.dart';
import 'server_discovery.dart';
import 'song_thumbnail.dart';
import 'song_details.dart';

/// Loads an installed song's cover through the paired connection.
class OwnerSongCover extends StatelessWidget {
  const OwnerSongCover({
    super.key,
    required this.session,
    required this.catalogKey,
    required this.title,
    this.size = 48,
  });

  final OwnerSession session;
  final String catalogKey;
  final String title;
  final double size;

  @override
  Widget build(BuildContext context) => FutureBuilder(
    future: session.cover(catalogKey),
    builder: (_, snapshot) =>
        SongCover(bytes: snapshot.data, title: title, size: size),
  );
}

Future<void> runOwnerAction(
  BuildContext context,
  Future<void> Function() action, {
  String? success,
  String? unavailable,
}) async {
  String? message;
  try {
    await action();
    message = success;
  } on Exception catch (error) {
    message = unavailable == null
        ? describeOwnerError(error)
        : describeOwnerError(error, unavailable: unavailable);
  }
  if (message != null && context.mounted) showRoomMessage(context, message);
}

Future<void> invitePlayers(BuildContext context, OwnerSession session) =>
    runOwnerAction(
      context,
      () => session.run((api) => api.invitePlayers()),
      success: 'The player QR is on the UltraStar screen.',
      unavailable:
          'Open the UltraStar main menu and close any dialog, then try again.',
    );

Future<void> presentOwnerSong(
  BuildContext context,
  OwnerSession session,
  String key,
) => runOwnerAction(
  context,
  () => session.run((api) => api.presentSong(key)),
  success: 'Song highlighted in UltraStar.',
  unavailable:
      'Open the song selector in UltraStar and close any dialog, then try again.',
);

void openInstalledSongDetails(
  BuildContext context,
  OwnerSession session, {
  required String key,
  required String title,
  String artist = '',
  bool hasCover = true,
  Future<bool> Function()? onDelete,
}) {
  FocusScope.of(context).unfocus();
  openOwnerPage(
    context,
    SongDetailsPage(
      title: title,
      artist: artist,
      source: 'Installed',
      cover: OwnerSongCover(
        session: session,
        catalogKey: hasCover ? key : '',
        title: title,
        size: 240,
      ),
      onPresent: key.isEmpty
          ? null
          : (context) => presentOwnerSong(context, session, key),
      onPlay: key.isEmpty
          ? null
          : (context) => runOwnerAction(
              context,
              () => session.run((api) => api.playSong(key)),
              success: 'Song selected to play in UltraStar.',
              unavailable:
                  'UltraStar can’t switch songs right now. Close any dialog or leave the current game mode and try again.',
            ),
      onDelete: onDelete,
    ),
  );
}

Future<void> changeVolume(BuildContext context, OwnerSession session) =>
    runOwnerAction(context, () async {
      final api = session.api;
      if (api == null || session.working) return;
      final current = await api.musicVolume();
      if (!context.mounted || session.api != api) return;
      final volume = await showDialog<int>(
        context: context,
        builder: (_) => _VolumeDialog(current: current),
      );
      if (volume != null) {
        await session.run((api) => api.setMusicVolume(volume));
      }
    });

Future<void> findUltraStar(BuildContext context, OwnerSession session) async {
  final service = await showDialog<Service>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('Find this UltraStar again'),
      content: SingleChildScrollView(
        child: ServerDiscovery(
          owner: true,
          enabled: true,
          onSelected: (service) => Navigator.pop(context, service),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Close'),
        ),
      ],
    ),
  );
  if (service == null || !context.mounted) return;
  await runOwnerAction(
    context,
    () => session.reconnect(service),
    success: 'Connected to UltraStar.',
  );
}

void openOwnerPage(BuildContext context, Widget page) => unawaited(
  Navigator.push<void>(context, MaterialPageRoute<void>(builder: (_) => page)),
);

class _VolumeDialog extends StatefulWidget {
  const _VolumeDialog({required this.current});

  final int current;

  @override
  State<_VolumeDialog> createState() => _VolumeDialogState();
}

class _VolumeDialogState extends State<_VolumeDialog> {
  late int _value = widget.current;

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Music volume'),
    content: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text('$_value%'),
        Slider(
          min: 0,
          max: 100,
          divisions: 100,
          value: _value.toDouble(),
          onChanged: (value) => setState(() => _value = value.round()),
        ),
      ],
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(
        onPressed: () => Navigator.pop(context, _value),
        child: const Text('Apply'),
      ),
    ],
  );
}
