import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:geolocator/geolocator.dart';

import '../app_config.dart';
import '../services/native_bridge.dart';
import '../services/rescue_service.dart';
import '../widgets/map_widgets.dart';

/// Notfall-Seite: Standort zum Durchsagen, 112 waehlen und naechste
/// Rettungspunkte. Ersetzt keinen Notruf und keine amtliche Notfall-App.
class EmergencyScreen extends StatelessWidget {
  final ValueListenable<Position?> position;
  final RescueData? data;

  const EmergencyScreen({super.key, required this.position, required this.data});

  static String _deg(double v) => v.toStringAsFixed(6);

  static String _dm(double v, String pos, String neg) {
    final h = v >= 0 ? pos : neg;
    final a = v.abs();
    final d = a.floor();
    final m = (a - d) * 60;
    return "$d° ${m.toStringAsFixed(3).replaceAll('.', ',')}' $h";
  }

  Future<void> _call(BuildContext context) async {
    final ok = await NativeBridge.dial('112');
    if (!ok && context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Keine Telefon-App gefunden. Wähle 112 von Hand.')),
      );
    }
  }

  Future<void> _copy(BuildContext context, String text) async {
    await Clipboard.setData(ClipboardData(text: text));
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Text kopiert')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Notfall'),
        backgroundColor: const Color(0xFFC62828),
        foregroundColor: Colors.white,
      ),
      body: ValueListenableBuilder<Position?>(
        valueListenable: position,
        builder: (context, pos, _) {
          final d = data;
          final near = (pos != null && d != null)
              ? RescueService.nearest(d.points, pos.latitude, pos.longitude, count: 5, maxKm: 60)
              : const <NearRescue>[];
          final first = near.isEmpty ? null : near.first;

          String? share;
          if (pos != null) {
            final buf = StringBuffer(
              'Notfall im Wald. Standort: ${_deg(pos.latitude)}, ${_deg(pos.longitude)} '
              '(± ${pos.accuracy.round()} m).',
            );
            if (first != null) {
              buf.write(
                ' Nächster Rettungspunkt: ${first.point.nr}'
                '${first.point.shortDesc.isEmpty ? '' : ', ${first.point.shortDesc}'}, '
                '${formatMeters(first.distanceM)} ${cardinal(first.bearing)} '
                '(${_deg(first.point.lat)}, ${_deg(first.point.lon)}).',
              );
            }
            share = buf.toString();
          }

          return ListView(
            padding: const EdgeInsets.all(16),
            children: [
              Card(
                color: const Color(0xFFFFEBEE),
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'Zuerst den Notruf 112 wählen.',
                        style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                      ),
                      const SizedBox(height: 4),
                      const Text(
                        'Nenne den Standort unten und, wenn möglich, den nächsten Rettungspunkt.',
                      ),
                      const SizedBox(height: 12),
                      SizedBox(
                        width: double.infinity,
                        child: FilledButton.icon(
                          style: FilledButton.styleFrom(
                            backgroundColor: const Color(0xFFC62828),
                            padding: const EdgeInsets.symmetric(vertical: 14),
                          ),
                          onPressed: () => _call(context),
                          icon: const Icon(Icons.call),
                          label: const Text('112 wählen', style: TextStyle(fontSize: 18)),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('Mein Standort', style: TextStyle(fontWeight: FontWeight.bold)),
                      const SizedBox(height: 6),
                      if (pos == null)
                        const Text('Noch kein GPS-Signal. Gehe, wenn möglich, an eine offene Stelle.')
                      else ...[
                        SelectableText(
                          '${_deg(pos.latitude)}, ${_deg(pos.longitude)}',
                          style: const TextStyle(fontSize: 22, fontWeight: FontWeight.bold),
                        ),
                        SelectableText(
                          '${_dm(pos.latitude, 'N', 'S')}   ${_dm(pos.longitude, 'O', 'W')}',
                        ),
                        Text('Genauigkeit des GPS: ± ${pos.accuracy.round()} m (WGS 84)'),
                      ],
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('Nächster Rettungspunkt', style: TextStyle(fontWeight: FontWeight.bold)),
                      const SizedBox(height: 6),
                      if (d == null)
                        const Text('Die Rettungspunkte sind nicht geladen.')
                      else if (pos == null)
                        const Text('Wird angezeigt, sobald dein Standort bekannt ist.')
                      else if (first == null)
                        const Text('Im Umkreis von 60 km ist kein Rettungspunkt gespeichert.')
                      else ...[
                        Row(
                          children: [
                            const RescueMarker(size: 28),
                            const SizedBox(width: 10),
                            Expanded(
                              child: SelectableText(
                                first.point.nr,
                                style: const TextStyle(fontSize: 22, fontWeight: FontWeight.bold),
                              ),
                            ),
                          ],
                        ),
                        if (first.point.shortDesc.isNotEmpty) Text(first.point.shortDesc),
                        Text('${formatMeters(first.distanceM)} Luftlinie Richtung ${cardinal(first.bearing)}'),
                        SelectableText(
                          '${_deg(first.point.lat)}, ${_deg(first.point.lon)}',
                        ),
                        const SizedBox(height: 8),
                        FilledButton.icon(
                          onPressed: () => Navigator.of(context).pop(first.point),
                          icon: const Icon(Icons.flag),
                          label: const Text('Als Ziel wählen'),
                        ),
                        if (near.length > 1) ...[
                          const SizedBox(height: 12),
                          const Text('Weitere in der Nähe', style: TextStyle(fontWeight: FontWeight.bold)),
                          for (final n in near.skip(1))
                            ListTile(
                              dense: true,
                              contentPadding: EdgeInsets.zero,
                              title: Text(n.point.nr),
                              subtitle: Text(
                                '${formatMeters(n.distanceM)} ${cardinal(n.bearing)}'
                                '${n.point.shortDesc.isEmpty ? '' : ' · ${n.point.shortDesc}'}',
                              ),
                              trailing: TextButton(
                                onPressed: () => Navigator.of(context).pop(n.point),
                                child: const Text('Ziel'),
                              ),
                            ),
                        ],
                      ],
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed: share == null ? null : () => _copy(context, share!),
                icon: const Icon(Icons.copy),
                label: const Text('Standort und Rettungspunkt als Text kopieren'),
              ),
              const SizedBox(height: 16),
              Text(
                'Hinweis: Diese Seite ersetzt weder den Notruf noch eine amtliche '
                'Notfall-App (zum Beispiel „Hilfe im Wald“). Die Rettungspunkte '
                'können unvollständig oder veraltet sein; die Entfernung ist '
                'Luftlinie. Das Handy-GPS ist unter Bäumen oft nur auf mehrere '
                'Meter genau.',
                style: const TextStyle(fontSize: 12, color: Colors.black54),
              ),
              const SizedBox(height: 8),
              if (d != null)
                Wrap(
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      'Daten: © ',
                      style: const TextStyle(fontSize: 12, color: Colors.black54),
                    ),
                    TextButton(
                      style: TextButton.styleFrom(padding: EdgeInsets.zero, minimumSize: const Size(0, 30)),
                      onPressed: () => NativeBridge.openUrl(kRescueUrl),
                      child: Text('KWF-Rettungspunkte V${d.version}', style: const TextStyle(fontSize: 12)),
                    ),
                    const Text(', ', style: TextStyle(fontSize: 12, color: Colors.black54)),
                    TextButton(
                      style: TextButton.styleFrom(padding: EdgeInsets.zero, minimumSize: const Size(0, 30)),
                      onPressed: () => NativeBridge.openUrl(kRescueMetaUrl),
                      child: const Text('Datenurheber', style: TextStyle(fontSize: 12)),
                    ),
                    Text(
                      ' (Stand ${d.stand}, CC BY-ND 4.0)',
                      style: const TextStyle(fontSize: 12, color: Colors.black54),
                    ),
                  ],
                ),
            ],
          );
        },
      ),
    );
  }
}
