import 'package:localsend_app/provider/security_provider.dart';
import 'package:localsend_isolates/rust/api/http.dart';
import 'package:refena_flutter/refena_flutter.dart';

class HttpClientCollection {
  final String _privateKey;
  final String _certificate;

  // Keep the bound peer's connection pool across probes and transfers.
  String? _key;
  RsHttpClient? _client;
  RsHttpClient? _probe;

  /// A client that accepts any valid peer certificate.
  ///
  /// Only for discovery, where the certificate of the peer is not known yet
  /// and is learned from the response. Never use this to transfer files:
  /// it cannot tell the discovered device apart from anyone else answering
  /// on that address.
  final RsHttpClient discovery;

  HttpClientCollection({
    required String privateKey,
    required String certificate,
    required this.discovery,
  }) : _privateKey = privateKey,
       _certificate = certificate;

  /// A client that only talks to the peer holding the certificate with the
  /// given [fingerprint].
  ///
  /// The check happens during the TLS handshake, so a different peer never
  /// receives the request. Use this for everything that carries file data or
  /// belongs to a session with a device the user has picked.
  ///
  /// Connection setup (TCP connect and TLS handshake) is limited to 5 seconds;
  /// the request itself, e.g. waiting for the receiver to accept, is not.
  RsHttpClient pinnedTo(String fingerprint) {
    if (_key == fingerprint) return _client!;
    final client = createClient(
      privateKey: _privateKey,
      cert: _certificate,
      version: LsHttpClientVersion.v2,
      expectedFingerprint: fingerprint,
    );
    _probe = null;
    _key = fingerprint;
    return _client = client;
  }

  // Limit the native request itself so a timed-out probe releases its socket.
  RsHttpClient probeFor(String fingerprint) {
    pinnedTo(fingerprint);
    return _probe ??= createClient(
      privateKey: _privateKey,
      cert: _certificate,
      version: LsHttpClientVersion.v2,
      expectedFingerprint: fingerprint,
      timeoutMs: 2000,
    );
  }
}

/// Provides an HTTP client for each protocol version.
final httpProvider = ViewProvider((ref) {
  final securityContext = ref.watch(securityProvider);
  return HttpClientCollection(
    privateKey: securityContext.privateKey,
    certificate: securityContext.certificate,
    discovery: createClient(
      privateKey: securityContext.privateKey,
      cert: securityContext.certificate,
      version: LsHttpClientVersion.v2,
      expectedFingerprint: null,
    ),
  );
});
