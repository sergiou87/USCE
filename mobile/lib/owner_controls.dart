import 'dart:async';
import 'dart:ui' show FlutterView;

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'owner_actions.dart';
import 'owner_api.dart';
import 'owner_session.dart';
import 'room_theme.dart';

class OwnerControllerButton extends StatefulWidget {
  const OwnerControllerButton({
    super.key,
    required this.session,
    required this.navigator,
  });

  final OwnerSession session;
  final GlobalKey<NavigatorState> navigator;

  @override
  State<OwnerControllerButton> createState() => _OwnerControllerButtonState();
}

class _OwnerControllerButtonState extends State<OwnerControllerButton>
    with WidgetsBindingObserver {
  bool _opening = false;
  FlutterView? _viewWithKeyboard;
  Completer<void>? _keyboardHidden;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeMetrics() {
    final hidden = _keyboardHidden;
    if (hidden != null &&
        !hidden.isCompleted &&
        _viewWithKeyboard?.viewInsets.bottom == 0) {
      hidden.complete();
    }
  }

  Future<void> _open() async {
    final navigator = widget.navigator.currentState;
    if (_opening || navigator == null) return;
    _opening = true;
    try {
      final view = View.of(context);
      FocusManager.instance.primaryFocus?.unfocus();
      if (view.viewInsets.bottom > 0) {
        _viewWithKeyboard = view;
        final hidden = _keyboardHidden = Completer<void>();
        await hidden.future.timeout(
          const Duration(seconds: 1),
          onTimeout: () {},
        );
        _keyboardHidden = null;
        _viewWithKeyboard = null;
      }
      if (!mounted || !navigator.mounted || widget.session.api == null) return;
      final session = widget.session;
      await showDialog<void>(
        context: navigator.context,
        builder: (context) => Dialog(
          child: SizedBox(
            width: 520,
            height: 570,
            child: ListenableBuilder(
              listenable: session,
              builder: (context, _) => Column(
                children: [
                  Padding(
                    padding: const EdgeInsetsDirectional.fromSTEB(16, 8, 4, 0),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            'Game controller',
                            style: Theme.of(context).textTheme.titleLarge,
                          ),
                        ),
                        IconButton(
                          tooltip: 'Music volume',
                          onPressed: session.working || session.api == null
                              ? null
                              : () => changeVolume(context, session),
                          icon: const Icon(Icons.volume_up_outlined),
                        ),
                        IconButton(
                          tooltip: 'Close game controller',
                          onPressed: () => Navigator.pop(context),
                          icon: const Icon(Icons.close),
                        ),
                      ],
                    ),
                  ),
                  Expanded(child: _OwnerControls(session: session)),
                ],
              ),
            ),
          ),
        ),
      );
    } finally {
      _opening = false;
    }
  }

  @override
  Widget build(BuildContext context) => TextButton.icon(
    onPressed: _open,
    icon: const Icon(Icons.gamepad_outlined),
    label: const Text('Game controller'),
  );
}

class _OwnerControls extends StatefulWidget {
  const _OwnerControls({required this.session});

  final OwnerSession session;

  @override
  State<_OwnerControls> createState() => _OwnerControlsState();
}

class _OwnerControlsState extends State<_OwnerControls> {
  bool _sending = false;
  bool _failed = false;
  String _status = 'Ready';

  Future<void> _send(String label, String command) async {
    final api = widget.session.api;
    if (api == null) return;
    if (_sending) {
      await HapticFeedback.heavyImpact();
      return;
    }
    setState(() {
      _sending = true;
      _failed = false;
      _status = '$label · Sending';
    });
    HapticFeedback.selectionClick();
    try {
      await api.control(command);
      if (!mounted) return;
      HapticFeedback.lightImpact();
      setState(() => _status = '$label · Accepted');
    } on Exception catch (error) {
      if (!mounted) return;
      HapticFeedback.heavyImpact();
      setState(() {
        _failed = true;
        _status = error is OwnerApiException && error.code == 'game_unavailable'
            ? '$label · Unavailable on this screen'
            : '$label · Not confirmed';
      });
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Widget _key(
    IconData icon,
    String label,
    String command, {
    bool primary = false,
  }) {
    final playback = !command.startsWith('menu.');
    final accent = playback ? roomMint : roomCoral;
    return Expanded(
      child: Padding(
        padding: const EdgeInsets.all(3),
        child: SizedBox.expand(
          child: FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: primary
                  ? roomCoral
                  : playback
                  ? roomSurface
                  : const Color(0xff392c4e),
              foregroundColor: primary ? roomBackground : Colors.white,
              side: primary ? null : const BorderSide(color: Colors.white12),
              padding: EdgeInsets.zero,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(20),
              ),
            ),
            onPressed: widget.session.api == null
                ? null
                : () => _send(label, command),
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    icon,
                    size: 44,
                    color: primary ? roomBackground : accent,
                  ),
                  Text(label),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _feedback() {
    final offline = _sending ? null : widget.session.connectionError;
    final (icon, color) = offline != null
        ? (Icons.info_outline, roomCoral)
        : _failed
        ? (Icons.error_outline, Theme.of(context).colorScheme.error)
        : _sending
        ? (Icons.more_horiz, roomMuted)
        : (Icons.check_circle_rounded, roomMint);
    // Status changes must never shift the buttons under a player's thumb.
    return SizedBox(
      height: 42,
      child: Center(
        child: Semantics(
          liveRegion: true,
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 19, color: color),
                const SizedBox(width: 8),
                Text(
                  offline ?? _status,
                  style: TextStyle(fontWeight: FontWeight.w700, color: color),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  List<Widget> _navigationKeys() => [
    Expanded(
      child: Row(
        children: [
          const Spacer(),
          _key(Icons.keyboard_arrow_up, 'Up', 'menu.up'),
          const Spacer(),
        ],
      ),
    ),
    Expanded(
      child: Row(
        children: [
          _key(Icons.keyboard_arrow_left, 'Left', 'menu.left'),
          _key(Icons.check, 'OK', 'menu.select', primary: true),
          _key(Icons.keyboard_arrow_right, 'Right', 'menu.right'),
        ],
      ),
    ),
    Expanded(
      child: Row(
        children: [
          _key(Icons.arrow_back, 'Back', 'menu.back'),
          _key(Icons.keyboard_arrow_down, 'Down', 'menu.down'),
          _key(Icons.shuffle, 'Random song', 'song.random'),
        ],
      ),
    ),
  ];

  List<Widget> _playbackKeys() => [
    _key(Icons.pause, 'Pause', 'game.pause'),
    _key(Icons.play_arrow, 'Resume', 'game.resume'),
    _key(Icons.skip_next, 'Skip', 'continuous.skip'),
  ];

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, bounds) {
      // A phone on its side has room for playback beside the arrows, not below.
      final sideways =
          bounds.maxHeight < 420 && bounds.maxWidth > bounds.maxHeight;
      return Center(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: sideways ? double.infinity : 520,
            maxHeight: 650,
          ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
            child: Column(
              children: [
                _feedback(),
                if (sideways)
                  Expanded(
                    child: Row(
                      children: [
                        Expanded(
                          flex: 3,
                          child: Column(children: _navigationKeys()),
                        ),
                        const SizedBox(width: 12),
                        Expanded(child: Column(children: _playbackKeys())),
                      ],
                    ),
                  )
                else ...[
                  ..._navigationKeys(),
                  const SizedBox(height: 12),
                  Expanded(child: Row(children: _playbackKeys())),
                ],
              ],
            ),
          ),
        ),
      );
    },
  );
}
