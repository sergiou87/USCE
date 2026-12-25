// Keep compatibility with Flutter releases that ship Material in the SDK.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';

class SongThumbnail extends StatelessWidget {
  const SongThumbnail({super.key, required this.image, this.size = 48});

  final ImageProvider? image;
  final double size;

  @override
  Widget build(BuildContext context) {
    final provider = image;
    final expanded = size > 48;
    final placeholder = ColoredBox(
      color: const Color(0x20FFFFFF),
      child: Center(
        child: Icon(Icons.music_note_outlined, size: expanded ? 56 : 24),
      ),
    );
    return SizedBox.square(
      dimension: size,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(expanded ? 16 : 6),
        child: provider == null
            ? placeholder
            : Image(
                image: ResizeImage(
                  provider,
                  width: expanded ? size.round() : 160,
                  height: expanded ? size.round() : 160,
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
