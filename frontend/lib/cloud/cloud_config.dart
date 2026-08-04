/// Configuration for the optional cloud backend.
///
/// The app is offline-first and stays fully usable with no cloud at all: when
/// [CloudConfig.enabled] is false nothing in `lib/cloud/` runs, scoring and
/// history behave exactly as before, and the PDF, JSON, and CSV exports keep
/// working from the local record.
///
/// Values come from `--dart-define` so a build can be pointed at a backend
/// without a code change:
///
/// ```bash
/// flutter run \
///   --dart-define=SQUASHSHEET_CLOUD_URL=http://localhost:8080 \
///   --dart-define=SQUASHSHEET_CLUB_ID=11111111-1111-4111-8111-111111111111 \
///   --dart-define=SQUASHSHEET_DEV_TOKEN=dev:referee-1
/// ```
library;

/// Supplies the bearer token for cloud requests.
///
/// This is the seam where a real sign-in flow plugs in later. Returning null
/// means "not signed in", and the sync service treats that the same way it
/// treats being offline — work queues locally and nothing is lost.
typedef CloudTokenProvider = Future<String?> Function();

class CloudConfig {
  const CloudConfig({
    required this.baseUrl,
    required this.clubId,
    this.tokenProvider,
  });

  /// Reads configuration from `--dart-define`. A build with no
  /// `SQUASHSHEET_CLOUD_URL` is a local-only build.
  factory CloudConfig.fromEnvironment({CloudTokenProvider? tokenProvider}) {
    const baseUrl = String.fromEnvironment('SQUASHSHEET_CLOUD_URL');
    const clubId = String.fromEnvironment('SQUASHSHEET_CLUB_ID');
    const devToken = String.fromEnvironment('SQUASHSHEET_DEV_TOKEN');

    return CloudConfig(
      baseUrl: baseUrl,
      clubId: clubId,
      // The dart-define token is a development convenience only — it is the
      // backend's `dev:<userId>` format, which that service refuses to accept
      // outside APP_ENV=development.
      tokenProvider: tokenProvider ??
          (devToken.isEmpty ? null : (() async => devToken)),
    );
  }

  /// Origin of the API, with no trailing slash — e.g. `https://api.example`.
  final String baseUrl;

  /// The club every request is scoped to, sent as `X-Club-Id`.
  final String clubId;

  final CloudTokenProvider? tokenProvider;

  /// True when this build has somewhere to sync to and someone to sync as.
  bool get enabled =>
      baseUrl.isNotEmpty && clubId.isNotEmpty && tokenProvider != null;

  Uri endpoint(String path, [Map<String, String>? query]) {
    final normalised = baseUrl.endsWith('/')
        ? baseUrl.substring(0, baseUrl.length - 1)
        : baseUrl;
    return Uri.parse('$normalised$path').replace(
      queryParameters: query == null || query.isEmpty ? null : query,
    );
  }
}
