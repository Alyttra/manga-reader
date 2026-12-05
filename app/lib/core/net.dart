import 'dart:convert';

import 'package:http/http.dart' as http;

/// Shared HTTP client for the whole app.
class Net {
  Net._();

  static final http.Client client = http.Client();

  static const appUA = 'MioManga/0.2';

  static Future<http.Response> get(Uri url, {Map<String, String>? headers}) async {
    final res = await client
        .get(url, headers: {'User-Agent': appUA, ...?headers})
        .timeout(const Duration(seconds: 25));
    if (res.statusCode >= 400) {
      throw HttpStatusError(res.statusCode, url.host);
    }
    return res;
  }

  static Future<dynamic> json(Uri url, {Map<String, String>? headers}) async {
    final res = await get(url, headers: headers);
    return jsonDecode(utf8.decode(res.bodyBytes));
  }

  /// Builds a URL with repeated query keys (e.g. includes[]=a&includes[]=b).
  static Uri url(String base, List<(String, String)> query) {
    final q = query
        .map((e) => '${Uri.encodeQueryComponent(e.$1)}=${Uri.encodeQueryComponent(e.$2)}')
        .join('&');
    return Uri.parse(q.isEmpty ? base : '$base?$q');
  }
}

class HttpStatusError implements Exception {
  HttpStatusError(this.status, this.host);
  final int status;
  final String host;
  @override
  String toString() => '$host answered $status';
}
