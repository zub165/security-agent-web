import 'package:flutter/material.dart';

import 'src/theme.dart';
import 'src/ui/dashboard_page.dart';

void main() {
  runApp(const SecurityAgentApp());
}

class SecurityAgentApp extends StatelessWidget {
  const SecurityAgentApp({super.key, this.home});

  /// Overridable for tests.
  final Widget? home;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Security Agent',
      debugShowCheckedModeBanner: false,
      theme: buildSecurityTheme(),
      home: home ?? const DashboardPage(),
    );
  }
}
