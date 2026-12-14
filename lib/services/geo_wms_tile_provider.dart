import 'dart:math' as math;

import 'package:flutter_map/flutter_map.dart';
import 'package:http/http.dart' as http;

/// Kachelanbieter fuer WMS-Dienste, die kein Web-Mercator (EPSG:3857), aber
/// geografische Koordinaten (EPSG:4326) anbieten. Fuer jede Kachel der Karte
/// wird der Ausschnitt in Laengen- und Breitengrad angefragt; das Bild passt
/// (bei Kachelgroessen bis wenige Kilometer) auf die Kachel der Karte.
class GeoWmsTileProvider extends NetworkTileProvider {
  GeoWmsTileProvider({
    required http.BaseClient client,
    required this.baseUrl,
    required this.layers,
    required this.format,
  }) : super(httpClient: client);

  final String baseUrl;
  final List<String> layers;
  final String format;

  static double _lon(double x, double n) => x / n * 360.0 - 180.0;

  static double _lat(double y, double n) {
    final r = math.pi * (1 - 2 * y / n);
    return math.atan((math.exp(r) - math.exp(-r)) / 2) * 180 / math.pi;
  }

  @override
  String getTileUrl(TileCoordinates coordinates, TileLayer options) {
    final n = math.pow(2, coordinates.z).toDouble();
    final west = _lon(coordinates.x.toDouble(), n);
    final east = _lon(coordinates.x + 1.0, n);
    final north = _lat(coordinates.y.toDouble(), n);
    final south = _lat(coordinates.y + 1.0, n);
    final bbox = [west, south, east, north].map((v) => v.toStringAsFixed(7)).join(',');
    final names = layers.map(Uri.encodeComponent).join(',');
    return '${baseUrl}SERVICE=WMS&VERSION=1.1.1&REQUEST=GetMap'
        '&LAYERS=$names&STYLES=&FORMAT=${Uri.encodeComponent(format)}'
        '&TRANSPARENT=true&SRS=EPSG:4326&WIDTH=256&HEIGHT=256&BBOX=$bbox';
  }
}
