import 'dart:async';
import 'dart:io';

import 'package:atelier/core/config/google_auth_config.dart';
import 'package:atelier/core/utils/app_logger.dart';
import 'package:atelier/services/backup_failures.dart';
import 'package:atelier/services/google_auth_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_sign_in/google_sign_in.dart';

class _FakeAppLogger implements AppLogger {
  final List<String> entries = <String>[];

  @override
  void debug(String message) => entries.add(message);

  @override
  void error(String message, [Object? error, StackTrace? stackTrace]) {
    entries.add(message);
  }
}

class _FakeGoogleSignInAdapter implements GoogleSignInAdapter {
  int initCalls = 0;
  String? lastClientId;
  String? lastServerClientId;
  int authenticateCalls = 0;
  int signOutCalls = 0;
  final List<List<String>> requestedSilentScopes = [];
  final List<List<String>> requestedInteractiveScopes = [];
  final List<String> clearedTokens = [];

  Object? initError;
  Object? authenticateError;
  Object? silentAuthError;
  Object? signOutError;

  GoogleAuthUser userToReturn = const GoogleAuthUser(
    id: 'user-1',
    email: 'tailor@example.com',
    displayName: 'Master Tailor',
    photoUrl: 'https://example.com/avatar.png',
  );
  String? silentTokenToReturn;
  String interactiveTokenToReturn = 'interactive-token';

  @override
  Future<void> initialize({String? clientId, String? serverClientId}) async {
    initCalls++;
    lastClientId = clientId;
    lastServerClientId = serverClientId;
    if (initError != null) {
      throw initError!;
    }
  }

  @override
  Future<GoogleAuthUser> authenticate({
    List<String> scopeHint = const <String>[],
  }) async {
    authenticateCalls++;
    if (authenticateError != null) {
      throw authenticateError!;
    }
    return userToReturn;
  }

  @override
  Future<String?> authorizationForScopes(
    List<String> scopes, {
    GoogleAuthUser? account,
  }) async {
    requestedSilentScopes.add(List<String>.from(scopes));
    if (silentAuthError != null) {
      throw silentAuthError!;
    }
    return silentTokenToReturn;
  }

  @override
  Future<String> authorizeScopes(
    List<String> scopes, {
    GoogleAuthUser? account,
  }) async {
    requestedInteractiveScopes.add(List<String>.from(scopes));
    return interactiveTokenToReturn;
  }

  @override
  Future<void> clearAuthorizationToken({
    required String accessToken,
    GoogleAuthUser? account,
  }) async {
    clearedTokens.add(accessToken);
  }

  @override
  Future<void> signOut() async {
    signOutCalls++;
    if (signOutError != null) {
      throw signOutError!;
    }
  }
}

void main() {
  late _FakeGoogleSignInAdapter adapter;
  late _FakeAppLogger logger;
  late GoogleAuthService authService;

  setUp(() {
    adapter = _FakeGoogleSignInAdapter();
    logger = _FakeAppLogger();
    authService = GoogleAuthService(adapter: adapter, logger: logger);
  });

  group('GoogleAuthService', () {
    test('requests only drive.appdata scope during signIn and silent auth', () async {
      adapter.silentTokenToReturn = null;

      final user = await authService.signIn();

      expect(user.email, 'tailor@example.com');
      expect(user.photoUrl, 'https://example.com/avatar.png');
      expect(authService.currentUser, user);
      expect(adapter.initCalls, 1);
      expect(adapter.lastServerClientId, GoogleAuthConfig.serverClientId);
      expect(adapter.authenticateCalls, 1);
      expect(
        adapter.requestedSilentScopes.single,
        ['https://www.googleapis.com/auth/drive.appdata'],
      );
      expect(
        adapter.requestedInteractiveScopes.single,
        ['https://www.googleapis.com/auth/drive.appdata'],
      );
    });

    test('skips interactive authorizeScopes when silent auth already has token', () async {
      adapter.silentTokenToReturn = 'existing-token';

      await authService.signIn();

      expect(adapter.requestedSilentScopes, hasLength(1));
      expect(adapter.requestedInteractiveScopes, isEmpty);
    });

    test('getAccessToken returns token silently and initializes once', () async {
      adapter.silentTokenToReturn = 'silent-access-token';

      final first = await authService.getAccessToken();
      final second = await authService.getAccessToken();

      expect(first, 'silent-access-token');
      expect(second, 'silent-access-token');
      expect(adapter.initCalls, 1);
    });

    test('getAccessToken throws AuthRequired when authorizationForScopes returns null', () async {
      adapter.silentTokenToReturn = null;

      await expectLater(
        authService.getAccessToken(),
        throwsA(isA<AuthRequired>()),
      );
    });

    test('maps GoogleSignInException to AuthRequired', () async {
      adapter.authenticateError = const GoogleSignInException(
        code: GoogleSignInExceptionCode.canceled,
        description: 'User closed dialog',
      );

      await expectLater(
        authService.signIn(),
        throwsA(
          isA<AuthRequired>().having(
            (e) => e.message,
            'message',
            contains('cancelled'),
          ),
        ),
      );
    });

    test('maps SocketException and TimeoutException to NetworkFailure', () async {
      adapter.silentAuthError = const SocketException('No route to host');
      await expectLater(
        authService.getAccessToken(),
        throwsA(isA<NetworkFailure>()),
      );

      adapter.silentAuthError = TimeoutException('Timed out');
      await expectLater(
        authService.getAccessToken(),
        throwsA(isA<NetworkFailure>()),
      );
    });

    test('signOut clears currentUser and delegates to adapter', () async {
      adapter.silentTokenToReturn = 'token';
      await authService.signIn();
      expect(authService.currentUser, isNotNull);

      await authService.signOut();
      expect(authService.currentUser, isNull);
      expect(adapter.signOutCalls, 1);
    });

    test('invalidateAccessToken delegates to adapter', () async {
      await authService.invalidateAccessToken('stale-token');
      expect(adapter.clearedTokens, ['stale-token']);
    });

    test('retries initialization after an initialization failure', () async {
      adapter.initError = const SocketException('Offline during init');
      await expectLater(
        authService.getAccessToken(),
        throwsA(isA<NetworkFailure>()),
      );

      adapter.initError = null;
      adapter.silentTokenToReturn = 'recovered-token';
      expect(await authService.getAccessToken(), 'recovered-token');
      expect(adapter.initCalls, 2);
    });
  });
}
