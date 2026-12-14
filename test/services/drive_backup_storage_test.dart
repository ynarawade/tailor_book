import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:atelier/core/utils/app_logger.dart';
import 'package:atelier/services/backup_failures.dart';
import 'package:atelier/services/drive_backup_storage.dart';
import 'package:atelier/services/drive_http_client.dart';
import 'package:atelier/services/google_auth_service.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeAppLogger implements AppLogger {
  @override
  void debug(String message) {}

  @override
  void error(String message, [Object? error, StackTrace? stackTrace]) {}
}

class _FakeAccessTokenProvider implements AccessTokenProvider {
  final List<String> tokens;
  final List<String> invalidatedTokens = <String>[];
  Object? errorToThrow;
  int _index = 0;

  _FakeAccessTokenProvider([this.tokens = const ['token-1']]);

  @override
  Future<String> getAccessToken() async {
    if (errorToThrow != null) {
      throw errorToThrow!;
    }
    if (_index >= tokens.length) {
      return tokens.last;
    }
    return tokens[_index++];
  }

  @override
  Future<void> invalidateAccessToken(String accessToken) async {
    invalidatedTokens.add(accessToken);
  }
}

class _RecordedRequest {
  final String method;
  final Uri uri;
  final Map<String, String> headers;
  final List<int> bodyBytes;

  const _RecordedRequest({
    required this.method,
    required this.uri,
    required this.headers,
    required this.bodyBytes,
  });
}

class _FakeDriveHttpClient implements DriveHttpClient {
  final List<_RecordedRequest> requests = <_RecordedRequest>[];
  final Future<DriveHttpResponse> Function(_RecordedRequest request) _handler;
  bool closed = false;

  _FakeDriveHttpClient(this._handler);

  @override
  Future<DriveHttpResponse> send(DriveHttpRequest request) async {
    final bodyBytes = <int>[];
    if (request.bodyStream != null) {
      await for (final chunk in request.bodyStream!) {
        bodyBytes.addAll(chunk);
      }
    }
    final recorded = _RecordedRequest(
      method: request.method,
      uri: request.uri,
      headers: Map<String, String>.from(request.headers),
      bodyBytes: bodyBytes,
    );
    requests.add(recorded);
    return _handler(recorded);
  }

  @override
  void close({bool force = false}) {
    closed = true;
  }
}

DriveHttpResponse _jsonResponse(
  int statusCode,
  Map<String, dynamic> body, {
  Map<String, String> headers = const <String, String>{},
}) {
  return DriveHttpResponse(
    statusCode: statusCode,
    headers: headers,
    bodyStream: Stream<List<int>>.value(utf8.encode(jsonEncode(body))),
  );
}

void main() {
  late _FakeAccessTokenProvider tokenProvider;
  late _FakeAppLogger logger;

  setUp(() {
    tokenProvider = _FakeAccessTokenProvider();
    logger = _FakeAppLogger();
  });

  group('DriveBackupStorage operations and caching', () {
    test('list paginates appDataFolder, returns names, and populates cache', () async {
      final client = _FakeDriveHttpClient((req) async {
        expect(req.method, 'GET');
        expect(req.uri.path, '/drive/v3/files');
        expect(req.uri.queryParameters['spaces'], 'appDataFolder');
        expect(req.headers['authorization'], 'Bearer token-1');

        if (req.uri.queryParameters['pageToken'] == null) {
          return _jsonResponse(200, {
            'nextPageToken': 'page-2',
            'files': [
              {'id': 'id-1', 'name': 'manifest.json'},
            ],
          });
        }
        return _jsonResponse(200, {
          'files': [
            {'id': 'id-2', 'name': 'customers.db'},
          ],
        });
      });

      final storage = DriveBackupStorage(
        tokenProvider: tokenProvider,
        httpClient: client,
        logger: logger,
      );

      final names = await storage.list();
      expect(names, ['manifest.json', 'customers.db']);
      expect(storage.cachedFileIds, {
        'manifest.json': 'id-1',
        'customers.db': 'id-2',
      });

      // exists() hits the cache without extra HTTP calls
      expect(await storage.exists('manifest.json'), isTrue);
      expect(client.requests, hasLength(2));
    });

    test('upload streams bytes via resumable session and updates existing cached file', () async {
      final client = _FakeDriveHttpClient((req) async {
        if (req.method == 'GET') {
          return _jsonResponse(200, {'files': []});
        }
        if (req.method == 'POST') {
          expect(req.uri.path, '/upload/drive/v3/files');
          expect(req.uri.queryParameters['uploadType'], 'resumable');
          final meta = jsonDecode(utf8.decode(req.bodyBytes)) as Map<String, dynamic>;
          expect(meta['name'], 'backup.zip');
          expect(meta['parents'], ['appDataFolder']);
          expect(req.headers['X-Upload-Content-Length'], '11');
          return DriveHttpResponse(
            statusCode: 200,
            headers: const {'location': 'https://www.googleapis.com/upload/session/1'},
            bodyStream: const Stream<List<int>>.empty(),
          );
        }
        if (req.method == 'PATCH') {
          expect(req.uri.path, '/upload/drive/v3/files/drive-id-99');
          return DriveHttpResponse(
            statusCode: 200,
            headers: const {'location': 'https://www.googleapis.com/upload/session/2'},
            bodyStream: const Stream<List<int>>.empty(),
          );
        }
        if (req.method == 'PUT') {
          expect(req.headers['content-length'], req.bodyBytes.length.toString());
          return _jsonResponse(200, {'id': 'drive-id-99', 'name': 'backup.zip'});
        }
        fail('Unexpected request: ${req.method} ${req.uri}');
      });

      final storage = DriveBackupStorage(
        tokenProvider: tokenProvider,
        httpClient: client,
        logger: logger,
      );

      final payload = utf8.encode('hello world');
      await storage.upload(
        'backup.zip',
        Stream<List<int>>.fromIterable([payload.sublist(0, 5), payload.sublist(5)]),
        payload.length,
      );

      expect(storage.cachedFileIds['backup.zip'], 'drive-id-99');

      // Second upload uses cached id via PATCH without a lookup GET
      final payload2 = utf8.encode('updated');
      await storage.upload(
        'backup.zip',
        Stream<List<int>>.value(payload2),
        payload2.length,
      );

      final methods = client.requests.map((r) => r.method).toList();
      expect(methods, ['GET', 'POST', 'PUT', 'PATCH', 'PUT']);
    });

    test('download streams file bytes and recovers from stale cached fileId', () async {
      var lookupCount = 0;
      final client = _FakeDriveHttpClient((req) async {
        if (req.method == 'GET' && req.uri.path == '/drive/v3/files') {
          lookupCount++;
          return _jsonResponse(200, {
            'files': [
              {'id': 'fresh-id-$lookupCount', 'name': 'snapshot.json'},
            ],
          });
        }
        if (req.method == 'GET' && req.uri.path == '/drive/v3/files/stale-id') {
          return _jsonResponse(404, {
            'error': {'code': 404, 'message': 'File not found'},
          });
        }
        if (req.method == 'GET' && req.uri.path == '/drive/v3/files/fresh-id-1') {
          return DriveHttpResponse(
            statusCode: 200,
            headers: const {},
            bodyStream: Stream<List<int>>.fromIterable([
              utf8.encode('chunk1-'),
              utf8.encode('chunk2'),
            ]),
          );
        }
        fail('Unexpected request: ${req.method} ${req.uri}');
      });

      // Seed stale cache via list()
      final staleClient = _FakeDriveHttpClient((req) async {
        return _jsonResponse(200, {
          'files': [
            {'id': 'stale-id', 'name': 'snapshot.json'},
          ],
        });
      });
      final seededStorage = DriveBackupStorage(
        tokenProvider: tokenProvider,
        httpClient: _DelegatingClient((req) {
          if (req.uri.path == '/drive/v3/files' &&
              req.uri.queryParameters['q'] == 'trashed = false') {
            return staleClient.send(req);
          }
          return client.send(req);
        }),
        logger: logger,
      );

      await seededStorage.list();
      final stream = await seededStorage.download('snapshot.json');
      final content = await utf8.decodeStream(stream);

      expect(content, 'chunk1-chunk2');
      expect(seededStorage.cachedFileIds['snapshot.json'], 'fresh-id-1');
    });

    test('download throws BackupFileNotFoundException when file does not exist', () async {
      final client = _FakeDriveHttpClient(
        (_) async => _jsonResponse(200, {'files': []}),
      );
      final storage = DriveBackupStorage(
        tokenProvider: tokenProvider,
        httpClient: client,
        logger: logger,
      );

      await expectLater(
        storage.download('missing.json'),
        throwsA(isA<BackupFileNotFoundException>()),
      );
    });

    test('delete removes file and evicts cache entry; missing file is a no-op', () async {
      final client = _FakeDriveHttpClient((req) async {
        if (req.method == 'GET') {
          return _jsonResponse(200, {
            'files': [
              {'id': 'del-id', 'name': 'old.zip'},
            ],
          });
        }
        if (req.method == 'DELETE') {
          expect(req.uri.path, '/drive/v3/files/del-id');
          return DriveHttpResponse(
            statusCode: 204,
            headers: const {},
            bodyStream: const Stream<List<int>>.empty(),
          );
        }
        fail('Unexpected request: ${req.method}');
      });

      final storage = DriveBackupStorage(
        tokenProvider: tokenProvider,
        httpClient: client,
        logger: logger,
      );

      await storage.delete('old.zip');
      expect(storage.cachedFileIds, isEmpty);
    });
  });

  group('DriveBackupStorage error mapping', () {
    test('maps HTTP 401 to AuthRequired and invalidates stale token', () async {
      final client = _FakeDriveHttpClient(
        (_) async => _jsonResponse(401, {
          'error': {'code': 401, 'message': 'Invalid Credentials'},
        }),
      );
      final storage = DriveBackupStorage(
        tokenProvider: tokenProvider,
        httpClient: client,
        logger: logger,
      );

      await expectLater(storage.list(), throwsA(isA<AuthRequired>()));
      expect(tokenProvider.invalidatedTokens, ['token-1']);
    });

    test('retries once on HTTP 401 when refreshed token differs', () async {
      final refreshingProvider =
          _FakeAccessTokenProvider(['expired-token', 'fresh-token']);
      final client = _FakeDriveHttpClient((req) async {
        if (req.headers['authorization'] == 'Bearer expired-token') {
          return _jsonResponse(401, {
            'error': {'code': 401, 'message': 'Invalid Credentials'},
          });
        }
        return _jsonResponse(200, {
          'files': [
            {'id': 'id-1', 'name': 'ok.json'},
          ],
        });
      });

      final storage = DriveBackupStorage(
        tokenProvider: refreshingProvider,
        httpClient: client,
        logger: logger,
      );

      final files = await storage.list();
      expect(files, ['ok.json']);
      expect(refreshingProvider.invalidatedTokens, ['expired-token']);
    });

    test('maps 403 storageQuotaExceeded, quotaExceeded, and 507 to StorageFull', () async {
      for (final reason in ['storageQuotaExceeded', 'quotaExceeded']) {
        final client = _FakeDriveHttpClient(
          (_) async => _jsonResponse(403, {
            'error': {
              'code': 403,
              'message': 'Drive storage quota exceeded.',
              'errors': [
                {'domain': 'usageLimits', 'reason': reason},
              ],
            },
          }),
        );
        final storage = DriveBackupStorage(
          tokenProvider: tokenProvider,
          httpClient: client,
          logger: logger,
        );

        await expectLater(storage.list(), throwsA(isA<StorageFull>()));
      }

      final client507 = _FakeDriveHttpClient(
        (_) async => _jsonResponse(507, {
          'error': {'code': 507, 'message': 'Insufficient storage'},
        }),
      );
      final storage507 = DriveBackupStorage(
        tokenProvider: tokenProvider,
        httpClient: client507,
        logger: logger,
      );

      await expectLater(storage507.list(), throwsA(isA<StorageFull>()));
    });

    test('maps 403 insufficientPermissions to AuthRequired', () async {
      final client = _FakeDriveHttpClient(
        (_) async => _jsonResponse(403, {
          'error': {
            'code': 403,
            'message': 'Insufficient Permission',
            'errors': [
              {'domain': 'global', 'reason': 'insufficientPermissions'},
            ],
          },
        }),
      );
      final storage = DriveBackupStorage(
        tokenProvider: tokenProvider,
        httpClient: client,
        logger: logger,
      );

      await expectLater(storage.list(), throwsA(isA<AuthRequired>()));
    });

    test('maps 403 rateLimitExceeded and 5xx/429 to NetworkFailure', () async {
      final rateLimitClient = _FakeDriveHttpClient(
        (_) async => _jsonResponse(403, {
          'error': {
            'code': 403,
            'message': 'Rate limit exceeded',
            'errors': [
              {'domain': 'usageLimits', 'reason': 'rateLimitExceeded'},
            ],
          },
        }),
      );
      final rateLimitStorage = DriveBackupStorage(
        tokenProvider: tokenProvider,
        httpClient: rateLimitClient,
        logger: logger,
      );
      await expectLater(
        rateLimitStorage.list(),
        throwsA(
          isA<NetworkFailure>().having((e) => e.statusCode, 'statusCode', 403),
        ),
      );

      final serverErrorClient = _FakeDriveHttpClient(
        (_) async => _jsonResponse(503, {
          'error': {'code': 503, 'message': 'Backend Error'},
        }),
      );
      final serverErrorStorage = DriveBackupStorage(
        tokenProvider: tokenProvider,
        httpClient: serverErrorClient,
        logger: logger,
      );
      await expectLater(
        serverErrorStorage.list(),
        throwsA(
          isA<NetworkFailure>().having((e) => e.statusCode, 'statusCode', 503),
        ),
      );
    });

    test('maps SocketException, TimeoutException, and HttpException to NetworkFailure', () async {
      for (final transportError in <Object>[
        const SocketException('Failed host lookup'),
        TimeoutException('Connection timed out'),
        const HttpException('Connection closed before full header was received'),
      ]) {
        final client = _FakeDriveHttpClient((_) async => throw transportError);
        final storage = DriveBackupStorage(
          tokenProvider: tokenProvider,
          httpClient: client,
          logger: logger,
        );

        await expectLater(storage.list(), throwsA(isA<NetworkFailure>()));
      }
    });

    test('propagates AuthRequired from AccessTokenProvider', () async {
      tokenProvider.errorToThrow = const AuthRequired('Not signed in');
      final client = _FakeDriveHttpClient(
        (_) async => fail('HTTP should not be called without a token'),
      );
      final storage = DriveBackupStorage(
        tokenProvider: tokenProvider,
        httpClient: client,
        logger: logger,
      );

      await expectLater(storage.exists('any.json'), throwsA(isA<AuthRequired>()));
      expect(client.requests, isEmpty);
    });
  });
}

class _DelegatingClient implements DriveHttpClient {
  final Future<DriveHttpResponse> Function(DriveHttpRequest request) _onSend;

  _DelegatingClient(this._onSend);

  @override
  Future<DriveHttpResponse> send(DriveHttpRequest request) => _onSend(request);

  @override
  void close({bool force = false}) {}
}
