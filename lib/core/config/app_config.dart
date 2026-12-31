/// App configuration.
///
/// Accounts and lists live in Supabase (third-party backend; the project
/// is created with an email account at supabase.com — no Google account
/// of the developer is involved). Until the two values below are replaced
/// with the real ones from the new Supabase project (Project Settings →
/// API), sign-in shows a "not configured" message and the app otherwise
/// works fully offline/local.
class AppConfig {
  static const String supabaseUrl = 'https://poiluwgbswvszoprashw.supabase.co';

  /// Publishable (anon) key. It is public by design: row-level security
  /// in Postgres is what protects each user's rows.
  static const String supabaseAnonKey =
      'sb_publishable_Bjyr3EYO6BWh3K7rsx6KVg_-nol0QzD';

  /// OAuth 2.0 "Web application" client ID from Google Cloud, used as the
  /// `serverClientId` for the native Android picker. Must match the
  /// Client ID configured in Supabase → Authentication → Providers →
  /// Google. Default is the previously registered client; replace it
  /// with the one from the current Google Cloud project.
  static const String googleWebClientId =
      '60459124986-qmuqifgisi1i8o6d3kfqvdrtml9k962f.apps.googleusercontent.com';

  /// Shown in "Acerca de" and used to compare against the GitHub releases.
  static const String appVersion = '0.3.7';

  /// GitHub repo that hosts the public releases (.apk / .exe) and the
  /// download page (GitHub Pages). Used by "Buscar actualizaciones".
  static const String githubOwner = 'YuunoKaori';
  static const String githubRepo = 'kaori';

  /// Latest release URL (the page + the API endpoint for updates).
  static String get githubReleasePage =>
      'https://github.com/$githubOwner/$githubRepo/releases/latest';
}
