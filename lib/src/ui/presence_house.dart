import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../presence/presence.dart';
import '../theme.dart';

class PresenceHouse extends StatefulWidget {
  const PresenceHouse({super.key, required this.presence});

  final PresenceController presence;

  @override
  State<PresenceHouse> createState() => _PresenceHouseState();
}

class _PresenceHouseState extends State<PresenceHouse>
    with SingleTickerProviderStateMixin {
  late final AnimationController _pulse;

  @override
  void initState() {
    super.initState();
    _pulse = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 3),
    )..repeat();
  }

  @override
  void dispose() {
    _pulse.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: Listenable.merge([widget.presence, _pulse]),
      builder: (context, _) {
        final readings = widget.presence.readings;
        final living = readings['living']?.state ?? PresenceState.clear;
        final hallway = readings['hallway']?.state ?? PresenceState.motion;
        final bedroom = readings['bedroom']?.state ?? PresenceState.clear;
        final kitchen = readings['kitchen']?.state ?? PresenceState.present;

        return Container(
          height: 300,
          clipBehavior: Clip.antiAlias,
          decoration: BoxDecoration(
            color: const Color(0xFF0D1722),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: cardBorder),
          ),
          child: CustomPaint(
            painter: _HousePainter(
              pulse: _pulse.value,
              living: living,
              hallway: hallway,
              bedroom: bedroom,
              kitchen: kitchen,
            ),
            child: Stack(
              children: [
                const Positioned(left: 12, top: 12, child: _MapLabel()),
                _roomLabel('LIVING', 11, 172),
                _roomLabel('HALLWAY', 225, 176),
                _roomLabel('BEDROOM', 430, 176),
                _roomLabel('KITCHEN', 430, 48),
                _roomReading('living', readings['living']),
                _roomReading('hallway', readings['hallway']),
                _roomReading('bedroom', readings['bedroom']),
                _roomReading('kitchen', readings['kitchen']),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _roomLabel(String text, double left, double top) {
    return Positioned(
      left: left,
      top: top,
      child: Text(
        text,
        style: const TextStyle(
          color: mutedText,
          fontSize: 9,
          fontWeight: FontWeight.w700,
          letterSpacing: 1,
        ),
      ),
    );
  }

  Widget _roomReading(String id, PresenceReading? reading) {
    final state = reading?.state;
    final position = switch (id) {
      'living' => const Offset(150, 172),
      'hallway' => const Offset(330, 188),
      'bedroom' => const Offset(500, 208),
      _ => const Offset(500, 80),
    };
    final active =
        state == PresenceState.present || state == PresenceState.motion;
    if (!active) return const SizedBox.shrink();
    return Positioned(
      left: position.dx,
      top: position.dy,
      child: Container(
        width: 13,
        height: 13,
        decoration: BoxDecoration(
          color: state!.color,
          shape: BoxShape.circle,
          boxShadow: [
            BoxShadow(
              color: state.color.withValues(alpha: 0.55),
              blurRadius: 12,
              spreadRadius: 4,
            ),
          ],
        ),
      ),
    );
  }
}

class _MapLabel extends StatelessWidget {
  const _MapLabel();

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
      decoration: BoxDecoration(
        color: panelRaised,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: cardBorder),
      ),
      child: const Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.wifi_rounded, size: 13, color: accentColor),
          SizedBox(width: 6),
          Text(
            'WI-FI PRESENCE MAP',
            style: TextStyle(
              fontSize: 9,
              color: mutedText,
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ),
    );
  }
}

class _HousePainter extends CustomPainter {
  const _HousePainter({
    required this.pulse,
    required this.living,
    required this.hallway,
    required this.bedroom,
    required this.kitchen,
  });

  final double pulse;
  final PresenceState living;
  final PresenceState hallway;
  final PresenceState bedroom;
  final PresenceState kitchen;

  @override
  void paint(Canvas canvas, Size size) {
    final scale = size.width / 620;
    canvas.scale(scale);

    final wall = Paint()
      ..color = const Color(0xFF263849)
      ..strokeWidth = 5
      ..style = PaintingStyle.stroke;

    final floor = Paint()..color = const Color(0xFF101C29);
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        const Rect.fromLTWH(16, 38, 588, 238),
        const Radius.circular(12),
      ),
      floor,
    );

    final rooms = const [
      Rect.fromLTWH(20, 42, 180, 230),
      Rect.fromLTWH(200, 42, 130, 230),
      Rect.fromLTWH(330, 42, 270, 230),
      Rect.fromLTWH(330, 42, 270, 112),
    ];
    for (final rect in rooms) {
      canvas.drawRect(rect, wall);
    }

    canvas.drawLine(const Offset(330, 154), const Offset(600, 154), wall);
    canvas.drawLine(const Offset(330, 154), const Offset(330, 268), wall);

    _drawRouter(canvas);
    _drawWaves(canvas, const Offset(440, 112), 88 + pulse * 25, kitchen);
    _drawWaves(canvas, const Offset(270, 155), 70 + pulse * 22, hallway);
    _drawWaves(canvas, const Offset(128, 180), 58 + pulse * 18, living);
    _drawWaves(canvas, const Offset(500, 220), 54 + pulse * 16, bedroom);

    _drawFurniture(canvas);
  }

  void _drawRouter(Canvas canvas) {
    final paint = Paint()..color = accentColor;
    canvas.drawCircle(const Offset(440, 112), 6, paint);
    for (var i = 1; i <= 3; i++) {
      canvas.drawArc(
        Rect.fromCircle(center: const Offset(440, 112), radius: i * 9),
        -math.pi * 0.75,
        math.pi * 1.5,
        false,
        Paint()
          ..color = accentColor.withValues(alpha: 0.75)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5,
      );
    }
  }

  void _drawWaves(
    Canvas canvas,
    Offset center,
    double radius,
    PresenceState state,
  ) {
    if (state == PresenceState.clear || state == PresenceState.unknown) return;
    for (var i = 1; i <= 3; i++) {
      canvas.drawCircle(
        center,
        radius * i / 3,
        Paint()
          ..color = state.color.withValues(alpha: 0.16 - i * 0.035)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2,
      );
    }
  }

  void _drawFurniture(Canvas canvas) {
    final furniture = Paint()..color = const Color(0xFF1E3040);
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        const Rect.fromLTWH(42, 195, 95, 28),
        const Radius.circular(6),
      ),
      furniture,
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        const Rect.fromLTWH(368, 70, 78, 22),
        const Radius.circular(5),
      ),
      furniture,
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        const Rect.fromLTWH(520, 190, 64, 36),
        const Radius.circular(6),
      ),
      furniture,
    );
  }

  @override
  bool shouldRepaint(covariant _HousePainter oldDelegate) =>
      oldDelegate.pulse != pulse ||
      oldDelegate.living != living ||
      oldDelegate.hallway != hallway ||
      oldDelegate.bedroom != bedroom ||
      oldDelegate.kitchen != kitchen;
}
