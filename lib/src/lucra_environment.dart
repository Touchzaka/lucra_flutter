/// Lucra SDK environment, typically sourced from remote config
/// (e.g. `GET /config` -> `lucra.environment`).
enum LucraEnvironment {
  sandbox,
  production;

  /// Defaults to [sandbox] for any missing/unknown value so a misconfigured
  /// payload can never silently promote the app to the production environment.
  static LucraEnvironment fromString(String? value) {
    switch (value?.trim().toLowerCase()) {
      case 'production':
        return LucraEnvironment.production;
      case 'sandbox':
        return LucraEnvironment.sandbox;
      default:
        return LucraEnvironment.sandbox;
    }
  }

  String get wireValue => name;
}
