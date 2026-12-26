// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import 'room_theme.dart';

const roomPadding = EdgeInsets.fromLTRB(16, 8, 16, 28);

void showRoomMessage(BuildContext context, String message) =>
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));

Future<bool> confirmRoomAction(
  BuildContext context, {
  required String title,
  required String message,
  required String action,
}) async =>
    await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: Text(message),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Keep'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(action),
          ),
        ],
      ),
    ) ??
    false;

/// Keeps lists readable on tablets while staying full width on phones.
class RoomColumn extends StatelessWidget {
  const RoomColumn({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => Align(
    alignment: Alignment.topCenter,
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 736),
      child: child,
    ),
  );
}

class RoomHeading extends StatelessWidget {
  const RoomHeading(this.title, {super.key, this.hint});

  final String title;
  final String? hint;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 20, bottom: 6),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Semantics(
          header: true,
          child: Text(title, style: Theme.of(context).textTheme.titleLarge),
        ),
        if (hint case final hint?)
          Text(hint, style: const TextStyle(color: roomMuted)),
      ],
    ),
  );
}

class StageMessage extends StatelessWidget {
  const StageMessage({
    super.key,
    required this.label,
    required this.title,
    required this.detail,
    this.action,
  });

  final String label;
  final String title;
  final String detail;
  final Widget? action;

  @override
  Widget build(BuildContext context) => RoomStage(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label.toUpperCase(),
          style: const TextStyle(
            color: Color(0xffffcebd),
            fontSize: 12,
            fontWeight: FontWeight.w800,
            letterSpacing: 1.2,
          ),
        ),
        const SizedBox(height: 6),
        Text(
          title,
          style: const TextStyle(
            fontSize: 25,
            height: 1.12,
            letterSpacing: -.8,
            fontWeight: FontWeight.w800,
          ),
        ),
        if (detail.isNotEmpty) ...[const SizedBox(height: 5), Text(detail)],
        if (action case final action?) ...[const SizedBox(height: 16), action],
      ],
    ),
  );
}

class SongRow extends StatelessWidget {
  const SongRow({
    super.key,
    required this.cover,
    required this.title,
    this.subtitle = '',
    this.position,
    this.progress,
    this.actions = const [],
    this.onTap,
  });

  final Widget cover;
  final String title;
  final String subtitle;
  final int? position;
  final double? progress;
  final List<Widget> actions;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => InkWell(
    onTap: onTap,
    child: Container(
      constraints: const BoxConstraints(minHeight: 72),
      padding: const EdgeInsets.symmetric(vertical: 10),
      decoration: BoxDecoration(
        border: Border(
          bottom: BorderSide(
            color: Theme.of(context).colorScheme.outlineVariant,
          ),
        ),
      ),
      child: Row(
        children: [
          if (position case final position?)
            Container(
              constraints: const BoxConstraints(minWidth: 24),
              margin: const EdgeInsets.only(right: 10),
              alignment: Alignment.center,
              child: Text(
                '$position',
                style: const TextStyle(
                  color: roomCoral,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          cover,
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: Theme.of(context).textTheme.titleMedium),
                if (subtitle.isNotEmpty)
                  Text(
                    subtitle,
                    style: const TextStyle(color: roomMuted, fontSize: 14),
                  ),
                if (progress case final progress?)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: LinearProgressIndicator(
                      value: progress,
                      borderRadius: BorderRadius.circular(4),
                    ),
                  ),
              ],
            ),
          ),
          if (actions.isNotEmpty) const SizedBox(width: 8),
          ...actions,
        ],
      ),
    ),
  );
}

class RoomEmpty extends StatelessWidget {
  const RoomEmpty({
    super.key,
    required this.icon,
    required this.title,
    required this.hint,
    this.action,
    this.onAction,
  });

  final IconData icon;
  final String title;
  final String hint;
  final String? action;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) => Container(
    width: double.infinity,
    margin: const EdgeInsets.only(top: 12),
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
        if (action case final action?) ...[
          const SizedBox(height: 16),
          FilledButton.tonal(onPressed: onAction, child: Text(action)),
        ],
      ],
    ),
  );
}

class RoomNotice extends StatelessWidget {
  const RoomNotice(
    this.message, {
    super.key,
    this.busy = false,
    this.action,
    this.onAction,
  });

  final String message;
  final bool busy;
  final String? action;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) => Semantics(
    liveRegion: true,
    child: Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Row(
        children: [
          if (busy)
            const SizedBox.square(
              dimension: 20,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          else
            const Icon(Icons.info_outline, color: roomCoral),
          const SizedBox(width: 10),
          Expanded(child: Text(message)),
          if (action case final action?)
            TextButton(onPressed: onAction, child: Text(action)),
        ],
      ),
    ),
  );
}

class RoomTitle extends StatelessWidget {
  const RoomTitle(this.title, {super.key});

  final String title;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      const Icon(Icons.auto_awesome_rounded, color: roomCoral, size: 26),
      const SizedBox(width: 8),
      Flexible(child: Text(title)),
    ],
  );
}
