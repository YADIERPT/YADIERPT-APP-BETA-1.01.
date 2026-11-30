/// Configuración central del sistema de actualizaciones OTA vía GitHub Releases.
///
/// Permite sobreescribir el repositorio en compilación mediante `--dart-define`:
/// `flutter build apk --release --dart-define=UPDATE_GITHUB_OWNER=YADIERPT --dart-define=UPDATE_GITHUB_REPO=planteapp-releases`
class ActualizacionConfig {
  static const String githubOwner = String.fromEnvironment(
    'UPDATE_GITHUB_OWNER',
    defaultValue: 'YADIERPT',
  );

  static const String githubRepo = String.fromEnvironment(
    'UPDATE_GITHUB_REPO',
    defaultValue: 'planteapp-releases',
  );

  /// Endpoint público de GitHub Releases para consultar la última versión publicada.
  static Uri get latestReleaseUri => Uri.https(
        'api.github.com',
        '/repos/$githubOwner/$githubRepo/releases/latest',
      );
}
