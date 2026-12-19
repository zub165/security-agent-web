import 'package:flutter/material.dart';

import '../checks/check.dart';
import '../format.dart';
import '../theme.dart';

/// Timeline of confirmed state changes.
class EventsPanel extends StatelessWidget {
  const EventsPanel({super.key, required this.events, required this.onClear});

  final List<SecurityEvent> events;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(18, 16, 18, 10),
      decoration: BoxDecoration(
        color: panelColor,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: cardBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Text(
                'RECENT EVENTS',
                style: TextStyle(
                  color: mutedText,
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 1.1,
                ),
              ),
              const Spacer(),
              if (events.isNotEmpty)
                TextButton(
                  onPressed: onClear,
                  style: TextButton.styleFrom(
                    foregroundColor: mutedText,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    minimumSize: Size.zero,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    textStyle: const TextStyle(fontSize: 12.5),
                  ),
                  child: const Text('Clear'),
                ),
            ],
          ),
          if (events.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 16),
              child: Text(
                'No state changes yet. When a check goes offline, degrades, or '
                'recovers, it appears here and triggers an alert.',
                style: TextStyle(color: mutedText, fontSize: 13.5, height: 1.45),
              ),
            )
          else
            ...events.take(10).toList().asMap().entries.map((entry) {
              final index = entry.key;
              final event = entry.value;
              return _EventRow(
                event: event,
                showDivider: index < events.take(10).length - 1,
              );
            }),
        ],
      ),
    );
  }
}

class _EventRow extends StatelessWidget {
  const _EventRow({required this.event, required this.showDivider});

  final SecurityEvent event;
  final bool showDivider;

  @override
  Widget build(BuildContext context) {
    final color = event.to.color;
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 11),
      decoration: BoxDecoration(
        border: showDivider
            ? const Border(bottom: BorderSide(color: cardBorder))
            : null,
      ),
      child: Row(
        children: [
          Container(
            width: 30,
            height: 30,
            decoration: BoxDecoration(
              color: color.withValues(alpha: 0.12),
              shape: BoxShape.circle,
            ),
            child: Icon(
              event.isRecovery
                  ? Icons.arrow_upward_rounded
                  : Icons.arrow_downward_rounded,
              size: 16,
              color: color,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${event.checkLabel}: ${event.from.label} → ${event.to.label}',
                  style: const TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                if (event.detail.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(
                    event.detail,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: mutedText, fontSize: 12.5),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: 10),
          Text(
            relativeTime(event.at),
            style: const TextStyle(color: Color(0xFF5B6B7F), fontSize: 12),
          ),
        ],
      ),
    );
  }
}
