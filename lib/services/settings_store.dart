import 'package:shared_preferences/shared_preferences.dart';

enum BaseMap { topo, aerial }

/// Einstellungen der Karte (keine Zugangsdaten).
class MapSettings {
  BaseMap base;
  bool flurOn;
  double flurOpacity;
  bool gstOn;
  bool headingUp;
  bool keepAwake;
  bool pointsOn;
  bool parcelLabels;
  bool boundaryInfo;
  bool gpsOnly;
  bool rescueOn;
  bool shadeOn;
  double shadeOpacity;
  bool floodOn;
  double floodOpacity;
  bool hintSeen;

  /// Gewaehlte Ebenen der Flurkarte; null = Standardauswahl der App.
  List<String>? flurLayers;

  /// Gewaehlte Ebenen des Luftbilds; null = Standardauswahl der App.
  List<String>? aerialLayers;

  /// Gewaehlte Ebenen der Sturzflutkarte; null = Standardauswahl.
  List<String>? floodLayers;

  /// Ausgeblendete Arten (Schluessel siehe Ansicht), z. B. 'jagd', 'shape:weg'.
  final Set<String> hidden;

  MapSettings({
    this.base = BaseMap.aerial,
    this.flurOn = true,
    this.flurOpacity = 0.9,
    this.gstOn = false,
    this.headingUp = false,
    this.keepAwake = false,
    this.pointsOn = true,
    this.parcelLabels = false,
    this.boundaryInfo = true,
    this.gpsOnly = true,
    this.rescueOn = false,
    this.shadeOn = false,
    this.shadeOpacity = 0.5,
    this.floodOn = false,
    this.floodOpacity = 0.6,
    this.hintSeen = false,
    this.flurLayers,
    this.aerialLayers,
    this.floodLayers,
    Set<String>? hidden,
  }) : hidden = hidden ?? <String>{};

  static Future<MapSettings> load() async {
    final p = await SharedPreferences.getInstance();
    return MapSettings(
      base: p.getString('base') == 'topo' ? BaseMap.topo : BaseMap.aerial,
      flurOn: p.getBool('flurOn') ?? true,
      flurOpacity: p.getDouble('flurOpacity') ?? 0.9,
      gstOn: p.getBool('gstOn') ?? false,
      headingUp: p.getBool('headingUp') ?? false,
      keepAwake: p.getBool('keepAwake') ?? false,
      pointsOn: p.getBool('pointsOn') ?? true,
      parcelLabels: p.getBool('parcelLabels') ?? false,
      boundaryInfo: p.getBool('boundaryInfo') ?? true,
      gpsOnly: p.getBool('gpsOnly') ?? true,
      rescueOn: p.getBool('rescueOn') ?? false,
      shadeOn: p.getBool('shadeOn') ?? false,
      shadeOpacity: p.getDouble('shadeStrength') ?? 0.5,
      floodOn: p.getBool('floodOn') ?? false,
      floodOpacity: p.getDouble('floodOpacity') ?? 0.6,
      floodLayers: p.getStringList('floodLayers'),
      hintSeen: p.getBool('hintSeen') ?? false,
      flurLayers: p.getStringList('flurLayers'),
      aerialLayers: p.getStringList('aerialLayers'),
      hidden: (p.getStringList('hidden') ?? const <String>[]).toSet(),
    );
  }

  Future<void> save() async {
    final p = await SharedPreferences.getInstance();
    await p.setString('base', base == BaseMap.topo ? 'topo' : 'aerial');
    await p.setBool('flurOn', flurOn);
    await p.setDouble('flurOpacity', flurOpacity);
    await p.setBool('gstOn', gstOn);
    await p.setBool('headingUp', headingUp);
    await p.setBool('keepAwake', keepAwake);
    await p.setBool('pointsOn', pointsOn);
    await p.setBool('parcelLabels', parcelLabels);
    await p.setBool('boundaryInfo', boundaryInfo);
    await p.setBool('gpsOnly', gpsOnly);
    await p.setBool('rescueOn', rescueOn);
    await p.setBool('shadeOn', shadeOn);
    await p.setDouble('shadeStrength', shadeOpacity);
    await p.setBool('floodOn', floodOn);
    await p.setDouble('floodOpacity', floodOpacity);
    final flood = floodLayers;
    if (flood == null) {
      await p.remove('floodLayers');
    } else {
      await p.setStringList('floodLayers', flood);
    }
    await p.setBool('hintSeen', hintSeen);
    final layers = flurLayers;
    if (layers == null) {
      await p.remove('flurLayers');
    } else {
      await p.setStringList('flurLayers', layers);
    }
    await p.setStringList('hidden', hidden.toList());
    final aerial = aerialLayers;
    if (aerial == null) {
      await p.remove('aerialLayers');
    } else {
      await p.setStringList('aerialLayers', aerial);
    }
  }
}
