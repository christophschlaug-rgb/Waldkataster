import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:latlong2/latlong.dart';

import 'geo_utils.dart';

class SoilResult {
  final String? text;
  final Map<String, dynamic> props;
  final String? error;
  const SoilResult({this.text, this.props = const {}, this.error});
}

/// Bodentyp aus der Bodenuebersichtskarte 1:50.000 des Landesamts fuer
/// Geologie und Bergbau (offene Daten, OGC-API-Features des Geoportals).
class SoilService {
  static const String _base = 'https://www.geoportal.rlp.de/spatial-objects/608';
  static const Map<String, String> _headers = {
    'Accept': 'application/geo+json, application/json',
  };
  static const String _fallbackId = 'ms:bodenkarte';
  static String? _collectionId;

  static String _norm(String s) => s
      .toLowerCase()
      .replaceAll('ü', 'ue')
      .replaceAll('ö', 'oe')
      .replaceAll('ä', 'ae')
      .replaceAll('ß', 'ss');

  static String? _idOf(Map c) {
    for (final key in const ['id', 'name', 'collectionId', 'featuretype']) {
      final v = c[key];
      if (v != null && '$v'.trim().isNotEmpty) return '$v'.trim();
    }
    final links = c['links'];
    if (links is List) {
      for (final l in links) {
        if (l is Map && l['href'] is String) {
          final m = RegExp(r'collections/([^/?]+)').firstMatch(l['href'] as String);
          if (m != null) return Uri.decodeComponent(m.group(1)!);
        }
      }
    }
    return null;
  }

  static Future<List<String>> _candidates() async {
    final out = <String>[];
    final cached = _collectionId;
    if (cached != null) out.add(cached);
    try {
      final resp = await http
          .get(Uri.parse('$_base/collections?f=json'), headers: _headers)
          .timeout(const Duration(seconds: 20));
      if (resp.statusCode == 200) {
        final data = jsonDecode(utf8.decode(resp.bodyBytes, allowMalformed: true));
        final list = data is Map ? data['collections'] : null;
        if (list is List) {
          final exact = <String>[];
          final loose = <String>[];
          for (final c in list) {
            if (c is! Map) continue;
            final id = _idOf(c);
            if (id == null) continue;
            final text = _norm('$id ${c['title'] ?? ''}');
            if (text.contains('bodenkarte')) {
              exact.add(id);
            } else if (text.contains('boden') && !text.contains('schaetzung')) {
              loose.add(id);
            }
          }
          out.addAll(exact);
          out.addAll(loose);
        }
      }
    } catch (_) {}
    if (!out.contains(_fallbackId)) out.add(_fallbackId);
    return out;
  }

  static Map<String, dynamic> _flatten(Map<String, dynamic> m, [String prefix = '']) {
    final out = <String, dynamic>{};
    m.forEach((k, v) {
      final key = prefix.isEmpty ? k : '$prefix.$k';
      if (v is Map) {
        out.addAll(_flatten(Map<String, dynamic>.from(v), key));
      } else {
        out[key] = v;
      }
    });
    return out;
  }

  /// Aus den Angaben einen lesbaren Text bilden (Bodentyp, Bodenform ...).
  static String? _describe(Map<String, dynamic> props) {
    final flat = _flatten(props);
    // Bodengrosslandschaft (Text): das ist die brauchbare Angabe
    for (final e in flat.entries) {
      if (_norm(e.key) == 'genleg1_t' && e.value != null && '${e.value}'.trim().isNotEmpty) {
        return '${e.value}'.trim();
      }
    }
    const wanted = [
      'bodentyp',
      'bodenform',
      'bodengesellschaft',
      'leitbodenform',
      'bodenart',
      'substrat',
      'kurzbezeichnung',
      'bezeichnung',
      'legende',
      'name',
      'text',
    ];
    final parts = <String>[];
    for (final w in wanted) {
      for (final e in flat.entries) {
        final v = e.value;
        if (v == null || '$v'.trim().isEmpty) continue;
        if (!_norm(e.key).contains(w)) continue;
        final s = '$v'.trim();
        if (double.tryParse(s.replaceAll(',', '.')) != null) continue;
        if (!parts.contains(s)) parts.add(s);
        break;
      }
      if (parts.length >= 3) break;
    }
    return parts.isEmpty ? null : parts.join('; ');
  }

  /// Bodenangaben fuer einen Punkt (z. B. Mitte einer Parzelle). Schlaegt
  /// der Abruf fehl, kommt ein leeres Ergebnis ohne Text.
  static Future<SoilResult> at(LatLng p) async {
    try {
      const d = 0.00003;
      final bbox = [
        p.longitude - d,
        p.latitude - d,
        p.longitude + d,
        p.latitude + d,
      ].map((v) => v.toStringAsFixed(7)).join(',');
      String lastError = '';
      for (final id in await _candidates()) {
        final url = '$_base/collections/${Uri.encodeComponent(id)}/items'
            '?f=json&limit=10&bbox=$bbox';
        final resp = await http
            .get(Uri.parse(url), headers: _headers)
            .timeout(const Duration(seconds: 25));
        if (resp.statusCode != 200) {
          lastError = 'HTTP ${resp.statusCode}';
          continue;
        }
        Object? data;
        try {
          data = jsonDecode(utf8.decode(resp.bodyBytes, allowMalformed: true));
        } catch (_) {
          lastError = 'keine JSON-Antwort';
          continue;
        }
        final feats = data is Map ? data['features'] : null;
        if (feats is! List) {
          lastError = 'unerwartete Antwort';
          continue;
        }
        _collectionId = id;
        Map<String, dynamic>? best;
        for (final f in feats) {
          if (f is! Map || f['properties'] is! Map) continue;
          final props = Map<String, dynamic>.from(f['properties'] as Map);
          final geom = ParcelGeometry.fromGeoJson(f['geometry']);
          if (geom != null && geom.contains(p)) {
            best = props;
            break;
          }
          best ??= props;
        }
        if (best == null) return const SoilResult(error: 'keine Bodendaten an dieser Stelle');
        return SoilResult(text: _describe(best), props: best);
      }
      return SoilResult(error: lastError.isEmpty ? 'nicht verfügbar' : lastError);
    } catch (e) {
      return SoilResult(error: e.toString());
    }
  }
}
