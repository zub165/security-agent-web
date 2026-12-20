import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../checks/checks.dart';
import '../format.dart';
import '../monitor_controller.dart';
import '../theme.dart';
import 'events_panel.dart';
import 'settings_dialog.dart';
import 'status_card.dart';
import 'presence_house.dart';
import '../presence/presence.dart';
import '../settings.dart' show appVersion;

class DashboardPage extends StatefulWidget {
  const DashboardPage({super.key, this.controller});

  /// Optional injected controller (used by tests).
  final MonitorController? controller;

  @override
  State<DashboardPage> createState() => _DashboardPageState();
}

class _DashboardPageState extends State<DashboardPage> {
  late final MonitorController _controller;
  late final bool _ownsController;
  Timer? _ticker;

  @override
  void initState() {
    super.initState();
    _ownsController = widget.controller == null;
    _controller =
        widget.controller ?? MonitorController(checks: createChecks());
    _seedPresenceDemo();
    _controller.onAlert = _handleAlert;
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
    unawaited(_bootstrap());
  }

  void _seedPresenceDemo() {
    final now = DateTime.now();
    final demoController = widget.controller?.presence;
    if (demoController == null) return;
    demoController.accept(
      PresenceReading(
        zoneId: 'living',
        zoneName: 'Living Room',
        state: PresenceState.clear,
        confidence: 0.92,
        checkedAt: now,
      ),
    );
    demoController.accept(
      PresenceReading(
        zoneId: 'hallway',
        zoneName: 'Hallway',
        state: PresenceState.motion,
        confidence: 0.84,
        checkedAt: now,
      ),
    );
    demoController.accept(
      PresenceReading(
        zoneId: 'bedroom',
        zoneName: 'Bedroom',
        state: PresenceState.clear,
        confidence: 0.95,
        checkedAt: now,
      ),
    );
    demoController.accept(
      PresenceReading(
        zoneId: 'kitchen',
        zoneName: 'Kitchen',
        state: PresenceState.present,
        confidence: 0.88,
        checkedAt: now,
      ),
    );
  }

  Future<void> _bootstrap() async {
    await _controller.initialize();
    if (!mounted || _controller.paused) return;
    await _controller.refresh();
  }

  @override
  void dispose() {
    _ticker?.cancel();
    if (_ownsController) _controller.dispose();
    super.dispose();
  }

  // -- actions -------------------------------------------------------------
  void _handleAlert(SecurityEvent event) {
    if (!mounted) return;
    final urgent = event.to != CheckState.online;
    if (urgent) {
      unawaited(SystemSound.play(SystemSoundType.alert));
      unawaited(HapticFeedback.mediumImpact());
    }
    final messenger = ScaffoldMessenger.maybeOf(context);
    messenger?.hideCurrentSnackBar();
    messenger?.showSnackBar(
      SnackBar(
        duration: const Duration(seconds: 6),
        content: Row(
          children: [
            Icon(
              event.isRecovery
                  ? Icons.check_circle_rounded
                  : Icons.warning_amber_rounded,
              color: event.to.color,
              size: 20,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                '${event.checkLabel}: ${event.from.label} → ${event.to.label}',
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _openSettings() async {
    final next = await SettingsDialog.show(context, _controller.settings);
    if (next == null || !mounted) return;
    await _controller.applySettings(next);
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(const SnackBar(content: Text('Settings saved')));
  }

  Future<void> _grantPermission() async {
    await _controller.grantPermission();
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        const SnackBar(content: Text('Checking permission and refreshing…')),
      );
  }

  // -- build ---------------------------------------------------------------
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: DecoratedBox(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Color(0xFF0C141F), appBackground, appBackground],
            stops: [0, 0.35, 1],
          ),
        ),
        child: Stack(
          children: [
            Positioned(
              top: -170,
              right: -130,
              child: IgnorePointer(
                child: Container(
                  width: 460,
                  height: 460,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    gradient: RadialGradient(
                      colors: [
                        accentColor.withValues(alpha: 0.10),
                        accentColor.withValues(alpha: 0),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            SafeArea(
              child: AnimatedBuilder(
                animation: _controller,
                builder: (context, _) => LayoutBuilder(
                  builder: (context, constraints) {
                    final horizontal = constraints.maxWidth < 640 ? 16.0 : 28.0;
                    final inner = (constraints.maxWidth - horizontal * 2).clamp(
                      0.0,
                      1120.0,
                    );
                    return SingleChildScrollView(
                      padding: EdgeInsets.fromLTRB(
                        horizontal,
                        20,
                        horizontal,
                        40,
                      ),
                      child: Center(
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 1120),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              _buildHeader(inner),
                              const SizedBox(height: 22),
                              _buildSummary(inner),
                              const SizedBox(height: 24),
                              if (_controller.needsPermission) ...[
                                _buildPermissionBanner(),
                                const SizedBox(height: 16),
                              ],
                              _buildSectionTitle(),
                              const SizedBox(height: 12),
                              _buildGrid(inner),
                              const SizedBox(height: 24),
                              PresenceHouse(presence: _controller.presence),
                              const SizedBox(height: 24),
                              EventsPanel(
                                events: _controller.events,
                                onClear: _controller.clearEvents,
                              ),
                              const SizedBox(height: 18),
                              _buildFooter(),
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildHeader(double width) {
    final brand = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 44,
          height: 44,
          decoration: BoxDecoration(
            gradient: const LinearGradient(
              colors: [accentColor, Color(0xFF0EA5E9)],
            ),
            borderRadius: BorderRadius.circular(13),
          ),
          child: const Icon(
            Icons.shield_rounded,
            color: Color(0xFF06121A),
            size: 24,
          ),
        ),
        const SizedBox(width: 12),
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text(
              'Security Agent',
              style: TextStyle(
                fontSize: 20,
                fontWeight: FontWeight.w700,
                letterSpacing: -0.3,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              'Wi-Fi & camera watch · $platformLabel',
              style: const TextStyle(fontSize: 12.5, color: mutedText),
            ),
          ],
        ),
      ],
    );

    final controls = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        StatePill(state: _controller.overall),
        const SizedBox(width: 4),
        IconButton(
          tooltip: _controller.paused
              ? 'Resume monitoring'
              : 'Pause monitoring',
          onPressed: _controller.togglePaused,
          icon: Icon(
            _controller.paused ? Icons.play_arrow_rounded : Icons.pause_rounded,
          ),
          color: mutedText,
        ),
        IconButton(
          tooltip: 'Check now',
          onPressed: _controller.paused ? null : () => _controller.refresh(),
          icon: _controller.isPolling
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.refresh_rounded),
          color: mutedText,
        ),
        IconButton(
          tooltip: 'Settings',
          onPressed: _openSettings,
          icon: const Icon(Icons.tune_rounded),
          color: mutedText,
        ),
      ],
    );

    if (width < 640) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [brand, const SizedBox(height: 12), controls],
      );
    }
    return Row(
      children: [
        Expanded(child: brand),
        controls,
      ],
    );
  }

  Widget _buildSummary(double width) {
    final state = _controller.overall;
    final (headline, strapline, icon) = switch (state) {
      CheckState.online => (
        'All systems online',
        'Every monitored device is responding.',
        Icons.verified_user_rounded,
      ),
      CheckState.degraded => (
        'Degraded connection',
        'Connected, but something is not fully healthy.',
        Icons.network_check_rounded,
      ),
      CheckState.offline => (
        'Attention required',
        'A monitored device is offline.',
        Icons.gpp_maybe_rounded,
      ),
      CheckState.unknown => (
        'Waiting for first reading',
        'Running the first scan now…',
        Icons.hourglass_top_rounded,
      ),
    };

    final lastPoll = _controller.lastPollAt;
    final subline = lastPoll == null
        ? 'Running the first scan…'
        : 'Last scan ${relativeTime(lastPoll)} · every '
              '${_controller.settings.intervalSeconds}s'
              '${_controller.paused ? ' · paused' : ''}';

    final lead = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 52,
          height: 52,
          decoration: BoxDecoration(
            color: state.color.withValues(alpha: 0.14),
            shape: BoxShape.circle,
            border: Border.all(color: state.color.withValues(alpha: 0.3)),
          ),
          child: Icon(icon, color: state.color, size: 26),
        ),
        const SizedBox(width: 14),
        Flexible(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                headline,
                style: const TextStyle(
                  fontSize: 21,
                  fontWeight: FontWeight.w700,
                  letterSpacing: -0.3,
                ),
              ),
              const SizedBox(height: 3),
              Text(
                strapline,
                style: const TextStyle(fontSize: 13, color: mutedText),
              ),
              const SizedBox(height: 2),
              Text(
                subline,
                style: const TextStyle(fontSize: 12, color: Color(0xFF5B6B7F)),
              ),
            ],
          ),
        ),
      ],
    );

    final stats = Wrap(
      spacing: 24,
      runSpacing: 10,
      children: [
        _Stat(
          label: 'Online',
          value: '${_controller.onlineCount}/${_controller.checks.length}',
          color: const Color(0xFF34D399),
        ),
        _Stat(
          label: 'Issues',
          value: '${_controller.issueCount}',
          color: _controller.issueCount > 0
              ? const Color(0xFFF87171)
              : mutedText,
        ),
        _Stat(
          label: 'Polls',
          value: '${_controller.polls}',
          color: const Color(0xFFCBD5E1),
        ),
        _Stat(
          label: 'Uptime',
          value: shortUptime(DateTime.now().difference(_controller.startedAt)),
          color: const Color(0xFFCBD5E1),
        ),
      ],
    );

    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [state.color.withValues(alpha: 0.16), panelColor, panelColor],
        ),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: state.color.withValues(alpha: 0.3)),
      ),
      child: width < 700
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [lead, const SizedBox(height: 18), stats],
            )
          : Row(
              children: [
                Expanded(child: lead),
                const SizedBox(width: 20),
                stats,
              ],
            ),
    );
  }

  Widget _buildPermissionBanner() {
    const amber = Color(0xFFFBBF24);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: amber.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: amber.withValues(alpha: 0.3)),
      ),
      child: Row(
        children: [
          const Icon(Icons.lock_outline_rounded, size: 18, color: amber),
          const SizedBox(width: 10),
          const Expanded(
            child: Text(
              'Android hides the Wi-Fi network name without permission. '
              'Grant it to see the SSID.',
              style: TextStyle(fontSize: 13),
            ),
          ),
          TextButton(
            onPressed: _grantPermission,
            style: TextButton.styleFrom(foregroundColor: amber),
            child: const Text('Grant'),
          ),
        ],
      ),
    );
  }

  Widget _buildSectionTitle() {
    return Row(
      children: [
        const Text(
          'CHECKS',
          style: TextStyle(
            color: mutedText,
            fontSize: 11.5,
            fontWeight: FontWeight.w700,
            letterSpacing: 1.1,
          ),
        ),
        const SizedBox(width: 10),
        if (_controller.paused)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
            decoration: BoxDecoration(
              color: const Color(0xFFFBBF24).withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(999),
            ),
            child: const Text(
              'PAUSED',
              style: TextStyle(
                fontSize: 10,
                fontWeight: FontWeight.w700,
                letterSpacing: 0.8,
                color: Color(0xFFFBBF24),
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildGrid(double width) {
    const gap = 16.0;
    final columns = width >= 980
        ? 3
        : width >= 620
        ? 2
        : 1;
    final cardWidth = (width - gap * (columns - 1)) / columns;
    return Wrap(
      spacing: gap,
      runSpacing: gap,
      children: [
        for (final check in _controller.checks)
          SizedBox(
            width: cardWidth,
            child: StatusCard(
              check: check,
              result: _controller.resultFor(check.id),
              changedAt: _controller.changedAtFor(check.id),
              needsPermission: check.needsPermission,
              onGrantPermission: _grantPermission,
            ),
          ),
      ],
    );
  }

  Widget _buildFooter() {
    final webhookError = _controller.webhookError;
    final mqttError = _controller.mqttError;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 16,
          runSpacing: 6,
          children: [
            _foot('$platformLabel build · v$appVersion'),
            _foot(
              'Alerts after ${_controller.settings.confirmations} matching '
              'reading${_controller.settings.confirmations == 1 ? '' : 's'}',
            ),
            if (_controller.settings.mqttEnabled)
              _foot('MQTT: ${_controller.mqttStatus.label}'),
            if (_controller.webhookHost != null)
              _foot('Webhook: ${_controller.webhookHost}'),
            if (webhookError != null)
              Text(
                webhookError,
                style: const TextStyle(fontSize: 12, color: Color(0xFFF87171)),
              ),
            if (mqttError != null)
              Text(
                mqttError,
                style: const TextStyle(fontSize: 12, color: Color(0xFFF87171)),
              ),
          ],
        ),
        const SizedBox(height: 6),
        Text(
          platformNote,
          style: const TextStyle(fontSize: 12, color: Color(0xFF5B6B7F)),
        ),
      ],
    );
  }

  Widget _foot(String text) {
    return Text(
      text,
      style: const TextStyle(fontSize: 12, color: Color(0xFF5B6B7F)),
    );
  }
}

class _Stat extends StatelessWidget {
  const _Stat({required this.label, required this.value, required this.color});

  final String label;
  final String value;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          value,
          style: TextStyle(
            fontSize: 18,
            fontWeight: FontWeight.w700,
            color: color,
            letterSpacing: -0.2,
          ),
        ),
        const SizedBox(height: 1),
        Text(
          label.toUpperCase(),
          style: const TextStyle(
            fontSize: 10,
            fontWeight: FontWeight.w700,
            letterSpacing: 0.9,
            color: Color(0xFF5B6B7F),
          ),
        ),
      ],
    );
  }
}
