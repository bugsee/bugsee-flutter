// One network exchange the app observed itself and reports with `Bugsee.addNetworkEvent`: the
// public description, its validation, and its translation into the stages the pipeline carries.
import 'package:meta/meta.dart';

import '../errors.dart';
import 'body_capture.dart' show utf8Length;
import 'network_event.dart';
import 'network_policy.dart';
import 'url_redaction.dart';

/// A finished HTTP-style exchange made through a stack neither the `dart:io` capture nor the SDK's
/// own interception records (gRPC, a WebSocket handshake, a platform channel; `cupertino_http` or
/// `cronet_http` only where the SDK's interception does not reach them), reported
/// with `Bugsee.addNetworkEvent`.
///
/// Exactly one outcome is given: a [statusCode] (a response arrived; any status, 4xx and 5xx
/// included) or an [error] (no response). Bodies are text; there is no binary body.
final class BugseeNetworkExchange {
  const BugseeNetworkExchange({
    required this.method,
    required this.url,
    this.requestHeaders = const <String, String>{},
    this.requestBody,
    this.statusCode,
    this.responseHeaders = const <String, String>{},
    this.responseBody,
    this.error,
    this.startTime,
    this.duration = Duration.zero,
  });

  /// The HTTP method (`GET`, `POST`, ...); a gRPC call is `POST`, a WebSocket handshake `GET`.
  final String method;

  /// The absolute URL, with scheme and host. Userinfo and the fragment are removed before anything
  /// leaves the app.
  final String url;

  /// Request headers. Names are lower-cased; a name given twice (in another case) is one entry
  /// with its values joined by `, `.
  final Map<String, String> requestHeaders;

  /// The request body as text, or `null`.
  final String? requestBody;

  /// The HTTP status of the response (100 to 599), or `null` when [error] is given.
  final int? statusCode;

  /// Response headers (see [requestHeaders]).
  final Map<String, String> responseHeaders;

  /// The response body as text, or `null`.
  final String? responseBody;

  /// Why there was no response: `SocketException: Connection refused`, a gRPC status, a timeout.
  /// Given, the exchange is recorded as an error exchange; it excludes [statusCode],
  /// [responseHeaders] and [responseBody].
  final String? error;

  /// When the exchange started, on the device clock; `null` means it ended just now, so it
  /// started [duration] ago.
  final DateTime? startTime;

  /// How long the exchange took (never negative). Reported to the SDK as the total time.
  final Duration duration;
}

final RegExp _methodToken = RegExp(r"^[!#$%&'*+.^_`|~0-9A-Za-z-]+$");

BugseeArgumentException _bad(String argument, String message) =>
    BugseeArgumentException(argument, message);

/// Checks [exchange] and returns its parsed URL. Throws [BugseeArgumentException] for what is
/// clearly invalid; the message names the field and never carries its value (a URL may hold a
/// secret).
@internal
Uri validateExchange(BugseeNetworkExchange exchange) {
  final method = exchange.method.trim();
  if (method.isEmpty || !_methodToken.hasMatch(method)) {
    throw _bad(
      'method',
      'the HTTP method must be a non-empty token such as GET',
    );
  }
  final uri = Uri.tryParse(exchange.url.trim());
  if (uri == null || !uri.hasScheme || uri.host.isEmpty) {
    throw _bad('url', 'the URL must be absolute, with a scheme and a host');
  }
  final status = exchange.statusCode;
  final error = exchange.error;
  if ((status == null) == (error == null)) {
    throw _bad(
      'statusCode',
      'give either a statusCode (a response arrived) or an error (it did not), not both or neither',
    );
  }
  if (status != null && (status < 100 || status > 599)) {
    throw _bad('statusCode', 'the status code must be between 100 and 599');
  }
  if (error != null) {
    if (error.trim().isEmpty) {
      throw _bad('error', 'the error text must not be empty');
    }
    if (exchange.responseBody != null || exchange.responseHeaders.isNotEmpty) {
      throw _bad(
        'responseBody',
        'an exchange that failed has no response headers or body',
      );
    }
  }
  if (exchange.duration.isNegative) {
    throw _bad('duration', 'the duration must not be negative');
  }
  return uri;
}

Map<String, String> _headers(Map<String, String> headers) {
  final out = <String, String>{};
  headers.forEach((name, value) {
    final key = name.toLowerCase();
    out[key] = out.containsKey(key) ? '${out[key]}, $value' : value;
  });
  return out;
}

/// A body as the SDKs record it: text within [limit] bytes is kept, a longer one is dropped (not
/// cut), as with the captured traffic.
(String?, NoBodyReason?, int) _body(String? text, int limit) {
  if (text == null || text.isEmpty) return (null, null, 0);
  final size = utf8Length(text);
  if (size > limit) return (null, NoBodyReason.sizeTooLarge, size);
  return (text, null, size);
}

/// The stages of [exchange] (`before`, then `complete` or `error`), sharing [id], stamped with
/// when they happened: [nowMicros] is the monotonic reading of [now].
@internal
List<BugseeNetworkEvent> exchangeEvents(
  BugseeNetworkExchange exchange,
  Uri uri, {
  required String id,
  required NetworkPolicy policy,
  required DateTime now,
  required int nowMicros,
}) {
  final method = exchange.method.trim().toUpperCase();
  final url = stripFragment(stripUserInfo(uri.toString()));
  final duration = exchange.duration;
  final start = exchange.startTime ?? now.subtract(duration);
  var startAgo = now.difference(start);
  // A start in the future (a clock set ahead) is now; the end is never before the start.
  if (startAgo.isNegative) {
    startAgo = Duration.zero;
  }
  var endAgo = startAgo - duration;
  if (endAgo.isNegative) {
    endAgo = Duration.zero;
  }
  final startUs = nowMicros - startAgo.inMicroseconds;
  final endUs = nowMicros - endAgo.inMicroseconds;
  final startedAt = now.subtract(startAgo);
  final endedAt = now.subtract(endAgo);

  final (requestBody, requestReason, requestSize) = _body(
    exchange.requestBody,
    policy.bodySizeLimit,
  );
  final events = <BugseeNetworkEvent>[
    stampedNetworkEvent(
      id: id,
      stage: NetworkStage.before,
      method: method,
      url: url,
      headers: _headers(exchange.requestHeaders),
      body: requestBody,
      noBodyReason: requestReason,
      size: requestSize,
      time: startedAt,
      monotonicUs: startUs,
    ),
  ];
  final error = exchange.error;
  if (error != null) {
    final text = error.trim();
    events.add(
      stampedNetworkEvent(
        id: id,
        stage: NetworkStage.error,
        method: method,
        url: url,
        error: errorShort(text),
        errorDescription: errorLong(text),
        timings: duration > Duration.zero
            ? <String, double>{'total': duration.inMicroseconds / 1000.0}
            : null,
        time: endedAt,
        monotonicUs: endUs,
      ),
    );
  } else {
    final (responseBody, responseReason, responseSize) = _body(
      exchange.responseBody,
      policy.bodySizeLimit,
    );
    events.add(
      stampedNetworkEvent(
        id: id,
        stage: NetworkStage.complete,
        method: method,
        url: url,
        headers: _headers(exchange.responseHeaders),
        body: responseBody,
        noBodyReason: responseReason,
        size: responseSize,
        statusCode: exchange.statusCode!,
        timings: duration > Duration.zero
            ? <String, double>{'total': duration.inMicroseconds / 1000.0}
            : null,
        time: endedAt,
        monotonicUs: endUs,
      ),
    );
  }
  return events;
}
