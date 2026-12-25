import 'dart:async';
import 'dart:convert';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:nsd/nsd.dart' show Service;

import 'owner_api.dart';
import 'owner_downloads.dart';
import 'owner_library.dart';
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
        setState(() => _requests = requests);
      }
    } on Exception catch (error) {
      if (mounted && identical(_api, api)) {
        setState(() => _message = _describe(error));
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
      _message = null;
    });
  }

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

  Widget _control(IconData icon, String label, String command) =>
      IconButton.filledTonal(
        tooltip: label,
        onPressed: _working
            ? null
            : () => _mutate((api) => api.control(command)),
        icon: Icon(icon),
      );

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
        title: const Text('UltraStar Owner Remote'),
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
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                if (_message != null)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: Text(_message!),
                  ),
                if (_api == null) ...[
                  const Text(
                    'Open the owner pairing link in UltraStar, then paste it here.',
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _invitation,
                    autocorrect: false,
                    enableSuggestions: false,
                    decoration: const InputDecoration(
                      labelText: 'Owner pairing link',
                    ),
                    onSubmitted: (_) => _pair(),
                  ),
                  const SizedBox(height: 12),
                  FilledButton(
                    onPressed: _working ? null : _pair,
                    child: const Text('Pair'),
                  ),
                  TextButton.icon(
                    onPressed: _working ? null : _scan,
                    icon: const Icon(Icons.qr_code_scanner),
                    label: const Text('Scan owner code'),
                  ),
                ] else ...[
                  Text(
                    'Up next',
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                  if (approved.isEmpty)
                    const ListTile(title: Text('No approved songs.')),
                  for (final (index, item) in approved.indexed)
                    ListTile(
                      title: Text(
                        item.available ? item.title : 'Song unavailable',
                      ),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                            tooltip: 'Move earlier',
                            onPressed: _working || index == 0
                                ? null
                                : () => _mutate((api) => api.move(item.id, -1)),
                            icon: const Icon(Icons.arrow_upward),
                          ),
                          IconButton(
                            tooltip: 'Move later',
                            onPressed: _working || index + 1 == approved.length
                                ? null
                                : () => _mutate((api) => api.move(item.id, 1)),
                            icon: const Icon(Icons.arrow_downward),
                          ),
                          IconButton(
                            tooltip: 'Remove from queue',
                            onPressed: _working
                                ? null
                                : () => _mutate((api) => api.dismiss(item.id)),
                            icon: const Icon(Icons.close),
                          ),
                        ],
                      ),
                    ),
                  FilledButton(
                    onPressed:
                        _working ||
                            approved.isEmpty ||
                            !approved.first.available
                        ? null
                        : () => _mutate((api) => api.start(approved.first.id)),
                    child: const Text('Start next song'),
                  ),
                  OutlinedButton(
                    onPressed: _working
                        ? null
                        : () => Navigator.push<void>(
                            context,
                            MaterialPageRoute<void>(
                              builder: (_) => OwnerDownloadsPage(api: _api!),
                            ),
                          ),
                    child: const Text('Song management'),
                  ),
                  OutlinedButton(
                    onPressed: _working
                        ? null
                        : () => Navigator.push<void>(
                            context,
                            MaterialPageRoute<void>(
                              builder: (_) => OwnerLibraryPage(api: _api!),
                            ),
                          ),
                    child: const Text('Installed songs'),
                  ),
                  OutlinedButton(
                    onPressed: _working ? null : _changeVolume,
                    child: const Text('Music volume'),
                  ),
                  const SizedBox(height: 20),
                  Text(
                    'Requests',
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                  if (pending.isEmpty)
                    const ListTile(title: Text('No pending requests.')),
                  for (final item in pending)
                    ListTile(
                      title: Text(
                        item.available ? item.title : 'Song unavailable',
                      ),
                      subtitle: Text(
                        '${item.votes} ${item.votes == 1 ? 'vote' : 'votes'}',
                      ),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                            tooltip: 'Approve',
                            onPressed: _working || !item.available
                                ? null
                                : () => _mutate((api) => api.approve(item.id)),
                            icon: const Icon(Icons.check),
                          ),
                          IconButton(
                            tooltip: 'Dismiss',
                            onPressed: _working
                                ? null
                                : () => _mutate((api) => api.dismiss(item.id)),
                            icon: const Icon(Icons.close),
                          ),
                        ],
                      ),
                    ),
                  const SizedBox(height: 20),
                  Text(
                    'Game controls',
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      _control(Icons.keyboard_arrow_up, 'Up', 'menu.up'),
                    ],
                  ),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      _control(Icons.keyboard_arrow_left, 'Left', 'menu.left'),
                      _control(Icons.check, 'OK', 'menu.select'),
                      _control(
                        Icons.keyboard_arrow_right,
                        'Right',
                        'menu.right',
                      ),
                    ],
                  ),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      _control(Icons.keyboard_arrow_down, 'Down', 'menu.down'),
                    ],
                  ),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      _control(Icons.arrow_back, 'Back', 'menu.back'),
                      _control(Icons.pause, 'Pause', 'game.pause'),
                      _control(Icons.play_arrow, 'Resume', 'game.resume'),
                      _control(Icons.skip_next, 'Skip', 'continuous.skip'),
                    ],
                  ),
                ],
              ],
            ),
    );
  }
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
    appBar: AppBar(title: const Text('Scan the UltraStar owner code')),
    body: MobileScanner(onDetect: _detect),
  );
}
