import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../app_config.dart';
import 'db_service.dart';
import 'native_bridge.dart';

class BackupState {
  final String? tree;
  final bool auto;
  final DateTime? lastAt;
  final String? lastMessage;

  const BackupState({
    required this.tree,
    required this.auto,
    required this.lastAt,
    required this.lastMessage,
  });

  String get folderLabel {
    final t = tree;
    if (t == null) return 'Kein Ordner gewählt';
    try {
      final dec = Uri.decodeComponent(t);
      final i = dec.lastIndexOf(':');
      return i >= 0 && i < dec.length - 1 ? dec.substring(i + 1) : dec;
    } catch (_) {
      return t;
    }
  }
}

class BackupOutcome {
  final bool ok;
  final bool skipped;
  final String message;
  const BackupOutcome(this.ok, this.skipped, this.message);
}

/// Verkleinert ein Foto fuer die Sicherung (lange Kante max. 1280 Pixel,
/// JPEG-Qualitaet 70). Laeuft in einem eigenen Thread (compute).
Uint8List _resizeJpeg(Uint8List input) {
  final decoded = img.decodeImage(input);
  if (decoded == null) return input;
  var image = img.bakeOrientation(decoded);
  final longest = image.width > image.height ? image.width : image.height;
  if (longest > 1280) {
    image = image.width >= image.height
        ? img.copyResize(image, width: 1280)
        : img.copyResize(image, height: 1280);
  }
  return Uint8List.fromList(img.encodeJpg(image, quality: 70));
}

/// Sicherung in einen vom Nutzer gewaehlten Ordner (z. B. OneDrive): alle Daten
/// als eine Datei, Fotos verkleinert und nur einmal uebertragen.
class BackupService {
  static const _kTree = 'backup_tree';
  static const _kAuto = 'backup_auto';
  static const _kLastAt = 'backup_last_at';
  static const _kLastHash = 'backup_last_hash';
  static const _kLastMsg = 'backup_last_msg';
  static const _prefix = 'forstrevier_daten_';

  static Future<BackupState> state() async {
    final prefs = await SharedPreferences.getInstance();
    final at = prefs.getString(_kLastAt);
    return BackupState(
      tree: prefs.getString(_kTree),
      auto: prefs.getBool(_kAuto) ?? true,
      lastAt: at == null ? null : DateTime.tryParse(at),
      lastMessage: prefs.getString(_kLastMsg),
    );
  }

  static Future<void> setTree(String tree) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kTree, tree);
    await prefs.remove(_kLastHash); // neuer Ordner: vollstaendig sichern
  }

  static Future<void> setAuto(bool value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_kAuto, value);
  }

  static Future<String> _photosDir() async {
    final base = await getApplicationDocumentsDirectory();
    return p.join(base.path, 'photos');
  }

  static String _stamp(DateTime d) {
    String two(int v) => v.toString().padLeft(2, '0');
    return '${d.year}${two(d.month)}${two(d.day)}_${two(d.hour)}${two(d.minute)}${two(d.second)}';
  }

  /// Fotos in den Zeilen auf reine Dateinamen umstellen; liefert die
  /// vollstaendigen Pfade der vorhandenen Fotos.
  static Set<String> _photosToNames(Map<String, List<Map<String, Object?>>> dump) {
    final full = <String>{};
    for (final t in const ['points', 'objects', 'damages', 'shapes']) {
      for (final row in dump[t] ?? const <Map<String, Object?>>[]) {
        final raw = row['photos'];
        if (raw is! String || raw.isEmpty) continue;
        try {
          final list = (jsonDecode(raw) as List).map((e) => e.toString()).toList();
          full.addAll(list);
          row['photos'] = jsonEncode([for (final f in list) p.basename(f)]);
        } catch (_) {}
      }
    }
    return full;
  }

  static Set<String> _photoNames(Map<String, List<Map<String, Object?>>> dump) {
    final names = <String>{};
    for (final t in const ['points', 'objects', 'damages', 'shapes']) {
      for (final row in dump[t] ?? const <Map<String, Object?>>[]) {
        final raw = row['photos'];
        if (raw is! String || raw.isEmpty) continue;
        try {
          names.addAll((jsonDecode(raw) as List).map((e) => e.toString()));
        } catch (_) {}
      }
    }
    return names;
  }

  static void _photosToPaths(
    Map<String, List<Map<String, Object?>>> dump,
    String dir,
  ) {
    for (final t in const ['points', 'objects', 'damages', 'shapes']) {
      for (final row in dump[t] ?? const <Map<String, Object?>>[]) {
        final raw = row['photos'];
        if (raw is! String || raw.isEmpty) continue;
        try {
          final list = (jsonDecode(raw) as List).map((e) => e.toString()).toList();
          row['photos'] = jsonEncode([for (final n in list) p.join(dir, n)]);
        } catch (_) {}
      }
    }
  }

  /// Automatische Sicherung: hoechstens einmal taeglich, nur im WLAN und
  /// nur bei Aenderungen.
  static Future<BackupOutcome> runAuto() async {
    final prefs = await SharedPreferences.getInstance();
    if (!(prefs.getBool(_kAuto) ?? true)) {
      return const BackupOutcome(true, true, 'Automatische Sicherung ist aus.');
    }
    if (prefs.getString(_kTree) == null) {
      return const BackupOutcome(true, true, 'Kein Sicherungsordner gewählt.');
    }
    final last = DateTime.tryParse(prefs.getString(_kLastAt) ?? '');
    if (last != null && DateTime.now().difference(last) < const Duration(hours: 24)) {
      return const BackupOutcome(true, true, 'Heute schon gesichert.');
    }
    return runBackup(force: false, requireWifi: true);
  }

  static Future<BackupOutcome> runBackup({
    required bool force,
    required bool requireWifi,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    final tree = prefs.getString(_kTree);
    if (tree == null) {
      return const BackupOutcome(false, false, 'Kein Sicherungsordner gewählt.');
    }
    if (requireWifi && !await NativeBridge.isUnmeteredWifi()) {
      return const BackupOutcome(true, true, 'Kein WLAN: die Sicherung wartet.');
    }
    try {
      final dump = await DbService.instance.dumpAll();
      final photoPaths = _photosToNames(dump);
      final hash = md5.convert(utf8.encode(jsonEncode(dump))).toString();
      if (!force && hash == prefs.getString(_kLastHash)) {
        return const BackupOutcome(true, true, 'Keine Änderungen seit der letzten Sicherung.');
      }

      final names = (await NativeBridge.listFiles(tree)).toSet();
      var uploaded = 0;
      for (final path in photoPaths) {
        final name = p.basename(path);
        if (names.contains(name)) continue;
        final file = File(path);
        if (!await file.exists()) continue;
        final small = await compute(_resizeJpeg, await file.readAsBytes());
        await NativeBridge.writeFile(tree, name, small, mime: 'image/jpeg');
        uploaded++;
      }

      final now = DateTime.now();
      final fileName = '$_prefix${_stamp(now)}.json';
      final payload = jsonEncode({
        'app': kAppName,
        'format': 1,
        'created': now.toIso8601String(),
        'tables': dump,
      });
      await NativeBridge.writeFile(
        tree,
        fileName,
        Uint8List.fromList(utf8.encode(payload)),
        mime: 'application/json',
      );

      // Aeltere Staende entfernen, die letzten drei bleiben
      final dataFiles = [
        ...names.where((n) => n.startsWith(_prefix) && n.endsWith('.json')),
        fileName,
      ]..sort();
      while (dataFiles.length > 3) {
        await NativeBridge.deleteFile(tree, dataFiles.removeAt(0));
      }

      final msg = 'Gesichert: $uploaded neue Fotos übertragen.';
      await prefs.setString(_kLastAt, now.toIso8601String());
      await prefs.setString(_kLastHash, hash);
      await prefs.setString(_kLastMsg, msg);
      return BackupOutcome(true, false, msg);
    } catch (e) {
      final msg = 'Sicherung fehlgeschlagen: $e';
      await prefs.setString(_kLastMsg, msg);
      return BackupOutcome(false, false, msg);
    }
  }

  /// Stellt den neuesten Stand aus dem Sicherungsordner wieder her. Alle
  /// aktuellen Daten werden ersetzt.
  static Future<BackupOutcome> restore() async {
    final prefs = await SharedPreferences.getInstance();
    final tree = prefs.getString(_kTree);
    if (tree == null) {
      return const BackupOutcome(false, false, 'Kein Sicherungsordner gewählt.');
    }
    try {
      final names = (await NativeBridge.listFiles(tree)).toSet();
      final dataFiles = names
          .where((n) => n.startsWith(_prefix) && n.endsWith('.json'))
          .toList()
        ..sort();
      if (dataFiles.isEmpty) {
        return const BackupOutcome(false, false, 'Im Ordner wurde keine Sicherung gefunden.');
      }
      final bytes = await NativeBridge.readFile(tree, dataFiles.last);
      if (bytes == null) {
        return const BackupOutcome(false, false, 'Die Sicherungsdatei konnte nicht gelesen werden.');
      }
      final data = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
      final raw = data['tables'] as Map<String, dynamic>;
      final tables = <String, List<Map<String, Object?>>>{
        for (final e in raw.entries)
          e.key: [
            for (final r in e.value as List) Map<String, Object?>.from(r as Map),
          ],
      };

      final dir = await _photosDir();
      await Directory(dir).create(recursive: true);
      var restored = 0;
      for (final name in _photoNames(tables)) {
        final target = File(p.join(dir, name));
        if (await target.exists() || !names.contains(name)) continue;
        final photo = await NativeBridge.readFile(tree, name);
        if (photo != null) {
          await target.writeAsBytes(photo);
          restored++;
        }
      }
      _photosToPaths(tables, dir);
      await DbService.instance.restoreAll(tables);
      await prefs.remove(_kLastHash);
      return BackupOutcome(true, false, 'Wiederhergestellt ($restored Fotos geladen).');
    } catch (e) {
      return BackupOutcome(false, false, 'Wiederherstellung fehlgeschlagen: $e');
    }
  }
}
