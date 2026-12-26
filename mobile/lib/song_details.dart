// Keep compatibility with Flutter releases that ship Material in the SDK.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';

class SongDetailsPage extends StatefulWidget {
  const SongDetailsPage({
    super.key,
    required this.title,
    required this.artist,
    required this.source,
    required this.cover,
    this.details = '',
    this.canInstall = false,
    this.onDelete,
    this.onPresent,
    this.onPlay,
  });

  final String title;
  final String artist;
  final String source;
  final Widget cover;
  final String details;
  final bool canInstall;
  final Future<bool> Function()? onDelete;
  final Future<void> Function(BuildContext context)? onPresent;
  final Future<void> Function(BuildContext context)? onPlay;

  @override
  State<SongDetailsPage> createState() => _SongDetailsPageState();
}

class _SongDetailsPageState extends State<SongDetailsPage> {
  bool _deleting = false;
  bool _selecting = false;

  Future<void> _select(
    Future<void> Function(BuildContext context) action,
  ) async {
    setState(() => _selecting = true);
    try {
      await action(context);
    } finally {
      if (mounted) setState(() => _selecting = false);
    }
  }

  Future<void> _delete(Future<bool> Function() onDelete) async {
    setState(() => _deleting = true);
    try {
      final deleted = await onDelete();
      if (mounted && deleted && ModalRoute.of(context)?.isCurrent == true) {
        Navigator.pop(context);
      }
    } finally {
      if (mounted) setState(() => _deleting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final onDelete = widget.onDelete;
    final onPresent = widget.onPresent;
    final onPlay = widget.onPlay;
    return Scaffold(
      appBar: AppBar(title: const Text('Song details')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(24),
          children: [
            Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 480),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Center(child: widget.cover),
                    const SizedBox(height: 24),
                    Text(
                      widget.source,
                      textAlign: TextAlign.center,
                      style: theme.textTheme.labelLarge?.copyWith(
                        color: theme.colorScheme.primary,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      widget.title,
                      textAlign: TextAlign.center,
                      style: theme.textTheme.headlineSmall?.copyWith(
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    if (widget.artist.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Text(
                        widget.artist,
                        textAlign: TextAlign.center,
                        style: theme.textTheme.titleMedium?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                    if (widget.details.isNotEmpty) ...[
                      const SizedBox(height: 12),
                      Text(
                        widget.details,
                        textAlign: TextAlign.center,
                        style: theme.textTheme.bodyMedium,
                      ),
                    ],
                    if (onPlay != null) ...[
                      const SizedBox(height: 24),
                      FilledButton.icon(
                        onPressed: _selecting || _deleting
                            ? null
                            : () => _select(onPlay),
                        icon: const Icon(Icons.play_arrow_rounded),
                        label: const Text('Play song'),
                      ),
                    ],
                    if (onPresent != null) ...[
                      SizedBox(height: onPlay == null ? 24 : 8),
                      FilledButton.tonalIcon(
                        onPressed: _selecting || _deleting
                            ? null
                            : () => _select(onPresent),
                        icon: const Icon(Icons.queue_music_rounded),
                        label: const Text('Show in song selector'),
                      ),
                    ],
                    if (widget.canInstall) ...[
                      const SizedBox(height: 24),
                      FilledButton.icon(
                        onPressed: () => Navigator.pop(context, true),
                        icon: const Icon(Icons.download_outlined),
                        label: const Text('Install song'),
                      ),
                    ],
                    if (onDelete != null) ...[
                      const SizedBox(height: 24),
                      OutlinedButton.icon(
                        onPressed: _deleting || _selecting
                            ? null
                            : () => _delete(onDelete),
                        icon: const Icon(Icons.delete_outline),
                        label: Text(
                          _deleting ? 'Moving to trash…' : 'Move to trash',
                        ),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: theme.colorScheme.error,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
