import 'dart:typed_data';

import 'package:flutter/foundation.dart' show listEquals;
// Keep compatibility with Flutter releases that ship Material in the SDK.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';

class SongThumbnail extends StatelessWidget {
  const SongThumbnail({
    super.key,
    required this.image,
    required this.title,
    this.size = 48,
  });

  final ImageProvider? image;
  final String title;
  final double size;

  @override
  Widget build(BuildContext context) {
    final provider = image;
    final expanded = size > 48;
    final placeholder = CustomPaint(
      size: Size.square(size),
      painter: _Record(title.codeUnits.fold(0, (sum, unit) => sum + unit) % 5),
    );
    return SizedBox.square(
      dimension: size,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(expanded ? 20 : 10),
        child: provider == null
            ? placeholder
            : Image(
                image: ResizeImage(
                  provider,
                  width: expanded ? size.round() * 2 : 160,
                  height: expanded ? size.round() * 2 : 160,
                  policy: ResizeImagePolicy.fit,
                ),
                fit: expanded ? BoxFit.contain : BoxFit.cover,
                excludeFromSemantics: true,
                frameBuilder: (_, child, frame, synchronous) =>
                    synchronous || frame != null ? child : placeholder,
                errorBuilder: (_, _, _) => placeholder,
              ),
      ),
    );
  }
}

/// Polling decodes the same cover into new bytes. Reuse the first copy so the
/// row does not flash its placeholder on every refresh.
class SongCover extends StatefulWidget {
  const SongCover({
    super.key,
    required this.bytes,
    required this.title,
    this.size = 48,
  });

  final Uint8List? bytes;
  final String title;
  final double size;

  @override
  State<SongCover> createState() => _SongCoverState();
}

class _SongCoverState extends State<SongCover> {
  late Uint8List? _bytes = widget.bytes;

  @override
  void didUpdateWidget(SongCover oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!listEquals(_bytes, widget.bytes)) _bytes = widget.bytes;
  }

  @override
  Widget build(BuildContext context) => SongThumbnail(
    image: _bytes == null ? null : MemoryImage(_bytes!),
    title: widget.title,
    size: widget.size,
  );
}

/// The same record placeholder and colors as the player room.
class _Record extends CustomPainter {
  const _Record(this.color);

  final int color;

  static const _colors = [
    [Color(0xffffe8bb), Color(0xffff8791), Color(0xffcd5c97)],
    [Color(0xffd9c8ff), Color(0xff9a7bff), Color(0xff5a4fd0)],
    [Color(0xffc9f7e6), Color(0xff5fd0b0), Color(0xff2b7f86)],
    [Color(0xfff6f0b0), Color(0xffe0a84a), Color(0xffb5602e)],
    [Color(0xffffd0ee), Color(0xffe071c8), Color(0xff8a4bc0)],
  ];

  @override
  void paint(Canvas canvas, Size size) {
    final bounds = Offset.zero & size;
    final paint = Paint()
      ..shader = LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: _colors[color],
        stops: const [0, .6, 1],
      ).createShader(bounds);
    canvas.drawRect(bounds, paint);
    final radius = size.width / 2;
    final vinyl = Paint()
      ..color = const Color(0xe615121e)
      ..style = PaintingStyle.stroke
      ..strokeWidth = radius * .5;
    canvas.drawCircle(bounds.center, radius * .49, vinyl);
    canvas.drawCircle(
      bounds.center,
      radius * .52,
      Paint()
        ..color = Colors.white24
        ..style = PaintingStyle.stroke
        ..strokeWidth = radius * .04,
    );
    canvas.drawCircle(
      bounds.center,
      radius * .06,
      Paint()..color = const Color(0xff231b35),
    );
  }

  @override
  bool shouldRepaint(_Record oldDelegate) => oldDelegate.color != color;
}
