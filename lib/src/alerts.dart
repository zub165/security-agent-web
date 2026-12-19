import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import 'settings.dart';

/// Posts alerts to an optional webhook (generic JSON, Slack, or Discord).
class AlertDispatcher {
  AlertDispatcher(this.settings, {http.Client? client})
      : _client = client ?? http.Client();

  final http.Client _client;
  MonitorSettings settings;

  String? lastError;

  String? get webhookHost {
    final url = settings.webhookUrl.trim();
    if (url.isEmpty) return null;
    return Uri.tryParse(url)?.host;
  }

  Future<bool> send({
    required String title,
    required String message,
    required bool urgent,
  }) async {
    final raw = settings.webhookUrl.trim();
    if (raw.isEmpty) return false;
    final uri = Uri.tryParse(raw);
    if (uri == null || !uri.hasScheme) {
      lastError = 'Invalid webhook URL';
      return false;
    }

    final body = _payload(uri, title, message, urgent);
    try {
      final response = await _client
          .post(
            uri,
            headers: const {'Content-Type': 'application/json'},
            body: jsonEncode(body),
          )
          .timeout(const Duration(seconds: 6));
      if (response.statusCode >= 300) {
        lastError = 'Webhook returned ${response.statusCode}';
        return false;
      }
      lastError = null;
      return true;
    } on TimeoutException {
      lastError = 'Webhook timed out';
      return false;
    } catch (error) {
      lastError = 'Webhook failed: $error';
      return false;
    }
  }

  Map<String, Object?> _payload(
    Uri uri,
    String title,
    String message,
    bool urgent,
  ) {
    final host = uri.host;
    if (host.contains('slack.com')) {
      return {'text': '*$title*\n$message'};
    }
    if (host.contains('discord.com') || host.contains('discordapp.com')) {
      return {'content': '**$title**\n$message'};
    }
    return {
      'source': 'security-agent',
      'title': title,
      'message': message,
      'urgent': urgent,
      'timestamp': DateTime.now().toUtc().toIso8601String(),
    };
  }

  void dispose() => _client.close();
}
