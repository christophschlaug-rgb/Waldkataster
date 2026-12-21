import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;

/// Zaehler je Dienst und Kachelstufe (fuer die Fehlersuche).
class TileStat {
  int ok = 0;
  int blank = 0;
  int http = 0;
  int nonImage = 0;
  int failed = 0;
  int retried = 0;
  String? sample;
}

/// Begrenzt die Zahl gleichzeitiger Anfragen. Der Kartenserver wird sonst
/// bei vielen Ebenen mit hunderten Anfragen auf einmal ueberlastet.
class _Pool {
  _Pool(this.limit);
  final int limit;
  int _active = 0;
  final List<Completer<void>> _queue = [];

  Future<void> acquire() async {
    if (_active < limit) {
      _active++;
      return;
    }
    final c = Completer<void>();
    _queue.add(c);
    await c.future;
  }

  void release() {
    if (_queue.isNotEmpty) {
      _queue.removeAt(0).complete();
    } else {
      _active--;
    }
  }
}

/// HTTP-Client, der Kartenkacheln auf dem Geraet zwischenspeichert.
/// Bereits angesehene Kartenteile bleiben so auch bei Funkloch sichtbar
/// und laden schneller. Er begrenzt die gleichzeitigen Anfragen, wiederholt
/// fehlgeschlagene Abrufe und fuehrt eine Statistik fuer die Fehlersuche.
class TileCachingClient extends http.BaseClient {
  TileCachingClient(this._inner, this._dir,
      {this.maxAge = const Duration(days: 30)});

  final http.Client _inner;
  final Directory _dir;
  final Duration maxAge;
  final _Pool _pool = _Pool(8);

  /// Luftbild-Kacheln (JPEG) unter ca. 3,5 KB sind praktisch einfarbig
  /// (weiss): der Dienst liefert dort kein Bild (ausserhalb des Massstabs,
  /// kein Datenbestand). Solche Kacheln gelten als Fehler, damit die
  /// darunterliegende Karte sichtbar bleibt. Gilt nur fuer die hier
  /// genannten Dienste (glatte Ebenen wie die Schummerung ergeben auch bei
  /// gueltigem Inhalt sehr kleine Dateien).
  static const int _blankJpegLimit = 3500;
  Set<String> blankCheckIds = const {'dop'};

  /// Anfang der Kartenadresse je Dienst (id -> Adresse), um Anfragen einem
  /// Dienst zuzuordnen.
  Map<String, String> servicePrefixes = const {};

  /// Wird (gebremst) aufgerufen, wenn sich die Statistik geaendert hat.
  void Function()? onStatsChanged;

  final Map<String, TileStat> stats = {};
  Timer? _notifyTimer;

  String _serviceOf(Uri url) {
    final t = url.toString().toLowerCase();
    String best = 'andere';
    var bestLen = -1;
    servicePrefixes.forEach((id, prefix) {
      final p = prefix.toLowerCase();
      if (p.isNotEmpty && t.startsWith(p) && p.length > bestLen) {
        best = id;
        bestLen = p.length;
      }
    });
    return best;
  }

  /// Kachelstufe aus dem Ausschnitt (BBOX) der Anfrage; -1 wenn unbekannt.
  int _levelOf(Uri url) {
    try {
      final q = {
        for (final e in url.queryParameters.entries) e.key.toLowerCase(): e.value,
      };
      final bbox = q['bbox'];
      if (bbox == null) return -1;
      final v = bbox.split(',').map(double.parse).toList();
      if (v.length != 4) return -1;
      final width = (v[2] - v[0]).abs();
      if (width <= 0) return -1;
      final srs = (q['srs'] ?? q['crs'] ?? '').toUpperCase();
      if (srs.contains('3857') || srs.contains('900913')) {
        return (math.log(40075016.6856 / width) / math.ln2).round();
      }
      if (srs.contains('4326')) {
        return (math.log(360.0 / width) / math.ln2).round();
      }
    } catch (_) {}
    return -1;
  }

  void _record(Uri url, void Function(TileStat s) update) {
    final id = _serviceOf(url);
    final key = '$id|${_levelOf(url)}';
    update(stats.putIfAbsent(key, () => TileStat()));
    _notifyTimer ??= Timer(const Duration(seconds: 1), () {
      _notifyTimer = null;
      onStatsChanged?.call();
    });
  }

  /// Hoechste Kachelstufe (bis maxLevel), auf der fast alle Kacheln des
  /// Dienstes leer waren; -1 wenn keine.
  int maxInvalidLevel(String id, {int maxLevel = 17}) {
    var out = -1;
    stats.forEach((k, s) {
      if (!k.startsWith('$id|')) return;
      final level = int.tryParse(k.substring(id.length + 1)) ?? -1;
      if (level < 0 || level > maxLevel) return;
      final total = s.ok + s.blank;
      if (total >= 6 && s.blank / total >= 0.85 && level > out) out = level;
    });
    return out;
  }

  void resetStats() => stats.clear();

  Future<int> clearCache() async {
    var n = 0;
    try {
      await for (final e in _dir.list()) {
        if (e is File) {
          try {
            await e.delete();
            n++;
          } catch (_) {}
        }
      }
    } catch (_) {}
    return n;
  }

  /// Statistik als Textzeilen je Dienst.
  Map<String, List<String>> statLines() {
    final keys = stats.keys.toList()
      ..sort((a, b) {
        final ia = a.indexOf('|');
        final ib = b.indexOf('|');
        final c = a.substring(0, ia).compareTo(b.substring(0, ib));
        if (c != 0) return c;
        return (int.tryParse(a.substring(ia + 1)) ?? -1)
            .compareTo(int.tryParse(b.substring(ib + 1)) ?? -1);
      });
    final out = <String, List<String>>{};
    for (final k in keys) {
      final i = k.indexOf('|');
      final id = k.substring(0, i);
      final level = k.substring(i + 1);
      final s = stats[k]!;
      final parts = <String>[
        'ok ${s.ok}',
        if (s.blank > 0) 'leer ${s.blank}',
        if (s.http > 0) 'HTTP-Fehler ${s.http}',
        if (s.nonImage > 0) 'kein Bild ${s.nonImage}',
        if (s.failed > 0) 'Abbruch ${s.failed}',
        if (s.retried > 0) 'Wiederholungen ${s.retried}',
      ];
      out.putIfAbsent(id, () => []).add(
            'Stufe $level: ${parts.join(', ')}'
            '${s.sample != null ? '\n   z. B. ${s.sample}' : ''}',
          );
    }
    return out;
  }

  bool _isBlankJpeg(Uri url, int length, String serviceId) {
    if (length >= _blankJpegLimit || !blankCheckIds.contains(serviceId)) {
      return false;
    }
    final t = url.toString().toLowerCase();
    return t.contains('image%2fjpeg') || t.contains('image/jpeg');
  }

  http.StreamedResponse _notFound(http.BaseRequest request) {
    return http.StreamedResponse(
      Stream<List<int>>.value(const <int>[]),
      404,
      contentLength: 0,
      request: request,
      reasonPhrase: 'Kachel ohne Bild',
    );
  }

  File _fileFor(Uri url) {
    final key = md5.convert(utf8.encode(url.toString())).toString();
    return File('${_dir.path}/$key.tile');
  }

  static String _short(String s) {
    final t = s.replaceAll(RegExp(r'\s+'), ' ').trim();
    return t.length > 110 ? '${t.substring(0, 110)}…' : t;
  }

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (request.method != 'GET') return _inner.send(request);

    final id = _serviceOf(request.url);
    final file = _fileFor(request.url);
    try {
      if (await file.exists()) {
        final stat = await file.stat();
        if (DateTime.now().difference(stat.modified) < maxAge) {
          final bytes = await file.readAsBytes();
          if (_isBlankJpeg(request.url, bytes.length, id)) {
            // alte, leere Kachel aus dem Zwischenspeicher verwerfen
            try {
              await file.delete();
            } catch (_) {}
          } else {
            _record(request.url, (s) => s.ok++);
            return http.StreamedResponse(
              Stream.value(bytes),
              200,
              contentLength: bytes.length,
              request: request,
              headers: const {'content-type': 'image/png'},
            );
          }
        }
      }
    } catch (_) {
      // Zwischenspeicher defekt: einfach neu laden
    }

    await _pool.acquire();
    try {
      http.StreamedResponse? response;
      List<int> bytes = const [];
      Object? lastError;
      for (var attempt = 1; attempt <= 3; attempt++) {
        try {
          final req = attempt == 1
              ? request
              : (http.Request('GET', request.url)
                ..headers.addAll(request.headers));
          final r = await _inner.send(req).timeout(const Duration(seconds: 30));
          final b = await r.stream.toBytes().timeout(const Duration(seconds: 30));
          final transient = r.statusCode == 429 || r.statusCode >= 500;
          if (transient && attempt < 3) {
            _record(request.url, (s) => s.retried++);
            await Future<void>.delayed(Duration(milliseconds: 600 * attempt));
            continue;
          }
          response = r;
          bytes = b;
          lastError = null;
          break;
        } catch (e) {
          final name = '${e.runtimeType}';
          if (name.contains('Abort')) rethrow;
          lastError = e;
          if (attempt < 3) {
            _record(request.url, (s) => s.retried++);
            await Future<void>.delayed(Duration(milliseconds: 600 * attempt));
          }
        }
      }

      if (response == null) {
        _record(request.url, (s) {
          s.failed++;
          s.sample = _short('${lastError ?? 'unbekannt'}');
        });
        throw lastError ?? http.ClientException('Kachel nicht ladbar', request.url);
      }

      final type = (response.headers['content-type'] ?? '').toLowerCase();
      if (response.statusCode != 200) {
        _record(request.url, (s) {
          s.http++;
          s.sample = 'HTTP ${response!.statusCode}';
        });
      } else if (!type.startsWith('image/')) {
        _record(request.url, (s) {
          s.nonImage++;
          s.sample = _short(utf8.decode(bytes, allowMalformed: true));
        });
      } else if (_isBlankJpeg(request.url, bytes.length, id)) {
        _record(request.url, (s) => s.blank++);
        return _notFound(request);
      } else {
        _record(request.url, (s) => s.ok++);
        try {
          await file.writeAsBytes(bytes);
        } catch (_) {}
      }
      return http.StreamedResponse(
        Stream.value(bytes),
        response.statusCode,
        contentLength: bytes.length,
        request: request,
        headers: response.headers,
        isRedirect: response.isRedirect,
        persistentConnection: response.persistentConnection,
        reasonPhrase: response.reasonPhrase,
      );
    } finally {
      _pool.release();
    }
  }

  /// flutter_map schliesst den Kachel-Client, sobald eine Kartenebene entfernt
  /// oder ausgetauscht wird (zum Beispiel beim Ein- oder Ausschalten einer
  /// Ebene). Dieser Client wird aber von allen Ebenen gemeinsam genutzt: Danach
  /// schlug jede neue Kachel mit "Client is already closed" fehl, nur bereits
  /// gespeicherte Kacheln waren noch sichtbar. Deshalb ignoriert close() den
  /// Aufruf; beendet wird er erst mit shutdown().
  @override
  void close() {}

  void shutdown() {
    _notifyTimer?.cancel();
    _inner.close();
  }
}

/// Raeumt den Zwischenspeicher auf: Kacheln aelter als 30 Tage werden
/// geloescht, die Gesamtgroesse bleibt unter ca. 500 MB.
Future<void> cleanTileCache(
  Directory dir, {
  Duration maxAge = const Duration(days: 30),
  int maxBytes = 500 * 1024 * 1024,
}) async {
  try {
    final entries = <MapEntry<File, FileStat>>[];
    var total = 0;
    await for (final e in dir.list()) {
      if (e is File) {
        final s = await e.stat();
        entries.add(MapEntry(e, s));
        total += s.size;
      }
    }

    final now = DateTime.now();
    for (final e in entries.toList()) {
      if (now.difference(e.value.modified) > maxAge) {
        await e.key.delete();
        total -= e.value.size;
        entries.remove(e);
      }
    }

    if (total > maxBytes) {
      entries.sort((a, b) => a.value.modified.compareTo(b.value.modified));
      for (final e in entries) {
        if (total <= maxBytes * 0.8) break;
        await e.key.delete();
        total -= e.value.size;
      }
    }
  } catch (_) {}
}
