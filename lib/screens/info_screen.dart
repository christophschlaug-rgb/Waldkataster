import 'package:flutter/material.dart';

import '../app_config.dart';
import '../services/native_bridge.dart';

/// Info, Kontakt, Datenschutz, Quellen, Lizenzen und Feedback.
class InfoScreen extends StatefulWidget {
  const InfoScreen({super.key});

  @override
  State<InfoScreen> createState() => _InfoScreenState();
}

class _InfoScreenState extends State<InfoScreen> {
  Map<String, dynamic> _info = {};

  @override
  void initState() {
    super.initState();
    NativeBridge.appInfo().then((i) {
      if (mounted) setState(() => _info = i);
    });
  }

  String get _version => '${_info['version'] ?? '?'} (${_info['build'] ?? '?'})';

  Future<void> _feedback() async {
    final body = 'Hallo ${kContactName.split(' ').first},\n\n'
        '(Bitte hier deine Rückmeldung eintragen)\n\n'
        '---\n'
        'App: $kAppName $_version\n'
        'Android: ${_info['android'] ?? '?'} (SDK ${_info['sdk'] ?? '?'})\n'
        'Gerät: ${_info['manufacturer'] ?? ''} ${_info['model'] ?? ''}\n';
    final ok = await NativeBridge.sendMail(
      kContactMail,
      'Feedback $kAppName $_version',
      body,
    );
    if (!ok && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Keine E-Mail-App gefunden. Schreibe an $kContactMail')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Info und Feedback')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text(
            kAppName,
            style: const TextStyle(fontSize: 24, fontWeight: FontWeight.bold),
          ),
          Text('Version $_version'),
          const SizedBox(height: 8),
          const Text(
            'Flurkarte, Grenzpunkte, Parzellen, Jagdeinrichtungen, Schäden und '
            'Maßnahmen für den Wald in Rheinland-Pfalz. Eine private, nicht amtliche App.',
          ),
          const SizedBox(height: 16),
          Card(
            child: ListTile(
              leading: const Icon(Icons.mail_outline),
              title: const Text('Feedback senden'),
              subtitle: Text('An $kContactName, $kContactMail\nmit App- und Geräteangaben'),
              isThreeLine: true,
              onTap: _feedback,
            ),
          ),
          Card(
            child: ListTile(
              leading: const Icon(Icons.description_outlined),
              title: const Text('Open-Source-Lizenzen'),
              onTap: () => showLicensePage(
                context: context,
                applicationName: kAppName,
                applicationVersion: _version,
              ),
            ),
          ),
          const SizedBox(height: 8),
          ExpansionTile(
            tilePadding: EdgeInsets.zero,
            title: const Text('Datenschutz'),
            children: const [
              Padding(
                padding: EdgeInsets.only(bottom: 12),
                child: Text(
                  'Alle Daten (Parzellen, Punkte, Notizen, Fotos) liegen auf deinem '
                  'Gerät. Es gibt keine Nutzerkonten und keinen Server des Anbieters. '
                  'Dein Standort wird nur auf dem Gerät verarbeitet.\n\n'
                  'Zum Anzeigen der Karte und zum Abrufen von Flurstücken, '
                  'Grenzpunkten und Bodendaten ruft die App Dienste des Landesamts für '
                  'Vermessung und Geobasisinformation sowie des Landesamts für Geologie '
                  'und Bergbau Rheinland-Pfalz ab. Dabei werden der sichtbare '
                  'Kartenausschnitt und deine IP-Adresse an diese Stellen übermittelt.\n\n'
                  'Richtest du die Sicherung ein, schreibt die App Dateien in den von '
                  'dir gewählten Ordner. Das Hochladen übernimmt die jeweilige Cloud-App '
                  '(zum Beispiel OneDrive). Fotos können Ortsangaben enthalten.\n\n'
                  'Feedback per E-Mail sendest du selbst aus deiner E-Mail-App.',
                ),
              ),
            ],
          ),
          ExpansionTile(
            tilePadding: EdgeInsets.zero,
            title: const Text('Quellen'),
            children: [
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Text(
                  '${attributionText()}\n\n$kSoilAttribution\n\n$kFloodAttribution',
                ),
              ),
              const Padding(
                padding: EdgeInsets.only(bottom: 4),
                child: Text(
                  'Forstliche Rettungspunkte: © KWF-Rettungspunkte (Version 2.21, Stand 10/2026), '
                  'Datenurheber, Lizenz CC BY-ND 4.0. Die Daten sind unverändert übernommen '
                  '(Auswahl für Rheinland-Pfalz und Randgebiet).',
                ),
              ),
              Row(
                children: [
                  TextButton(
                    onPressed: () => NativeBridge.openUrl(kRescueUrl),
                    child: const Text('KWF-Rettungspunkte'),
                  ),
                  TextButton(
                    onPressed: () => NativeBridge.openUrl(kRescueMetaUrl),
                    child: const Text('Datenurheber'),
                  ),
                ],
              ),
              const SizedBox(height: 8),
            ],
          ),
          ExpansionTile(
            tilePadding: EdgeInsets.zero,
            title: const Text('Wichtige Hinweise'),
            children: const [
              Padding(
                padding: EdgeInsets.only(bottom: 12),
                child: Text(
                  'Die Flurkarte ist eine Orientierungshilfe und keine rechtsverbindliche '
                  'Grenzfeststellung. Die Lage der Katasterpunkte ist unterschiedlich '
                  'genau; die Übertragung in die Örtlichkeit erfordert fachkundige '
                  'Bewertung. Das Handy-GPS ist unter Baumkronen oft nur auf mehrere '
                  'Meter genau. Flächen und Anteile sind berechnete Näherungswerte. '
                  'Die Nutzung erfolgt auf eigene Verantwortung.\n\n'
                  'Rettungspunkte und die Notfall-Seite ersetzen weder den Notruf 112 noch '
                  'eine amtliche Notfall-App. Die Daten können unvollständig oder veraltet '
                  'sein; Entfernungen sind Luftlinie.',
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            'Kontakt: $kContactName, $kContactMail',
            style: const TextStyle(fontSize: 12, color: Colors.grey),
          ),
        ],
      ),
    );
  }
}
