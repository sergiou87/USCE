// ignore: deprecated_member_use
import 'package:flutter/material.dart';

const roomBackground = Color(0xff121019);
const roomSurface = Color(0xff24212f);
const roomCoral = Color(0xffffac99);
const roomMint = Color(0xff87ebca);
const roomMuted = Color(0xffbeb9cc);
const roomSelected = Color(0xff523342);

ThemeData roomTheme() {
  final colors =
      ColorScheme.fromSeed(
        seedColor: const Color(0xff6639ae),
        brightness: Brightness.dark,
      ).copyWith(
        primary: roomCoral,
        onPrimary: const Color(0xff2c1421),
        primaryContainer: const Color(0xff432b38),
        onPrimaryContainer: roomCoral,
        secondary: roomMint,
        secondaryContainer: const Color(0xff392c4e),
        onSecondaryContainer: const Color(0xfff3e7ff),
        surface: roomBackground,
        surfaceContainer: roomSurface,
        onSurface: const Color(0xfffaf8ff),
        onSurfaceVariant: roomMuted,
        outline: const Color(0xff756c87),
        outlineVariant: const Color(0xff383344),
      );
  // Keep the platform's font family in styles that replace a component default.
  final base = ThemeData(colorScheme: colors).textTheme;
  final navigationIcons = WidgetStateProperty.resolveWith<IconThemeData>(
    (states) => IconThemeData(
      color: states.contains(WidgetState.selected) ? roomCoral : roomMuted,
    ),
  );
  const button = ButtonStyle(
    minimumSize: WidgetStatePropertyAll(Size(48, 52)),
    shape: WidgetStatePropertyAll(
      RoundedRectangleBorder(
        borderRadius: BorderRadius.all(Radius.circular(16)),
      ),
    ),
  );
  return ThemeData(
    colorScheme: colors,
    scaffoldBackgroundColor: roomBackground,
    appBarTheme: AppBarTheme(
      backgroundColor: roomBackground,
      surfaceTintColor: Colors.transparent,
      centerTitle: false,
      titleTextStyle: base.titleLarge?.copyWith(
        fontSize: 22,
        fontWeight: FontWeight.w800,
        letterSpacing: -.65,
      ),
    ),
    textTheme: const TextTheme(
      titleLarge: TextStyle(
        fontSize: 18,
        fontWeight: FontWeight.w800,
        letterSpacing: -.5,
      ),
      titleMedium: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
      labelLarge: TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
      bodyMedium: TextStyle(fontSize: 15, height: 1.45),
    ),
    inputDecorationTheme: const InputDecorationTheme(
      filled: true,
      fillColor: roomSurface,
      border: OutlineInputBorder(
        borderRadius: BorderRadius.all(Radius.circular(16)),
      ),
    ),
    filledButtonTheme: const FilledButtonThemeData(style: button),
    outlinedButtonTheme: const OutlinedButtonThemeData(style: button),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: const Color(0xff1c1925),
      iconTheme: navigationIcons,
      indicatorColor: roomSelected,
      surfaceTintColor: Colors.transparent,
      height: 72,
    ),
    navigationRailTheme: const NavigationRailThemeData(
      backgroundColor: Color(0xff1c1925),
      indicatorColor: roomSelected,
      selectedIconTheme: IconThemeData(color: roomCoral),
      unselectedIconTheme: IconThemeData(color: roomMuted),
    ),
    segmentedButtonTheme: SegmentedButtonThemeData(
      style: ButtonStyle(
        minimumSize: const WidgetStatePropertyAll(Size(48, 52)),
        padding: const WidgetStatePropertyAll(
          EdgeInsets.symmetric(horizontal: 8, vertical: 12),
        ),
        textStyle: WidgetStatePropertyAll(
          base.labelLarge?.copyWith(fontSize: 15, fontWeight: FontWeight.w700),
        ),
        side: const WidgetStatePropertyAll(BorderSide.none),
        backgroundColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.selected)
              ? roomSelected
              : roomSurface,
        ),
        foregroundColor: WidgetStateProperty.resolveWith(
          (states) =>
              states.contains(WidgetState.selected) ? roomCoral : roomMuted,
        ),
        shape: const WidgetStatePropertyAll(
          RoundedRectangleBorder(
            borderRadius: BorderRadius.all(Radius.circular(16)),
          ),
        ),
      ),
    ),
    snackBarTheme: const SnackBarThemeData(behavior: SnackBarBehavior.floating),
  );
}

/// The same microphone and stage colors as the offline player room.
class RoomStage extends StatelessWidget {
  const RoomStage({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, bounds) {
      final art = (bounds.maxWidth * .36).clamp(90.0, 160.0);
      return DecoratedBox(
        decoration: BoxDecoration(
          gradient: const LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [
              Color(0xff382765),
              Color(0xff6639ae),
              Color(0xffc358a1),
              Color(0xffef797b),
            ],
            stops: [0, .62, .89, 1],
          ),
          borderRadius: BorderRadius.circular(22),
          border: Border.all(color: Colors.white12),
        ),
        child: Stack(
          alignment: Alignment.centerRight,
          children: [
            Padding(
              padding: EdgeInsets.fromLTRB(18, 20, art, 20),
              child: SizedBox(width: double.infinity, child: child),
            ),
            Positioned(
              right: 0,
              top: 0,
              bottom: 0,
              width: art,
              child: Center(
                child: CustomPaint(
                  size: Size.square(art),
                  painter: const _Microphone(),
                ),
              ),
            ),
          ],
        ),
      );
    },
  );
}

class _Microphone extends CustomPainter {
  const _Microphone();

  @override
  void paint(Canvas canvas, Size size) {
    final scale = size.shortestSide / 160;
    canvas.translate(
      (size.width - size.shortestSide) / 2,
      (size.height - size.shortestSide) / 2,
    );
    canvas.scale(scale);
    final outline = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1
      ..color = Colors.white24;
    final fill = Paint();
    for (final radius in [48.0, 59.0, 70.0]) {
      canvas.drawCircle(const Offset(89, 80), radius, outline);
    }
    outline
      ..color = const Color(0xff311942)
      ..strokeWidth = 4
      ..strokeJoin = StrokeJoin.round;
    canvas.save();
    canvas.translate(80, 80);
    canvas.rotate(.65);
    final handle = Path()
      ..moveTo(-18, -10)
      ..lineTo(18, -10)
      ..lineTo(11, 61)
      ..lineTo(-11, 61)
      ..close();
    canvas.drawPath(handle, fill..color = const Color(0xffff897f));
    canvas.drawPath(handle, outline);
    canvas.drawLine(
      const Offset(4, 20),
      const Offset(4, 32),
      outline..strokeCap = StrokeCap.round,
    );
    const head = Offset(0, -28);
    canvas.drawCircle(head, 32, fill..color = const Color(0xffffebca));
    canvas.drawCircle(head, 32, outline);
    final band = RRect.fromRectAndRadius(
      const Rect.fromLTWH(-35, -31, 70, 8),
      const Radius.circular(4),
    );
    canvas.drawRRect(band, fill..color = roomCoral);
    canvas.drawRRect(band, outline);
    fill.color = outline.color;
    for (var i = -2; i <= 2; i++) {
      canvas.drawCircle(Offset(i * 9, -39), 1.7, fill);
      if (i.abs() < 2) canvas.drawCircle(Offset(i * 9, -47), 1.7, fill);
    }
    canvas.restore();
    final star = Path()
      ..moveTo(0, -14)
      ..quadraticBezierTo(1, -1, 12, 0)
      ..quadraticBezierTo(1, 1, 0, 14)
      ..quadraticBezierTo(-1, 1, -12, 0)
      ..quadraticBezierTo(-1, -1, 0, -14);
    fill.color = const Color(0xffffedb9);
    canvas.drawPath(star.shift(const Offset(34, 39)), fill);
    canvas.drawPath(star.shift(const Offset(129, 116)), fill);
  }

  @override
  bool shouldRepaint(_Microphone oldDelegate) => false;
}
