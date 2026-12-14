import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../core/utils/app_logger.dart';
import 'backup_failures.dart';
import 'backup_storage.dart';
import 'drive_http_client.dart';
import 'google_auth_service.dart';

/// Google Drive REST v3 implementation of [BackupStorage] scoped strictly to
/// `appDataFolder`, using streaming uploads/downloads and a `name -> fileId` cache.
class DriveBackupStorage implements BackupStorage {
  static const String _apiHost = 'www.googleapis.com';
  static const String _filesPath = '/drive/v3/files';
  static const String _uploadFilesPath = '/upload/drive/v3/files';
  static const String _appDataSpace = 'appDataFolder';

  final AccessTokenProvider _tokenProvider;
  final DriveHttpClient _httpClient;
  final AppLogger _logger;
  final Map<String, String> _fileIdCache = <String, String>{};

  /// Creates a [DriveBackupStorage].
  DriveBackupStorage({
    required AccessTokenProvider tokenProvider,
    DriveHttpClient? httpClient,
    AppLogger logger = const DebugAppLogger(),
  })  : _tokenProvider = tokenProvider,
        _httpClient = httpClient ?? IoDriveHttpClient(),
        _logger = logger;

  /// Read-only view of cached `name -> Drive fileId` mappings.
  Map<String, String> get cachedFileIds => Map.unmodifiable(_fileIdCache);

  @override
  Future<void> upload(String name, Stream<List<int>> stream, int length) async {
    final session = await _initiateResumableUpload(name: name, length: length);
    final uploadUri = Uri.parse(session.location);

    final response = await _sendStreamSafely(
      DriveHttpRequest(
        method: 'PUT',
        uri: uploadUri,
        headers: {
          HttpHeaders.authorizationHeader: 'Bearer ${session.accessToken}',
          HttpHeaders.contentTypeHeader: 'application/octet-stream',
          HttpHeaders.contentLengthHeader: length.toString(),
        },
        bodyStream: stream,
        contentLength: length,
      ),
    );

    if (response.statusCode == HttpStatus.unauthorized) {
      await _drainStream(response.bodyStream);
      await _tokenProvider.invalidateAccessToken(session.accessToken);
      throw const AuthRequired(
        'Google Drive authorization expired during upload.',
      );
    }

    if (!_isSuccess(response.statusCode)) {
      throw await _mapErrorResponse(response);
    }

    final bodyText = await _readStreamAsString(response.bodyStream);
    if (bodyText.isNotEmpty) {
      final decoded = jsonDecode(bodyText) as Map<String, dynamic>;
      final uploadedId = decoded['id'] as String?;
      if (uploadedId != null && uploadedId.isNotEmpty) {
        _fileIdCache[name] = uploadedId;
      }
    }
  }

  @override
  Future<Stream<List<int>>> download(String name) async {
    final hadCachedId = _fileIdCache.containsKey(name);
    var fileId = await _resolveFileId(name);
    if (fileId == null) {
      throw BackupFileNotFoundException(name);
    }

    var response = await _sendAuthorizedRequest(
      (token) => DriveHttpRequest(
        method: 'GET',
        uri: Uri.https(_apiHost, '$_filesPath/$fileId', {'alt': 'media'}),
        headers: {HttpHeaders.authorizationHeader: 'Bearer $token'},
      ),
    );

    if (response.statusCode == HttpStatus.notFound && hadCachedId) {
      await _drainStream(response.bodyStream);
      _fileIdCache.remove(name);
      fileId = await _resolveFileId(name);
      if (fileId == null) {
        throw BackupFileNotFoundException(name);
      }
      response = await _sendAuthorizedRequest(
        (token) => DriveHttpRequest(
          method: 'GET',
          uri: Uri.https(_apiHost, '$_filesPath/$fileId', {'alt': 'media'}),
          headers: {HttpHeaders.authorizationHeader: 'Bearer $token'},
        ),
      );
    }

    if (response.statusCode == HttpStatus.notFound) {
      await _drainStream(response.bodyStream);
      _fileIdCache.remove(name);
      throw BackupFileNotFoundException(name);
    }

    if (!_isSuccess(response.statusCode)) {
      throw await _mapErrorResponse(response);
    }

    return response.bodyStream;
  }

  @override
  Future<List<String>> list() async {
    final names = <String>[];
    final refreshedCache = <String, String>{};
    String? pageToken;

    do {
      final queryParams = <String, String>{
        'spaces': _appDataSpace,
        'q': 'trashed = false',
        'fields': 'nextPageToken,files(id,name)',
        'pageSize': '1000',
        if (pageToken != null) 'pageToken': pageToken,
      };

      final response = await _sendAuthorizedRequest(
        (token) => DriveHttpRequest(
          method: 'GET',
          uri: Uri.https(_apiHost, _filesPath, queryParams),
          headers: {HttpHeaders.authorizationHeader: 'Bearer $token'},
        ),
      );

      if (!_isSuccess(response.statusCode)) {
        throw await _mapErrorResponse(response);
      }

      final body = await _readStreamAsString(response.bodyStream);
      final decoded = jsonDecode(body) as Map<String, dynamic>;
      final files = decoded['files'] as List<dynamic>? ?? const <dynamic>[];

      for (final rawFile in files) {
        final file = rawFile as Map<String, dynamic>;
        final id = file['id'] as String?;
        final name = file['name'] as String?;
        if (id != null && name != null) {
          refreshedCache[name] = id;
          names.add(name);
        }
      }

      pageToken = decoded['nextPageToken'] as String?;
    } while (pageToken != null && pageToken.isNotEmpty);

    _fileIdCache
      ..clear()
      ..addAll(refreshedCache);

    return names;
  }

  @override
  Future<void> delete(String name) async {
    final fileId = await _resolveFileId(name);
    if (fileId == null) {
      return;
    }

    final response = await _sendAuthorizedRequest(
      (token) => DriveHttpRequest(
        method: 'DELETE',
        uri: Uri.https(_apiHost, '$_filesPath/$fileId'),
        headers: {HttpHeaders.authorizationHeader: 'Bearer $token'},
      ),
    );

    _fileIdCache.remove(name);

    if (response.statusCode == HttpStatus.notFound) {
      await _drainStream(response.bodyStream);
      return;
    }

    if (!_isSuccess(response.statusCode)) {
      throw await _mapErrorResponse(response);
    }

    await _drainStream(response.bodyStream);
  }

  @override
  Future<bool> exists(String name) async {
    return (await _resolveFileId(name)) != null;
  }

  /// Releases underlying HTTP client resources.
  void dispose() {
    _httpClient.close();
  }

  Future<String?> _resolveFileId(String name) async {
    final cached = _fileIdCache[name];
    if (cached != null) {
      return cached;
    }

    final escapedName = name.replaceAll(r'\', r'\\').replaceAll("'", r"\'");
    final response = await _sendAuthorizedRequest(
      (token) => DriveHttpRequest(
        method: 'GET',
        uri: Uri.https(_apiHost, _filesPath, {
          'spaces': _appDataSpace,
          'q': "name = '$escapedName' and trashed = false",
          'fields': 'files(id,name)',
          'pageSize': '10',
        }),
        headers: {HttpHeaders.authorizationHeader: 'Bearer $token'},
      ),
    );

    if (!_isSuccess(response.statusCode)) {
      throw await _mapErrorResponse(response);
    }

    final body = await _readStreamAsString(response.bodyStream);
    final decoded = jsonDecode(body) as Map<String, dynamic>;
    final files = decoded['files'] as List<dynamic>? ?? const <dynamic>[];
    if (files.isEmpty) {
      return null;
    }

    final first = files.first as Map<String, dynamic>;
    final id = first['id'] as String?;
    if (id != null) {
      _fileIdCache[name] = id;
    }
    return id;
  }

  Future<_UploadSession> _initiateResumableUpload({
    required String name,
    required int length,
  }) async {
    var existingId = await _resolveFileId(name);
    var result = await _sendUploadInitRequest(
      name: name,
      length: length,
      existingId: existingId,
    );

    if (result.response.statusCode == HttpStatus.notFound &&
        existingId != null) {
      await _drainStream(result.response.bodyStream);
      _fileIdCache.remove(name);
      existingId = null;
      result = await _sendUploadInitRequest(
        name: name,
        length: length,
        existingId: null,
      );
    }

    if (!_isSuccess(result.response.statusCode)) {
      throw await _mapErrorResponse(result.response);
    }

    await _drainStream(result.response.bodyStream);
    final location = result.response.headers['location'];
    if (location == null || location.isEmpty) {
      throw const NetworkFailure(
        'Drive upload session response missing Location header.',
      );
    }

    return _UploadSession(
      location: location,
      accessToken: result.accessToken,
    );
  }

  Future<_AuthorizedResponse> _sendUploadInitRequest({
    required String name,
    required int length,
    required String? existingId,
  }) {
    final isUpdate = existingId != null;
    final metadata = jsonEncode(
      isUpdate
          ? <String, dynamic>{'name': name}
          : <String, dynamic>{
              'name': name,
              'parents': <String>[_appDataSpace],
            },
    );
    final metadataBytes = utf8.encode(metadata);

    return _sendAuthorizedRequestWithToken(
      (token) => DriveHttpRequest(
        method: isUpdate ? 'PATCH' : 'POST',
        uri: Uri.https(
          _apiHost,
          isUpdate ? '$_uploadFilesPath/$existingId' : _uploadFilesPath,
          const {'uploadType': 'resumable', 'fields': 'id,name'},
        ),
        headers: {
          HttpHeaders.authorizationHeader: 'Bearer $token',
          HttpHeaders.contentTypeHeader: 'application/json; charset=UTF-8',
          HttpHeaders.contentLengthHeader: metadataBytes.length.toString(),
          'X-Upload-Content-Type': 'application/octet-stream',
          'X-Upload-Content-Length': length.toString(),
        },
        bodyStream: Stream<List<int>>.value(metadataBytes),
        contentLength: metadataBytes.length,
      ),
    );
  }

  Future<DriveHttpResponse> _sendAuthorizedRequest(
    DriveHttpRequest Function(String token) buildRequest,
  ) async {
    final result = await _sendAuthorizedRequestWithToken(buildRequest);
    return result.response;
  }

  Future<_AuthorizedResponse> _sendAuthorizedRequestWithToken(
    DriveHttpRequest Function(String token) buildRequest,
  ) async {
    var token = await _tokenProvider.getAccessToken();
    var response = await _sendStreamSafely(buildRequest(token));

    if (response.statusCode == HttpStatus.unauthorized) {
      await _drainStream(response.bodyStream);
      await _tokenProvider.invalidateAccessToken(token);

      final refreshedToken = await _tokenProvider.getAccessToken();
      if (refreshedToken == token) {
        throw const AuthRequired(
          'Google Drive authorization expired or was revoked.',
        );
      }

      token = refreshedToken;
      response = await _sendStreamSafely(buildRequest(token));
      if (response.statusCode == HttpStatus.unauthorized) {
        await _drainStream(response.bodyStream);
        throw const AuthRequired(
          'Google Drive authorization rejected after refresh.',
        );
      }
    }

    return _AuthorizedResponse(response: response, accessToken: token);
  }

  Future<DriveHttpResponse> _sendStreamSafely(DriveHttpRequest request) async {
    try {
      return await _httpClient.send(request);
    } on BackupFailure {
      rethrow;
    } on SocketException catch (error, stackTrace) {
      _logger.error('Socket error during Drive request', error, stackTrace);
      throw NetworkFailure(
        'No internet connection while contacting Google Drive.',
        cause: error,
      );
    } on TimeoutException catch (error, stackTrace) {
      _logger.error('Timeout during Drive request', error, stackTrace);
      throw NetworkFailure('Google Drive request timed out.', cause: error);
    } on HttpException catch (error, stackTrace) {
      _logger.error('HTTP error during Drive request', error, stackTrace);
      throw NetworkFailure(
        'HTTP transport error contacting Google Drive.',
        cause: error,
      );
    } on HandshakeException catch (error, stackTrace) {
      _logger.error('TLS handshake error during Drive request', error, stackTrace);
      throw NetworkFailure(
        'Secure connection to Google Drive failed.',
        cause: error,
      );
    } on OSError catch (error, stackTrace) {
      _logger.error('OS error during Drive request', error, stackTrace);
      throw NetworkFailure('Network error contacting Google Drive.', cause: error);
    }
  }

  Future<BackupFailure> _mapErrorResponse(DriveHttpResponse response) async {
    final body = await _readStreamAsString(response.bodyStream);
    final parsed = _parseDriveError(body);
    final message = parsed.message ??
        'Google Drive request failed with HTTP ${response.statusCode}.';
    final reason = parsed.reason;

    if (response.statusCode == HttpStatus.unauthorized) {
      return AuthRequired(message);
    }

    if (response.statusCode == HttpStatus.insufficientStorage) {
      return StorageFull(message);
    }

    if (response.statusCode == HttpStatus.forbidden) {
      if (reason == 'storageQuotaExceeded' || reason == 'quotaExceeded') {
        return StorageFull(message);
      }
      if (reason == 'insufficientPermissions' || reason == 'authError') {
        return AuthRequired(message);
      }
      return NetworkFailure(message, statusCode: response.statusCode);
    }

    return NetworkFailure(message, statusCode: response.statusCode);
  }

  _DriveApiError _parseDriveError(String body) {
    if (body.isEmpty) {
      return const _DriveApiError();
    }
    try {
      final decoded = jsonDecode(body);
      if (decoded is! Map<String, dynamic>) {
        return const _DriveApiError();
      }
      final error = decoded['error'];
      if (error is! Map<String, dynamic>) {
        return const _DriveApiError();
      }
      final message = error['message'] as String?;
      String? reason;
      final errors = error['errors'];
      if (errors is List<dynamic> && errors.isNotEmpty) {
        final first = errors.first;
        if (first is Map<String, dynamic>) {
          reason = first['reason'] as String?;
        }
      }
      return _DriveApiError(message: message, reason: reason);
    } catch (_) {
      return const _DriveApiError();
    }
  }

  bool _isSuccess(int statusCode) => statusCode >= 200 && statusCode < 300;

  Future<String> _readStreamAsString(Stream<List<int>> stream) async {
    final bytes = <int>[];
    await for (final chunk in stream) {
      bytes.addAll(chunk);
    }
    return utf8.decode(bytes, allowMalformed: true);
  }

  Future<void> _drainStream(Stream<List<int>> stream) async {
    await stream.drain<void>();
  }
}

class _UploadSession {
  final String location;
  final String accessToken;

  const _UploadSession({
    required this.location,
    required this.accessToken,
  });
}

class _AuthorizedResponse {
  final DriveHttpResponse response;
  final String accessToken;

  const _AuthorizedResponse({
    required this.response,
    required this.accessToken,
  });
}

class _DriveApiError {
  final String? message;
  final String? reason;

  const _DriveApiError({this.message, this.reason});
}
