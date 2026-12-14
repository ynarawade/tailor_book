import 'package:flutter/foundation.dart';

/// Minimal logging abstraction so non-UI classes avoid `print()` and remain testable.
abstract interface class AppLogger {
  /// Logs an informational/debug [message].
  void debug(String message);

  /// Logs an error [message] with optional [error] and [stackTrace].
  void error(String message, [Object? error, StackTrace? stackTrace]);
}

/// Default [AppLogger] backed by Flutter's [debugPrint].
class DebugAppLogger implements AppLogger {
  /// Creates a [DebugAppLogger].
  const DebugAppLogger();

  @override
  void debug(String message) {
    debugPrint(message);
  }

  @override
  void error(String message, [Object? error, StackTrace? stackTrace]) {
    final buffer = StringBuffer(message);
    if (error != null) {
      buffer.write(' | error: $error');
    }
    if (stackTrace != null) {
      buffer.write('\n$stackTrace');
    }
    debugPrint(buffer.toString());
  }
}
