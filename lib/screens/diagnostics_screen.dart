import 'package:flutter/material.dart';

import '../app_config.dart';
import '../services/wms_service.dart';

/// Zeigt, welche Kartendienste erreichbar sind und was die App daraus liest.
/// Hilfreich, falls eine Ebene auf der Karte fehlt oder Kachelschnitte zeigt.
class DiagnosticsScreen extends StatefulWidget {
  final Map<String, WmsService> services;
  final Map<String, int> tileErrors;
  final String? lastTileError;
  final List<String> extraLines;
  final Future<String> Function(WmsService svc)? onTest;

  /// Statistik der Kartenkacheln je Dienst (Zeilen je Kachelstufe).
  final Map<String, List<String>> Function()? statLines;
  final ValueNotifier<bool>? debugTiles;
  final void Function()? onResetStats;
  final Future<int> Function()? onClearCache;

  const DiagnosticsScreen({
    super.key,
    required this.services,
    required this.tileErrors,
    required this.lastTileError,
    this.extraLines = const [],
    this.onTest,
    this.statLines,
    this.debugTiles,
    this.onResetStats,
    this.onClearCache,
  });

  @override
  State<DiagnosticsScreen> createState() => _DiagnosticsScreenState();
}

class _DiagnosticsScreenState extends State<DiagnosticsScreen> {
  String _details(WmsService s, Map<String, List<String>> stats) {
    final lines = <String>[];
    if (s.usable) {
      lines.add('Bereit${s.fromCache ? ' (aus dem Zwischenspeicher)' : ''}'
          '${s.geoRequest ? ', Abruf über EPSG:4326' : ''}');
    } else {
      lines.add('Nicht nutzbar: ${s.problem}');
    }
    final caps = s.caps;
    if (caps != null) {
      lines.add('Koordinatensysteme: ${caps.srs.join(', ')}');
      lines.add('Bildformate: ${caps.formats.join(', ')}');
      final names = caps.layers.map((l) => l.name).toList();
      final shown = names.take(12).join(', ');
      lines.add(
        'Ebenen (${names.length}): $shown${names.length > 12 ? ' …' : ''}',
      );
      final defaults = WmsCatalog.defaultLayers(s);
      lines.add('Standardebenen: ${defaults.join(', ')}');
      final minZ = caps.minZoomFor(defaults);
      lines.add(
        minZ > 0
            ? 'Zeigt Bilder ab Zoomstufe ${minZ.toStringAsFixed(1)}'
            : 'Keine Maßstabsgrenze erkannt',
      );
      lines.add('Kartenadresse: ${caps.getMapUrl}');
    }
    final errors = widget.tileErrors[s.def.id] ?? 0;
    if (errors > 0) lines.add('Fehlerhafte Kartenkacheln: $errors');
    final st = stats[s.def.id];
    if (st != null && st.isNotEmpty) {
      lines.add('Kachelstatistik:');
      lines.addAll(st.map((l) => '  $l'));
    }
    if (s.error != null && s.usable) lines.add('Hinweis: ${s.error}');
    return lines.join('\n');
  }

  @override
  Widget build(BuildContext context) {
    final services = widget.services;
    final onTest = widget.onTest;
    final stats = widget.statLines?.call() ?? const <String, List<String>>{};
    final other = stats['andere'];
    return Scaffold(
      appBar: AppBar(title: const Text('Dienste prüfen')),
      body: ListView(
        padding: const EdgeInsets.all(12),
        children: [
          for (final line in widget.extraLines)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Text(line, style: const TextStyle(fontSize: 13)),
            ),
          if (widget.debugTiles != null)
            ValueListenableBuilder<bool>(
              valueListenable: widget.debugTiles!,
              builder: (context, on, _) => SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Kachelraster einblenden'),
                subtitle: const Text(
                  'Zeichnet Rahmen und Kachelstufe (Stufe/Spalte/Zeile) für '
                  'Luftbild (rot), Schummerung (blau) und Karte (grün) auf die '
                  'Karte. Hilft bei der Suche nach Kachelschnitten.',
                ),
                value: on,
                onChanged: (v) => widget.debugTiles!.value = v,
              ),
            ),
          Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  onPressed: widget.onResetStats == null
                      ? null
                      : () {
                          widget.onResetStats!();
                          setState(() {});
                        },
                  child: const Text('Statistik zurücksetzen'),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: OutlinedButton(
                  onPressed: widget.onClearCache == null
                      ? null
                      : () async {
                          final n = await widget.onClearCache!();
                          if (!context.mounted) return;
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(content: Text('$n Kacheln gelöscht')),
                          );
                        },
                  child: const Text('Kachelspeicher leeren'),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          TextButton.icon(
            onPressed: () => setState(() {}),
            icon: const Icon(Icons.refresh),
            label: const Text('Anzeige aktualisieren'),
          ),
          for (final def in kServiceDefs)
            Card(
              child: ListTile(
                leading: Icon(
                  services[def.id]?.usable == true
                      ? Icons.check_circle
                      : Icons.error,
                  color: services[def.id]?.usable == true
                      ? Colors.green
                      : Colors.red,
                ),
                title: Text(def.title),
                trailing: (services[def.id]?.usable == true && onTest != null)
                    ? TextButton(
                        onPressed: () async {
                          final result = await onTest(services[def.id]!);
                          if (!context.mounted) return;
                          await showDialog<void>(
                            context: context,
                            builder: (ctx) => AlertDialog(
                              title: Text('Test: ${def.title}'),
                              content: SingleChildScrollView(
                                child: SelectableText(
                                  result,
                                  style: const TextStyle(fontSize: 12),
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
                        },
                        child: const Text('Test'),
                      )
                    : null,
                subtitle: Text(
                  services[def.id] == null
                      ? 'Noch nicht geladen'
                      : _details(services[def.id]!, stats),
                  style: const TextStyle(fontSize: 12),
                ),
              ),
            ),
          if (other != null && other.isNotEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Text(
                'Weitere Anfragen:\n${other.join('\n')}',
                style: const TextStyle(fontSize: 12),
              ),
            ),
          if (widget.lastTileError != null)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Text(
                'Letzter Kachelfehler: ${widget.lastTileError}',
                style: const TextStyle(fontSize: 12),
              ),
            ),
          const SizedBox(height: 8),
          FilledButton.icon(
            onPressed: () => Navigator.of(context).pop(true),
            icon: const Icon(Icons.refresh),
            label: const Text('Dienste neu laden'),
          ),
        ],
      ),
    );
  }
}
