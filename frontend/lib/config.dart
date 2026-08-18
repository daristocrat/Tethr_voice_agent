/// App-level configuration.
///
/// [apiBaseUrl]: where the Tethr Agent backend is running.
///  - Android emulator: use http://10.0.2.2:8000
///  - iOS simulator / web / desktop: http://127.0.0.1:8000
///  - Physical device: your machine's LAN IP.
///
/// [devUserId]: a real auth.users id from Supabase. Until the app has a
/// login flow, create a user in Supabase (Authentication -> Users -> Add
/// user) and paste its UUID here.
class AppConfig {
  static const String apiBaseUrl = 'http://127.0.0.1:8000';
  static const String devUserId = '8000c312-9a3b-4bc7-abe9-53fbc9a8addd';
}
