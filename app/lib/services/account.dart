import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:http/http.dart' as http;

import '../core/kv.dart';
import 'firebase_config.dart';

/// A sign-in problem worded for the person, not the server.
class _RegisterFailed implements Exception {
  _RegisterFailed({required this.taken, required this.detail});
  final bool taken;
  final String detail;
}

class AccountException implements Exception {
  AccountException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Who is signed in, kept between launches.
class AccountInfo {
  AccountInfo({required this.uid, required this.email, this.username, required this.provider});
  final String uid;
  final String email;
  final String? username;

  /// 'password' or 'google.com'.
  final String provider;

  /// Username accounts without a real email get a placeholder address that never receives mail.
  bool get hasRealEmail => !email.endsWith(Account.placeholderDomain);
  String get displayName => username ?? email;

  Map<String, dynamic> toJson() => {'uid': uid, 'email': email, 'username': ?username, 'provider': provider};
  static AccountInfo? fromJson(Object? j) => j is Map && j['uid'] is String
      ? AccountInfo(uid: j['uid'], email: '${j['email'] ?? ''}', username: j['username'] as String?, provider: '${j['provider'] ?? 'password'}')
      : null;
}

/// Optional Mio account, through Firebase's free sign-in service called over plain HTTPS (no
/// Firebase SDK, so nothing in the app depends on Google's native libraries except Google sign-in).
///
/// Two kinds of account:
/// * username + password, with an optional email for password resets. Firebase only knows emails,
///   so a username-only account is stored as `<username>@users.mio.example.com` behind the scenes.
///   Every username is also registered in `usernames/<name>` so it can't be taken twice and so
///   people who added an email can still sign in with their username.
/// * Google sign-in.
class Account extends ChangeNotifier {
  Account._();
  static final instance = Account._();

  static const placeholderDomain = '@users.mio.example.com';
  static const _kInfo = 'account.info';
  static const _kAuth = 'account.auth';

  static final usernamePattern = RegExp(r'^[a-z0-9_.-]{3,30}$');

  AccountInfo? get info => AccountInfo.fromJson(KV.get<Map>(_kInfo));
  bool get signedIn => info != null;

  // ---- Sign in / out ----

  Future<void> createWithUsername({required String username, required String password, String? email}) async {
    final name = username.trim().toLowerCase();
    if (!usernamePattern.hasMatch(name)) {
      throw AccountException('Usernames are 3 to 30 characters: letters, numbers, dots, dashes and underscores.');
    }
    if (password.length < 6) throw AccountException('Passwords need at least 6 characters.');
    final mail = (email ?? '').trim();
    if (mail.isNotEmpty && !mail.contains('@')) throw AccountException("That email doesn't look right.");
    if (await _lookupUsername(name) != null) throw AccountException('That username is taken.');

    final r = await _auth('accounts:signUp', {
      'email': mail.isEmpty ? '$name$placeholderDomain' : mail,
      'password': password,
      'returnSecureToken': true,
    });
    _saveTokens(r);
    final uid = '${r['localId']}';
    try {
      await _registerUsername(name, uid, mail.isEmpty ? null : mail);
    } on _RegisterFailed catch (e) {
      // Undo the half-made account so the person can try again with a clean slate.
      try {
        await _post('https://identitytoolkit.googleapis.com/v1/accounts:delete', {'idToken': await idToken()});
      } catch (_) {}
      _clear();
      throw AccountException(e.taken ? 'That username is taken.' : 'Could not save the username (${e.detail}). Nothing was created, so try again.');
    }
    _saveInfo(AccountInfo(uid: uid, email: '${r['email']}', username: name, provider: 'password'));
  }

  /// [login] is a username or an email.
  Future<void> signInWithPassword(String login, String password) async {
    final l = login.trim();
    String? username;
    var email = l;
    if (!l.contains('@')) {
      username = l.toLowerCase();
      email = (await _lookupUsername(username))?['email'] as String? ?? '$username$placeholderDomain';
    }
    final r = await _auth('accounts:signInWithPassword', {'email': email, 'password': password, 'returnSecureToken': true});
    _saveTokens(r);
    username ??= await _usernameFor('${r['localId']}', email);
    _saveInfo(AccountInfo(uid: '${r['localId']}', email: '${r['email']}', username: username, provider: 'password'));
  }

  Future<void> signInWithGoogle() async {
    if (!FirebaseConfig.googleReady) throw AccountException("Google sign-in isn't set up in this build yet.");
    final g = GoogleSignIn.instance;
    String? idToken;
    try {
      await g.initialize(
        clientId: defaultTargetPlatform == TargetPlatform.iOS ? FirebaseConfig.googleIosClientId : null,
        serverClientId: FirebaseConfig.googleWebClientId,
      );
      final acct = await g.authenticate();
      idToken = acct.authentication.idToken;
    } on GoogleSignInException catch (e) {
      if (e.code == GoogleSignInExceptionCode.canceled) throw AccountException('Google sign-in was cancelled.');
      throw AccountException('Google sign-in failed: ${e.description ?? e.code.name}');
    }
    if (idToken == null) throw AccountException('Google sign-in failed: no token came back.');
    final r = await _auth('accounts:signInWithIdp', {
      'postBody': 'id_token=$idToken&providerId=google.com',
      'requestUri': 'http://localhost',
      'returnSecureToken': true,
      'returnIdpCredential': true,
    });
    _saveTokens(r);
    _saveInfo(AccountInfo(uid: '${r['localId']}', email: '${r['email'] ?? ''}', provider: 'google.com'));
  }

  /// Signing out only forgets the account on this device. The library stays.
  Future<void> signOut() async {
    if (info?.provider == 'google.com') {
      try {
        await GoogleSignIn.instance.signOut();
      } catch (_) {}
    }
    _clear();
  }

  // ---- Password and email ----

  /// Sends a reset link. Works for accounts with a real email (or Google accounts, which don't
  /// need it). [login] is a username or an email.
  Future<void> sendPasswordReset(String login) async {
    var email = login.trim();
    if (!email.contains('@')) {
      final reg = await _lookupUsername(email.toLowerCase());
      email = reg?['email'] as String? ?? '';
      if (email.isEmpty) {
        throw AccountException(
          "That account has no email, so a reset link can't be sent. "
          'Sign in on a device that is still signed in and change the password there.',
        );
      }
    }
    await _auth('accounts:sendOobCode', {'requestType': 'PASSWORD_RESET', 'email': email});
  }

  Future<void> changePassword(String newPassword) async {
    if (newPassword.length < 6) throw AccountException('Passwords need at least 6 characters.');
    final r = await _auth('accounts:update', {'idToken': await idToken(), 'password': newPassword, 'returnSecureToken': true});
    _saveTokens(r);
  }

  /// Adds (or changes) the reset email. Firebase emails a confirmation link; the email takes effect
  /// once it's clicked, and [refreshProfile] then records it for username sign-in.
  Future<void> addEmail(String email) async {
    final e = email.trim();
    if (!e.contains('@')) throw AccountException("That email doesn't look right.");
    await _auth('accounts:sendOobCode', {'requestType': 'VERIFY_AND_CHANGE_EMAIL', 'idToken': await idToken(), 'newEmail': e});
  }

  /// Picks up an email confirmed since the last launch, and registers a username that never got
  /// saved (so it can be used to sign in on other devices).
  Future<void> refreshProfile() async {
    final i = info;
    if (i == null || i.provider != 'password') return;
    try {
      final name = i.username;
      if (name != null) {
        final reg = await _lookupUsername(name);
        if (reg == null) await _registerUsername(name, i.uid, i.hasRealEmail ? i.email : null);
      }
      final r = await _auth('accounts:lookup', {'idToken': await idToken()});
      final user = (r['users'] as List?)?.firstOrNull as Map?;
      final email = '${user?['email'] ?? ''}';
      if (email.isEmpty || email == i.email) return;
      if (i.username != null) await _registerUsername(i.username!, i.uid, email, update: true);
      _saveInfo(AccountInfo(uid: i.uid, email: email, username: i.username, provider: i.provider));
    } catch (_) {}
  }

  // ---- Tokens ----

  /// A fresh ID token for database calls (they last an hour; refreshed a few minutes early).
  Future<String> idToken() async {
    final a = KV.get<Map>(_kAuth);
    if (a == null) throw AccountException('Not signed in.');
    final exp = DateTime.fromMillisecondsSinceEpoch((a['exp'] as num?)?.toInt() ?? 0);
    if (DateTime.now().isBefore(exp.subtract(const Duration(minutes: 5)))) return '${a['id']}';
    final res = await http.post(
      Uri.parse('https://securetoken.googleapis.com/v1/token?key=${FirebaseConfig.apiKey}'),
      headers: {'Content-Type': 'application/x-www-form-urlencoded'},
      body: {'grant_type': 'refresh_token', 'refresh_token': '${a['refresh']}'},
    );
    final j = _json(res);
    if (res.statusCode != 200) {
      final code = _errorCode(j);
      if (code == 'TOKEN_EXPIRED' || code == 'USER_DISABLED' || code == 'USER_NOT_FOUND' || code == 'INVALID_REFRESH_TOKEN') {
        _clear();
        throw AccountException('You were signed out. Sign in again to keep syncing.');
      }
      throw AccountException('Could not reach the account service.');
    }
    _saveTokens({'idToken': j['id_token'], 'refreshToken': j['refresh_token'], 'expiresIn': j['expires_in']});
    return '${j['id_token']}';
  }

  void _saveTokens(Map r) {
    final secs = int.tryParse('${r['expiresIn']}') ?? 3600;
    KV.set(_kAuth, {
      'id': r['idToken'],
      'refresh': r['refreshToken'],
      'exp': DateTime.now().add(Duration(seconds: secs)).millisecondsSinceEpoch,
    });
  }

  void _saveInfo(AccountInfo i) {
    KV.set(_kInfo, i.toJson());
    KV.flush();
    notifyListeners();
  }

  void _clear() {
    KV.set(_kAuth, null);
    KV.set(_kInfo, null);
    KV.flush();
    notifyListeners();
  }

  // ---- Username registry (Firestore usernames/<name>) ----

  static String get _docs => 'https://firestore.googleapis.com/v1/projects/${FirebaseConfig.projectId}/databases/(default)/documents';

  Future<Map<String, dynamic>?> _lookupUsername(String name) async {
    if (!usernamePattern.hasMatch(name)) return null;
    final res = await _send(() => http.get(Uri.parse('$_docs/usernames/$name?key=${FirebaseConfig.apiKey}')));
    if (res.statusCode == 404) return null;
    if (res.statusCode != 200) throw AccountException('Could not reach the account service.');
    final f = (_json(res)['fields'] as Map?) ?? {};
    return {for (final e in f.entries) '${e.key}': (e.value as Map?)?['stringValue']};
  }

  Future<String?> _usernameFor(String uid, String email) async {
    if (email.endsWith(placeholderDomain)) return email.substring(0, email.length - placeholderDomain.length);
    try {
      final res = await http.get(Uri.parse('$_docs/users/$uid/sync/profile'), headers: {'Authorization': 'Bearer ${await idToken()}'});
      if (res.statusCode != 200) return null;
      return ((_json(res)['fields'] as Map?)?['username'] as Map?)?['stringValue'] as String?;
    } catch (_) {
      return null;
    }
  }

  Future<void> _registerUsername(String name, String uid, String? email, {bool update = false}) async {
    final token = await idToken();
    final reg = '${_docs.replaceFirst('https://firestore.googleapis.com/v1/', '')}/usernames/$name';
    final profile = '${_docs.replaceFirst('https://firestore.googleapis.com/v1/', '')}/users/$uid/sync/profile';
    final res = await http.post(
      Uri.parse('$_docs:commit'),
      headers: {'Authorization': 'Bearer $token', 'Content-Type': 'application/json'},
      body: jsonEncode({
        'writes': [
          {
            'update': {
              'name': reg,
              'fields': {
                'uid': {'stringValue': uid},
                'email': {'stringValue': email ?? ''},
              },
            },
            'currentDocument': update ? {'exists': true} : {'exists': false},
          },
          {
            'update': {
              'name': profile,
              'fields': {
                'username': {'stringValue': name},
              },
            },
          },
        ],
      }),
    );
    if (res.statusCode != 200) {
      final j = _json(res);
      final status = '${(j['error'] as Map?)?['status'] ?? res.statusCode}';
      throw _RegisterFailed(taken: status == 'ALREADY_EXISTS' || status == 'FAILED_PRECONDITION', detail: status);
    }
  }

  // ---- HTTP ----

  Future<Map<String, dynamic>> _auth(String method, Map<String, dynamic> body) async {
    if (!FirebaseConfig.ready) throw AccountException("Accounts aren't set up in this build yet.");
    final res = await _post('https://identitytoolkit.googleapis.com/v1/$method', body);
    final j = _json(res);
    if (res.statusCode != 200) throw AccountException(_friendly(_errorCode(j)));
    return j;
  }

  Future<http.Response> _post(String url, Map<String, dynamic> body) => _send(
    () => http.post(Uri.parse('$url?key=${FirebaseConfig.apiKey}'), headers: {'Content-Type': 'application/json'}, body: jsonEncode(body)),
  );

  Future<http.Response> _send(Future<http.Response> Function() f) async {
    try {
      return await f().timeout(const Duration(seconds: 20));
    } catch (_) {
      throw AccountException('No connection to the account service. Check your internet and try again.');
    }
  }

  static Map<String, dynamic> _json(http.Response r) {
    try {
      final j = jsonDecode(r.body);
      return j is Map<String, dynamic> ? j : {};
    } catch (_) {
      return {};
    }
  }

  static String _errorCode(Map j) => '${(j['error'] as Map?)?['message'] ?? ''}'.split(' ').first.split(':').first;

  static String _friendly(String code) => switch (code) {
    'EMAIL_EXISTS' => 'That email already has an account.',
    'INVALID_LOGIN_CREDENTIALS' || 'INVALID_PASSWORD' || 'EMAIL_NOT_FOUND' => "That username or password isn't right.",
    'USER_DISABLED' => 'That account is disabled.',
    'WEAK_PASSWORD' => 'Passwords need at least 6 characters.',
    'INVALID_EMAIL' => "That email doesn't look right.",
    'TOO_MANY_ATTEMPTS_TRY_LATER' => 'Too many tries. Wait a few minutes and try again.',
    'CREDENTIAL_TOO_OLD_LOGIN_AGAIN' || 'REQUIRES_RECENT_LOGIN' => 'For safety, sign out and back in, then try again.',
    'OPERATION_NOT_ALLOWED' => "This sign-in type isn't turned on in Firebase yet.",
    _ => 'Something went wrong ($code).',
  };
}
