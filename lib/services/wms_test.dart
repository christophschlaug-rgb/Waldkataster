import 'dart:convert';
import 'dart:math' as math;

import 'package:http/http.dart' as http;

import 'wms_service.dart';

/// Ruft eine Kachel eines Kartendienstes so ab, wie es die Karte tut, und
/// beschreibt die Antwort (Hilfe bei der Fehlersuche).
Future<String> testWmsTile({
  required WmsService svc,
  required List<String> layers,
  required double lat,
  required double lon,
  int zoom = 15,
}) async {
  final caps = svc.caps;
  if (caps == null || !svc.usable) {
    return 'Dienst nicht nutzbar: ${svc.problem}';
  }
  if (layers.isEmpty) return 'Es ist keine Ebene gewählt.';

  final n = math.pow(2, zoom).toDouble();
  final x = ((lon + 180) / 360 * n).floor();
  final latRad = lat * math.pi / 180;
  final y = ((1 -
              math.log(math.tan(latRad) + 1 / math.cos(latRad)) / math.pi) /
          2 *
          n)
      .floor();

  final format = caps.pickFormat(
    transparent: svc.def.overlay,
    preferJpeg: svc.def.preferJpeg,
  );

  String bbox;
  String srs;
  if (svc.geoRequest) {
    double lonOf(double tx) => tx / n * 360.0 - 180.0;
    double latOf(double ty) {
      final r = math.pi * (1 - 2 * ty / n);
      return math.atan((math.exp(r) - math.exp(-r)) / 2) * 180 / math.pi;
    }

    bbox = [lonOf(x.toDouble()), latOf(y + 1.0), lonOf(x + 1.0), latOf(y.toDouble())]
        .map((v) => v.toStringAsFixed(7))
        .join(',');
    srs = 'EPSG:4326';
  } else {
    const origin = 20037508.342789244;
    final size = 2 * origin / n;
    final minx = x * size - origin;
    final maxx = (x + 1) * size - origin;
    final maxy = origin - y * size;
    final miny = origin - (y + 1) * size;
    bbox = [minx, miny, maxx, maxy].map((v) => v.toStringAsFixed(2)).join(',');
    srs = 'EPSG:3857';
  }

  final names = layers.map(Uri.encodeComponent).join(',');
  final url = '${caps.getMapUrl}SERVICE=WMS&VERSION=1.1.1&REQUEST=GetMap'
      '&LAYERS=$names&STYLES=&FORMAT=${Uri.encodeComponent(format)}'
      '&TRANSPARENT=${svc.def.overlay}&SRS=$srs&WIDTH=256&HEIGHT=256&BBOX=$bbox';

  try {
    final resp = await http.get(Uri.parse(url)).timeout(const Duration(seconds: 25));
    final type = resp.headers['content-type'] ?? '';
    final kb = (resp.bodyBytes.length / 1024).toStringAsFixed(1);
    final isImage = type.startsWith('image/');
    final head = isImage
        ? 'Bild erhalten (Zoomstufe $zoom): HTTP ${resp.statusCode}, $type, $kb KB'
            '${resp.bodyBytes.length < 1500 ? '\nSehr klein: vermutlich leer (kein Inhalt an dieser Stelle oder Maßstab).' : ''}'
        : 'Keine Bildantwort: HTTP ${resp.statusCode}, $type\n\n'
            '${utf8.decode(resp.bodyBytes, allowMalformed: true).replaceAll(RegExp(r'\s+'), ' ').trim()}';
    return '$head\n\nEbenen: ${layers.join(', ')}\nAbfrage:\n$url';
  } catch (e) {
    return 'Abruf fehlgeschlagen: $e\n\nAbfrage:\n$url';
  }
}
