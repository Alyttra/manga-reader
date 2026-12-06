import 'dart:io';

/// The free Firebase (Spark) project that holds accounts and synced libraries.
///
/// None of these are secrets: Firebase web/API keys only identify the project, and the database
/// rules (firebase/firestore.rules) are what keep each person's data private to their account.
/// Empty values mean "not set up yet": the Account screen says so and everything stays local.
class FirebaseConfig {
  FirebaseConfig._();

  /// Project settings › General › Web API key.
  static const apiKey = String.fromEnvironment('FIREBASE_API_KEY', defaultValue: '');

  /// Project settings › General › Project ID.
  static const projectId = String.fromEnvironment('FIREBASE_PROJECT_ID', defaultValue: '');

  /// Authentication › Sign-in method › Google › Web SDK configuration › Web client ID.
  /// Google sign-in asks for a token meant for this client on both iPad and Android.
  static const googleWebClientId = String.fromEnvironment('GOOGLE_WEB_CLIENT_ID', defaultValue: '');

  /// CLIENT_ID from the iOS app's GoogleService-Info.plist. Its reversed form must also be a URL
  /// scheme in ios/Runner/Info.plist, or Google sign-in can't return to the app.
  static const googleIosClientId = String.fromEnvironment('GOOGLE_IOS_CLIENT_ID', defaultValue: '');

  static bool get ready => apiKey.isNotEmpty && projectId.isNotEmpty;

  static bool get googleReady =>
      ready && googleWebClientId.isNotEmpty && (!Platform.isIOS || googleIosClientId.isNotEmpty);
}
