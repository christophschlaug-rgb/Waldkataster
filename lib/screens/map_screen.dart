import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as http;
import 'package:latlong2/latlong.dart';
import 'package:path_provider/path_provider.dart';

import '../app_config.dart';
import '../models/forest_models.dart';
import '../models/marked_point.dart';
import '../models/shape_models.dart';
import '../services/geo_calc.dart';
import '../widgets/draw_panel.dart';
import '../services/flurstueck_service.dart';
import '../services/geo_utils.dart';
import '../services/photo_service.dart';
import '../widgets/stand_editor.dart';
import 'damage_sheet.dart';
import 'forest_screen.dart';
import 'object_sheet.dart';
import 'parcel_screen.dart';
import 'shape_screen.dart';
import 'view_screen.dart';
import '../services/backup_service.dart';
import '../services/rescue_service.dart';
import 'emergency_screen.dart';
import '../services/geo_wms_tile_provider.dart';
import '../services/native_bridge.dart';
import '../services/report_service.dart';
import '../services/soil_service.dart';
import '../services/wms_test.dart';
import 'backup_screen.dart';
import 'info_screen.dart';
import '../services/db_service.dart';
import '../services/grenzpunkt_service.dart';
import '../services/heading_tracker.dart';
import '../services/settings_store.dart';
import '../services/tile_cache.dart';
import '../services/wms_service.dart';
import '../widgets/map_widgets.dart';
import 'diagnostics_screen.dart';
import 'point_sheet.dart';
import 'points_screen.dart';

/// Grenzpunkte werden erst ab dieser Zoomstufe geladen und angezeigt.
const double kPointsMinZoom = 16;

class _Sample {
  final double lat;
  final double lon;
  final double acc;
  const _Sample(this.lat, this.lon, this.acc);
}

class _ParcelView {
  final Parcel parcel;
  final ParcelGeometry geometry;
  final LatLng centroid;
  _ParcelView(this.parcel, this.geometry) : centroid = geometry.centroid;
}

/// Laufende Zeichnung einer Flaeche oder Linie.
class _DrawSession {
  final ShapeType type;
  final GeoShape? replace;
  final Damage? convertFrom;
  final List<LatLng> points = [];
  bool recording = false;
  _DrawSession(this.type, {this.replace, this.convertFrom});
}

/// Nachtraegliches Verschieben der Eckpunkte einer Flaeche oder Linie.
class _VertexEdit {
  final GeoShape shape;
  final List<LatLng> points;
  int? selected;
  _VertexEdit(this.shape) : points = List<LatLng>.of(shape.points);
}

class MapScreen extends StatefulWidget {
  const MapScreen({super.key});

  @override
  State<MapScreen> createState() => _MapScreenState();
}

class _MapScreenState extends State<MapScreen> with WidgetsBindingObserver {
  static const MethodChannel _screenChannel =
      MethodChannel('de.meinforstrevier.app/native');

  final MapController _map = MapController();
  final HeadingTracker _heading = HeadingTracker();
  final Distance _distance = const Distance();
  final ValueNotifier<double> _zoom = ValueNotifier<double>(9);
  // Nur in halben Zoomstufen aktualisiert, damit die Marker beim Zoomen
  // nicht dauernd neu gezeichnet werden.
  final ValueNotifier<double> _dotZoom = ValueNotifier<double>(9);

  MapSettings _settings = MapSettings();
  Map<String, WmsService> _services = {};
  TileCachingClient? _client;
  NetworkTileProvider? _provider;

  bool _loading = true;
  String? _fatal;
  String? _dbError;

  Position? _pos;
  StreamSubscription<Position>? _posSub;
  String? _locationMessage;
  bool _follow = true;
  bool _mapReady = false;
  bool _firstFixDone = false;
  DateTime _lastRotate = DateTime.fromMillisecondsSinceEpoch(0);

  final Map<String, int> _tileErrors = {};
  final Map<String, GeoWmsTileProvider> _geoProviders = {};
  String? _lastTileError;

  // Punkte
  Map<String, MarkedPoint> _saved = {};
  List<CadastralPoint> _cad = [];
  LatLngBounds? _loadedBounds;
  Timer? _loadTimer;
  bool _loadingPoints = false;
  String? _pointsMessage;
  String? _pointsDiag;

  // Ziel und Messung
  String? _targetId;
  String _targetName = '';
  LatLng? _targetPos;
  int? _lastBand;
  bool _measuring = false;
  DateTime? _measureEnd;
  Timer? _measureTimer;
  final List<_Sample> _samples = [];

  // Mein Wald
  List<_ParcelView> _parcels = [];
  List<Dept> _depts = [];
  List<ForestObject> _objects = [];
  List<Damage> _damages = [];
  List<GeoShape> _shapes = [];
  _DrawSession? _draw;
  _VertexEdit? _vedit;
  String? _placeChoice;
  bool _backupRunning = false;
  int _dopBadLevel = -1;
  RescueData? _rescue;
  final ValueNotifier<List<RescuePoint>> _rescueView =
      ValueNotifier<List<RescuePoint>>(const []);
  final ValueNotifier<Position?> _posLive = ValueNotifier<Position?>(null);
  Timer? _rescueTimer;
  RescuePoint? _nearestRescue;
  DateTime? _nearestRescueAt;
  final ValueNotifier<bool> _debugTiles = ValueNotifier<bool>(false);
  double _bestAcc = double.infinity;
  DateTime? _bestAccAt;
  DateTime? _lastGoodAt;
  String? _selParcelId;
  bool _pickMode = false;
  bool _pickBusy = false;
  FlurstueckHit? _pending;
  String? _repickId;

  static const List<Color> _deptPalette = [
    Color(0xFF8E24AA),
    Color(0xFF00897B),
    Color(0xFFD81B60),
    Color(0xFF3949AB),
    Color(0xFF7CB342),
    Color(0xFF6D4C41),
    Color(0xFF00ACC1),
    Color(0xFFF4511E),
  ];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _heading.heading.addListener(_onHeading);
    _debugTiles.addListener(_onDebugTiles);
    _loadRescue();
    _bootstrap();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _posSub?.cancel();
    _loadTimer?.cancel();
    _measureTimer?.cancel();
    _heading.heading.removeListener(_onHeading);
    _debugTiles.removeListener(_onDebugTiles);
    _debugTiles.dispose();
    _rescueTimer?.cancel();
    _rescueView.dispose();
    _posLive.dispose();
    _heading.dispose();
    _zoom.dispose();
    _dotZoom.dispose();
    _client?.shutdown();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) {
      _stopSensors();
      _maybeAutoBackup();
    } else if (state == AppLifecycleState.resumed && !_loading) {
      _startSensors();
      _maybeAutoBackup();
    }
  }

  // ------------------------------------------------------------- Start

  Future<Map<String, WmsService>> _loadServices({bool force = false}) async {
    final list = await Future.wait(
      kServiceDefs.map((d) => WmsCatalog.load(d, forceRefresh: force)),
    );
    return {for (final s in list) s.def.id: s};
  }

  Future<void> _bootstrap() async {
    try {
      final settings = await MapSettings.load();
      final support = await getApplicationSupportDirectory();
      final tileDir = Directory('${support.path}/tiles');
      if (!await tileDir.exists()) await tileDir.create(recursive: true);
      unawaited(cleanTileCache(tileDir));

      Map<String, MarkedPoint> saved = {};
      String? dbError;
      List<Parcel> parcels = [];
      List<Dept> depts = [];
      List<ForestObject> objects = [];
      List<Damage> damages = [];
      List<GeoShape> shapes = [];
      try {
        final list = await DbService.instance.all();
        saved = {for (final p in list) p.id: p};
        parcels = await DbService.instance.parcels();
        depts = await DbService.instance.depts();
        objects = await DbService.instance.objects();
        damages = await DbService.instance.damages();
        shapes = await DbService.instance.shapes();
      } catch (e) {
        dbError = e.toString();
      }

      final client = TileCachingClient(http.Client(), tileDir);
      final services = await _loadServices();
      if (!mounted) {
        client.shutdown();
        return;
      }
      client.servicePrefixes = _prefixesOf(services);
      client.onStatsChanged = _onTileStats;
      setState(() {
        _settings = settings;
        _saved = saved;
        _depts = depts;
        _setParcels(parcels);
        _objects = objects;
        _damages = damages;
        _shapes = shapes;
        _dbError = dbError;
        _client = client;
        _provider = NetworkTileProvider(httpClient: client);
        _services = services;
        _loading = false;
      });
      _startSensors();
      _applyKeepAwake();
      _maybeAutoBackup();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _fatal = e.toString();
        _loading = false;
      });
    }
  }

  // ---------------------------------------------------------- Sensoren

  void _startSensors() {
    _startLocation();
    _heading.start();
  }

  void _stopSensors() {
    _posSub?.cancel();
    _posSub = null;
    _heading.stop();
  }

  Future<void> _startLocation() async {
    if (_posSub != null) return;
    try {
      if (!await Geolocator.isLocationServiceEnabled()) {
        if (mounted) {
          setState(() => _locationMessage =
              'Die Standortdienste des Handys sind ausgeschaltet.');
        }
        return;
      }
      var permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
      }
      if (permission == LocationPermission.denied ||
          permission == LocationPermission.deniedForever) {
        if (mounted) {
          setState(() => _locationMessage =
              'Ohne Standortfreigabe kann die Position nicht angezeigt '
              'werden. Bitte in den Android-Einstellungen erlauben.');
        }
        return;
      }
      _posSub = Geolocator.getPositionStream(
        locationSettings: AndroidSettings(
          accuracy: LocationAccuracy.best,
          distanceFilter: 0,
          forceLocationManager: _settings.gpsOnly,
          intervalDuration: const Duration(seconds: 1),
        ),
      ).listen(
        _onPosition,
        onError: (Object e) {
          if (mounted) setState(() => _locationMessage = 'GPS-Fehler: $e');
        },
      );
    } catch (e) {
      if (mounted) setState(() => _locationMessage = 'GPS nicht verfügbar: $e');
    }
  }

  /// Ignoriert einzelne Ausreisser: eine Messung, die deutlich schlechter ist
  /// als die beste der letzten 30 Sekunden, wird hoechstens 20 Sekunden lang
  /// uebergangen. So springen Anzeige und Position weniger.
  bool _acceptFix(Position p) {
    final now = DateTime.now();
    final bestAt = _bestAccAt;
    if (bestAt != null && now.difference(bestAt) > const Duration(seconds: 30)) {
      _bestAcc = double.infinity;
    }
    if (p.accuracy < _bestAcc) {
      _bestAcc = p.accuracy;
      _bestAccAt = now;
    }
    final last = _lastGoodAt;
    final bad = p.accuracy > 25 && p.accuracy > _bestAcc * 2.5;
    if (bad && last != null && now.difference(last) < const Duration(seconds: 20)) {
      return false;
    }
    _lastGoodAt = now;
    return true;
  }

  void _onPosition(Position p) {
    if (!mounted) return;
    if (!_acceptFix(p)) return;
    _posLive.value = p;
    setState(() {
      _pos = p;
      _locationMessage = null;
    });

    if (_measuring && p.accuracy <= 40) {
      _samples.add(_Sample(p.latitude, p.longitude, p.accuracy));
    }
    _updateHaptics(p);
    _recordWalk(p);

    if (!_mapReady) return;
    final ll = LatLng(p.latitude, p.longitude);
    if (!_firstFixDone) {
      _firstFixDone = true;
      _follow = true;
      _map.move(ll, 17);
    } else if (_follow) {
      _map.move(ll, _map.camera.zoom);
    }
  }

  /// Kurze Vibration, wenn man dem Ziel naeher kommt (10 m, 5 m, 2 m).
  void _updateHaptics(Position p) {
    final target = _targetPos;
    if (target == null) return;
    final d = _distance.as(
      LengthUnit.Meter,
      LatLng(p.latitude, p.longitude),
      target,
    );
    final band = d > 10 ? 3 : (d > 5 ? 2 : (d > 2 ? 1 : 0));
    final last = _lastBand;
    if (last != null && band != last) {
      if (band < last) {
        HapticFeedback.heavyImpact();
      } else {
        HapticFeedback.lightImpact();
      }
    }
    _lastBand = band;
  }

  void _onHeading() {
    final h = _heading.heading.value;
    if (h == null || !_settings.headingUp || !_mapReady) return;
    final now = DateTime.now();
    if (now.difference(_lastRotate).inMilliseconds < 120) return;
    _lastRotate = now;
    _map.rotate(-h); // Blickrichtung nach oben
  }

  void _onMapReady() {
    _mapReady = true;
    final p = _pos;
    if (p != null) {
      _firstFixDone = true;
      _map.move(LatLng(p.latitude, p.longitude), 17);
    }
    if (_settings.headingUp) {
      final h = _heading.heading.value;
      if (h != null) _map.rotate(-h);
    }
    _zoom.value = _map.camera.zoom;
    _dotZoom.value = (_map.camera.zoom * 2).floor() / 2;
    _scheduleLoadPoints(_map.camera);
    _updateRescueView(_map.camera);
  }

  void _onCameraChanged(MapCamera camera, bool hasGesture) {
    _zoom.value = camera.zoom;
    final q = (camera.zoom * 2).floor() / 2;
    if (q != _dotZoom.value) _dotZoom.value = q;
    if (hasGesture && _follow) setState(() => _follow = false);
    _scheduleLoadPointsAndRescue(camera);
  }

  Future<void> _applyKeepAwake() async {
    try {
      await _screenChannel
          .invokeMethod<void>('keepOn', {'on': _settings.keepAwake});
    } catch (_) {}
  }

  // ------------------------------------------------------ Grenzpunkte

  void _scheduleLoadPointsAndRescue(MapCamera camera) {
    _scheduleRescueView();
    _scheduleLoadPoints(camera);
  }

  void _scheduleLoadPoints(MapCamera camera) {
    _loadTimer?.cancel();
    if (!_settings.pointsOn) return;
    _loadTimer = Timer(
      const Duration(milliseconds: 700),
      () => _loadPoints(camera),
    );
  }

  Future<void> _loadPoints(MapCamera camera) async {
    if (!mounted || !_settings.pointsOn) return;

    if (camera.zoom < kPointsMinZoom) {
      if (_cad.isNotEmpty || _pointsMessage == null) {
        setState(() {
          _cad = [];
          _loadedBounds = null;
          _pointsMessage = 'Für Grenzpunkte näher heranzoomen';
        });
      }
      return;
    }

    final b = camera.visibleBounds;
    final lb = _loadedBounds;
    if (lb != null && lb.contains(b.northWest) && lb.contains(b.southEast)) {
      return;
    }

    final dLat = (b.north - b.south) * 0.3;
    final dLon = (b.east - b.west) * 0.3;
    final west = b.west - dLon;
    final south = b.south - dLat;
    final east = b.east + dLon;
    final north = b.north + dLat;

    setState(() => _loadingPoints = true);
    final res = await GrenzpunktService.fetch(west, south, east, north);
    if (!mounted) return;
    setState(() {
      _loadingPoints = false;
      if (res.error != null) {
        _loadedBounds = null;
        _pointsMessage = 'Grenzpunkte nicht geladen: ${res.error}';
        _pointsDiag = 'Fehler: ${res.error}';
      } else {
        _cad = res.points;
        _loadedBounds = LatLngBounds(LatLng(south, west), LatLng(north, east));
        _pointsMessage = null;
        _pointsDiag = '${res.points.length} Grenzpunkte geladen '
            '(${res.pages} Seite(n)'
            '${res.matched != null ? ', laut Dienst ${res.matched} im Ausschnitt' : ''})';
      }
    });
  }

  // ------------------------------------------------------------ Punkte

  Future<void> _savePoint(MarkedPoint p) async {
    try {
      await DbService.instance.upsert(p);
      if (!mounted) return;
      setState(() {
        _saved[p.id] = p;
        if (_targetId == p.id) _targetName = p.name;
      });
    } catch (e) {
      _snack('Speichern nicht möglich: $e');
    }
  }

  Future<void> _deletePoint(MarkedPoint p) async {
    try {
      await DbService.instance.delete(p.id);
      if (!mounted) return;
      setState(() {
        _saved.remove(p.id);
        if (_targetId == p.id) _clearTarget();
      });
    } catch (e) {
      _snack('Löschen nicht möglich: $e');
    }
  }

  Future<void> _openPointSheet(
    MarkedPoint p, {
    Map<String, dynamic>? attrs,
  }) async {
    Map<String, dynamic>? attributes = attrs;
    if (attributes == null && p.attributesJson != null) {
      try {
        attributes =
            (jsonDecode(p.attributesJson!) as Map).cast<String, dynamic>();
      } catch (_) {}
    }
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) => PointSheet(
        point: p,
        attributes: attributes,
        isTarget: _targetId == p.id,
        onSave: _savePoint,
        onToggleTarget: () {
          Navigator.pop(ctx);
          if (_targetId == p.id) {
            setState(_clearTarget);
          } else {
            _setTarget(p);
          }
        },
        onDelete: (p.isOwn || _saved.containsKey(p.id))
            ? () => _deletePoint(p)
            : null,
      ),
    );
  }

  void _onCadastralTap(CadastralPoint c) {
    final id = 'k:${c.id}';
    final p = _saved[id] ??
        MarkedPoint(
          id: id,
          kind: 'kataster',
          name: 'Grenzpunkt ${c.title}',
          lat: c.lat,
          lon: c.lon,
          attributesJson: jsonEncode(c.properties),
          updatedAt: DateTime.now(),
        );
    _openPointSheet(p, attrs: c.properties);
  }

  int get _ownCount => _saved.values.where((p) => p.isOwn).length;

  double _meters(LatLng from, double lat, double lon) {
    final dy = (lat - from.latitude) * 110574.0;
    final dx = (lon - from.longitude) *
        111320.0 *
        math.cos(from.latitude * math.pi / 180);
    return math.sqrt(dx * dx + dy * dy);
  }

  /// Antippen der Karte: der naechste Punkt bzw. das naechste Objekt in ca.
  /// 26 Bildpunkten Umkreis wird geoeffnet. Sonst gilt: im Auswahlmodus wird
  /// das Flurstueck geladen, sonst die angetippte eigene Parzelle gezeigt.
  void _onMapTap(LatLng tap) {
    if (_vedit != null) {
      _vertexTap(tap);
      return;
    }
    if (_draw != null) {
      _drawAddPoint(tap);
      return;
    }
    final place = _placeChoice;
    if (place != null) {
      setState(() => _placeChoice = null);
      _createByChoice(place, tap, null);
      return;
    }
    final zoom = _map.camera.zoom;
    final metersPerPixel =
        156543.034 * math.cos(tap.latitude * math.pi / 180) / math.pow(2, zoom);
    double best = 26 * metersPerPixel;
    CadastralPoint? cad;
    MarkedPoint? own;
    ForestObject? obj;
    Damage? dmg;
    RescuePoint? resc;

    void clear() {
      resc = null;
      cad = null;
      own = null;
      obj = null;
      dmg = null;
    }

    if (_settings.pointsOn) {
      for (final c in _cad) {
        final d = _meters(tap, c.lat, c.lon);
        if (d < best) {
          best = d;
          clear();
          cad = c;
        }
      }
    }
    for (final p in _saved.values) {
      if (!p.isOwn || !_vis('own')) continue;
      final d = _meters(tap, p.lat, p.lon);
      if (d < best) {
        best = d;
        clear();
        own = p;
      }
    }
    for (final o in _objects) {
      if (!_vis(o.kind)) continue;
      final d = _meters(tap, o.lat, o.lon);
      if (d < best) {
        best = d;
        clear();
        obj = o;
      }
    }
    for (final x in _damages) {
      if (!_vis('damages')) continue;
      final d = _meters(tap, x.lat, x.lon);
      if (d < best) {
        best = d;
        clear();
        dmg = x;
      }
    }

    if (_settings.rescueOn && zoom >= 12) {
      for (final r in _rescueView.value) {
        final d = _meters(tap, r.lat, r.lon);
        if (d < best) {
          best = d;
          clear();
          resc = r;
        }
      }
    }
    final hitResc = resc;
    final hitDamage = dmg;
    final hitObject = obj;
    final hitOwn = own;
    final hitCad = cad;
    if (hitResc != null) {
      _openRescueSheet(hitResc);
      return;
    }
    if (hitDamage != null) {
      _openDamageSheet(hitDamage);
      return;
    }
    if (hitObject != null) {
      _openObjectSheet(hitObject);
      return;
    }
    if (hitOwn != null) {
      _openPointSheet(hitOwn);
      return;
    }
    if (hitCad != null) {
      _onCadastralTap(hitCad);
      return;
    }

    final hitShape = _shapeAt(tap, 26 * metersPerPixel);
    if (hitShape != null) {
      _openShape(hitShape);
      return;
    }

    if (_repickId != null) {
      _pickParcelAt(tap);
      return;
    }
    for (final v in (_vis('parcels') ? _parcels : <_ParcelView>[])) {
      if (v.geometry.contains(tap)) {
        _showParcelQuick(v.parcel);
        return;
      }
    }
    if (_pickMode) _pickParcelAt(tap);
  }

  // ------------------------------------------------------ Mein Wald

  Color _deptColor(String? deptId) {
    if (deptId == null) return const Color(0xFFFFA000);
    final i = _depts.indexWhere((d) => d.id == deptId);
    if (i < 0) return const Color(0xFFFFA000);
    return _deptPalette[i % _deptPalette.length];
  }

  void _setParcels(List<Parcel> list) {
    final views = <_ParcelView>[];
    for (final p in list) {
      final g = ParcelGeometry.fromJsonString(p.geometryJson);
      if (g != null) views.add(_ParcelView(p, g));
    }
    _parcels = views;
  }

  Future<void> _reloadForest() async {
    try {
      final parcels = await DbService.instance.parcels();
      final depts = await DbService.instance.depts();
      final objects = await DbService.instance.objects();
      final damages = await DbService.instance.damages();
      final shapes = await DbService.instance.shapes();
      if (!mounted) return;
      setState(() {
        _depts = depts;
        _setParcels(parcels);
        _objects = objects;
        _damages = damages;
        _shapes = shapes;
      });
    } catch (e) {
      _snack('Daten konnten nicht geladen werden: $e');
    }
  }

  String? _parcelIdAt(LatLng p) {
    for (final v in _parcels) {
      if (v.geometry.contains(p)) return v.parcel.id;
    }
    return null;
  }

  String? _parcelName(String? id) {
    if (id == null) return null;
    for (final v in _parcels) {
      if (v.parcel.id == id) return v.parcel.name;
    }
    return null;
  }

  void _fitPoints(List<LatLng> pts) {
    if (pts.isEmpty) {
      _snack('Noch keine Parzellen vorhanden.');
      return;
    }
    if (!_mapReady) return;
    setState(() => _follow = false);
    _map.fitCamera(
      CameraFit.bounds(
        bounds: LatLngBounds.fromPoints(pts),
        padding: const EdgeInsets.all(48),
      ),
    );
  }

  Future<void> _handleAction(String? r) async {
    if (r == null) return;
    final i = r.indexOf(':');
    if (i < 0) return;
    final kind = r.substring(0, i);
    final id = r.substring(i + 1);
    if (kind == 'parcel') {
      for (final v in _parcels) {
        if (v.parcel.id == id) {
          _fitPoints(v.geometry.allPoints);
          return;
        }
      }
    } else if (kind == 'dept') {
      _fitPoints([
        for (final v in _parcels)
          if (v.parcel.deptId == id) ...v.geometry.allPoints,
      ]);
    } else if (kind == 'shape' || kind == 'shapetarget') {
      for (final s in _shapes) {
        if (s.id == id) {
          if (kind == 'shape') {
            _fitPoints(s.points);
          } else {
            final c = centroidOf(s.points);
            await _setTargetRaw(
              id: s.id,
              name: s.title,
              lat: c.latitude,
              lon: c.longitude,
            );
          }
          return;
        }
      }
    } else if (kind == 'editpoints') {
      for (final s in _shapes) {
        if (s.id == id) {
          _startVertexEdit(s);
          return;
        }
      }
    } else if (kind == 'redraw') {
      for (final s in _shapes) {
        if (s.id == id) {
          _startDraw(s.type, replace: s);
          return;
        }
      }
    } else if (kind == 'damage') {
      for (final d in _damages) {
        if (d.id == id) {
          if (_mapReady) {
            setState(() => _follow = false);
            _map.move(LatLng(d.lat, d.lon), 19);
          }
          await _openDamageSheet(d);
          return;
        }
      }
    } else if (kind == 'repick') {
      setState(() {
        _repickId = id;
        _pickMode = true;
      });
      _snack('Tippe jetzt das neue Flurstück auf der Karte an.');
    } else if (kind == 'object') {
      for (final o in _objects) {
        if (o.id == id) {
          if (_mapReady) {
            setState(() => _follow = false);
            _map.move(LatLng(o.lat, o.lon), 19);
          }
          await _openObjectSheet(o);
          return;
        }
      }
    }
  }

  Future<void> _openForest() async {
    final r = await Navigator.of(context).push<String>(
      MaterialPageRoute(builder: (_) => const ForestScreen()),
    );
    await _reloadForest();
    await _handleAction(r);
  }

  Future<void> _openParcel(Parcel p) async {
    final r = await Navigator.of(context).push<String>(
      MaterialPageRoute(builder: (_) => ParcelScreen(parcel: p)),
    );
    await _reloadForest();
    await _handleAction(r);
  }

  void _showParcelQuick(Parcel p) {
    setState(() => _selParcelId = p.id);
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                p.name,
                style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 4),
              Text('Flurstück: ${p.label.isEmpty ? '–' : p.label}'),
              Text('Fläche: ${formatArea(p.area)}'),
              const SizedBox(height: 12),
              FilledButton.icon(
                onPressed: () {
                  Navigator.pop(ctx);
                  _openParcel(p);
                },
                icon: const Icon(Icons.description_outlined),
                label: const Text('Steckbrief öffnen'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Nutzung, Lage und Bodentyp aus dem Kataster in die Bestandsaufnahme
  /// uebernehmen (ohne vorhandene Eintraege zu ueberschreiben).
  Future<void> _applyCadastreToStand(
    String ownerId,
    FlurstueckHit hit,
    SoilResult soil,
  ) async {
    final notes = <String>[
      if (hit.nutzung != null) 'Nutzung laut Kataster: ${hit.nutzung}',
      if (hit.lage != null) 'Lage: ${hit.lage}',
    ];
    final boden = soil.text ?? '';
    if (notes.isEmpty && boden.isEmpty) return;
    final existing = await DbService.instance.stand(ownerId);
    if (existing == null) {
      await DbService.instance.upsertStand(
        Stand(
          ownerId: ownerId,
          boden: boden,
          bemerkungen: notes.join('\n'),
          updatedAt: DateTime.now(),
        ),
      );
    } else if (boden.isNotEmpty && existing.boden.isEmpty) {
      await DbService.instance.upsertStand(
        Stand(
          ownerId: ownerId,
          hauptbaumart: existing.hauptbaumart,
          mischbaumarten: existing.mischbaumarten,
          alter: existing.alter,
          struktur: existing.struktur,
          zustand: existing.zustand,
          bemerkungen: existing.bemerkungen,
          boden: boden,
          updatedAt: DateTime.now(),
        ),
      );
    }
  }

  /// Auswahlmodus: Flurstueck an der angetippten Stelle laden und als
  /// eigene Parzelle speichern (oder einer vorhandenen Parzelle neu zuordnen).
  Future<void> _pickParcelAt(LatLng at) async {
    if (_pickBusy) return;
    setState(() => _pickBusy = true);
    final res = await FlurstueckService.at(at);
    if (!mounted) return;
    setState(() => _pickBusy = false);

    final hit = res.hit;
    if (hit == null) {
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Flurstück nicht geladen'),
          content: SingleChildScrollView(
            child: SelectableText(res.error ?? 'Kein Flurstück gefunden.'),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Schließen'),
            ),
          ],
        ),
      );
      return;
    }

    Parcel? target;
    final repickId = _repickId;
    if (repickId != null) {
      for (final v in _parcels) {
        if (v.parcel.id == repickId) target = v.parcel;
      }
    }

    final soil = await SoilService.at(hit.geometry.centroid);
    if (!mounted) return;
    setState(() => _pending = hit);
    final controller = TextEditingController(text: hit.label);
    final answer = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(target == null ? 'Parzelle speichern' : 'Flurstück neu zuordnen'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Flurstück: ${hit.label}\nFläche: ${formatArea(hit.area)}'
                '${hit.lage != null ? '\nLage: ${hit.lage}' : ''}'
                '${hit.nutzung != null ? '\nNutzung laut Kataster: ${hit.nutzung}' : ''}'
                '${soil.text != null ? '\nBoden: ${soil.text}' : ''}',
              ),
              const SizedBox(height: 12),
              if (target == null)
                TextField(
                  controller: controller,
                  autofocus: true,
                  decoration: const InputDecoration(
                    labelText: 'Name der Parzelle',
                    border: OutlineInputBorder(),
                  ),
                )
              else
                Text('Das gewählte Flurstück ersetzt die Fläche der Parzelle '
                    '"${target.name}".'),
              ExpansionTile(
                tilePadding: EdgeInsets.zero,
                title: const Text('Angaben des Dienstes'),
                children: [
                  for (final e in hit.props.entries)
                    Align(
                      alignment: Alignment.centerLeft,
                      child: Padding(
                        padding: const EdgeInsets.only(bottom: 4),
                        child: Text(
                          '${e.key}: ${e.value}',
                          style: const TextStyle(fontSize: 12),
                        ),
                      ),
                    ),
                ],
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Abbrechen'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, controller.text.trim()),
            child: Text(target == null ? 'Speichern' : 'Zuordnen'),
          ),
        ],
      ),
    );
    if (!mounted) return;
    setState(() => _pending = null);
    if (answer == null) return;

    try {
      if (target != null) {
        await DbService.instance.upsertParcel(
          Parcel(
            id: target.id,
            name: target.name,
            label: hit.label,
            area: hit.area,
            geometryJson: hit.geometry.toJsonString(),
            attrsJson: jsonEncode(hit.props),
            deptId: target.deptId,
            updatedAt: DateTime.now(),
          ),
        );
        await _applyCadastreToStand('p:${target.id}', hit, soil);
        setState(() {
          _repickId = null;
          _pickMode = false;
        });
        await _reloadForest();
        _snack('Flurstück neu zugeordnet');
      } else {
        if (answer.isEmpty) return;
        await DbService.instance.upsertParcel(
          Parcel(
            id: 'f:${hit.id}',
            name: answer,
            label: hit.label,
            area: hit.area,
            geometryJson: hit.geometry.toJsonString(),
            attrsJson: jsonEncode(hit.props),
            updatedAt: DateTime.now(),
          ),
        );
        await _applyCadastreToStand('p:f:${hit.id}', hit, soil);
        await _reloadForest();
        _snack('Parzelle "$answer" gespeichert');
      }
    } catch (e) {
      _snack('Speichern nicht möglich: $e');
    }
  }

  // ------------------------------------------------ Flaechen und Linien

  List<ParcelRef> _parcelRefs() =>
      [for (final v in _parcels) ParcelRef(v.parcel.id, v.geometry)];

  Future<void> _chooseShapeType() async {
    final choice = await showModalBottomSheet<ShapeType>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Text(
                'Was möchtest du zeichnen?',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
              ),
            ),
            for (final t in kShapeTypes)
              ListTile(
                leading: Icon(t.icon, color: t.color),
                title: Text(t.label),
                subtitle: t.isLine ? const Text('Linie mit Breite') : null,
                onTap: () => Navigator.pop(ctx, t),
              ),
          ],
        ),
      ),
    );
    if (choice != null) _startDraw(choice);
  }

  void _startDraw(ShapeType type, {GeoShape? replace, Damage? convertFrom}) {
    setState(() {
      _pickMode = false;
      _repickId = null;
      _draw = _DrawSession(type, replace: replace, convertFrom: convertFrom);
    });
    _snack(
      'Tippe ${type.isLine ? 'die Punkte der Linie' : 'die Eckpunkte der Fläche'} '
      'an oder starte die Aufzeichnung.',
    );
  }

  void _drawAddPoint(LatLng p) {
    final d = _draw;
    if (d == null) return;
    setState(() => d.points.add(p));
  }

  void _drawUndo() {
    final d = _draw;
    if (d == null || d.points.isEmpty) return;
    setState(() => d.points.removeLast());
  }

  void _drawAddHere() {
    final p = _pos;
    if (p == null) {
      _snack(_locationMessage ?? 'Noch kein GPS-Signal.');
      return;
    }
    _drawAddPoint(LatLng(p.latitude, p.longitude));
  }

  void _drawToggleRecord() {
    final d = _draw;
    if (d == null) return;
    if (!d.recording && _pos == null) {
      _snack(_locationMessage ?? 'Noch kein GPS-Signal.');
      return;
    }
    setState(() => d.recording = !d.recording);
    if (d.recording) {
      _snack('Aufzeichnung gestartet: gehe die Grenze ab (Punkte alle 3 m).');
    }
  }

  /// Beim Gehen alle ca. 3 m einen Punkt aufnehmen (nur bei brauchbarem GPS).
  void _recordWalk(Position p) {
    final d = _draw;
    if (d == null || !d.recording || !mounted) return;
    if (p.accuracy > 25) return;
    if (d.points.isNotEmpty &&
        _meters(d.points.last, p.latitude, p.longitude) < 3) {
      return;
    }
    setState(() => d.points.add(LatLng(p.latitude, p.longitude)));
  }

  void _drawCancel() => setState(() => _draw = null);

  Future<void> _drawFinish() async {
    final d = _draw;
    if (d == null) return;
    final needed = d.type.isLine ? 2 : 3;
    if (d.points.length < needed) {
      _snack('Zu wenige Punkte.');
      return;
    }

    // Aufgezeichnete Routen glaetten (Abweichung bis 2 m entfernen)
    final pts = simplifyPoints(d.points, 2.0);
    final base = d.replace;
    final dmg = d.convertFrom;
    final width = base?.width ?? (d.type.isLine ? d.type.defaultWidth : 0.0);
    final stats = computeShapeStats(
      isLine: d.type.isLine,
      points: pts,
      width: width,
      parcels: _parcelRefs(),
    );

    final now = DateTime.now();
    final GeoShape shape;
    if (base != null) {
      shape = base.copyWith(
        points: pts,
        areaM2: stats.areaM2,
        lengthM: stats.lengthM,
        shares: stats.shares,
      );
    } else {
      shape = GeoShape(
        id: newId('s'),
        kind: d.type.key,
        points: pts,
        width: width,
        dateOn: dmg?.foundOn ??
            (d.type.hasDate ? DateTime(now.year, now.month, now.day) : null),
        status: dmg?.status ??
            (d.type.statusOptions.isNotEmpty ? d.type.statusOptions.first : ''),
        amount: dmg?.amount,
        note: dmg?.note ?? '',
        photos: dmg?.photos ?? const [],
        areaM2: stats.areaM2,
        lengthM: stats.lengthM,
        shares: stats.shares,
        updatedAt: now,
      );
    }

    try {
      await DbService.instance.upsertShape(shape);
      // Aus einem Punkt wurde eine Flaeche: den Punkt entfernen
      if (dmg != null && base == null) {
        await DbService.instance.deleteDamage(dmg.id);
      }
    } catch (e) {
      _snack('Speichern nicht möglich: $e');
      return;
    }
    if (!mounted) return;
    setState(() => _draw = null);
    await _reloadForest();
    _snack(
      '${shape.type.label} gespeichert: '
      '${shape.isLine ? formatMeters(shape.lengthM) : formatArea(shape.areaM2)}',
    );
    await _openShape(shape);
  }

  Future<void> _openShape(GeoShape s) async {
    final r = await Navigator.of(context).push<String>(
      MaterialPageRoute(
        builder: (_) => ShapeScreen(
          shape: s,
          parcels: [for (final v in _parcels) v.parcel],
          allShapes: _shapes,
        ),
      ),
    );
    await _reloadForest();
    await _handleAction(r);
  }

  /// Flaeche oder Linie an der angetippten Stelle (Linien zuerst, dann die
  /// kleinste Flaeche).
  GeoShape? _shapeAt(LatLng tap, double radiusM) {
    GeoShape? best;
    var bestScore = double.infinity;
    for (final s in _shapes) {
      if (!_vis('shape:${s.kind}')) continue;
      double? score;
      if (s.isLine) {
        final d = distanceToLineM(tap, s.points);
        if (d <= radiusM) score = d;
      } else if (s.points.length >= 3 && pointInRing(tap, s.points)) {
        score = 1000000 + s.areaM2;
      }
      if (score != null && score < bestScore) {
        bestScore = score;
        best = s;
      }
    }
    return best;
  }

  // ------------------------------------------ Eckpunkte verschieben

  void _startVertexEdit(GeoShape s) {
    setState(() {
      _pickMode = false;
      _repickId = null;
      _draw = null;
      _vedit = _VertexEdit(s);
    });
    _fitPoints(s.points);
    _snack('Tippe einen Punkt an und danach die neue Stelle auf der Karte.');
  }

  void _vertexTap(LatLng tap) {
    final v = _vedit;
    if (v == null) return;
    final metersPerPixel = 156543.034 *
        math.cos(tap.latitude * math.pi / 180) /
        math.pow(2, _map.camera.zoom);
    var best = 30 * metersPerPixel;
    int? hit;
    for (var i = 0; i < v.points.length; i++) {
      final d = _meters(tap, v.points[i].latitude, v.points[i].longitude);
      if (d < best) {
        best = d;
        hit = i;
      }
    }
    final sel = v.selected;
    if (hit == null && sel == null) {
      _snack('Tippe zuerst den Punkt an, den du verschieben möchtest.');
      return;
    }
    setState(() {
      if (hit != null) {
        v.selected = hit;
      } else if (sel != null) {
        v.points[sel] = tap;
      }
    });
  }

  void _vertexHere() {
    final v = _vedit;
    final sel = v?.selected;
    if (v == null || sel == null) return;
    final p = _pos;
    if (p == null) {
      _snack(_locationMessage ?? 'Noch kein GPS-Signal.');
      return;
    }
    setState(() => v.points[sel] = LatLng(p.latitude, p.longitude));
  }

  /// Fuegt hinter dem gewaehlten Punkt einen neuen in die Mitte der Strecke ein.
  void _vertexInsert() {
    final v = _vedit;
    final sel = v?.selected;
    if (v == null || sel == null) return;
    final n = v.points.length;
    var a = sel;
    var b = sel + 1;
    if (b >= n) {
      if (v.shape.isLine) {
        a = sel - 1;
        b = sel;
      } else {
        b = 0;
      }
    }
    final mid = LatLng(
      (v.points[a].latitude + v.points[b].latitude) / 2,
      (v.points[a].longitude + v.points[b].longitude) / 2,
    );
    setState(() {
      v.points.insert(a + 1, mid);
      v.selected = a + 1;
    });
  }

  void _vertexDelete() {
    final v = _vedit;
    final sel = v?.selected;
    if (v == null || sel == null) return;
    final min = v.shape.isLine ? 2 : 3;
    if (v.points.length <= min) {
      _snack('Es müssen mindestens $min Punkte bleiben.');
      return;
    }
    setState(() {
      v.points.removeAt(sel);
      v.selected = null;
    });
  }

  void _vertexCancel() => setState(() => _vedit = null);

  Future<void> _vertexFinish() async {
    final v = _vedit;
    if (v == null) return;
    final shape = v.shape;
    final stats = computeShapeStats(
      isLine: shape.isLine,
      points: v.points,
      width: shape.width,
      parcels: _parcelRefs(),
    );
    final updated = shape.copyWith(
      points: List<LatLng>.of(v.points),
      areaM2: stats.areaM2,
      lengthM: stats.lengthM,
      shares: stats.shares,
    );
    try {
      await DbService.instance.upsertShape(updated);
    } catch (e) {
      _snack('Speichern nicht möglich: $e');
      return;
    }
    if (!mounted) return;
    setState(() => _vedit = null);
    await _reloadForest();
    _snack(
      '${updated.type.label} geändert: '
      '${updated.isLine ? formatMeters(updated.lengthM) : formatArea(updated.areaM2)}',
    );
    await _openShape(updated);
  }

  Widget _buildVertexPanel() {
    final v = _vedit;
    if (v == null) return const SizedBox.shrink();
    final pts = v.points;
    final area = (!v.shape.isLine && pts.length >= 3) ? ringAreaM2(pts) : 0.0;
    return Positioned(
      left: 8,
      right: 8,
      bottom: 30,
      child: SafeArea(
        top: false,
        child: VertexPanel(
          type: v.shape.type,
          pointCount: pts.length,
          selected: v.selected,
          areaM2: area,
          lengthM: lineLengthM(pts),
          accuracyM: _pos?.accuracy,
          onInsert: _vertexInsert,
          onDelete: _vertexDelete,
          onHere: _vertexHere,
          onFinish: _vertexFinish,
          onCancel: _vertexCancel,
        ),
      ),
    );
  }

  Widget _buildDrawPanel() {
    final d = _draw;
    if (d == null) return const SizedBox.shrink();
    final pts = d.points;
    final area = (!d.type.isLine && pts.length >= 3) ? ringAreaM2(pts) : 0.0;
    return Positioned(
      left: 8,
      right: 8,
      bottom: 30,
      child: SafeArea(
        top: false,
        child: DrawPanel(
          type: d.type,
          pointCount: pts.length,
          areaM2: area,
          lengthM: lineLengthM(pts),
          recording: d.recording,
          accuracyM: _pos?.accuracy,
          onUndo: _drawUndo,
          onToggleRecord: _drawToggleRecord,
          onAddHere: _drawAddHere,
          onFinish: _drawFinish,
          onCancel: _drawCancel,
        ),
      ),
    );
  }

  // ------------------------------------------------ Kaefernest, Sturmschaden

  Future<void> _createDamage(String kind, LatLng at, double? accuracy) async {
    final now = DateTime.now();
    final d = Damage(
      id: newId('x'),
      kind: kind,
      lat: at.latitude,
      lon: at.longitude,
      accuracy: accuracy,
      foundOn: DateTime(now.year, now.month, now.day),
      status: kind == 'kaefer' ? 'Neu' : 'Nicht aufgearbeitet',
      parcelId: _parcelIdAt(at),
      updatedAt: now,
    );
    await _openDamageSheet(d, isNew: true);
  }

  Future<void> _openDamageSheet(Damage d, {bool isNew = false}) async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) => DamageSheet(
        damage: d,
        isNew: isNew,
        parcelName: _parcelName(d.parcelId),
        onSave: _saveDamage,
        onDelete: () => _deleteDamage(d),
        onDrawArea: isNew
            ? null
            : () => _startDraw(shapeTypeOf(d.kind), convertFrom: d),
        onTarget: () => _setTargetRaw(
          id: d.id,
          name: d.title,
          lat: d.lat,
          lon: d.lon,
        ),
      ),
    );
  }

  Future<void> _saveDamage(Damage d) async {
    try {
      final saved = d.parcelId == null
          ? d.copyWith(parcelId: _parcelIdAt(LatLng(d.lat, d.lon)))
          : d;
      await DbService.instance.upsertDamage(saved);
      if (!mounted) return;
      setState(() {
        final i = _damages.indexWhere((x) => x.id == saved.id);
        if (i >= 0) {
          _damages[i] = saved;
        } else {
          _damages.insert(0, saved);
        }
        if (_targetId == saved.id) _targetName = saved.title;
      });
    } catch (e) {
      _snack('Speichern nicht möglich: $e');
    }
  }

  Future<void> _deleteDamage(Damage d) async {
    try {
      for (final path in d.photos) {
        await PhotoService.deleteFile(path);
      }
      await DbService.instance.deleteDamage(d.id);
      if (!mounted) return;
      setState(() {
        _damages.removeWhere((x) => x.id == d.id);
        if (_targetId == d.id) _clearTarget();
      });
    } catch (e) {
      _snack('Löschen nicht möglich: $e');
    }
  }

  // -------------------------------------------- Jagdeinrichtung, Habitatbaum

  /// Anlegen-Menue. Mit [at] (langes Druecken) steht die Stelle fest, sonst
  /// wird nach der Auswahl gefragt: eigene Position oder Stelle auf der Karte.
  Future<void> _showCreateMenu(LatLng? at, {double? accuracy}) async {
    final choice = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.adjust),
              title: const Text('Eigener Punkt'),
              subtitle: const Text('Markierung mit Status und Notiz'),
              onTap: () => Navigator.pop(ctx, 'point'),
            ),
            ListTile(
              leading: const Icon(Icons.cabin),
              title: const Text('Jagdeinrichtung'),
              subtitle: const Text('Leiter, Bock, Kanzel'),
              onTap: () => Navigator.pop(ctx, 'jagd'),
            ),
            ListTile(
              leading: const Icon(Icons.park),
              title: const Text('Habitatbaum'),
              onTap: () => Navigator.pop(ctx, 'habitat'),
            ),
            ListTile(
              leading: const Icon(Icons.star),
              title: const Text('Zukunftsbaum (Z-Baum)'),
              onTap: () => Navigator.pop(ctx, 'zbaum'),
            ),
            ListTile(
              leading: const Icon(Icons.grass),
              title: const Text('Anpflanzung'),
              subtitle: const Text('Einzelne Bäume oder kleine Gruppe'),
              onTap: () => Navigator.pop(ctx, 'pflanz'),
            ),
            ListTile(
              leading: const Icon(Icons.gesture),
              title: const Text('Fläche zeichnen'),
              subtitle: const Text(
                'Käfernest, Sturmschaden, Wildschaden, Anpflanzung, '
                'Polterplatz, Rückegasse, Jagdschneise, Weg',
              ),
              onTap: () => Navigator.pop(ctx, 'flaeche'),
            ),
          ],
        ),
      ),
    );
    if (choice == null) return;
    if (choice == 'flaeche') {
      await _chooseShapeType();
      return;
    }

    var target = at;
    var acc = accuracy;
    if (target == null) {
      final where =
          (choice == 'habitat' || choice == 'zbaum') ? 'here' : await _askWhere();
      if (where == null) return;
      if (where == 'here') {
        final p = _pos;
        if (p == null) {
          _snack(_locationMessage ?? 'Noch kein GPS-Signal.');
          return;
        }
        target = LatLng(p.latitude, p.longitude);
        acc = p.accuracy;
      } else {
        setState(() => _placeChoice = choice);
        return;
      }
    }
    final t = target;
    if (t == null) return;
    await _createByChoice(choice, t, acc);
  }

  Future<String?> _askWhere() {
    return showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Text(
                'Wo soll der Punkt liegen?',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
              ),
            ),
            ListTile(
              leading: const Icon(Icons.my_location),
              title: const Text('An meiner Position'),
              onTap: () => Navigator.pop(ctx, 'here'),
            ),
            ListTile(
              leading: const Icon(Icons.touch_app),
              title: const Text('Stelle auf der Karte antippen'),
              onTap: () => Navigator.pop(ctx, 'map'),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _createByChoice(String choice, LatLng at, double? accuracy) async {
    if (choice == 'point') {
      await _createOwnPoint(at);
    } else if (choice == 'jagd' ||
        choice == 'habitat' ||
        choice == 'pflanz' ||
        choice == 'zbaum') {
      await _createObject(choice, at, accuracy);
    }
  }

  void _showCreateMenuHere() => _showCreateMenu(null);

  Future<void> _createObject(String kind, LatLng at, double? accuracy) async {
    final o = ForestObject(
      id: newId('o'),
      kind: kind,
      lat: at.latitude,
      lon: at.longitude,
      accuracy: accuracy,
      zustand: kind == 'pflanz' ? 'Gepflanzt' : (kind == 'zbaum' ? 'Ausgewählt' : ''),
      checkedOn: (kind == 'pflanz' || kind == 'zbaum') ? DateTime.now() : null,
      parcelId: _parcelIdAt(at),
      updatedAt: DateTime.now(),
    );
    await _openObjectSheet(o, isNew: true);
  }

  Future<void> _openObjectSheet(ForestObject o, {bool isNew = false}) async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) => ObjectSheet(
        object: o,
        isNew: isNew,
        parcelName: _parcelName(o.parcelId),
        onSave: _saveObject,
        onDelete: () => _deleteObject(o),
        onTarget: () => _setTargetRaw(
          id: o.id,
          name: o.title,
          lat: o.lat,
          lon: o.lon,
        ),
      ),
    );
  }

  Future<void> _saveObject(ForestObject o) async {
    try {
      final saved = o.parcelId == null
          ? o.copyWith(parcelId: _parcelIdAt(LatLng(o.lat, o.lon)))
          : o;
      await DbService.instance.upsertObject(saved);
      if (!mounted) return;
      setState(() {
        final i = _objects.indexWhere((x) => x.id == saved.id);
        if (i >= 0) {
          _objects[i] = saved;
        } else {
          _objects.insert(0, saved);
        }
        if (_targetId == saved.id) _targetName = saved.title;
      });
    } catch (e) {
      _snack('Speichern nicht möglich: $e');
    }
  }

  Future<void> _deleteObject(ForestObject o) async {
    try {
      await DbService.instance.deleteObject(o.id);
      if (!mounted) return;
      setState(() {
        _objects.removeWhere((x) => x.id == o.id);
        if (_targetId == o.id) _clearTarget();
      });
    } catch (e) {
      _snack('Löschen nicht möglich: $e');
    }
  }

  Future<void> _createOwnPoint(LatLng at) async {
    final controller = TextEditingController(text: 'Punkt ${_ownCount + 1}');
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Eigenen Punkt anlegen'),
        content: TextField(
          controller: controller,
          autofocus: true,
          textCapitalization: TextCapitalization.sentences,
          decoration: const InputDecoration(
            labelText: 'Name',
            border: OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Abbrechen'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, controller.text.trim()),
            child: const Text('Anlegen'),
          ),
        ],
      ),
    );
    if (name == null || name.isEmpty) return;
    final p = MarkedPoint(
      id: 'e:${DateTime.now().microsecondsSinceEpoch}',
      kind: 'eigen',
      name: name,
      lat: at.latitude,
      lon: at.longitude,
      updatedAt: DateTime.now(),
    );
    await _savePoint(p);
    _snack('Punkt "$name" angelegt');
  }

  void _createOwnPointHere() {
    final p = _pos;
    if (p == null) {
      _snack(_locationMessage ?? 'Noch kein GPS-Signal.');
      return;
    }
    _createOwnPoint(LatLng(p.latitude, p.longitude));
  }

  Future<void> _openPoints() async {
    final id = await Navigator.of(context).push<String>(
      MaterialPageRoute(
        builder: (_) => PointsScreen(
          points: _saved.values.toList(),
          onDelete: _deletePoint,
        ),
      ),
    );
    if (id == null) return;
    final p = _saved[id];
    if (p == null) return;
    if (_mapReady) {
      setState(() => _follow = false);
      _map.move(LatLng(p.lat, p.lon), 18);
    }
    _openPointSheet(p);
  }

  // ------------------------------------------------- Ziel und Messung

  Future<void> _setTarget(MarkedPoint p) =>
      _setTargetRaw(id: p.id, name: p.name, lat: p.lat, lon: p.lon);

  Future<void> _setTargetRaw({
    required String id,
    required String name,
    required double lat,
    required double lon,
  }) async {
    setState(() {
      _targetId = id;
      _targetName = name;
      _targetPos = LatLng(lat, lon);
      _lastBand = null;
    });
    if (!_settings.hintSeen) {
      _settings.hintSeen = true;
      _settings.save();
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Wichtiger Hinweis'),
          content: const Text(
            'Die Zielführung ist eine Orientierungshilfe. Die Lage der '
            'Katasterpunkte ist unterschiedlich genau, und das Handy-GPS '
            'ist unter Baumkronen oft nur auf mehrere Meter genau. Den '
            'Grenzstein findest du damit nur ungefähr, die verbindliche '
            'Grenze klärt die Vermessung.',
          ),
          actions: [
            FilledButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Verstanden'),
            ),
          ],
        ),
      );
    }
  }

  void _clearTarget() {
    _targetId = null;
    _targetName = '';
    _targetPos = null;
    _lastBand = null;
    _cancelMeasure();
  }

  void _cancelMeasure() {
    _measureTimer?.cancel();
    _measureTimer = null;
    _measuring = false;
    _measureEnd = null;
    _samples.clear();
  }

  void _startMeasure() {
    if (_pos == null) {
      _snack(_locationMessage ?? 'Noch kein GPS-Signal.');
      return;
    }
    setState(() {
      _samples.clear();
      _measuring = true;
      _measureEnd = DateTime.now().add(const Duration(seconds: 60));
    });
    _measureTimer?.cancel();
    _measureTimer = Timer.periodic(const Duration(milliseconds: 500), (_) {
      if (!mounted) return;
      final end = _measureEnd;
      if (end != null && DateTime.now().isAfter(end)) {
        _finishMeasure();
      } else {
        setState(() {});
      }
    });
  }

  Future<void> _finishMeasure() async {
    _measureTimer?.cancel();
    _measureTimer = null;
    final samples = List<_Sample>.of(_samples);
    setState(() {
      _measuring = false;
      _measureEnd = null;
      _samples.clear();
    });

    if (samples.length < 5) {
      _snack('Zu wenige GPS-Werte für eine Messung. Bitte erneut versuchen.');
      return;
    }

    // Gewichteter Mittelwert (genauere Werte zaehlen mehr)
    double sw = 0, slat = 0, slon = 0;
    for (final s in samples) {
      final w = 1 / (s.acc * s.acc);
      sw += w;
      slat += w * s.lat;
      slon += w * s.lon;
    }
    final mean = LatLng(slat / sw, slon / sw);

    double sumSq = 0, accSum = 0;
    for (final s in samples) {
      final d = _distance.as(LengthUnit.Meter, mean, LatLng(s.lat, s.lon));
      sumSq += d * d;
      accSum += s.acc;
    }
    final spread = math.sqrt(sumSq / samples.length);
    final meanAcc = accSum / samples.length;

    final target = _targetPos;
    String versatz = '';
    if (target != null) {
      final d = _distance.as(LengthUnit.Meter, mean, target);
      final b = (_distance.bearing(mean, target) + 360) % 360;
      versatz = '\n\nAbstand zum Zielpunkt: ${formatMeters(d)} '
          'in Richtung ${cardinal(b)}';
    }

    if (!mounted) return;
    final choice = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Messung abgeschlossen'),
        content: Text(
          'Mittlere Position aus ${samples.length} GPS-Werten:\n'
          '${mean.latitude.toStringAsFixed(6)}, ${mean.longitude.toStringAsFixed(6)}\n\n'
          'Streuung ± ${spread.toStringAsFixed(1)} m, '
          'mittlere GPS-Genauigkeit ± ${meanAcc.toStringAsFixed(1)} m'
          '$versatz',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, 'discard'),
            child: const Text('Verwerfen'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, 'save'),
            child: const Text('Messung speichern'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, 'found'),
            child: const Text('Gefunden'),
          ),
        ],
      ),
    );
    if (choice == null || choice == 'discard') return;

    final id = _targetId;
    if (id == null) return;
    if (!(id.startsWith('k:') || id.startsWith('e:'))) {
      _snack('Für Waldobjekte wird die Messung nicht gespeichert.');
      return;
    }
    MarkedPoint? base = _saved[id];
    if (base == null) {
      // Katasterpunkt ohne bisherigen Eintrag: aus Ziel neu anlegen
      final t = _targetPos;
      if (t == null) return;
      base = MarkedPoint(
        id: id,
        kind: id.startsWith('e:') ? 'eigen' : 'kataster',
        name: _targetName,
        lat: t.latitude,
        lon: t.longitude,
        updatedAt: DateTime.now(),
      );
      for (final c in _cad) {
        if ('k:${c.id}' == id) {
          base = MarkedPoint(
            id: id,
            kind: 'kataster',
            name: _targetName,
            lat: c.lat,
            lon: c.lon,
            attributesJson: jsonEncode(c.properties),
            updatedAt: DateTime.now(),
          );
        }
      }
    }
    await _savePoint(
      base!.copyWith(
        status: choice == 'found' ? PointStatus.found : null,
        measuredLat: mean.latitude,
        measuredLon: mean.longitude,
        measuredAccuracy: meanAcc,
        measuredSamples: samples.length,
        measuredAt: DateTime.now(),
      ),
    );
    _snack(choice == 'found' ? 'Als gefunden gespeichert' : 'Messung gespeichert');
  }

  // ------------------------------------------------------------- Aktionen

  void _snack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  void _centerOnMe() {
    final p = _pos;
    if (p == null) {
      _snack(_locationMessage ?? 'Noch kein GPS-Signal.');
      return;
    }
    setState(() => _follow = true);
    if (_mapReady) {
      _map.move(
        LatLng(p.latitude, p.longitude),
        math.max(_map.camera.zoom, 16),
      );
    }
  }

  void _toggleHeadingUp() {
    final on = !_settings.headingUp;
    if (on && _heading.heading.value == null) {
      _snack('Kompass wird gestartet. Handy flach halten und leicht bewegen.');
    }
    setState(() => _settings.headingUp = on);
    _settings.save();
    if (!_mapReady) return;
    if (on) {
      final h = _heading.heading.value;
      if (h != null) _map.rotate(-h);
    } else {
      _map.rotate(0);
    }
  }

  void _change(StateSetter setSheet, VoidCallback change) {
    setState(change);
    setSheet(() {});
    _settings.save();
  }

  // ------------------------------------------------------------- Karte

  GeoWmsTileProvider? _geoProviderFor(
    WmsService svc,
    List<String> names,
    String format,
  ) {
    final client = _client;
    if (client == null) return null;
    final key = '${svc.def.id}|${names.join(',')}|$format';
    return _geoProviders.putIfAbsent(
      key,
      () => GeoWmsTileProvider(
        client: client,
        baseUrl: svc.caps!.getMapUrl,
        layers: names,
        format: format,
      ),
    );
  }

  TileLayer? _wmsLayer(
    WmsService? svc, {
    required bool transparent,
    required double opacity,
    List<String>? layerNames,
    double minZoom = 0,
    double maxZoom = 22,
    int maxNativeZoom = 20,
    Widget Function(BuildContext, Widget, TileImage)? tileBuilder,
  }) {
    if (svc == null || !svc.usable || _provider == null) return null;
    final caps = svc.caps!;
    final names = layerNames ?? WmsCatalog.defaultLayers(svc);
    if (names.isEmpty) return null;

    final format = caps.pickFormat(
      transparent: transparent,
      preferJpeg: svc.def.preferJpeg,
    );
    final geo = svc.geoRequest;
    final geoProvider = geo ? _geoProviderFor(svc, names, format) : null;

    return TileLayer(
      key: ValueKey(
        '${svc.def.id}:${names.join('|')}:$minZoom:$maxZoom:${_debugTiles.value}',
      ),
      urlTemplate: geo ? 'https://wms.invalid/{z}/{x}/{y}' : null,
      wmsOptions: geo
          ? null
          : WMSTileLayerOptions(
              baseUrl: caps.getMapUrl,
              layers: names,
              format: format,
              transparent: transparent,
              version: '1.1.1',
            ),
      tileProvider: geo ? geoProvider : _provider,
      userAgentPackageName: kAppPackage,
      minZoom: minZoom,
      maxZoom: maxZoom,
      maxNativeZoom: maxNativeZoom,
      tileBuilder: _debugBuilder(svc.def.id, tileBuilder),
      panBuffer: 1,
      keepBuffer: 2,
      tileDisplay: TileDisplay.instantaneous(opacity: opacity),
      errorTileCallback: (tile, error, stackTrace) {
        _tileErrors.update(svc.def.id, (v) => v + 1, ifAbsent: () => 1);
        final text = error.toString();
        _lastTileError = '${svc.def.title}: '
            '${text.length > 160 ? text.substring(0, 160) : text}';
      },
    );
  }

  Widget _buildMap() {
    final s = _settings;
    final layers = <Widget>[];

    // Luftbild nur ab der Zoomstufe, in der der Dienst Bilder liefert;
    // darunter zeigt die Karte RP (sonst waere das Bild weiss).
    final aerialSvc = _services['dop'];
    double aerialMin = 0;
    final aerialWanted = s.base == BaseMap.aerial && aerialSvc?.usable == true;
    if (aerialWanted) {
      aerialMin = aerialSvc!.minZoomFor(
        s.aerialLayers ?? WmsCatalog.defaultLayers(aerialSvc),
      );
      if (_dopBadLevel >= 0 && _dopBadLevel + 0.5 > aerialMin) {
        aerialMin = _dopBadLevel + 0.5;
      }
    }

    // Schummerung (Relief): liegt als deckende Ebene UNTER der Hintergrundkarte,
    // die je nach Reliefstaerke teiltransparent darueber liegt. So bleibt das
    // Relief auch im Wald sichtbar. Ohne Schummerung liegt die Karte RP immer
    // unter dem Luftbild (kein weisses Bild, wo das Luftbild fehlt).
    final shadeSvc = s.shadeOn ? _services['shade'] : null;
    TileLayer? shade;
    if (shadeSvc != null) {
      final shadeNames = WmsCatalog.defaultLayers(shadeSvc);
      shade = _wmsLayer(
        shadeSvc,
        transparent: false,
        opacity: 1,
        minZoom: shadeSvc.minZoomFor(shadeNames),
        maxNativeZoom: 16,
      );
    }
    final baseOpacity = shade != null ? 1.0 - 0.6 * s.shadeOpacity : 1.0;
    final topoSvc = _services['topo'];

    if (shade == null) {
      final topo = _wmsLayer(topoSvc, transparent: false, opacity: 1);
      if (topo != null) layers.add(topo);
    } else {
      layers.add(shade);
      {
        final topo = _wmsLayer(
          topoSvc,
          transparent: false,
          opacity: baseOpacity,
          maxZoom: aerialWanted ? (aerialMin > 0 ? aerialMin - 0.01 : 14.0) : 22,
        );
        if (topo != null) layers.add(topo);
      }
    }

    if (aerialWanted) {
      final aerial = _wmsLayer(
        aerialSvc,
        transparent: false,
        opacity: baseOpacity,
        layerNames: s.aerialLayers,
        minZoom: aerialMin,
      );
      if (aerial != null) layers.add(aerial);
    }

    if (s.floodOn) {
      final floodSvc = _services['flood'];
      final names = s.floodLayers ??
          (floodSvc == null ? <String>[] : WmsCatalog.defaultLayers(floodSvc));
      final flood = _wmsLayer(
        floodSvc,
        transparent: true,
        opacity: s.floodOpacity,
        layerNames: s.floodLayers,
        minZoom: floodSvc == null ? 0 : floodSvc.minZoomFor(names),
      );
      if (flood != null) layers.add(flood);
    }

    if (s.flurOn) {
      final flurSvc = _services['flur'];
      final names = s.flurLayers ??
          (flurSvc == null ? <String>[] : WmsCatalog.defaultLayers(flurSvc));
      final flur = _wmsLayer(
        flurSvc,
        transparent: true,
        opacity: s.flurOpacity,
        layerNames: s.flurLayers,
        minZoom: flurSvc == null ? 0 : flurSvc.minZoomFor(names),
      );
      if (flur != null) layers.add(flur);
    }
    if (s.gstOn) {
      final gstSvc = _services['gst'];
      final gst = _wmsLayer(
        gstSvc,
        transparent: true,
        opacity: 0.6,
        minZoom: gstSvc == null
            ? 0
            : gstSvc.minZoomFor(WmsCatalog.defaultLayers(gstSvc)),
      );
      if (gst != null) layers.add(gst);
    }

    final pos = _pos;
    final here = pos == null ? null : LatLng(pos.latitude, pos.longitude);
    final target = _targetPos;

    return FlutterMap(
      mapController: _map,
      options: MapOptions(
        initialCenter: const LatLng(50.0, 7.4),
        initialZoom: 9,
        minZoom: 6,
        maxZoom: 21,
        interactionOptions: InteractionOptions(
          flags: InteractiveFlag.all & ~InteractiveFlag.rotate,
        ),
        onMapReady: _onMapReady,
        onPositionChanged: _onCameraChanged,
        onTap: (tapPosition, point) => _onMapTap(point),
        onLongPress: (tapPosition, point) {
          if (_draw == null && _vedit == null) _showCreateMenu(point);
        },
      ),
      children: [
        ...layers,
        PolygonLayer(
          polygons: [
            for (final v in (_vis('parcels') ? _parcels : <_ParcelView>[]))
              for (final poly in v.geometry.polygons)
                Polygon(
                  points: poly.first,
                  holePointsList: poly.length > 1 ? poly.sublist(1) : null,
                  color: _deptColor(v.parcel.deptId).withAlpha(45),
                  borderColor: _deptColor(v.parcel.deptId).withAlpha(235),
                  borderStrokeWidth: 2.5,
                ),
            if (_pending != null)
              for (final poly in _pending!.geometry.polygons)
                Polygon(
                  points: poly.first,
                  holePointsList: poly.length > 1 ? poly.sublist(1) : null,
                  color: const Color(0xFF00B8D4).withAlpha(70),
                  borderColor: const Color(0xFF00B8D4),
                  borderStrokeWidth: 4,
                ),
          ],
        ),
        PolygonLayer(
          polygons: [
            for (final sh in _shapes)
              if (!sh.isLine &&
                  sh.points.length >= 3 &&
                  _vis('shape:${sh.kind}') &&
                  sh.id != _vedit?.shape.id)
                Polygon(
                  points: sh.points,
                  color: sh.type.color.withAlpha(75),
                  borderColor: sh.type.color,
                  borderStrokeWidth: 2.5,
                ),
            if (_vedit != null &&
                !_vedit!.shape.isLine &&
                _vedit!.points.length >= 3)
              Polygon(
                points: _vedit!.points,
                color: _vedit!.shape.type.color.withAlpha(60),
                borderColor: _vedit!.shape.type.color,
                borderStrokeWidth: 3,
              ),
            if (_draw != null && !_draw!.type.isLine && _draw!.points.length >= 3)
              Polygon(
                points: _draw!.points,
                color: _draw!.type.color.withAlpha(60),
                borderColor: _draw!.type.color,
                borderStrokeWidth: 3,
              ),
          ],
        ),
        PolylineLayer(
          polylines: [
            for (final sh in _shapes)
              if (sh.isLine &&
                  sh.points.length >= 2 &&
                  _vis('shape:${sh.kind}') &&
                  sh.id != _vedit?.shape.id)
                Polyline(
                  points: sh.points,
                  strokeWidth: 5,
                  color: sh.type.color,
                ),
            if (_vedit != null && _vedit!.points.length >= 2)
              Polyline(
                points: _vedit!.shape.isLine
                    ? _vedit!.points
                    : [..._vedit!.points, _vedit!.points.first],
                strokeWidth: 3,
                color: _vedit!.shape.type.color,
              ),
            if (_draw != null && _draw!.points.length >= 2)
              Polyline(
                points: _draw!.type.isLine
                    ? _draw!.points
                    : [..._draw!.points, _draw!.points.first],
                strokeWidth: 3,
                color: _draw!.type.color,
              ),
          ],
        ),
        if (_draw != null && _draw!.points.isNotEmpty)
          MarkerLayer(
            markers: [
              for (var i = 0; i < _draw!.points.length; i++)
                Marker(
                  point: _draw!.points[i],
                  width: 18,
                  height: 18,
                  child: IgnorePointer(
                    child: Container(
                      decoration: BoxDecoration(
                        color: i == _draw!.points.length - 1
                            ? Colors.white
                            : _draw!.type.color,
                        shape: BoxShape.circle,
                        border: Border.all(color: _draw!.type.color, width: 2),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        if (_vedit != null)
          MarkerLayer(
            markers: [
              for (var i = 0; i < _vedit!.points.length; i++)
                Marker(
                  point: _vedit!.points[i],
                  width: i == _vedit!.selected ? 34 : 26,
                  height: i == _vedit!.selected ? 34 : 26,
                  child: IgnorePointer(
                    child: Container(
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: i == _vedit!.selected
                            ? Colors.yellow
                            : Colors.white,
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: _vedit!.shape.type.color,
                          width: i == _vedit!.selected ? 4 : 2,
                        ),
                      ),
                      child: Text(
                        '${i + 1}',
                        style: const TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.bold,
                          color: Colors.black87,
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ValueListenableBuilder<double>(
          valueListenable: _dotZoom,
          builder: (context, z, _) {
            if (z < 13 ||
                _parcels.isEmpty ||
                !_settings.parcelLabels ||
                !_vis('parcels')) {
              return const SizedBox.shrink();
            }
            return MarkerLayer(
              markers: [
                for (final v in _parcels)
                  Marker(
                    point: v.centroid,
                    width: 150,
                    height: 28,
                    child: IgnorePointer(
                      child: Center(
                        child: Text(
                          v.parcel.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.bold,
                            color: Colors.white,
                            shadows: [
                              Shadow(color: Colors.black, blurRadius: 4),
                              Shadow(color: Colors.black, blurRadius: 2),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            );
          },
        ),
        ValueListenableBuilder<List<RescuePoint>>(
          valueListenable: _rescueView,
          builder: (context, list, _) {
            if (list.isEmpty) return const SizedBox.shrink();
            final z = _dotZoom.value;
            final size = z < 14 ? 18.0 : (z < 16 ? 24.0 : 30.0);
            return MarkerLayer(
              markers: [
                for (final r in list)
                  Marker(
                    point: LatLng(r.lat, r.lon),
                    width: size,
                    height: size,
                    child: RescueMarker(
                      size: size,
                      highlighted: _targetId == 'r:${r.nr}',
                    ),
                  ),
              ],
            );
          },
        ),
        if (here != null && target != null)
          PolylineLayer(
            polylines: [
              Polyline(
                points: [here, target],
                strokeWidth: 3,
                color: const Color.fromARGB(200, 183, 28, 28),
              ),
            ],
          ),
        if (target != null)
          CircleLayer(
            circles: [
              CircleMarker(
                point: target,
                radius: 5,
                useRadiusInMeter: true,
                color: const Color.fromARGB(25, 183, 28, 28),
                borderColor: const Color.fromARGB(180, 183, 28, 28),
                borderStrokeWidth: 1.5,
              ),
              CircleMarker(
                point: target,
                radius: 2,
                useRadiusInMeter: true,
                color: const Color.fromARGB(40, 183, 28, 28),
                borderColor: const Color.fromARGB(200, 183, 28, 28),
                borderStrokeWidth: 1.5,
              ),
            ],
          ),
        if (pos != null && here != null)
          CircleLayer(
            circles: [
              CircleMarker(
                point: here,
                radius: pos.accuracy,
                useRadiusInMeter: true,
                color: const Color.fromARGB(45, 33, 150, 243),
                borderColor: const Color.fromARGB(200, 33, 150, 243),
                borderStrokeWidth: 1.5,
              ),
            ],
          ),
        if (s.pointsOn && _cad.isNotEmpty)
          ValueListenableBuilder<double>(
            valueListenable: _dotZoom,
            builder: (context, z, _) {
              final dot = dotSizeForZoom(z);
              return MarkerLayer(
                markers: [
                  for (final c in _cad)
                    Marker(
                      point: LatLng(c.lat, c.lon),
                      width: dot + 12,
                      height: dot + 12,
                      child: CadastralMarker(
                        status: _saved['k:${c.id}']?.status ?? PointStatus.open,
                        isTarget: _targetId == 'k:${c.id}',
                        dot: dot,
                      ),
                    ),
                ],
              );
            },
          ),
        ValueListenableBuilder<double>(
          valueListenable: _dotZoom,
          builder: (context, z, _) {
            final dot = dotSizeForZoom(z);
            return MarkerLayer(
              markers: [
                for (final p in _saved.values.where((p) => p.isOwn && _vis('own')))
                  Marker(
                    point: LatLng(p.lat, p.lon),
                    width: dot + 14,
                    height: dot + 14,
                    child: OwnPointMarker(
                      status: p.status,
                      isTarget: _targetId == p.id,
                      dot: dot,
                    ),
                  ),
              ],
            );
          },
        ),
        if (_objects.isNotEmpty)
          ValueListenableBuilder<double>(
            valueListenable: _dotZoom,
            builder: (context, z, _) {
              final size = (14 + (z - 14) * 2.5).clamp(14.0, 30.0).toDouble();
              return MarkerLayer(
                markers: [
                  for (final o in _objects)
                    if (_vis(o.kind))
                    Marker(
                      point: LatLng(o.lat, o.lon),
                      width: size + 8,
                      height: size + 8,
                      child: ObjectMarker(
                        icon: objectIconOf(o),
                        color: objectColorOf(o),
                        isTarget: _targetId == o.id,
                        size: size,
                      ),
                    ),
                ],
              );
            },
          ),
        if (_damages.isNotEmpty)
          ValueListenableBuilder<double>(
            valueListenable: _dotZoom,
            builder: (context, z, _) {
              final size = (14 + (z - 14) * 2.5).clamp(14.0, 30.0).toDouble();
              return MarkerLayer(
                markers: [
                  for (final d in _damages)
                    if (_vis('damages'))
                    Marker(
                      point: LatLng(d.lat, d.lon),
                      width: size + 8,
                      height: size + 8,
                      child: DamageMarker(
                        isKaefer: d.isKaefer,
                        done: d.status == 'Aufgearbeitet',
                        isTarget: _targetId == d.id,
                        size: size,
                      ),
                    ),
                ],
              );
            },
          ),
        if (here != null)
          ValueListenableBuilder<double?>(
            valueListenable: _heading.heading,
            builder: (context, h, _) => MarkerLayer(
              markers: [
                Marker(
                  point: here,
                  width: 56,
                  height: 56,
                  child: PositionMarker(heading: h),
                ),
              ],
            ),
          ),
      ],
    );
  }

  // ------------------------------------------------------- Oberfläche

  Widget _chip(String text, {required Color bg, required Color fg, VoidCallback? onTap}) {
    return GestureDetector(
      onTap: onTap,
      child: Material(
        elevation: 3,
        borderRadius: BorderRadius.circular(12),
        color: bg,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Text(text, style: TextStyle(color: fg, fontSize: 13)),
        ),
      ),
    );
  }

  Widget _buildStatus() {
    final p = _pos;
    String text;
    Color color;
    IconData icon;
    if (_locationMessage != null) {
      text = _locationMessage!;
      color = Colors.red.shade700;
      icon = Icons.location_off;
    } else if (p == null) {
      text = 'GPS-Signal wird gesucht …';
      color = Colors.orange.shade800;
      icon = Icons.gps_not_fixed;
    } else {
      text = 'GPS ± ${p.accuracy.round()} m';
      color = p.accuracy <= 5
          ? Colors.green.shade700
          : (p.accuracy <= 15 ? Colors.orange.shade800 : Colors.red.shade700);
      icon = Icons.gps_fixed;
    }

    final needed = <WmsServiceDef>[
      _settings.base == BaseMap.topo ? kTopoService : kAerialService,
      if (_settings.flurOn) kFlurService,
      if (_settings.gstOn) kAccuracyService,
      if (_settings.shadeOn) kShadeService,
      if (_settings.floodOn) kFloodService,
    ];
    final missing = needed
        .where((d) => _services[d.id]?.usable != true)
        .map((d) => d.title)
        .toList();

    final boundary = _boundaryText();
    final rescueHint = _rescueHintText();
    final notes = <String>[
      if (_settings.pointsOn && _loadingPoints) 'Grenzpunkte werden geladen …',
      if (_settings.pointsOn && !_loadingPoints && _pointsMessage != null)
        _pointsMessage!,
      if (_dbError != null) 'Punktspeicher nicht verfügbar: $_dbError',
    ];

    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(10),
        child: Align(
          alignment: Alignment.topLeft,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: MediaQuery.of(context).size.width - 100,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Material(
                  elevation: 3,
                  borderRadius: BorderRadius.circular(12),
                  color: Colors.white,
                  child: Padding(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(icon, color: color),
                            const SizedBox(width: 8),
                            Flexible(
                              child: Text(
                                text,
                                style: TextStyle(
                                  color: color,
                                  fontWeight: FontWeight.bold,
                                  fontSize: 16,
                                ),
                              ),
                            ),
                          ],
                        ),
                        ValueListenableBuilder<double>(
                          valueListenable: _zoom,
                          builder: (context, z, _) => Text(
                            'Zoomstufe ${z.toStringAsFixed(1).replaceAll('.', ',')}',
                            style: const TextStyle(
                              fontSize: 11,
                              color: Colors.black54,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                for (final n in notes) ...[
                  const SizedBox(height: 6),
                  _chip(n, bg: Colors.white, fg: Colors.black87),
                ],
                if (rescueHint != null) ...[
                  const SizedBox(height: 6),
                  _chip(
                    rescueHint,
                    bg: const Color(0xFFE8F5E9),
                    fg: Colors.black87,
                    onTap: _openEmergency,
                  ),
                ],
                if (boundary != null) ...[
                  const SizedBox(height: 6),
                  _chip(
                    _selParcelId != null ? '$boundary\nTippen zum Beenden' : boundary,
                    bg: Colors.white,
                    fg: Colors.black87,
                    onTap: _selParcelId != null
                        ? () => setState(() => _selParcelId = null)
                        : null,
                  ),
                ],
                if (_placeChoice != null) ...[
                  const SizedBox(height: 6),
                  _chip(
                    'Tippe die Stelle auf der Karte an. Tippen hier bricht ab.',
                    bg: Colors.teal.shade50,
                    fg: Colors.teal.shade900,
                    onTap: () => setState(() => _placeChoice = null),
                  ),
                ],
                if (_pickMode || _pickBusy) ...[
                  const SizedBox(height: 6),
                  _chip(
                    _pickBusy
                        ? 'Flurstück wird geladen …'
                        : (_repickId != null
                            ? 'Tippe das neue Flurstück an, das zu dieser '
                                'Parzelle gehören soll. Zum Abbrechen den '
                                'Auswahl-Knopf erneut tippen.'
                            : 'Parzellenauswahl: Tippe ein Flurstück an. '
                                'Zum Beenden den Auswahl-Knopf erneut tippen.'),
                    bg: Colors.teal.shade50,
                    fg: Colors.teal.shade900,
                  ),
                ],
                if (missing.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  _chip(
                    'Nicht verfügbar: ${missing.join(', ')}\nTippen für Details',
                    bg: Colors.red.shade50,
                    fg: Colors.red.shade900,
                    onTap: _openDiagnostics,
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildButtons() {
    final primary = Theme.of(context).colorScheme.primaryContainer;
    return SafeArea(
      child: Align(
        alignment: Alignment.centerRight,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              FloatingActionButton(
                heroTag: 'layers',
                tooltip: 'Karten und Ebenen',
                onPressed: _openLayers,
                child: const Icon(Icons.layers),
              ),
              const SizedBox(height: 12),
              FloatingActionButton(
                heroTag: 'compass',
                tooltip: _settings.headingUp
                    ? 'Norden nach oben'
                    : 'Karte nach Blickrichtung drehen',
                backgroundColor: _settings.headingUp ? primary : null,
                onPressed: _toggleHeadingUp,
                child: Icon(
                  _settings.headingUp ? Icons.explore : Icons.explore_outlined,
                ),
              ),
              const SizedBox(height: 12),
              FloatingActionButton.small(
                heroTag: 'pick',
                tooltip: _pickMode ? 'Parzellenauswahl beenden' : 'Parzelle wählen',
                backgroundColor: _pickMode ? primary : null,
                onPressed: () => setState(() {
                  _pickMode = !_pickMode;
                  _pending = null;
                  if (!_pickMode) _repickId = null;
                }),
                child: Icon(_pickMode ? Icons.check_box : Icons.crop_square),
              ),
              const SizedBox(height: 12),
              FloatingActionButton.small(
                heroTag: 'point',
                tooltip: 'Punkt anlegen (Eigener Punkt, Jagdeinrichtung, Habitatbaum)',
                onPressed: _showCreateMenuHere,
                child: const Icon(Icons.add_location_alt),
              ),
              const SizedBox(height: 12),
              FloatingActionButton(
                heroTag: 'me',
                tooltip: 'Auf meine Position zentrieren',
                backgroundColor: _follow ? primary : null,
                onPressed: _centerOnMe,
                child: Icon(
                  _follow ? Icons.my_location : Icons.location_searching,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildAttribution() {
    return Positioned(
      left: 0,
      right: 0,
      bottom: 0,
      child: SafeArea(
        top: false,
        child: GestureDetector(
          onTap: _showInfo,
          child: Container(
            color: const Color.fromARGB(210, 255, 255, 255),
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            child: Text(
              _attributionLine(),
              style: const TextStyle(fontSize: 10, color: Colors.black87),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildGuidance() {
    final target = _targetPos;
    if (target == null) return const SizedBox.shrink();
    return Positioned(
      left: 8,
      right: 8,
      bottom: 30,
      child: SafeArea(
        top: false,
        child: ValueListenableBuilder<double?>(
          valueListenable: _heading.heading,
          builder: (context, h, _) {
            final pos = _pos;
            double? dist;
            double? bearing;
            double? arrow;
            if (pos != null) {
              final here = LatLng(pos.latitude, pos.longitude);
              dist = _distance.as(LengthUnit.Meter, here, target);
              bearing = (_distance.bearing(here, target) + 360) % 360;
              double? facing = h;
              if (facing == null && pos.speed > 0.8 && pos.heading >= 0) {
                facing = pos.heading;
              }
              if (facing != null) arrow = (bearing - facing + 360) % 360;
            }
            final end = _measureEnd;
            final left = end == null
                ? 0
                : math.max(0, end.difference(DateTime.now()).inSeconds);
            return GuidancePanel(
              name: _targetName,
              distanceM: dist,
              arrowDeg: arrow,
              bearingDeg: bearing,
              accuracyM: pos?.accuracy,
              measuring: _measuring,
              secondsLeft: left,
              samples: _samples.length,
              onMeasure: _startMeasure,
              onCancelMeasure: () => setState(_cancelMeasure),
              onDetails: () {
                final id = _targetId;
                final p = id == null ? null : _saved[id];
                if (p != null) {
                  _openPointSheet(p);
                } else {
                  for (final c in _cad) {
                    if ('k:${c.id}' == id) {
                      _onCadastralTap(c);
                      return;
                    }
                  }
                }
              },
              onClose: () => setState(_clearTarget),
            );
          },
        ),
      ),
    );
  }

  Future<void> _openLayers() async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheet) => _buildSheet(ctx, setSheet),
      ),
    );
  }

  List<Widget> _flurLayerTiles(StateSetter setSheet) {
    final svc = _services['flur'];
    if (svc == null || !svc.usable) {
      return [const ListTile(title: Text('Flurkarte derzeit nicht verfügbar'))];
    }
    final current =
        (_settings.flurLayers ?? WmsCatalog.defaultLayers(svc)).toSet();
    return [
      for (final l in svc.caps!.layers)
        CheckboxListTile(
          dense: true,
          contentPadding: EdgeInsets.only(left: 16.0 + 12 * l.depth, right: 8),
          title: Text(l.title),
          value: current.contains(l.name),
          onChanged: (v) {
            final next =
                (_settings.flurLayers ?? WmsCatalog.defaultLayers(svc)).toSet();
            if (v == true) {
              next.add(l.name);
            } else {
              next.remove(l.name);
            }
            _change(setSheet, () => _settings.flurLayers = next.toList());
          },
        ),
      TextButton(
        onPressed: () => _change(setSheet, () => _settings.flurLayers = null),
        child: const Text('Standardauswahl wiederherstellen'),
      ),
    ];
  }

  /// Startet die Standortabfrage neu (nach Wechsel der Einstellung).
  void _restartSensors() {
    _stopSensors();
    _startSensors();
  }

  bool _vis(String key) => !_settings.hidden.contains(key);

  // ------------------------------------------ Forstliche Rettungspunkte

  Future<void> _loadRescue() async {
    try {
      final data = await RescueService.load();
      if (!mounted) return;
      setState(() => _rescue = data);
      if (_mapReady) _updateRescueView(_map.camera);
    } catch (_) {
      // Ohne Rettungspunkte bleibt die Karte benutzbar
    }
  }

  /// Sichtbare Rettungspunkte fuer die Karte (nur bei eingeschalteter Ebene
  /// und ab Zoomstufe 12).
  void _updateRescueView(MapCamera camera) {
    final data = _rescue;
    if (data == null || !_settings.rescueOn || camera.zoom < 12) {
      if (_rescueView.value.isNotEmpty) _rescueView.value = const [];
      return;
    }
    final b = camera.visibleBounds;
    final padLat = (b.north - b.south) * 0.15;
    final padLon = (b.east - b.west) * 0.15;
    final out = <RescuePoint>[];
    for (final r in data.points) {
      if (r.lat >= b.south - padLat &&
          r.lat <= b.north + padLat &&
          r.lon >= b.west - padLon &&
          r.lon <= b.east + padLon) {
        out.add(r);
        if (out.length >= 900) break;
      }
    }
    _rescueView.value = out;
  }

  void _scheduleRescueView() {
    if (!_settings.rescueOn) return;
    _rescueTimer?.cancel();
    _rescueTimer = Timer(const Duration(milliseconds: 200), () {
      if (mounted && _mapReady) _updateRescueView(_map.camera);
    });
  }

  String? _rescueHintText() {
    final data = _rescue;
    final pos = _pos;
    if (data == null || pos == null || !_settings.rescueOn) return null;
    final now = DateTime.now();
    final at = _nearestRescueAt;
    if (at == null || now.difference(at) > const Duration(seconds: 3)) {
      final n = RescueService.nearest(
        data.points,
        pos.latitude,
        pos.longitude,
        count: 1,
        maxKm: 30,
      );
      _nearestRescue = n.isEmpty ? null : n.first.point;
      _nearestRescueAt = now;
    }
    final r = _nearestRescue;
    if (r == null) return null;
    final from = LatLng(pos.latitude, pos.longitude);
    final d = _meters(from, r.lat, r.lon);
    final bearing = (_distance.bearing(from, LatLng(r.lat, r.lon)) + 360) % 360;
    return 'Nächster Rettungspunkt: ${r.nr}, ${formatMeters(d)} ${cardinal(bearing)}';
  }

  Future<void> _openEmergency() async {
    _posLive.value ??= _pos;
    final chosen = await Navigator.of(context).push<RescuePoint>(
      MaterialPageRoute<RescuePoint>(
        builder: (_) => EmergencyScreen(position: _posLive, data: _rescue),
      ),
    );
    if (chosen != null) {
      await _setTargetRaw(
        id: 'r:${chosen.nr}',
        name: 'Rettungspunkt ${chosen.nr}',
        lat: chosen.lat,
        lon: chosen.lon,
      );
    }
  }

  void _openRescueSheet(RescuePoint r) {
    final pos = _pos;
    String? dist;
    if (pos != null) {
      final from = LatLng(pos.latitude, pos.longitude);
      final d = _meters(from, r.lat, r.lon);
      final b = (_distance.bearing(from, LatLng(r.lat, r.lon)) + 360) % 360;
      dist = '${formatMeters(d)} Luftlinie Richtung ${cardinal(b)}';
    }
    final version = _rescue?.version ?? '';
    showModalBottomSheet<void>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const RescueMarker(size: 28),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'Rettungspunkt ${r.nr}',
                      style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              if (r.shortDesc.isNotEmpty) Text(r.shortDesc),
              if (dist != null) Text(dist),
              SelectableText('${r.lat.toStringAsFixed(6)}, ${r.lon.toStringAsFixed(6)} (WGS 84)'),
              Text(
                'Quelle: ${r.source} · KWF-Rettungspunkte V$version',
                style: const TextStyle(fontSize: 12, color: Colors.black54),
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 4,
                children: [
                  FilledButton.icon(
                    onPressed: () {
                      Navigator.of(ctx).pop();
                      _setTargetRaw(
                        id: 'r:${r.nr}',
                        name: 'Rettungspunkt ${r.nr}',
                        lat: r.lat,
                        lon: r.lon,
                      );
                    },
                    icon: const Icon(Icons.flag),
                    label: const Text('Als Ziel wählen'),
                  ),
                  OutlinedButton.icon(
                    onPressed: () {
                      Navigator.of(ctx).pop();
                      _openEmergency();
                    },
                    icon: const Icon(Icons.emergency),
                    label: const Text('Notfall-Seite'),
                  ),
                  TextButton(
                    onPressed: () => NativeBridge.openUrl(kRescueUrl),
                    child: const Text('KWF-Rettungspunkte'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _onDebugTiles() {
    if (mounted) setState(() {});
  }

  Map<String, String> _prefixesOf(Map<String, WmsService> m) => {
        for (final e in m.entries)
          if (e.value.caps != null) e.key: e.value.caps!.getMapUrl,
      };

  /// Die Kachelstatistik hat sich geaendert: Ab welcher Kachelstufe liefert das
  /// Luftbild brauchbare Bilder? Auf Stufen mit fast nur leeren Kacheln bleibt
  /// die Karte sichtbar.
  void _onTileStats() {
    if (!mounted) return;
    final bad = _client?.maxInvalidLevel('dop') ?? -1;
    if (bad != _dopBadLevel) setState(() => _dopBadLevel = bad);
  }

  /// Rahmen und Beschriftung je Kachel (Fehlersuche).
  Widget Function(BuildContext, Widget, TileImage)? _debugBuilder(
    String id,
    Widget Function(BuildContext, Widget, TileImage)? inner,
  ) {
    if (!_debugTiles.value) return inner;
    const colors = {
      'dop': Colors.red,
      'shade': Colors.blue,
      'topo': Colors.green,
    };
    const offsets = {'dop': 2.0, 'shade': 14.0, 'topo': 26.0};
    final color = colors[id];
    if (color == null) return inner;
    return (context, tileWidget, tile) {
      final child = inner != null ? inner(context, tileWidget, tile) : tileWidget;
      final c = tile.coordinates;
      return Stack(
        fit: StackFit.expand,
        children: [
          child,
          IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(border: Border.all(color: color, width: 1)),
            ),
          ),
          Positioned(
            left: 2,
            top: offsets[id] ?? 2,
            child: Container(
              color: Colors.white70,
              child: Text(
                '$id ${c.z}/${c.x}/${c.y}',
                style: TextStyle(fontSize: 9, color: color),
              ),
            ),
          ),
        ],
      );
    };
  }

  List<String> _layerNamesFor(WmsService svc) {
    switch (svc.def.id) {
      case 'flur':
        return _settings.flurLayers ?? WmsCatalog.defaultLayers(svc);
      case 'dop':
        return _settings.aerialLayers ?? WmsCatalog.defaultLayers(svc);
      case 'flood':
        return _settings.floodLayers ?? WmsCatalog.defaultLayers(svc);
      default:
        return WmsCatalog.defaultLayers(svc);
    }
  }

  /// Testabruf einer Kachel an der aktuellen Kartenmitte (Seite "Dienste prüfen").
  Future<String> _testService(WmsService svc) {
    final c = _mapReady ? _map.camera.center : const LatLng(50.0, 7.4);
    return testWmsTile(
      svc: svc,
      layers: _layerNamesFor(svc),
      lat: c.latitude,
      lon: c.longitude,
    );
  }

  String _attributionLine() {
    final parts = <String>[attributionText()];
    if (_settings.floodOn) parts.add(kFloodAttribution);
    final r = _rescue;
    if (_settings.rescueOn && r != null) {
      parts.add('© KWF-Rettungspunkte V${r.version}, Datenurheber');
    }
    return parts.join(' | ');
  }

  /// Automatische Sicherung: hoechstens taeglich, nur im WLAN, nur bei
  /// Aenderungen (Entscheidung trifft der Sicherungsdienst).
  Future<void> _maybeAutoBackup() async {
    if (_backupRunning || !mounted) return;
    _backupRunning = true;
    try {
      await BackupService.runAuto();
    } catch (_) {
      // Fehler zeigt die Seite "Sicherung" an
    } finally {
      _backupRunning = false;
    }
  }

  Future<void> _reloadAll() async {
    try {
      final list = await DbService.instance.all();
      if (mounted) setState(() => _saved = {for (final p in list) p.id: p});
    } catch (_) {}
    await _reloadForest();
  }

  void _openBackup() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => BackupScreen(onRestored: _reloadAll)),
    );
  }

  void _openInfo() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => const InfoScreen()),
    );
  }

  Future<void> _openReport() async {
    _snack('PDF wird erstellt …');
    try {
      final bytes = await ReportService.build();
      final now = DateTime.now();
      String two(int v) => v.toString().padLeft(2, '0');
      final name =
          'Mein_Forstrevier_Dokumentation_${now.year}-${two(now.month)}-${two(now.day)}.pdf';
      final ok = await NativeBridge.saveFile(name, 'application/pdf', bytes);
      _snack(ok ? 'PDF gespeichert.' : 'Speichern abgebrochen.');
    } catch (e) {
      _snack('PDF konnte nicht erstellt werden: $e');
    }
  }

  /// Abstand zur Parzellengrenze: fuer die gewaehlte Parzelle, sonst fuer die
  /// Parzelle, in der man gerade steht.
  String? _boundaryText() {
    if (!_settings.boundaryInfo) return null;
    final pos = _pos;
    if (pos == null) return null;
    final here = LatLng(pos.latitude, pos.longitude);
    final sel = _selParcelId;

    _ParcelView? view;
    for (final v in _parcels) {
      final match = sel != null ? v.parcel.id == sel : v.geometry.contains(here);
      if (match) {
        view = v;
        break;
      }
    }
    if (view == null) return null;

    var bestPoint = double.infinity;
    LatLng? bestPt;
    var bestLine = double.infinity;
    for (final poly in view.geometry.polygons) {
      for (final ring in poly) {
        for (var i = 0; i < ring.length; i++) {
          final pt = ring[i];
          final d = distM(here, pt);
          if (d < bestPoint) {
            bestPoint = d;
            bestPt = pt;
          }
          final dl = distanceToSegmentM(here, pt, ring[(i + 1) % ring.length]);
          if (dl < bestLine) bestLine = dl;
        }
      }
    }
    if (bestPt == null) return null;
    final bearing = (_distance.bearing(here, bestPt) + 360) % 360;
    final inside = view.geometry.contains(here);
    return '${view.parcel.name}${inside ? '' : ' (außerhalb)'}: '
        'Grenze ${formatMeters(bestLine)} · nächster Grenzpunkt '
        '${formatMeters(bestPoint)} ${cardinal(bearing)}';
  }

  void _openView() {
    final counts = <String, int>{
      'own': _saved.values.where((p) => p.isOwn).length,
      'damages': _damages.length,
      'parcels': _parcels.length,
    };
    for (final o in _objects) {
      counts[o.kind] = (counts[o.kind] ?? 0) + 1;
    }
    for (final s in _shapes) {
      counts['shape:${s.kind}'] = (counts['shape:${s.kind}'] ?? 0) + 1;
    }
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ViewScreen(
          settings: _settings,
          counts: counts,
          onChanged: () {
            if (mounted) setState(() {});
            _settings.save();
          },
        ),
      ),
    );
  }

  List<Widget> _floodLayerTiles(StateSetter setSheet) {
    final svc = _services['flood'];
    if (svc == null || !svc.usable) {
      return [const ListTile(title: Text('Sturzflutkarte derzeit nicht verfügbar'))];
    }
    final current =
        (_settings.floodLayers ?? WmsCatalog.defaultLayers(svc)).toSet();
    return [
      for (final l in svc.caps!.layers)
        CheckboxListTile(
          dense: true,
          contentPadding: EdgeInsets.only(left: 16.0 + 12 * l.depth, right: 8),
          title: Text(l.title),
          subtitle: Text(l.name, style: const TextStyle(fontSize: 11)),
          value: current.contains(l.name),
          onChanged: (v) {
            final next =
                (_settings.floodLayers ?? WmsCatalog.defaultLayers(svc)).toSet();
            if (v == true) {
              next.add(l.name);
            } else {
              next.remove(l.name);
            }
            _change(setSheet, () => _settings.floodLayers = next.toList());
          },
        ),
      TextButton(
        onPressed: () => _change(setSheet, () => _settings.floodLayers = null),
        child: const Text('Standardauswahl wiederherstellen'),
      ),
    ];
  }

  List<Widget> _aerialLayerTiles(StateSetter setSheet) {
    final svc = _services['dop'];
    if (svc == null || !svc.usable) {
      return [const ListTile(title: Text('Luftbild derzeit nicht verfügbar'))];
    }
    final current =
        (_settings.aerialLayers ?? WmsCatalog.defaultLayers(svc)).toSet();
    return [
      for (final l in svc.caps!.layers)
        CheckboxListTile(
          dense: true,
          contentPadding: EdgeInsets.only(left: 16.0 + 12 * l.depth, right: 8),
          title: Text(l.title),
          subtitle: Text(l.name, style: const TextStyle(fontSize: 11)),
          value: current.contains(l.name),
          onChanged: (v) {
            final next =
                (_settings.aerialLayers ?? WmsCatalog.defaultLayers(svc)).toSet();
            if (v == true) {
              next.add(l.name);
            } else {
              next.remove(l.name);
            }
            _change(setSheet, () => _settings.aerialLayers = next.toList());
          },
        ),
      TextButton(
        onPressed: () => _change(setSheet, () => _settings.aerialLayers = null),
        child: const Text('Standardauswahl wiederherstellen'),
      ),
    ];
  }

  Widget _buildSheet(BuildContext ctx, StateSetter setSheet) {
    final s = _settings;
    return SafeArea(
      child: ListView(
        shrinkWrap: true,
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        children: [
          Row(
            children: [
              IconButton(
                tooltip: 'Zurück zur Karte',
                icon: const Icon(Icons.arrow_back),
                onPressed: () => Navigator.of(ctx).pop(),
              ),
              const Text(
                'Hintergrund',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
              ),
            ],
          ),
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.emergency, color: Color(0xFFC62828)),
            title: const Text('Notfall: Standort und Rettungspunkt'),
            subtitle: const Text('Koordinaten zum Durchsagen, 112 wählen, nächster Rettungspunkt'),
            onTap: () {
              Navigator.of(ctx).pop();
              _openEmergency();
            },
          ),
          const Divider(),
          const SizedBox(height: 8),
          SegmentedButton<BaseMap>(
            segments: const [
              ButtonSegment(
                value: BaseMap.topo,
                label: Text('Karte'),
                icon: Icon(Icons.map_outlined),
              ),
              ButtonSegment(
                value: BaseMap.aerial,
                label: Text('Luftbild'),
                icon: Icon(Icons.satellite_alt),
              ),
            ],
            selected: {s.base},
            onSelectionChanged: (v) =>
                _change(setSheet, () => _settings.base = v.first),
          ),
          const SizedBox(height: 8),
          if (s.base == BaseMap.aerial)
            ExpansionTile(
              tilePadding: EdgeInsets.zero,
              title: const Text('Ebenen des Luftbilds'),
              subtitle: const Text('Bei störenden Linien oder Beschriftungen'),
              children: _aerialLayerTiles(setSheet),
            ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Flurkarte anzeigen'),
            subtitle: const Text('Flurstücksgrenzen und -nummern'),
            value: s.flurOn,
            onChanged: (v) => _change(setSheet, () => _settings.flurOn = v),
          ),
          if (s.flurOn) ...[
            Row(
              children: [
                const Text('Deckkraft'),
                Expanded(
                  child: Slider(
                    value: s.flurOpacity,
                    min: 0.2,
                    max: 1.0,
                    divisions: 8,
                    label: '${(s.flurOpacity * 100).round()} %',
                    onChanged: (v) =>
                        _change(setSheet, () => _settings.flurOpacity = v),
                  ),
                ),
              ],
            ),
            ExpansionTile(
              tilePadding: EdgeInsets.zero,
              title: const Text('Ebenen der Flurkarte'),
              children: _flurLayerTiles(setSheet),
            ),
          ],
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Rettungspunkte (Forst)'),
            subtitle: const Text('KWF-Rettungspunkte mit nächstem Punkt, auch ohne Netz'),
            value: s.rescueOn,
            onChanged: (v) {
              _change(setSheet, () => _settings.rescueOn = v);
              if (_mapReady) _updateRescueView(_map.camera);
            },
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Schummerung (Geländerelief)'),
            subtitle: const Text('Hänge und Senken; die Hintergrundkarte wird teiltransparent'),
            value: s.shadeOn,
            onChanged: (v) => _change(setSheet, () => _settings.shadeOn = v),
          ),
          if (s.shadeOn)
            Row(
              children: [
                const Text('Reliefstärke'),
                Expanded(
                  child: Slider(
                    value: s.shadeOpacity,
                    min: 0.2,
                    max: 1.0,
                    divisions: 8,
                    label: '${(s.shadeOpacity * 100).round()} %',
                    onChanged: (v) =>
                        _change(setSheet, () => _settings.shadeOpacity = v),
                  ),
                ),
              ],
            ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Sturzflutgefahr (Wasserabfluss)'),
            subtitle: const Text('Simulierte Starkregen-Szenarien des Landes, Hinweiskarte'),
            value: s.floodOn,
            onChanged: (v) => _change(setSheet, () => _settings.floodOn = v),
          ),
          if (s.floodOn) ...[
            Row(
              children: [
                const Text('Deckkraft'),
                Expanded(
                  child: Slider(
                    value: s.floodOpacity,
                    min: 0.2,
                    max: 1.0,
                    divisions: 8,
                    label: '${(s.floodOpacity * 100).round()} %',
                    onChanged: (v) =>
                        _change(setSheet, () => _settings.floodOpacity = v),
                  ),
                ),
              ],
            ),
            ExpansionTile(
              tilePadding: EdgeInsets.zero,
              title: const Text('Szenario und Darstellung'),
              subtitle: const Text('Wassertiefe, Fließrichtung, Fließgeschwindigkeit'),
              children: _floodLayerTiles(setSheet),
            ),
          ],
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Grenzpunkte anzeigen'),
            subtitle: Text(
              'Ab Zoomstufe ${kPointsMinZoom.round()}, antippen für Details und Ziel',
            ),
            value: s.pointsOn,
            onChanged: (v) {
              _change(setSheet, () {
                _settings.pointsOn = v;
                if (!v) {
                  _cad = [];
                  _loadedBounds = null;
                  _pointsMessage = null;
                }
              });
              if (v && _mapReady) _scheduleLoadPoints(_map.camera);
            },
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Parzellennamen auf der Karte'),
            subtitle: const Text('Ab Zoomstufe 13'),
            value: s.parcelLabels,
            onChanged: (v) => _change(setSheet, () => _settings.parcelLabels = v),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Nur GPS-Satelliten nutzen'),
            subtitle: const Text('Ruhigere Werte im Wald; ohne WLAN- und Funkzellen-Ortung, drinnen kein Empfang'),
            value: s.gpsOnly,
            onChanged: (v) {
              _change(setSheet, () => _settings.gpsOnly = v);
              _restartSensors();
            },
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Abstand zur Parzellengrenze'),
            subtitle: const Text('Nächster Grenzpunkt der gewählten oder aktuellen Parzelle'),
            value: s.boundaryInfo,
            onChanged: (v) => _change(setSheet, () => _settings.boundaryInfo = v),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Genauigkeit des Katasters'),
            subtitle: const Text('Farbflächen der Lagegenauigkeit'),
            value: s.gstOn,
            onChanged: (v) => _change(setSheet, () => _settings.gstOn = v),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Display wach halten'),
            subtitle: const Text('Verbraucht mehr Akku'),
            value: s.keepAwake,
            onChanged: (v) {
              _change(setSheet, () => _settings.keepAwake = v);
              _applyKeepAwake();
            },
          ),
          const Divider(),
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.visibility_outlined),
            title: const Text('Ansicht'),
            subtitle: const Text('Punkte, Flächen und Linien ein- und ausblenden'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () {
              Navigator.of(ctx).pop();
              _openView();
            },
          ),
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.forest),
            title: Text('Mein Wald (${_parcels.length} Parzellen)'),
            onTap: () {
              Navigator.of(ctx).pop();
              _openForest();
            },
          ),
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.zoom_out_map),
            title: const Text('Alle Parzellen anzeigen'),
            onTap: () {
              Navigator.of(ctx).pop();
              _fitPoints([for (final v in _parcels) ...v.geometry.allPoints]);
            },
          ),
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.place_outlined),
            title: Text('Meine Punkte (${_saved.length})'),
            onTap: () {
              Navigator.of(ctx).pop();
              _openPoints();
            },
          ),
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.cloud_upload_outlined),
            title: const Text('Sicherung'),
            subtitle: const Text('Ordner, automatisch im WLAN, Wiederherstellen'),
            onTap: () {
              Navigator.of(ctx).pop();
              _openBackup();
            },
          ),
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.picture_as_pdf_outlined),
            title: const Text('PDF-Dokumentation erstellen'),
            subtitle: const Text('Ganzer Betrieb, ohne Fotos'),
            onTap: () {
              Navigator.of(ctx).pop();
              _openReport();
            },
          ),
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.fact_check_outlined),
            title: const Text('Dienste prüfen'),
            onTap: () {
              Navigator.of(ctx).pop();
              _openDiagnostics();
            },
          ),
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.info_outline),
            title: const Text('Info, Datenschutz und Feedback'),
            onTap: () {
              Navigator.of(ctx).pop();
              _openInfo();
            },
          ),
        ],
      ),
    );
  }

  Future<void> _openDiagnostics() async {
    final reload = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => DiagnosticsScreen(
          services: _services,
          tileErrors: Map<String, int>.of(_tileErrors),
          lastTileError: _lastTileError,
          onTest: _testService,
          statLines: () => _client?.statLines() ?? const <String, List<String>>{},
          debugTiles: _debugTiles,
          onResetStats: () => _client?.resetStats(),
          onClearCache: () async => (await _client?.clearCache()) ?? 0,
          extraLines: [
            if (_dopBadLevel >= 0)
              'Luftbild: Kachelstufe $_dopBadLevel und darunter liefert leere Bilder; die Karte zeigt das Luftbild erst ab Zoomstufe ${(_dopBadLevel + 0.5).toStringAsFixed(1)}.',
            'Grenzpunkte (OGC API): ${_pointsDiag ?? 'noch nicht abgefragt (ab Zoomstufe ${kPointsMinZoom.round()})'}',
            if (_dbError != null) 'Punktspeicher: $_dbError',
          ],
        ),
      ),
    );
    if (reload == true) {
      setState(() {
        _loading = true;
        _mapReady = false;
      });
      final services = await _loadServices(force: true);
      if (!mounted) return;
      setState(() {
        _services = services;
        _client?.servicePrefixes = _prefixesOf(services);
        _tileErrors.clear();
        _lastTileError = null;
        _loading = false;
      });
    }
  }

  void _showInfo() {
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Info und Quellen'),
        content: SingleChildScrollView(
          child: Text(
            'Kartendaten und Grenzpunkte: ${attributionText()}\n\n'
            'Die Flurkarte ist eine Orientierungshilfe und keine '
            'rechtsverbindliche Grenzfeststellung. Die Lage der '
            'Katasterpunkte ist unterschiedlich genau; eine Übertragung in '
            'die Örtlichkeit erfordert fachkundige Bewertung. Die Genauigkeit '
            'des Handy-GPS liegt unter Baumkronen oft bei mehreren Metern. '
            'Zusätzlich weicht das amtliche Koordinatensystem (ETRS89) '
            'systematisch um etwa einen Meter vom GPS-System ab; das ist hier '
            'nicht herausgerechnet.',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Schließen'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Scaffold(
        body: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              CircularProgressIndicator(),
              SizedBox(height: 16),
              Text('Karten werden vorbereitet …'),
            ],
          ),
        ),
      );
    }
    if (_fatal != null) {
      return Scaffold(
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Text('Start fehlgeschlagen:\n$_fatal'),
          ),
        ),
      );
    }
    return Scaffold(
      body: Stack(
        children: [
          _buildMap(),
          _buildStatus(),
          _buildButtons(),
          _buildAttribution(),
          _buildGuidance(),
          _buildDrawPanel(),
          _buildVertexPanel(),
        ],
      ),
    );
  }
}
