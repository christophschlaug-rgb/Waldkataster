import 'dart:typed_data';

import 'package:flutter/services.dart';

/// Schnittstelle zu Android (siehe MainActivity.kt).
class NativeBridge {
  static const MethodChannel _ch = MethodChannel('de.meinforstrevier.app/native');

  /// Ordner waehlen (Dateiauswahl von Android, z. B. bei OneDrive); liefert
  /// die Adresse des Ordners oder null bei Abbruch.
  static Future<String?> pickFolder() => _ch.invokeMethod<String>('pickFolder');

  /// Datei an einem frei gewaehlten Ort speichern (z. B. PDF).
  static Future<bool> saveFile(String name, String mime, Uint8List bytes) async {
    final r = await _ch.invokeMethod<bool>(
      'saveFile',
      {'name': name, 'mime': mime, 'bytes': bytes},
    );
    return r ?? false;
  }

  static Future<List<String>> listFiles(String tree) async {
    final r = await _ch.invokeMethod<List<dynamic>>('listFiles', {'tree': tree});
    return (r ?? const []).map((e) => e.toString()).toList();
  }

  static Future<void> writeFile(
    String tree,
    String name,
    Uint8List bytes, {
    String mime = 'application/octet-stream',
  }) async {
    await _ch.invokeMethod<bool>(
      'writeFile',
      {'tree': tree, 'name': name, 'mime': mime, 'bytes': bytes},
    );
  }

  static Future<Uint8List?> readFile(String tree, String name) {
    return _ch.invokeMethod<Uint8List>('readFile', {'tree': tree, 'name': name});
  }

  static Future<void> deleteFile(String tree, String name) async {
    await _ch.invokeMethod<bool>('deleteFile', {'tree': tree, 'name': name});
  }

  static Future<bool> isUnmeteredWifi() async {
    try {
      return (await _ch.invokeMethod<bool>('isUnmeteredWifi')) ?? false;
    } catch (_) {
      return false;
    }
  }

  static Future<Map<String, dynamic>> appInfo() async {
    try {
      final r = await _ch.invokeMapMethod<String, dynamic>('appInfo');
      return r ?? <String, dynamic>{};
    } catch (_) {
      return <String, dynamic>{};
    }
  }

  /// Oeffnet die Telefon-App mit der Nummer (waehlt nicht selbst).
  static Future<bool> dial(String number) async {
    try {
      return (await _ch.invokeMethod<bool>('dial', {'number': number})) ?? false;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> openUrl(String url) async {
    try {
      return (await _ch.invokeMethod<bool>('openUrl', {'url': url})) ?? false;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> sendMail(String to, String subject, String body) async {
    try {
      return (await _ch.invokeMethod<bool>(
            'sendMail',
            {'to': to, 'subject': subject, 'body': body},
          )) ??
          false;
    } catch (_) {
      return false;
    }
  }
}
