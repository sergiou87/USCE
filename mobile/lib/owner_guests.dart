import 'dart:async';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import 'owner_api.dart';
import 'room_widgets.dart';

class OwnerGuestsPage extends StatefulWidget {
  const OwnerGuestsPage({super.key, required this.api});

  final OwnerApi api;

  @override
  State<OwnerGuestsPage> createState() => _OwnerGuestsPageState();
}

class _OwnerGuestsPageState extends State<OwnerGuestsPage> {
  List<GuestAccess>? _guests;
  Timer? _timer;
  bool _loading = false;
  bool _saving = false;
  String? _message;
  bool _loadFailed = false;

  @override
  void initState() {
    super.initState();
    unawaited(_refresh());
    _timer = Timer.periodic(
      const Duration(seconds: 3),
      (_) => unawaited(_refresh()),
    );
  }

  Future<void> _refresh() async {
    if (_loading || _saving) return;
    _loading = true;
    try {
      final guests = await widget.api.guests();
      guests.sort((a, b) => a.id.compareTo(b.id));
      if (mounted && !_saving) {
        setState(() {
          _guests = guests;
          _loadFailed = false;
        });
      }
    } on Exception {
      if (mounted) setState(() => _loadFailed = true);
    } finally {
      _loading = false;
    }
  }

  Future<void> _save(GuestAccess access) async {
    if (_saving) return;
    setState(() {
      _saving = true;
      _message = null;
    });
    try {
      final updated = await widget.api.setGuestAccess(access);
      if (mounted) {
        setState(
          () => _guests = [
            for (final guest in _guests!)
              if (guest.id == updated.id) updated else guest,
          ],
        );
      }
    } on Exception {
      if (mounted) {
        setState(() => _message = 'Could not update guest permissions.');
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Guest permissions')),
    body: SafeArea(
      child: RoomColumn(
        child: ListView(
          padding: roomPadding,
          children: [
            const Text(
              'Match the guest number shown in their browser. Permissions last until you revoke them or the room ends.',
            ),
            if (_loadFailed) const RoomNotice('Could not load the guest list.'),
            if (_message != null) RoomNotice(_message!),
            if (_guests?.isEmpty ?? false)
              const RoomEmpty(
                icon: Icons.people_outline,
                title: 'No guests yet',
                hint: 'Invite players to connect to this room.',
              ),
            if (_guests == null && !_loadFailed)
              const LinearProgressIndicator(),
            for (final guest in _guests ?? <GuestAccess>[]) ...[
              RoomHeading('Guest ${guest.id}'),
              SwitchListTile(
                title: const Text('Game controller'),
                subtitle: const Text(
                  'Navigate gameplay screens and use playback controls',
                ),
                value: guest.controller,
                onChanged: _saving
                    ? null
                    : (value) => _save((
                        id: guest.id,
                        controller: value,
                        playSong: guest.playSong,
                        random: guest.random,
                        present: guest.present,
                      )),
              ),
              SwitchListTile(
                title: const Text('Play installed songs'),
                subtitle: const Text(
                  'Choose an installed song from the song selector',
                ),
                value: guest.playSong,
                onChanged: _saving
                    ? null
                    : (value) => _save((
                        id: guest.id,
                        controller: guest.controller,
                        playSong: value,
                        random: guest.random,
                        present: guest.present,
                      )),
              ),
              SwitchListTile(
                title: const Text('Suggest a random song'),
                value: guest.random,
                onChanged: _saving
                    ? null
                    : (value) => _save((
                        id: guest.id,
                        controller: guest.controller,
                        playSong: guest.playSong,
                        random: value,
                        present: guest.present,
                      )),
              ),
              SwitchListTile(
                title: const Text('Preview installed songs'),
                subtitle: const Text(
                  'Show a song in the selector without starting playback',
                ),
                value: guest.present,
                onChanged: _saving
                    ? null
                    : (value) => _save((
                        id: guest.id,
                        controller: guest.controller,
                        playSong: guest.playSong,
                        random: guest.random,
                        present: value,
                      )),
              ),
            ],
          ],
        ),
      ),
    ),
  );
}
