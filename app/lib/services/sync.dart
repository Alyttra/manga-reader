import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:http/http.dart' as http;

import '../core/kv.dart';
import 'account.dart';
import 'backup.dart';
import 'firebase_config.dart';
import 'sync_marks.dart';

/// Keeps the library the same on every device signed in to one account.
///
/// The synced data is the backup file (same format as Settings › Backup) plus removal marks,
/// gzipped and stored in the account's own space in the free Firebase database
/// (`users/<uid>/sync/meta` + `chunk0..N`, each under Firestore's 1 MB limit). Everything is
/// merged per title, never overwritten whole:
/// * read chapters, saved titles, folders and sources from both devices are combined;
/// * reading position and status come from whichever device read that title most recently;
/// * removals win over older adds (see [SyncMarks]);
/// * settings and presets: if this device changed them since its last sync, this device's win;
///   otherwise the account's copy is taken (so a new device picks up your settings).
///
/// Runs when the app opens, comes back to the front, goes to the background, after signing in,
/// and from "Sync now". Each run costs one database read when nothing changed.
class Sync extends ChangeNotifier {
  Sync._();
  static final instance = Sync._();

  static const _kState = 'sync.state';
  static const chunkBytes = 700 * 1024;

  bool busy = false;
  String? error;

  /// What the running sync is doing, shown on the Account screen.
  String stage = '';

  void _at(String what) {
    stage = what;
    notifyListeners();
  }
  DateTime? get lastSynced {
    final ms = (KV.get<Map>(_kState)?['at'] as num?)?.toInt();
    return ms == null ? null : DateTime.fromMillisecondsSinceEpoch(ms);
  }

  AppLifecycleListener? _lifecycle;
  DateTime _lastRun = DateTime(2000);
  Future<void>? _running;
  bool _wasSignedIn = false;

  /// Call once at launch, after LibraryStore and KV are loaded.
  void start() {
    if (_lifecycle != null) return;
    _wasSignedIn = Account.instance.signedIn;
    Account.instance.addListener(() {
      final now = Account.instance.signedIn;
      if (now && !_wasSignedIn) {
        KV.set(_kState, null); // new sign-in on this device: start fresh, account settings win
        sync();
      }
      if (!now) {
        KV.set(_kState, null);
        error = null;
        notifyListeners();
      }
      _wasSignedIn = now;
    });
    _lifecycle = AppLifecycleListener(
      onResume: () {
        if (DateTime.now().difference(_lastRun) > const Duration(seconds: 60)) sync();
      },
      onHide: sync,
    );
    sync();
    Account.instance.refreshProfile();
  }

  /// Safe to call any time; overlapping calls share one run.
  Future<void> sync() {
    if (!FirebaseConfig.ready || !Account.instance.signedIn) return Future.value();
    return _running ??= _run().whenComplete(() => _running = null);
  }

  Future<void> _run() async {
    busy = true;
    error = null;
    _lastRun = DateTime.now();
    notifyListeners();
    try {
      try {
        await _once();
      } on _Conflict {
        await _once(); // another device saved in between: merge with that and try again
      }
      final st = Map<String, dynamic>.from(KV.get<Map>(_kState) ?? {});
      st['at'] = DateTime.now().millisecondsSinceEpoch;
      KV.set(_kState, st);
    } on AccountException catch (e) {
      error = e.message;
    } on _Conflict {
      error = 'Another device was syncing at the same time. It will retry next time.';
    } catch (e) {
      error = 'Sync failed: $e';
    } finally {
      busy = false;
      await KV.flush();
      notifyListeners();
    }
  }

  Future<void> _once() async {
    final uid = Account.instance.info!.uid;
    _at('Checking the account…');
    final token = await Account.instance.idToken();
    final state = Map<String, dynamic>.from(KV.get<Map>(_kState) ?? {});
    _at('Checking the cloud copy…');
    final remote = await _remoteMeta(uid, token);

    _at('Reading your library…');
    var local = payload();
    var localHash = await compute(hashOf, local);
    if (remote != null && remote.updateTime == state['remoteTime']) {
      // Nobody else saved since our last sync.
      if (localHash == state['pushedHash']) return;
      await _push(uid, token, local, localHash, precondition: remote);
      return;
    }
    if (remote == null) {
      await _push(uid, token, local, localHash, precondition: null);
      return;
    }

    _at('Downloading the cloud copy…');
    final theirs = await _pull(uid, token, remote);
    final firstSync = state['settingsHash'] == null;
    if (firstSync) await Backup.writeAuto(reason: 'before-import'); // undo point for the first merge
    final localSettingsWin = !firstSync && settingsHash(local) != state['settingsHash'];
    _at('Merging…');
    final merged = mergePayloads(local, theirs, localSettingsWin: localSettingsWin);
    await Backup.applyMerged(merged['library'] as Map, localSettingsWin ? null : theirs['prefs'] as Map?, theirs);
    SyncMarks.replace(Map<String, dynamic>.from(merged['marks'] as Map));

    local = payload();
    localHash = await compute(hashOf, local);
    await _push(uid, token, local, localHash, precondition: remote);
  }

  // ---- Payload ----

  /// What gets uploaded: the backup contents plus removal marks.
  static Map<String, dynamic> payload() {
    final b = Backup.build()..remove('created');
    b['marks'] = SyncMarks.all();
    return b;
  }

  static List<int> _pack(Map p) => gzip.encode(utf8.encode(jsonEncode(p)));

  static String hashOf(Map p) => sha1.convert(utf8.encode(jsonEncode(p))).toString();

  static String settingsHash(Map p) =>
      sha1.convert(utf8.encode(jsonEncode([(p['library'] as Map?)?['settings'], p['prefs']]))).toString();

  /// Pure merge of two payloads, used by sync (and tests).
  static Map<String, dynamic> mergePayloads(Map local, Map remote, {required bool localSettingsWin}) {
    final a = local['library'] as Map? ?? {}, b = remote['library'] as Map? ?? {};
    // mergeLibrary lets its second argument's settings win.
    final lib = localSettingsWin ? Backup.mergeLibrary(b, a) : Backup.mergeLibrary(a, b);
    final marks = SyncMarks.merge(local['marks'] as Map? ?? {}, remote['marks'] as Map? ?? {});
    SyncMarks.apply(lib, marks);
    return {'library': lib, 'marks': marks};
  }

  // ---- Firestore (REST) ----

  static String get _root => 'projects/${FirebaseConfig.projectId}/databases/(default)/documents';
  static String _doc(String uid, String name) => '$_root/users/$uid/sync/$name';
  static Map<String, String> _headers(String token) => {'Authorization': 'Bearer $token', 'Content-Type': 'application/json'};

  Future<_Meta?> _remoteMeta(String uid, String token) async {
    final res = await _http(() => http.get(Uri.parse('https://firestore.googleapis.com/v1/${_doc(uid, 'meta')}'), headers: _headers(token)));
    if (res.statusCode == 404) return null;
    _check(res);
    final j = jsonDecode(res.body) as Map;
    final f = j['fields'] as Map? ?? {};
    return _Meta('${j['updateTime']}', int.tryParse('${(f['chunks'] as Map?)?['integerValue']}') ?? 0);
  }

  Future<Map<String, dynamic>> _pull(String uid, String token, _Meta meta) async {
    final bytes = BytesBuilder(copy: false);
    for (var i = 0; i < meta.chunks; i++) {
      final res = await _http(() => http.get(Uri.parse('https://firestore.googleapis.com/v1/${_doc(uid, 'chunk$i')}'), headers: _headers(token)));
      _check(res);
      final f = (jsonDecode(res.body) as Map)['fields'] as Map? ?? {};
      bytes.add(base64Decode('${(f['data'] as Map?)?['bytesValue'] ?? ''}'));
    }
    final text = utf8.decode(gzip.decode(bytes.takeBytes()));
    final p = jsonDecode(text);
    if (p is! Map || p['format'] != Backup.format) throw const FormatException('The synced library is unreadable');
    if (((p['version'] as num?)?.toInt() ?? 0) > Backup.version) {
      throw AccountException('Another device has a newer version of Mio. Update this app to keep syncing.');
    }
    return Map<String, dynamic>.from(p);
  }

  Future<void> _push(String uid, String token, Map local, String hash, {required _Meta? precondition}) async {
    _at('Compressing…');
    final data = await compute(_pack, local);
    _at('Uploading ${(data.length / 1024).round()} KB…');
    final chunks = <List<int>>[
      for (var i = 0; i < data.length; i += chunkBytes) data.sublist(i, i + chunkBytes > data.length ? data.length : i + chunkBytes),
    ];
    final writes = [
      for (var i = 0; i < chunks.length; i++)
        {
          'update': {
            'name': _doc(uid, 'chunk$i'),
            'fields': {
              'data': {'bytesValue': base64Encode(chunks[i])},
            },
          },
        },
      for (var i = chunks.length; i < (precondition?.chunks ?? 0); i++) {'delete': _doc(uid, 'chunk$i')},
      {
        'update': {
          'name': _doc(uid, 'meta'),
          'fields': {
            'chunks': {'integerValue': '${chunks.length}'},
            'version': {'integerValue': '${Backup.version}'},
            'device': {'stringValue': Platform.operatingSystem},
            'updated': {'timestampValue': DateTime.now().toUtc().toIso8601String()},
          },
        },
        'currentDocument': precondition == null ? {'exists': false} : {'updateTime': precondition.updateTime},
      },
    ];
    final res = await _http(
      () => http.post(
        Uri.parse('https://firestore.googleapis.com/v1/$_root:commit'),
        headers: _headers(token),
        body: jsonEncode({'writes': writes}),
      ),
    );
    if (res.statusCode == 400 || res.statusCode == 409) {
      final status = '${((jsonDecode(res.body) as Map?)?['error'] as Map?)?['status'] ?? ''}';
      if (status == 'FAILED_PRECONDITION' || status == 'ABORTED' || status == 'ALREADY_EXISTS' || status == 'NOT_FOUND') throw _Conflict();
    }
    _check(res);
    final results = (jsonDecode(res.body) as Map)['writeResults'] as List? ?? [];
    final metaTime = (results.lastOrNull as Map?)?['updateTime'];
    KV.set(_kState, {
      ...?KV.get<Map>(_kState),
      'remoteTime': metaTime,
      'pushedHash': hash,
      'settingsHash': settingsHash(local),
    });
  }

  static Future<http.Response> _http(Future<http.Response> Function() f) async {
    try {
      return await f().timeout(const Duration(seconds: 30));
    } catch (_) {
      throw AccountException('No connection. Sync will try again later.');
    }
  }

  static void _check(http.Response res) {
    if (res.statusCode == 200) return;
    if (res.statusCode == 401 || res.statusCode == 403) {
      throw AccountException("The sync database refused access. Check that its rules are published (setup step 3).");
    }
    throw AccountException('Sync failed (${res.statusCode}).');
  }
}

class _Meta {
  _Meta(this.updateTime, this.chunks);
  final String updateTime;
  final int chunks;
}

class _Conflict implements Exception {}
