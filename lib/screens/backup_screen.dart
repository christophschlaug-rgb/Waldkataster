import 'package:flutter/material.dart';

import '../services/backup_service.dart';
import '../services/native_bridge.dart';

String _stamp(DateTime d) {
  String two(int v) => v.toString().padLeft(2, '0');
  return '${two(d.day)}.${two(d.month)}.${d.year} ${two(d.hour)}:${two(d.minute)}';
}

/// Sicherung in einen Ordner (z. B. OneDrive) und Wiederherstellung.
class BackupScreen extends StatefulWidget {
  /// Wird nach einer Wiederherstellung aufgerufen, damit die Karte neu laedt.
  final Future<void> Function() onRestored;
  const BackupScreen({super.key, required this.onRestored});

  @override
  State<BackupScreen> createState() => _BackupScreenState();
}

class _BackupScreenState extends State<BackupScreen> {
  BackupState? _state;
  bool _busy = false;
  String? _message;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final s = await BackupService.state();
    if (mounted) setState(() => _state = s);
  }

  Future<bool> _confirm(String title, String text, String yes) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: Text(text),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Abbrechen'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(yes),
          ),
        ],
      ),
    );
    return ok == true;
  }

  Future<void> _pick() async {
    try {
      final tree = await NativeBridge.pickFolder();
      if (tree != null) {
        await BackupService.setTree(tree);
        await _load();
        if (mounted) {
          setState(() => _message =
              'Ordner gewählt. Tippe auf "Jetzt sichern", um die erste Sicherung anzulegen.');
        }
      }
    } catch (e) {
      if (mounted) setState(() => _message = 'Ordner konnte nicht gewählt werden: $e');
    }
  }

  Future<void> _backupNow() async {
    if (!await NativeBridge.isUnmeteredWifi()) {
      if (!mounted) return;
      final ok = await _confirm(
        'Kein WLAN',
        'Du bist nicht im WLAN. Die Sicherung überträgt Daten, bei mobilen Daten '
            'können Kosten entstehen. Trotzdem jetzt sichern?',
        'Jetzt sichern',
      );
      if (!ok) return;
    }
    setState(() {
      _busy = true;
      _message = null;
    });
    final r = await BackupService.runBackup(force: true, requireWifi: false);
    await _load();
    if (mounted) {
      setState(() {
        _busy = false;
        _message = r.message;
      });
    }
  }

  Future<void> _restore() async {
    final ok = await _confirm(
      'Wiederherstellen?',
      'Alle Daten auf diesem Gerät werden durch den neuesten Stand aus dem '
          'Sicherungsordner ersetzt.',
      'Wiederherstellen',
    );
    if (!ok) return;
    setState(() {
      _busy = true;
      _message = null;
    });
    final r = await BackupService.restore();
    if (r.ok) await widget.onRestored();
    await _load();
    if (mounted) {
      setState(() {
        _busy = false;
        _message = r.message;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = _state;
    return Scaffold(
      appBar: AppBar(title: const Text('Sicherung')),
      body: s == null
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                const Text(
                  'Gesichert werden alle Daten und verkleinerte Fotos in einen Ordner '
                  'deiner Wahl, zum Beispiel bei OneDrive ("Anderer Speicher"). '
                  'Die Fotos werden nur einmal übertragen.',
                ),
                const SizedBox(height: 16),
                Card(
                  child: ListTile(
                    leading: const Icon(Icons.folder_outlined),
                    title: const Text('Sicherungsordner'),
                    subtitle: Text(s.folderLabel),
                    trailing: TextButton(
                      onPressed: _busy ? null : _pick,
                      child: Text(s.tree == null ? 'Wählen' : 'Ändern'),
                    ),
                  ),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Automatisch sichern'),
                  subtitle: const Text(
                    'Höchstens einmal täglich, nur im WLAN und nur, wenn sich '
                    'etwas geändert hat. Läuft beim Öffnen und Verlassen der App.',
                  ),
                  value: s.auto,
                  onChanged: s.tree == null
                      ? null
                      : (v) async {
                          await BackupService.setAuto(v);
                          await _load();
                        },
                ),
                const SizedBox(height: 8),
                Text(
                  s.lastAt == null
                      ? 'Noch keine Sicherung angelegt.'
                      : 'Letzte Sicherung: ${_stamp(s.lastAt!)}',
                  style: const TextStyle(fontWeight: FontWeight.bold),
                ),
                if (s.lastMessage != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(s.lastMessage!, style: const TextStyle(fontSize: 13)),
                  ),
                if (_message != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Text(_message!, style: const TextStyle(color: Colors.teal)),
                  ),
                const SizedBox(height: 16),
                if (_busy) const LinearProgressIndicator(),
                const SizedBox(height: 8),
                FilledButton.icon(
                  onPressed: (_busy || s.tree == null) ? null : _backupNow,
                  icon: const Icon(Icons.cloud_upload_outlined),
                  label: const Text('Jetzt sichern'),
                ),
                const SizedBox(height: 8),
                OutlinedButton.icon(
                  onPressed: (_busy || s.tree == null) ? null : _restore,
                  icon: const Icon(Icons.restore),
                  label: const Text('Aus Sicherung wiederherstellen'),
                ),
                const SizedBox(height: 16),
                const Text(
                  'Auf einem neuen Handy: App installieren, hier denselben Ordner '
                  'wählen und "Aus Sicherung wiederherstellen" tippen.',
                  style: TextStyle(fontSize: 12, color: Colors.grey),
                ),
              ],
            ),
    );
  }
}
