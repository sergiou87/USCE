import 'dart:async';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import 'owner_actions.dart';
import 'owner_api.dart';
import 'owner_session.dart';
import 'room_theme.dart';
import 'room_widgets.dart';

class OwnerPairingPage extends StatefulWidget {
  const OwnerPairingPage({
    super.key,
    required this.session,
    required this.legacyFinder,
  });

  final OwnerSession session;
  final WidgetBuilder legacyFinder;

  @override
  State<OwnerPairingPage> createState() => _OwnerPairingPageState();
}

class _OwnerPairingPageState extends State<OwnerPairingPage> {
  final _invitation = TextEditingController();

  Future<void> _pair() async {
    FocusScope.of(context).unfocus();
    await widget.session.pair(_invitation.text);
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

  @override
  void dispose() {
    _invitation.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final working = widget.session.working;
    return Scaffold(
      appBar: AppBar(title: const RoomTitle('UltraStar Owner')),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 520),
            child: ListView(
              padding: roomPadding,
              children: [
                const StageMessage(
                  label: 'Owner remote',
                  title: 'Pair your phone',
                  detail:
                      'Run the queue, approve requests and control UltraStar.',
                ),
                const RoomHeading(
                  'Connect to UltraStar',
                  hint:
                      'Join the same network as the game. In UltraStar, press F7 and choose Pair owner. Scan the code, then confirm on the game screen.',
                ),
                const SizedBox(height: 12),
                FilledButton.icon(
                  onPressed: working ? null : _scan,
                  icon: const Icon(Icons.qr_code_scanner_rounded),
                  label: const Text('Scan owner code'),
                ),
                if (widget.session.pairingMessage case final message?)
                  RoomNotice(message, busy: working),
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 20),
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
                  enabled: !working,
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
                  onPressed: working ? null : _pair,
                  child: const Text('Pair with link'),
                ),
                const SizedBox(height: 20),
                TextButton(
                  onPressed: working
                      ? null
                      : () => openOwnerPage(
                          context,
                          Builder(builder: widget.legacyFinder),
                        ),
                  child: const Text('Open Songs Finder'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _PairingScanner extends StatefulWidget {
  const _PairingScanner();

  @override
  State<_PairingScanner> createState() => _PairingScannerState();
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
