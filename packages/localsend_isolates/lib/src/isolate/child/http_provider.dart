import 'package:localsend_isolates/rust/api/http.dart';
import 'package:localsend_isolates/src/isolate/child/sync_provider.dart';
import 'package:refena_flutter/refena_flutter.dart';

class HttpClientCollection {
  final String _privateKey;
  final String _certificate;

  // Keep the bound peer's connection pool across probes and transfers.
  (String, int?)? _key;
  RsHttpClient? _client;

  HttpClientCollection({
    required String privateKey,
    required String certificate,
  }) : _privateKey = privateKey,
       _certificate = certificate;

  /// A client that only talks to the peer holding the certificate with the
  /// given [fingerprint].
  ///
  /// The check happens during the TLS handshake, so a different peer never
  /// receives the request. Reuse the client while the peer and timeout match.
  ///
  /// [timeoutMs] bounds each request. Leave it out for uploads, which may
  /// legitimately run for a long time; set it when the peer is unverified and
  /// could keep the request open forever.
  ///
  /// Connection setup (TCP connect and TLS handshake) is limited to 5 seconds;
  /// the request itself is only limited by [timeoutMs].
  RsHttpClient pinnedTo(String fingerprint, {int? timeoutMs}) {
    if (_key == (fingerprint, timeoutMs)) return _client!;
    final client = createClient(
      privateKey: _privateKey,
      cert: _certificate,
      version: LsHttpClientVersion.v2,
      expectedFingerprint: fingerprint,
      timeoutMs: timeoutMs,
    );
    _key = (fingerprint, timeoutMs);
    return _client = client;
  }
}

final httpProvider = ViewProvider((ref) {
  final securityContext = ref.watch(syncProvider.select((state) => state.securityContext));
  return HttpClientCollection(
    privateKey: securityContext.privateKey,
    certificate: securityContext.certificate,
  );
});
