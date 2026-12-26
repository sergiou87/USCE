import 'dart:async';
import 'dart:convert';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:nsd/nsd.dart' show Service;

import 'owner_api.dart';
import 'owner_controls.dart';
import 'owner_downloads.dart';
import 'owner_library.dart';
import 'room_theme.dart';
import 'server_discovery.dart';

class OwnerPage extends StatefulWidget {
  const OwnerPage({super.key, required this.legacyFinder});

  final WidgetBuilder legacyFinder;

  @override
  State<OwnerPage> createState() => _OwnerPageState();
}

class _OwnerPageState extends State<OwnerPage> {
  static const _storage = FlutterSecureStorage(
    aOptions: AndroidOptions(encryptedSharedPreferences: true),
  );
  static const _storageKey = 'usce_owner_connection';

  final _invitation = TextEditingController();
  OwnerApi? _api;
  Timer? _refreshTimer;
  bool _loading = true;
  bool _working = false;
  bool _refreshing = false;
  String? _message;
  String? _connectionError;
  int _section = 0;
  List<OwnerRequest> _requests = [];

  @override
  void initState() {
    super.initState();
    unawaited(_restore());
    _refreshTimer = Timer.periodic(
      const Duration(seconds: 3),
      (_) => unawaited(_refresh()),
    );
  }

  Future<void> _restore() async {
    try {
      final saved = await _storage.read(key: _storageKey);
      if (saved == null || !mounted) return;
      final data = jsonDecode(saved) as Map<String, dynamic>;
      _api = OwnerApi(
        Uri.parse(data['address'] as String),
        data['pin'] as String,
        token: data['token'] as String,
      );
      await _refresh();
    } on Exception {
      if (mounted) {
        _message = 'The saved connection is unavailable. Pair again.';
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  String _describe(Object error) => switch (error) {
    OwnerApiException(code: 'invalid_invitation') =>
      'Paste the owner pairing link from UltraStar.',
    OwnerApiException(code: 'pair_code_invalid' || 'claim_invalid') =>
      'The pairing link expired or was declined. Create a new one in UltraStar.',
    OwnerApiException(code: 'owner_pairing_required') =>
      'This phone is no longer paired. Open the menu to pair again.',
    OwnerApiException(code: 'game_unavailable') =>
      'UltraStar cannot do that on the current screen.',
    OwnerApiException(code: 'queue_changed' || 'no_available_approved_song') =>
      'The queue changed. Refresh it and try again.',
    _ => 'Could not complete the request. Check the connection to UltraStar.',
  };

  Future<void> _pair() async {
    if (_working) return;
    setState(() {
      _working = true;
      _message = null;
    });
    OwnerApi? candidate;
    try {
      final invite = OwnerInvitation.parse(_invitation.text);
      final api = OwnerApi(invite.address, invite.fingerprint);
      candidate = api;
      final claim = await api.claim(invite.code);
      if (!mounted) return;
      setState(() => _message = 'Confirm owner pairing in UltraStar.');
      final wait = Stopwatch()..start();
      while (mounted && wait.elapsed < const Duration(minutes: 2)) {
        if (await api.completePairing(claim)) break;
        await Future<void>.delayed(const Duration(seconds: 1));
      }
      if (!mounted) return;
      if (api.token == null) throw const OwnerApiException('claim_invalid');
      await _storage.write(
        key: _storageKey,
        value: jsonEncode({
          'address': api.address.toString(),
          'pin': api.fingerprint,
          'token': api.token,
        }),
      );
      if (!mounted) return;
      _api?.close();
      _api = api;
      candidate = null;
      _invitation.clear();
      setState(() => _message = null);
      await _refresh();
    } on Exception catch (error) {
      if (mounted) setState(() => _message = _describe(error));
    } finally {
      candidate?.close();
      if (mounted) setState(() => _working = false);
    }
  }

  Future<void> _scan() async {
    final invitation = await Navigator.push<String>(
      context,
      MaterialPageRoute<String>(builder: (_) => const _PairingScanner()),
    );
    if (invitation == null || !mounted) return;
    _invitation.text = invitation;
    await _pair();
  }

  Future<void> _refresh() async {
    final api = _api;
    if (api == null || _refreshing) return;
    _refreshing = true;
    try {
      final requests = await api.requests();
      if (mounted && identical(_api, api)) {
        setState(() {
          _requests = requests;
          _connectionError = null;
        });
      }
    } on Exception catch (error) {
      if (mounted && identical(_api, api)) {
        setState(() => _connectionError = _describe(error));
      }
    } finally {
      _refreshing = false;
    }
  }

  Future<void> _mutate(Future<void> Function(OwnerApi) run) async {
    final api = _api;
    if (api == null || _working) return;
    setState(() {
      _working = true;
      _message = null;
    });
    try {
      await run(api);
      await _refresh();
    } on Exception catch (error) {
      if (mounted) setState(() => _message = _describe(error));
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  Future<void> _forget() async {
    await _storage.delete(key: _storageKey);
    if (!mounted) return;
    _api?.close();
    setState(() {
      _api = null;
      _requests = [];
      _connectionError = null;
      _section = 0;
      _message = null;
    });
  }

  Future<void> _invitePlayers() => _mutate((api) async {
    await api.invitePlayers();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Player QR is on the UltraStar screen.')),
    );
  });

  Future<void> _changeVolume() async {
    final api = _api;
    if (api == null || _working) return;
    try {
      final current = await api.musicVolume();
      if (!mounted || _api != api) return;
      final selection = await showDialog<int>(
        context: context,
        builder: (_) => _VolumeDialog(current: current),
      );
      if (mounted && selection != null) {
        await _mutate((api) => api.setMusicVolume(selection));
      }
    } on Exception catch (error) {
      if (mounted) setState(() => _message = _describe(error));
    }
  }

  Future<void> _reconnect() async {
    final current = _api;
    if (current == null || _working) return;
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
      ),
    );
    if (service == null || !mounted || _api != current) return;
    setState(() => _working = true);
    try {
      final addresses = await discoveredOwnerAddresses(service);
      for (final address in addresses) {
        if (!mounted || _api != current) return;
        final candidate = OwnerApi(
          address,
          current.fingerprint,
          token: current.token,
        );
        var transferred = false;
        try {
          final requests = await candidate.requests();
          if (!mounted || _api != current) return;
          await _storage.write(
            key: _storageKey,
            value: jsonEncode({
              'address': address.toString(),
              'pin': current.fingerprint,
              'token': current.token,
            }),
          );
          if (!mounted || _api != current) return;
          current.close();
          transferred = true;
          setState(() {
            _api = candidate;
            _requests = requests;
            _connectionError = null;
            _message = null;
          });
          return;
        } on Exception {
          // Discovery only locates candidates. Keep the pinned certificate and
          // reconnect only to a candidate that proves the existing identity.
        } finally {
          if (!transferred) candidate.close();
        }
      }
      throw const OwnerApiException('request_failed');
    } on Exception catch (error) {
      if (mounted) setState(() => _message = _describe(error));
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  @override
  void dispose() {
    _refreshTimer?.cancel();
    _api?.close();
    _invitation.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final approved = _requests.where((item) => item.approved).toList();
    final pending = _requests.where((item) => !item.approved).toList()
      ..sort((a, b) {
        final votes = b.votes.compareTo(a.votes);
        return votes == 0 ? a.id.compareTo(b.id) : votes;
      });
    return Scaffold(
      appBar: AppBar(
        title: const Row(
          children: [
            Icon(Icons.auto_awesome_rounded, color: roomCoral, size: 26),
            SizedBox(width: 8),
            Flexible(child: Text('UltraStar')),
          ],
        ),
        actions: [
          if (_api != null)
            IconButton(
              tooltip: 'Refresh',
              onPressed: _refresh,
              icon: const Icon(Icons.refresh),
            ),
          PopupMenuButton<String>(
            enabled: !_working,
            onSelected: (action) async {
              if (action == 'forget') {
                await _forget();
              } else if (action == 'reconnect') {
                await _reconnect();
              } else if (context.mounted) {
                await Navigator.push<void>(
                  context,
                  MaterialPageRoute<void>(builder: widget.legacyFinder),
                );
              }
            },
            itemBuilder: (context) => [
              if (_api != null)
                const PopupMenuItem(
                  value: 'forget',
                  child: Text('Forget this connection'),
                ),
              if (_api != null)
                const PopupMenuItem(
                  value: 'reconnect',
                  child: Text('Find this UltraStar again'),
                ),
              const PopupMenuItem(
                value: 'legacy',
                child: Text('Open Songs Finder'),
              ),
            ],
          ),
        ],
      ),
      bottomNavigationBar: _loading || _api == null
          ? null
          : NavigationBar(
              selectedIndex: _section,
              onDestinationSelected: (value) =>
                  setState(() => _section = value),
              destinations: [
                NavigationDestination(
                  icon: Badge.count(
                    count: pending.length,
                    isLabelVisible: pending.isNotEmpty,
                    backgroundColor: roomCoral,
                    textColor: roomBackground,
                    child: const Icon(Icons.inbox_outlined),
                  ),
                  label: 'Requests',
                ),
                NavigationDestination(
                  icon: Badge.count(
                    count: approved.length,
                    isLabelVisible: approved.isNotEmpty,
                    backgroundColor: roomMint,
                    textColor: roomBackground,
                    child: const Icon(Icons.queue_music_rounded),
                  ),
                  label: 'Queue',
                ),
                const NavigationDestination(
                  icon: Icon(Icons.library_music_outlined),
                  label: 'Library',
                ),
              ],
            ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : SafeArea(
              child: LayoutBuilder(
                builder: (context, bounds) {
                  final paired = _api != null;
                  final split = paired && bounds.maxWidth >= 680;
                  final controls = <Widget>[
                    if (paired) ...[
                      _remote(),
                      const SizedBox(height: 12),
                      _shortcuts(context),
                      if (_connectionError != null || _message != null)
                        _notice(_connectionError ?? _message!),
                    ],
                  ];
                  const padding = EdgeInsets.fromLTRB(16, 8, 16, 28);
                  final content = ListView(
                    key: ValueKey(paired ? _section : -1),
                    padding: padding,
                    children: [
                      if (!paired)
                        ..._pairing(context)
                      else ...[
                        if (!split) ...[
                          ...controls,
                          const SizedBox(height: 26),
                        ],
                        ...switch (_section) {
                          0 => _inbox(context, pending),
                          1 => _queue(context, approved),
                          _ => _library(context),
                        },
                      ],
                    ],
                  );
                  return Center(
                    child: ConstrainedBox(
                      constraints: BoxConstraints(maxWidth: split ? 1040 : 640),
                      child: split
                          ? Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Expanded(
                                  child: ListView(
                                    primary: false,
                                    padding: padding,
                                    children: controls,
                                  ),
                                ),
                                Expanded(child: content),
                              ],
                            )
                          : content,
                    ),
                  );
                },
              ),
            ),
    );
  }

  Widget _notice(String text) => Semantics(
    liveRegion: true,
    child: Padding(
      padding: const EdgeInsets.only(top: 14),
      child: Row(
        children: [
          if (_working && _api == null)
            const SizedBox.square(
              dimension: 20,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          else
            const Icon(Icons.info_outline, color: roomCoral),
          const SizedBox(width: 10),
          Expanded(child: Text(text)),
        ],
      ),
    ),
  );

  List<Widget> _pairing(BuildContext context) => [
    const RoomStage(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'OWNER REMOTE',
            style: TextStyle(
              color: Color(0xffffcebd),
              fontSize: 12,
              fontWeight: FontWeight.w800,
              letterSpacing: 1.4,
            ),
          ),
          SizedBox(height: 8),
          Text(
            'Pair your phone',
            style: TextStyle(
              fontSize: 25,
              height: 1.12,
              letterSpacing: -.8,
              fontWeight: FontWeight.w800,
            ),
          ),
          SizedBox(height: 6),
          Text('Control the game and manage song requests.'),
        ],
      ),
    ),
    const SizedBox(height: 26),
    Text('Connect to UltraStar', style: Theme.of(context).textTheme.titleLarge),
    const SizedBox(height: 8),
    const Text(
      'Connect to the same network as the game. In UltraStar, press F7 and choose Pair owner. Scan the code, then confirm on the game screen.',
      style: TextStyle(color: roomMuted),
    ),
    const SizedBox(height: 18),
    FilledButton.icon(
      onPressed: _working ? null : _scan,
      icon: const Icon(Icons.qr_code_scanner_rounded),
      label: const Text('Scan owner code'),
    ),
    if (_message != null) _notice(_message!),
    const Padding(
      padding: EdgeInsets.symmetric(vertical: 22),
      child: Row(
        children: [
          Expanded(child: Divider()),
          Padding(
            padding: EdgeInsets.symmetric(horizontal: 14),
            child: Text(
              'or paste the link',
              style: TextStyle(color: roomMuted),
            ),
          ),
          Expanded(child: Divider()),
        ],
      ),
    ),
    TextField(
      controller: _invitation,
      enabled: !_working,
      autocorrect: false,
      enableSuggestions: false,
      keyboardType: TextInputType.url,
      textInputAction: TextInputAction.go,
      decoration: const InputDecoration(
        prefixIcon: Icon(Icons.link),
        labelText: 'Owner pairing link',
      ),
      onSubmitted: (_) => _pair(),
    ),
    const SizedBox(height: 12),
    FilledButton.tonal(
      onPressed: _working ? null : _pair,
      child: const Text('Pair with link'),
    ),
  ];

  void _open(Widget page) => Navigator.push<void>(
    context,
    MaterialPageRoute<void>(builder: (_) => page),
  );

  Widget _remote() {
    final connected = _connectionError == null;
    return RoomStage(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(
                Icons.circle,
                size: 10,
                color: connected ? roomMint : roomCoral,
              ),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  connected ? 'Connected' : 'Reconnecting…',
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          FilledButton.icon(
            style: FilledButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
            ),
            onPressed: _working
                ? null
                : () => _open(OwnerControlsPage(api: _api!)),
            icon: const Icon(Icons.gamepad_rounded),
            label: const Text('Open game remote'),
          ),
        ],
      ),
    );
  }

  Widget _shortcuts(BuildContext context) {
    final actions = [
      for (final (icon, text, action) in [
        (Icons.qr_code_rounded, 'Invite players', _invitePlayers),
        (Icons.volume_up_outlined, 'Music volume', _changeVolume),
      ])
        FilledButton.tonalIcon(
          style: FilledButton.styleFrom(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
          ),
          onPressed: _working ? null : action,
          icon: Icon(icon),
          label: Text(text),
        ),
    ];
    return LayoutBuilder(
      builder: (_, bounds) {
        if (bounds.maxWidth < MediaQuery.textScalerOf(context).scale(308)) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [actions.first, const SizedBox(height: 10), actions.last],
          );
        }
        return Row(
          children: [
            Expanded(child: actions.first),
            const SizedBox(width: 10),
            Expanded(child: actions.last),
          ],
        );
      },
    );
  }

  Widget _empty(IconData icon, String title, String hint) => Container(
    padding: const EdgeInsets.all(24),
    decoration: BoxDecoration(
      color: roomSurface,
      borderRadius: BorderRadius.circular(20),
    ),
    child: Column(
      children: [
        Icon(icon, color: roomCoral, size: 36),
        const SizedBox(height: 12),
        Text(
          title,
          textAlign: TextAlign.center,
          style: Theme.of(context).textTheme.titleMedium,
        ),
        const SizedBox(height: 4),
        Text(
          hint,
          textAlign: TextAlign.center,
          style: const TextStyle(color: roomMuted),
        ),
      ],
    ),
  );

  List<Widget> _inbox(BuildContext context, List<OwnerRequest> pending) => [
    Text('Song requests', style: Theme.of(context).textTheme.titleLarge),
    const SizedBox(height: 12),
    if (pending.isEmpty)
      _empty(
        Icons.music_note_rounded,
        'No requests yet',
        'Invite players to browse songs and vote for their favorites.',
      ),
    for (final item in pending) ...[
      Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  item.available ? item.title : 'Song unavailable',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                Text(
                  '${item.votes} ${item.votes == 1 ? 'vote' : 'votes'}',
                  style: const TextStyle(color: roomMuted),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          IconButton.filled(
            tooltip: 'Approve',
            onPressed: _working || !item.available
                ? null
                : () => _mutate((api) => api.approve(item.id)),
            icon: const Icon(Icons.check_rounded),
          ),
          IconButton(
            tooltip: 'Dismiss',
            onPressed: _working
                ? null
                : () => _mutate((api) => api.dismiss(item.id)),
            icon: const Icon(Icons.close_rounded),
          ),
        ],
      ),
      const Divider(height: 24),
    ],
  ];

  List<Widget> _queue(BuildContext context, List<OwnerRequest> approved) => [
    Text('Up next', style: Theme.of(context).textTheme.titleLarge),
    const SizedBox(height: 12),
    if (approved.isEmpty)
      _empty(
        Icons.queue_music_rounded,
        'The queue is empty',
        'Approve a song in Requests to add it here.',
      )
    else ...[
      FilledButton.icon(
        onPressed: _working || !approved.first.available
            ? null
            : () => _mutate((api) => api.start(approved.first.id)),
        icon: const Icon(Icons.play_arrow_rounded),
        label: const Text('Start next song'),
      ),
      const SizedBox(height: 14),
    ],
    for (final (index, item) in approved.indexed) ...[
      Row(
        children: [
          SizedBox(
            width: 30,
            child: Text(
              '${index + 1}',
              style: const TextStyle(
                color: roomCoral,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          Expanded(
            child: Text(
              item.available ? item.title : 'Song unavailable',
              style: Theme.of(context).textTheme.titleMedium,
            ),
          ),
          IconButton(
            tooltip: 'Move earlier',
            onPressed: _working || index == 0
                ? null
                : () => _mutate((api) => api.move(item.id, -1)),
            icon: const Icon(Icons.arrow_upward_rounded),
          ),
          IconButton(
            tooltip: 'Move later',
            onPressed: _working || index + 1 == approved.length
                ? null
                : () => _mutate((api) => api.move(item.id, 1)),
            icon: const Icon(Icons.arrow_downward_rounded),
          ),
          IconButton(
            tooltip: 'Remove from queue',
            onPressed: _working
                ? null
                : () => _mutate((api) => api.dismiss(item.id)),
            icon: const Icon(Icons.close_rounded),
          ),
        ],
      ),
      const Divider(height: 24),
    ],
  ];

  List<Widget> _library(BuildContext context) => [
    Text('Song library', style: Theme.of(context).textTheme.titleLarge),
    const SizedBox(height: 12),
    for (final (icon, title, action) in [
      (
        Icons.library_music_outlined,
        'Installed songs',
        () => _open(OwnerLibraryPage(api: _api!)),
      ),
      (
        Icons.download_rounded,
        'Song management',
        () => _open(OwnerDownloadsPage(api: _api!)),
      ),
    ]) ...[
      ListTile(
        tileColor: roomSurface,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        leading: Icon(icon, color: roomCoral),
        title: Text(title),
        trailing: const Icon(Icons.chevron_right_rounded),
        onTap: _working ? null : action,
      ),
      const SizedBox(height: 10),
    ],
  ];
}

class _PairingScanner extends StatefulWidget {
  const _PairingScanner();

  @override
  State<_PairingScanner> createState() => _PairingScannerState();
}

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

class _PairingScannerState extends State<_PairingScanner> {
  bool _found = false;

  void _detect(BarcodeCapture capture) {
    if (_found) return;
    for (final barcode in capture.barcodes) {
      final value = barcode.rawValue;
      if (value == null) continue;
      try {
        OwnerInvitation.parse(value);
      } on FormatException {
        continue;
      } on OwnerApiException {
        continue;
      }
      _found = true;
      Navigator.pop(context, value);
      return;
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Scan owner code')),
    body: MobileScanner(onDetect: _detect),
  );
}
