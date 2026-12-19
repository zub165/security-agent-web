import 'check.dart';
import 'checks_stub.dart'
    if (dart.library.io) 'checks_io.dart'
    if (dart.library.js_interop) 'checks_web.dart' as impl;

export 'check.dart';

/// Builds the checks for the platform this build is running on.
List<SecurityCheck> createChecks() => impl.createChecks();

/// Human-readable platform name ("macOS", "Android", "Web", ...).
String get platformLabel => impl.platformLabel;

/// One-line explanation of what this platform can and cannot read.
String get platformNote => impl.platformNote;
