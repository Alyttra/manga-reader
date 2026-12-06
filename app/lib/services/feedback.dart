import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';

import 'firebase_config.dart';

/// Sends tester feedback to the Firestore `feedback` collection (create-only rules, no sign-in).
class FeedbackService {
  FeedbackService._();

  /// The screen the tester was on before opening the form; set by the tab bar in main.dart.
  static String screen = 'Library';

  static const maxLength = 4000;

  static bool get available => FirebaseConfig.ready;

  /// [type] is `bug` or `idea`. Throws a readable message on failure.
  static Future<void> send({required String type, required String text, required String screenSize}) async {
    if (!available) throw 'Feedback is not set up in this build.';
    final info = await PackageInfo.fromPlatform();
    Map<String, Object> s(String v) => {'stringValue': v};
    final body = jsonEncode({
      'fields': {
        'type': s(type),
        'text': s(text.trim()),
        'version': s('${info.version} (${info.buildNumber})'),
        'device': s('${Platform.operatingSystem} $screenSize'),
        'os': s(Platform.operatingSystemVersion.length > 200
            ? Platform.operatingSystemVersion.substring(0, 200)
            : Platform.operatingSystemVersion),
        'screen': s(screen),
        'time': s(DateTime.now().toUtc().toIso8601String()),
      },
    });
    final uri = Uri.parse(
      'https://firestore.googleapis.com/v1/projects/${FirebaseConfig.projectId}/databases/(default)/documents/feedback'
      '?key=${FirebaseConfig.apiKey}',
    );
    try {
      final res = await http
          .post(uri, headers: {'Content-Type': 'application/json'}, body: body)
          .timeout(const Duration(seconds: 30));
      if (res.statusCode == 200) return;
      if (res.statusCode == 403 || res.statusCode == 401) {
        throw 'The feedback database refused it. Its rules may not be published yet.';
      }
      throw 'Sending failed (${res.statusCode}).';
    } on String {
      rethrow;
    } catch (_) {
      throw 'No connection. Try again in a moment.';
    }
  }
}
