import 'dart:io';

/// Outgoing HTTP request for Drive REST API calls, supporting streamed bodies.
class DriveHttpRequest {
  /// HTTP method (`GET`, `POST`, `PUT`, `PATCH`, `DELETE`).
  final String method;

  /// Target request URI.
  final Uri uri;

  /// Request headers.
  final Map<String, String> headers;

  /// Optional streaming request body.
  final Stream<List<int>>? bodyStream;

  /// Optional exact byte length when streaming [bodyStream].
  final int? contentLength;

  /// Creates a [DriveHttpRequest].
  const DriveHttpRequest({
    required this.method,
    required this.uri,
    this.headers = const <String, String>{},
    this.bodyStream,
    this.contentLength,
  });
}

/// Incoming HTTP response with a streaming body.
class DriveHttpResponse {
  /// HTTP status code.
  final int statusCode;

  /// Lowercased HTTP response headers.
  final Map<String, String> headers;

  /// Streaming response body bytes.
  final Stream<List<int>> bodyStream;

  /// Creates a [DriveHttpResponse].
  const DriveHttpResponse({
    required this.statusCode,
    required this.headers,
    required this.bodyStream,
  });
}

/// Minimal streaming HTTP transport abstraction for [DriveBackupStorage].
abstract interface class DriveHttpClient {
  /// Sends [request] and returns a streaming [DriveHttpResponse].
  Future<DriveHttpResponse> send(DriveHttpRequest request);

  /// Closes underlying HTTP resources.
  void close({bool force = false});
}

/// Default [DriveHttpClient] backed by `dart:io`'s [HttpClient].
class IoDriveHttpClient implements DriveHttpClient {
  final HttpClient _client;

  /// Creates an [IoDriveHttpClient].
  IoDriveHttpClient({
    HttpClient? client,
    Duration connectionTimeout = const Duration(seconds: 30),
  }) : _client = client ?? (HttpClient()..connectionTimeout = connectionTimeout);

  @override
  Future<DriveHttpResponse> send(DriveHttpRequest request) async {
    final ioRequest = await _client.openUrl(request.method, request.uri);
    request.headers.forEach(ioRequest.headers.set);

    if (request.contentLength != null) {
      ioRequest.contentLength = request.contentLength!;
    }
    if (request.bodyStream != null) {
      await ioRequest.addStream(request.bodyStream!);
    }

    final ioResponse = await ioRequest.close();
    final responseHeaders = <String, String>{};
    ioResponse.headers.forEach((name, values) {
      responseHeaders[name.toLowerCase()] = values.join(', ');
    });

    return DriveHttpResponse(
      statusCode: ioResponse.statusCode,
      headers: responseHeaders,
      bodyStream: ioResponse,
    );
  }

  @override
  void close({bool force = false}) {
    _client.close(force: force);
  }
}
