import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/services.dart' show rootBundle;
import 'package:latlong2/latlong.dart';

/// Ein Forstlicher Rettungspunkt (Daten: KWF-Rettungspunkte, CC BY-ND 4.0).
/// Bezeichnung und Koordinaten werden unveraendert angezeigt.
class RescuePoint {
  final String nr;
  final double lat;
  final double lon;
  final String desc;
  final String source;
  final String land;

  const RescuePoint({
    required this.nr,
    required this.lat,
    required this.lon,
    required this.desc,
    required this.source,
    required this.land,
  });

  /// Beschreibung ohne mehrfache Leerzeichen (nur fuer die Anzeige).
  String get shortDesc => desc.replaceAll(RegExp(r'\s+'), ' ').trim();
}

class RescueData {
  final String version;
  final String stand;
  final List<RescuePoint> points;

  const RescueData({
    required this.version,
    required this.stand,
    required this.points,
  });
}

class NearRescue {
  final RescuePoint point;
  final double distanceM;
  final double bearing;

  const NearRescue(this.point, this.distanceM, this.bearing);
}

class RescueService {
  static RescueData? _cache;

  /// Liest den in die App eingebauten Datensatz (Rheinland-Pfalz mit Randgebiet).
  static Future<RescueData> load() async {
    final cached = _cache;
    if (cached != null) return cached;
    final text = await rootBundle.loadString('assets/data/rettungspunkte.json');
    final map = jsonDecode(text) as Map<String, dynamic>;
    final sources = (map['quellen'] as List).map((e) => e.toString()).toList();
    final points = <RescuePoint>[];
    for (final e in map['punkte'] as List) {
      final a = e as List;
      points.add(
        RescuePoint(
          nr: a[0] as String,
          lat: (a[1] as num).toDouble(),
          lon: (a[2] as num).toDouble(),
          desc: a[3] as String,
          source: sources[(a[4] as num).toInt()],
          land: a[5] as String,
        ),
      );
    }
    final data = RescueData(
      version: map['version'] as String,
      stand: map['stand'] as String,
      points: points,
    );
    _cache = data;
    return data;
  }

  /// Die naechsten Punkte (Luftlinie) zu einer Position, aufsteigend nach
  /// Entfernung. Punkte weiter weg als maxKm werden ignoriert.
  static List<NearRescue> nearest(
    List<RescuePoint> points,
    double lat,
    double lon, {
    int count = 1,
    double maxKm = 60,
  }) {
    final cosLat = math.cos(lat * math.pi / 180);
    final maxM = maxKm * 1000;
    final best = <_Cand>[];
    for (final p in points) {
      final dy = (p.lat - lat) * 110574.0;
      if (dy > maxM || dy < -maxM) continue;
      final dx = (p.lon - lon) * 111320.0 * cosLat;
      final d = math.sqrt(dx * dx + dy * dy);
      if (d > maxM) continue;
      if (best.length >= count && d >= best.last.d) continue;
      var i = best.length;
      while (i > 0 && best[i - 1].d > d) {
        i--;
      }
      best.insert(i, _Cand(p, d));
      if (best.length > count) best.removeLast();
    }
    const distance = Distance();
    final from = LatLng(lat, lon);
    return [
      for (final c in best)
        NearRescue(
          c.p,
          c.d,
          (distance.bearing(from, LatLng(c.p.lat, c.p.lon)) + 360) % 360,
        ),
    ];
  }
}

class _Cand {
  final RescuePoint p;
  final double d;
  _Cand(this.p, this.d);
}
