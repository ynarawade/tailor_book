import 'dart:async';
import 'dart:io';

import 'package:google_sign_in/google_sign_in.dart';

import '../core/config/google_auth_config.dart';
import '../core/utils/app_logger.dart';
import 'backup_failures.dart';

/// Immutable representation of a signed-in Google user.
class GoogleAuthUser {
  /// Stable Google user ID.
  final String id;

  /// User's email address.
  final String email;

  /// Optional user display name.
  final String? displayName;

  /// Optional profile picture URL returned by Google Sign-In.
  final String? photoUrl;

  /// Creates a [GoogleAuthUser].
  const GoogleAuthUser({
    required this.id,
    required this.email,
    this.displayName,
    this.photoUrl,
  });

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is GoogleAuthUser &&
        other.id == id &&
        other.email == email &&
        other.displayName == displayName &&
        other.photoUrl == photoUrl;
  }

  @override
  int get hashCode => Object.hash(id, email, displayName, photoUrl);

  @override
  String toString() =>
      'GoogleAuthUser(id: $id, email: $email, displayName: $displayName, photoUrl: $photoUrl)';
}

/// Provides OAuth2 access tokens for Drive backup requests without prompting.
abstract interface class AccessTokenProvider {
  /// Returns a valid access token silently, or throws [AuthRequired].
  Future<String> getAccessToken();

  /// Evicts an invalidated [accessToken] from local authorization caches.
  Future<void> invalidateAccessToken(String accessToken);
}

/// Interactive sign-in and sign-out contract for Google Drive backup.
abstract interface class DriveAuthService {
  /// Interactively signs in a Google account and grants Drive appData scope.
  Future<GoogleAuthUser> signIn();

  /// Signs out the currently linked Google account.
  Future<void> signOut();
}

/// Adapter around `google_sign_in` 7.x so [GoogleAuthService] stays testable.
abstract interface class GoogleSignInAdapter {
  /// Initializes the underlying Google Sign-In SDK.
  Future<void> initialize({String? clientId, String? serverClientId});

  /// Runs interactive authentication via `GoogleSignIn.authenticate`.
  Future<GoogleAuthUser> authenticate({List<String> scopeHint});

  /// Checks silent authorization via `authorizationClient.authorizationForScopes`.
  ///
  /// Returns `null` if user interaction is required.
  Future<String?> authorizationForScopes(
    List<String> scopes, {
    GoogleAuthUser? account,
  });

  /// Prompts the user to grant [scopes] via `authorizationClient.authorizeScopes`.
  Future<String> authorizeScopes(
    List<String> scopes, {
    GoogleAuthUser? account,
  });

  /// Clears a cached invalid [accessToken].
  Future<void> clearAuthorizationToken({
    required String accessToken,
    GoogleAuthUser? account,
  });

  /// Signs out the active Google user.
  Future<void> signOut();
}

/// Default [GoogleSignInAdapter] backed by `package:google_sign_in` 7.x.
class PluginGoogleSignInAdapter implements GoogleSignInAdapter {
  final GoogleSignIn _googleSignIn;
  GoogleSignInAccount? _lastAccount;

  /// Creates a [PluginGoogleSignInAdapter].
  PluginGoogleSignInAdapter({GoogleSignIn? googleSignIn})
      : _googleSignIn = googleSignIn ?? GoogleSignIn.instance;

  @override
  Future<void> initialize({String? clientId, String? serverClientId}) {
    return _googleSignIn.initialize(
      clientId: clientId,
      serverClientId: serverClientId,
    );
  }

  @override
  Future<GoogleAuthUser> authenticate({
    List<String> scopeHint = const <String>[],
  }) async {
    final account = await _googleSignIn.authenticate(scopeHint: scopeHint);
    _lastAccount = account;
    return GoogleAuthUser(
      id: account.id,
      email: account.email,
      displayName: account.displayName,
      photoUrl: account.photoUrl,
    );
  }

  @override
  Future<String?> authorizationForScopes(
    List<String> scopes, {
    GoogleAuthUser? account,
  }) async {
    final client = _authorizationClientFor(account);
    final authorization = await client.authorizationForScopes(scopes);
    return authorization?.accessToken;
  }

  @override
  Future<String> authorizeScopes(
    List<String> scopes, {
    GoogleAuthUser? account,
  }) async {
    final client = _authorizationClientFor(account);
    final authorization = await client.authorizeScopes(scopes);
    return authorization.accessToken;
  }

  @override
  Future<void> clearAuthorizationToken({
    required String accessToken,
    GoogleAuthUser? account,
  }) {
    final client = _authorizationClientFor(account);
    return client.clearAuthorizationToken(accessToken: accessToken);
  }

  @override
  Future<void> signOut() async {
    _lastAccount = null;
    await _googleSignIn.signOut();
  }

  GoogleSignInAuthorizationClient _authorizationClientFor(
    GoogleAuthUser? account,
  ) {
    final cached = _lastAccount;
    if (account != null && cached != null && cached.id == account.id) {
      return cached.authorizationClient;
    }
    return _googleSignIn.authorizationClient;
  }
}

/// Manages Google Sign-In and Drive `appDataFolder` scope authorization using
/// the `google_sign_in` 7.x API.
class GoogleAuthService implements AccessTokenProvider, DriveAuthService {
  /// Exclusive Drive scope used by Atelier (app-private `appDataFolder` only).
  static const String driveAppDataScope =
      'https://www.googleapis.com/auth/drive.appdata';

  /// Unmodifiable list of required OAuth scopes.
  static const List<String> scopes = <String>[driveAppDataScope];

  final GoogleSignInAdapter _adapter;
  final String? _clientId;
  final String? _serverClientId;
  final AppLogger _logger;

  Future<void>? _initFuture;
  GoogleAuthUser? _currentUser;

  /// Creates a [GoogleAuthService].
  GoogleAuthService({
    GoogleSignInAdapter? adapter,
    String? clientId,
    String? serverClientId = GoogleAuthConfig.serverClientId,
    AppLogger logger = const DebugAppLogger(),
  })  : _adapter = adapter ?? PluginGoogleSignInAdapter(),
        _clientId = clientId,
        _serverClientId = serverClientId,
        _logger = logger;

  /// Returns the currently authenticated user from this session, if any.
  GoogleAuthUser? get currentUser => _currentUser;

  /// Interactively signs in the user and ensures [driveAppDataScope] is granted.
  @override
  Future<GoogleAuthUser> signIn() async {
    try {
      await _ensureInitialized();
      final user = await _adapter.authenticate(scopeHint: scopes);
      final existingToken = await _adapter.authorizationForScopes(
        scopes,
        account: user,
      );
      if (existingToken == null || existingToken.isEmpty) {
        await _adapter.authorizeScopes(scopes, account: user);
      }
      _currentUser = user;
      return user;
    } on BackupFailure {
      rethrow;
    } on GoogleSignInException catch (error, stackTrace) {
      _logger.error('Google sign-in failed', error, stackTrace);
      throw AuthRequired(_describeGoogleSignInException(error), error);
    } on SocketException catch (error, stackTrace) {
      _logger.error('Network error during sign-in', error, stackTrace);
      throw NetworkFailure('Network error during Google sign-in.', cause: error);
    } on TimeoutException catch (error, stackTrace) {
      _logger.error('Timeout during sign-in', error, stackTrace);
      throw NetworkFailure('Google sign-in timed out.', cause: error);
    }
  }

  /// Signs out the current Google account and clears cached session state.
  @override
  Future<void> signOut() async {
    try {
      await _ensureInitialized();
      _currentUser = null;
      await _adapter.signOut();
    } on GoogleSignInException catch (error, stackTrace) {
      _logger.error('Google sign-out failed', error, stackTrace);
      throw AuthRequired('Failed to sign out of Google account.', error);
    } on SocketException catch (error, stackTrace) {
      _logger.error('Network error during sign-out', error, stackTrace);
      throw NetworkFailure('Network error during Google sign-out.', cause: error);
    } on TimeoutException catch (error, stackTrace) {
      _logger.error('Timeout during sign-out', error, stackTrace);
      throw NetworkFailure('Google sign-out timed out.', cause: error);
    }
  }

  /// Silently retrieves an access token for [driveAppDataScope].
  ///
  /// Throws [AuthRequired] when `authorizationForScopes` returns `null` or
  /// authorization fails without user interaction.
  @override
  Future<String> getAccessToken() async {
    try {
      await _ensureInitialized();
      final token = await _adapter.authorizationForScopes(
        scopes,
        account: _currentUser,
      );
      if (token == null || token.isEmpty) {
        throw const AuthRequired(
          'Google Drive authorization required. Please sign in again.',
        );
      }
      return token;
    } on BackupFailure {
      rethrow;
    } on GoogleSignInException catch (error, stackTrace) {
      _logger.error('Silent Drive authorization failed', error, stackTrace);
      throw AuthRequired(_describeGoogleSignInException(error), error);
    } on SocketException catch (error, stackTrace) {
      _logger.error('Network error during silent auth', error, stackTrace);
      throw NetworkFailure(
        'Network error while refreshing Drive authorization.',
        cause: error,
      );
    } on TimeoutException catch (error, stackTrace) {
      _logger.error('Timeout during silent auth', error, stackTrace);
      throw NetworkFailure(
        'Timed out while refreshing Drive authorization.',
        cause: error,
      );
    }
  }

  @override
  Future<void> invalidateAccessToken(String accessToken) async {
    await _ensureInitialized();
    await _adapter.clearAuthorizationToken(
      accessToken: accessToken,
      account: _currentUser,
    );
  }

  Future<void> _ensureInitialized() async {
    final existing = _initFuture;
    if (existing != null) {
      return existing;
    }
    final future = _adapter.initialize(
      clientId: _clientId,
      serverClientId: _serverClientId,
    );
    _initFuture = future;
    try {
      await future;
    } catch (_) {
      _initFuture = null;
      rethrow;
    }
  }

  String _describeGoogleSignInException(GoogleSignInException error) {
    return switch (error.code) {
      GoogleSignInExceptionCode.canceled => 'Google sign-in was cancelled.',
      GoogleSignInExceptionCode.interrupted =>
        'Google sign-in was interrupted.',
      GoogleSignInExceptionCode.uiUnavailable =>
        'Google sign-in UI is currently unavailable.',
      GoogleSignInExceptionCode.userMismatch =>
        'Signed-in Google account does not match the active user.',
      GoogleSignInExceptionCode.clientConfigurationError ||
      GoogleSignInExceptionCode.providerConfigurationError =>
        error.description ?? 'Google Sign-In is not configured properly.',
      GoogleSignInExceptionCode.unknownError =>
        error.description ?? 'Google Sign-In authorization failed.',
    };
  }
}
