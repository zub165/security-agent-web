import 'package:flutter/material.dart';

import '../checks/check.dart';
import '../format.dart';
import '../theme.dart';

/// Small colored status badge: "● ONLINE".
class StatePill extends StatelessWidget {
  const StatePill({super.key, required this.state, this.compact = false});

  final CheckState state;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    return AnimatedContainer(
      duration: const Duration(milliseconds: 250),
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 8 : 10,
        vertical: compact ? 3 : 4,
      ),
      decoration: BoxDecoration(
        color: state.color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: state.color.withValues(alpha: 0.35)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 7,
            height: 7,
            decoration: BoxDecoration(
              color: state.color,
              shape: BoxShape.circle,
            ),
          ),
          const SizedBox(width: 6),
          Text(
            state.label.toUpperCase(),
            style: TextStyle(
              color: state.color,
              fontSize: compact ? 10 : 11,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.8,
            ),
          ),
        ],
      ),
    );
  }
}

/// One check rendered as a card.
class StatusCard extends StatelessWidget {
  const StatusCard({
    super.key,
    required this.check,
    required this.result,
    required this.changedAt,
    this.needsPermission = false,
    this.onGrantPermission,
  });

  final SecurityCheck check;
  final CheckResult? result;
  final DateTime? changedAt;
  final bool needsPermission;
  final VoidCallback? onGrantPermission;

  @override
  Widget build(BuildContext context) {
    final state = result?.state ?? CheckState.unknown;
    final attention = state.needsAttention;
    final detail = result?.detail ?? 'Waiting for first reading…';

    return AnimatedContainer(
      duration: const Duration(milliseconds: 300),
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: panelColor,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: attention ? state.color.withValues(alpha: 0.45) : cardBorder,
        ),
        boxShadow: [
          if (attention)
            BoxShadow(
              color: state.color.withValues(alpha: 0.10),
              blurRadius: 24,
              offset: const Offset(0, 8),
            ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: state.color.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(11),
                ),
                child: Icon(check.icon, color: state.color, size: 21),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  check.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              StatePill(state: state, compact: true),
            ],
          ),
          const SizedBox(height: 14),
          Text(
            detail,
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              color: mutedText,
              fontSize: 13.5,
              height: 1.4,
            ),
          ),
          const SizedBox(height: 14),
          Wrap(
            spacing: 12,
            runSpacing: 4,
            children: [
              _Meta(
                icon: Icons.schedule_rounded,
                text: 'checked ${relativeTime(result?.checkedAt)}',
              ),
              if (changedAt != null && result != null)
                _Meta(
                  icon: Icons.swap_vert_rounded,
                  text: 'changed ${relativeTime(changedAt)}',
                ),
            ],
          ),
          if (needsPermission) ...[
            const SizedBox(height: 10),
            TextButton.icon(
              onPressed: onGrantPermission,
              icon: const Icon(Icons.lock_open_rounded, size: 16),
              label: const Text('Grant Wi-Fi permission'),
              style: TextButton.styleFrom(
                foregroundColor: accentColor,
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                minimumSize: Size.zero,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                textStyle: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _Meta extends StatelessWidget {
  const _Meta({required this.icon, required this.text});

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 13, color: const Color(0xFF5B6B7F)),
        const SizedBox(width: 4),
        Text(
          text,
          style: const TextStyle(fontSize: 12, color: Color(0xFF5B6B7F)),
        ),
      ],
    );
  }
}
