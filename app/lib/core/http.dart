import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:html/dom.dart';
import 'package:html/parser.dart' as html_parser;
import 'package:http/http.dart' as http;

class HttpStatusError implements Exception {
  HttpStatusError(this.status, this.host, {this.retryAfter});
  final Duration? retryAfter;
  final int status;
  final String host;
  @override
  String toString() {
    if (Http.isPaced(host)) {
      if (status == 429 || status == 503) return '$host is busy or limiting requests (HTTP $status). Wait a minute and try again.';
      return '$host answered HTTP $status.';
    }
    if (status == 403 || status == 503) return '$host blocked the app (HTTP $status). Try ⋯ then Unlock in Settings › Sources.';
    return '$host answered HTTP $status.';
  }
}

/// Spaces out requests to one rate-limited host, in three tiers. Tier 0 (a search or page of
/// results the user is waiting on) goes at once. Tier 1 (work that decides what those results
/// show, such as chapter counts) waits only while a tier 0 request is pending. Tier 2
/// (background lookups) waits while anything above it is pending.
class Pacer {
  Pacer(this.gap, {DateTime Function()? clock}) : _now = clock ?? DateTime.now;
  final Duration gap;
  final DateTime Function() _now;
  DateTime? _next;
  final List<int> _pending = [0, 0, 0];

  int pending(int tier) => _pending[tier];
  void begin(int tier) => _pending[tier]++;
  void end(int tier) => _pending[tier]--;

  /// Pushes the next free slot out to [t] (after a 429/503).
  void holdUntil(DateTime t) {
    final n = _next;
    if (n == null || t.isAfter(n)) _next = t;
  }

  /// Reserves the next free slot synchronously, so callers queue in order.
  Duration reserve() {
    final now = _now();
    var at = _next ?? now;
    if (at.isBefore(now)) at = now;
    _next = at.add(gap);
    return at.difference(now);
  }

  bool _blocked(int tier) {
    for (var t = 0; t < tier; t++) {
      if (_pending[t] > 0) return true;
    }
    return false;
  }

  Future<void> slot({int tier = 0}) async {
    // Yield to anything more urgent that is waiting.
    while (_blocked(tier)) {
      await Future.delayed(const Duration(milliseconds: 100));
    }
    final wait = reserve();
    if (wait > Duration.zero) await Future.delayed(wait);
  }
}

class HostNotFound implements Exception {
  HostNotFound(this.host);
  final String host;
  @override
  String toString() => '$host no longer exists. The site probably moved: use Change address in Settings › Sources.';
}

class SourceError implements Exception {
  SourceError(this.message);
  final String message;
  static SourceError noPages() => SourceError('This chapter has no readable pages on this source.');
  static SourceError parse(String what) => SourceError("The site's layout changed ($what).");
  @override
  String toString() => message;
}

class TimeoutError implements Exception {
  TimeoutError(this.seconds);
  final double seconds;
  @override
  String toString() => "Didn't answer within ${seconds.round()} seconds.";
}

/// Gives up after [seconds] so one slow site can't hold up the rest.
Future<T> withTimeout<T>(double seconds, Future<T> Function() work) =>
    work().timeout(Duration(milliseconds: (seconds * 1000).round()), onTimeout: () => throw TimeoutError(seconds));

/// Plain error text for the screen.
String describe(Object e) {
  final s = e.toString();
  return s.startsWith('Exception: ') ? s.substring(11) : s;
}

/// HTTP for the site sources: browser-like headers, cookies kept per site (including those a
/// web view earned by passing a browser check), and a hidden web view fallback for 403/503.
class Http {
  Http._();

  static const safariUA =
      'Mozilla/5.0 (iPad; CPU OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1';

  static final http.Client _client = http.Client();

  /// API hosts with strict rate limits: requests are spaced out and 429/503 are retried.
  static const _pacedHosts = {'api.mangadex.org': Duration(milliseconds: 300)};
  static final Map<String, Pacer> _pacers = {};
  static bool isPaced(String host) => _pacedHosts.containsKey(host);

  static Pacer? _pacer(String host) {
    final gap = _pacedHosts[host];
    return gap == null ? null : _pacers.putIfAbsent(host, () => Pacer(gap));
  }

  /// host -> cookie name -> value
  static final Map<String, Map<String, String>> _cookies = {};

  /// The last page fetched from each site, so a user can send it for debugging.
  static final Map<String, (Uri, String)> lastPages = {};

  static String? _cookieHeader(Uri url) {
    final parts = <String>[];
    for (final e in _cookies.entries) {
      if (url.host == e.key || url.host.endsWith('.${e.key}')) {
        e.value.forEach((k, v) => parts.add('$k=$v'));
      }
    }
    return parts.isEmpty ? null : parts.join('; ');
  }

  static void _storeCookies(Uri url, String? header) {
    if (header == null || header.isEmpty) return;
    for (final c in header.split(RegExp(r',(?=\s*[^;,=\s]+=)'))) {
      final first = c.split(';').first.trim();
      final eq = first.indexOf('=');
      if (eq <= 0) continue;
      var domain = url.host;
      final m = RegExp(r'domain=\.?([^;]+)', caseSensitive: false).firstMatch(c);
      if (m != null) domain = m.group(1)!.trim();
      (_cookies[domain] ??= {})[first.substring(0, eq)] = first.substring(eq + 1);
    }
  }

  static void addCookies(String host, Map<String, String> cookies) {
    (_cookies[host] ??= {}).addAll(cookies);
  }

  static Future<http.Response> send(
    Uri url, {
    String method = 'GET',
    String? body,
    Map<String, String> headers = const {},
    int tier = 0,
  }) async {
    final pacer = _pacer(url.host);
    if (pacer == null) return _sendOnce(url, method: method, body: body, headers: headers);
    // A request the user is waiting on goes ahead of less urgent ones (see [Pacer]).
    pacer.begin(tier);
    try {
      for (var attempt = 0;; attempt++) {
        await pacer.slot(tier: tier);
        try {
          return await _sendOnce(url, method: method, body: body, headers: headers);
        } on HttpStatusError catch (e) {
          if ((e.status != 429 && e.status != 503) || attempt >= 3) rethrow;
          final wait = e.retryAfter ?? Duration(seconds: 1 << attempt);
          pacer.holdUntil(DateTime.now().add(wait));
          await Future.delayed(wait);
        }
      }
    } finally {
      pacer.end(tier);
    }
  }

  static Future<http.Response> _sendOnce(
    Uri url, {
    String method = 'GET',
    String? body,
    Map<String, String> headers = const {},
  }) async {
    final req = http.Request(method, url);
    req.headers['User-Agent'] = safariUA;
    req.headers['Accept-Language'] = 'en-US,en;q=0.9';
    final cookie = _cookieHeader(url);
    if (cookie != null) req.headers['Cookie'] = cookie;
    req.headers.addAll(headers);
    if (headers['Cookie'] != null && cookie != null) req.headers['Cookie'] = '${headers['Cookie']}; $cookie';
    if (body != null) req.body = body;
    http.Response res;
    try {
      res = await http.Response.fromStream(await _client.send(req).timeout(const Duration(seconds: 15)))
          .timeout(const Duration(seconds: 25));
    } on SocketException catch (e) {
      if (e.message.contains('host lookup') || e.osError?.errorCode == 8 || e.osError?.errorCode == 7) {
        throw HostNotFound(url.host);
      }
      rethrow;
    } on TimeoutException {
      throw TimeoutError(15);
    }
    _storeCookies(url, res.headers['set-cookie']);
    if (res.statusCode < 200 || res.statusCode >= 300) {
      final ra = int.tryParse(res.headers['retry-after'] ?? '');
      throw HttpStatusError(res.statusCode, url.host, retryAfter: ra == null ? null : Duration(seconds: ra.clamp(1, 30)));
    }
    return res;
  }

  static Future<String> string(
    Uri url, {
    String method = 'GET',
    String? body,
    Map<String, String> headers = const {},
    int tier = 0,
  }) async {
    final res = await send(url, method: method, body: body, headers: headers, tier: tier);
    return utf8.decode(res.bodyBytes, allowMalformed: true);
  }

  static Future<dynamic> json(Uri url, {Map<String, String> headers = const {}, int tier = 0}) async =>
      jsonDecode(await string(url, headers: headers, tier: tier));

  /// Fetches and parses a page. A GET the site blocks (403/503/429) is retried in a hidden
  /// web view, which can pass browser checks on its own.
  static Future<Document> document(
    Uri url, {
    String method = 'GET',
    String? body,
    Map<String, String> headers = const {},
  }) async {
    String html;
    try {
      html = await string(url, method: method, body: body, headers: headers);
    } on HttpStatusError catch (e) {
      if (method != 'GET' || !(e.status == 403 || e.status == 503 || e.status == 429)) rethrow;
      html = await WebFetcher.html(url);
    }
    lastPages[url.host] = (url, html);
    final doc = html_parser.parse(html, sourceUrl: url.toString());
    return doc;
  }

  static Uri url(String base, [List<(String, String)> query = const []]) {
    if (query.isEmpty) return Uri.parse(base);
    final q = query.map((e) => '${Uri.encodeQueryComponent(e.$1)}=${Uri.encodeQueryComponent(e.$2)}').join('&');
    return Uri.parse(base.contains('?') ? '$base&$q' : '$base?$q');
  }
}

/// Loads a page in a hidden in-app browser and returns its HTML, one page at a time.
class WebFetcher {
  static Future<void> _tail = Future.value();

  static Future<String> html(Uri url) {
    final run = _tail.then((_) => _load(url));
    _tail = run.then((_) {}, onError: (_) {});
    return run;
  }

  static bool _isChallenge(String title, String html) {
    final t = title.toLowerCase();
    if (t.contains('just a moment') ||
        t.contains('attention required') ||
        t.contains('checking your browser') ||
        t.contains('ddos-guard') ||
        t.contains('please wait')) {
      return true;
    }
    return html.contains('challenge-platform') && html.length < 30000;
  }

  static Future<String> _load(Uri url) async {
    HeadlessInAppWebView? web;
    try {
      final ready = Completer<void>();
      web = HeadlessInAppWebView(
        initialUrlRequest: URLRequest(url: WebUri.uri(url)),
        initialSettings: InAppWebViewSettings(userAgent: Http.safariUA, javaScriptEnabled: true),
        onLoadStop: (_, _) {
          if (!ready.isCompleted) ready.complete();
        },
      );
      await web.run();
      final deadline = DateTime.now().add(const Duration(seconds: 20));
      await Future.any([ready.future, Future.delayed(const Duration(seconds: 8))]);
      while (DateTime.now().isBefore(deadline)) {
        final c = web.webViewController;
        if (c != null) {
          final title = (await c.evaluateJavascript(source: 'document.title'))?.toString() ?? '';
          final html = (await c.evaluateJavascript(source: 'document.documentElement.outerHTML'))?.toString() ?? '';
          if (html.isNotEmpty && !_isChallenge(title, html)) {
            await copyCookies(url);
            return html;
          }
        }
        await Future.delayed(const Duration(milliseconds: 500));
      }
      throw HttpStatusError(403, url.host);
    } finally {
      await web?.dispose();
    }
  }

  /// Copies the web view's cookies for [url] (e.g. a passed browser check) to the app's requests.
  static Future<void> copyCookies(Uri url) async {
    try {
      final cookies = await CookieManager.instance().getCookies(url: WebUri.uri(url));
      Http.addCookies(url.host, {for (final c in cookies) c.name: '${c.value}'});
    } catch (_) {}
  }
}

/// Small helpers for reading site HTML.
class Soup {
  static const _lazyAttrs = ['data-src', 'data-lazy-src', 'data-original', 'data-cfsrc', 'data-url', 'src'];

  static String abs(String href, Uri base) {
    final h = href.trim();
    if (h.isEmpty) return '';
    if (h.startsWith('//')) return 'https:$h';
    try {
      return base.resolve(h.replaceAll(' ', '%20')).toString();
    } catch (_) {
      return h;
    }
  }

  static String attrAbs(Element e, String attr, Uri base) => abs(e.attributes[attr] ?? '', base);

  /// Best image URL of an <img>, handling the lazy-load attributes sites use.
  static String? imageUrl(Element? img, Uri base) {
    if (img == null) return null;
    for (final a in _lazyAttrs) {
      final v = (img.attributes[a] ?? '').trim();
      if (v.isEmpty || v.startsWith('data:')) continue;
      return abs(v, base);
    }
    final srcset = img.attributes['srcset'];
    if (srcset != null && srcset.trim().isNotEmpty) return abs(srcset.trim().split(' ').first, base);
    return null;
  }

  static String text(Element e) => e.text.replaceAll(RegExp(r'\s+'), ' ').trim();

  static String? textOf(Element? e, String selector) {
    if (e == null) return null;
    final f = e.querySelector(selector);
    if (f == null) return null;
    final t = text(f);
    return t.isEmpty ? null : t;
  }

  static String? nonEmpty(String? s) => (s == null || s.trim().isEmpty) ? null : s.trim();

  static DateTime? parseDate(String? text) {
    var t = text?.trim() ?? '';
    if (t.isEmpty) return null;
    final iso = DateTime.tryParse(t);
    if (iso != null) return iso;
    final lower = t.toLowerCase();
    final now = DateTime.now();
    if (lower.contains('today') || lower.contains('just now')) return now;
    if (lower.contains('yesterday')) return now.subtract(const Duration(days: 1));
    if (lower.contains('ago')) {
      final n = double.tryParse(lower.split(' ').first) ?? 1;
      double unit = 1;
      if (lower.contains('min')) {
        unit = 60;
      } else if (lower.contains('hour')) {
        unit = 3600;
      } else if (lower.contains('day')) {
        unit = 86400;
      } else if (lower.contains('week')) {
        unit = 604800;
      } else if (lower.contains('month')) {
        unit = 2592000;
      } else if (lower.contains('year')) {
        unit = 31536000;
      }
      return now.subtract(Duration(seconds: (n * unit).round()));
    }
    t = t.replaceAll(',', '');
    const months = ['jan', 'feb', 'mar', 'apr', 'may', 'jun', 'jul', 'aug', 'sep', 'oct', 'nov', 'dec'];
    int? month(String s) {
      final i = months.indexOf(s.toLowerCase().substring(0, s.length < 3 ? s.length : 3));
      return i < 0 ? null : i + 1;
    }

    final parts = t.split(RegExp(r'[\s/-]+'));
    try {
      if (parts.length == 3) {
        final a = parts[0], b = parts[1], c = parts[2];
        int year(String y) {
          final v = int.parse(y);
          return v < 100 ? 2000 + v : v;
        }

        if (month(a) != null && int.tryParse(a) == null) return DateTime(year(c), month(a)!, int.parse(b));
        if (month(b) != null && int.tryParse(b) == null) return DateTime(year(c), month(b)!, int.parse(a));
        if (a.length == 4) return DateTime(int.parse(a), int.parse(b), int.parse(c));
        final x = int.parse(a), y = int.parse(b);
        // dd/MM/yyyy when the first number can't be a month.
        return x > 12 ? DateTime(year(c), y, x) : DateTime(year(c), x, y);
      }
    } catch (_) {}
    return null;
  }
}
