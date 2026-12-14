import 'dart:typed_data';

import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../app_config.dart';
import '../models/forest_models.dart';
import '../models/shape_models.dart';
import 'db_service.dart';
import 'geo_utils.dart';

/// PDF-Dokumentation des gesamten Betriebs (ohne Fotos).
class ReportService {
  /// Die Standard-Schrift des PDF kennt nur westeuropaeische Zeichen.
  static String _s(String? t) => (t ?? '')
      .replaceAll('–', '-')
      .replaceAll('—', '-')
      .replaceAll('·', '|')
      .replaceAll('…', '...')
      .replaceAll('„', '"')
      .replaceAll('“', '"')
      .replaceAll('’', "'")
      .replaceAll('≈', '~');

  static String _two(int v) => v.toString().padLeft(2, '0');
  static String _d(DateTime d) => '${_two(d.day)}.${_two(d.month)}.${d.year}';

  static String _range(DateTime start, DateTime? end) {
    if (end == null || (end.year == start.year && end.month == start.month && end.day == start.day)) {
      return _d(start);
    }
    return '${_d(start)} - ${_d(end)}';
  }

  static final pw.TextStyle _small = pw.TextStyle(fontSize: 8, color: PdfColors.grey700);

  static pw.Widget _h1(String t) => pw.Padding(
        padding: const pw.EdgeInsets.only(top: 14, bottom: 6),
        child: pw.Text(_s(t), style: pw.TextStyle(fontSize: 17, fontWeight: pw.FontWeight.bold)),
      );

  static pw.Widget _h2(String t) => pw.Padding(
        padding: const pw.EdgeInsets.only(top: 10, bottom: 4),
        child: pw.Text(_s(t), style: pw.TextStyle(fontSize: 13, fontWeight: pw.FontWeight.bold)),
      );

  static pw.Widget _h3(String t) => pw.Padding(
        padding: const pw.EdgeInsets.only(top: 6, bottom: 2),
        child: pw.Text(_s(t), style: pw.TextStyle(fontSize: 10, fontWeight: pw.FontWeight.bold)),
      );

  static pw.Widget _p(String t, {double size = 9.5}) => pw.Padding(
        padding: const pw.EdgeInsets.only(bottom: 2),
        child: pw.Text(_s(t), style: pw.TextStyle(fontSize: size)),
      );

  static pw.Widget _table(
    List<String> headers,
    List<List<String>> rows, {
    List<double>? widths,
  }) {
    if (rows.isEmpty) return _p('Keine Einträge.', size: 9);
    pw.Widget cell(String t, {bool bold = false}) => pw.Padding(
          padding: const pw.EdgeInsets.all(3),
          child: pw.Text(
            _s(t),
            style: pw.TextStyle(
              fontSize: 8.5,
              fontWeight: bold ? pw.FontWeight.bold : pw.FontWeight.normal,
            ),
          ),
        );
    return pw.Table(
      border: pw.TableBorder.all(color: PdfColors.grey500, width: 0.4),
      columnWidths: widths == null
          ? null
          : {for (var i = 0; i < widths.length; i++) i: pw.FlexColumnWidth(widths[i])},
      children: [
        pw.TableRow(
          decoration: const pw.BoxDecoration(color: PdfColors.grey200),
          children: [for (final h in headers) cell(h, bold: true)],
        ),
        for (final r in rows) pw.TableRow(children: [for (final c in r) cell(c)]),
      ],
    );
  }

  /// Bestandsaufnahme, Kulturen und Massnahmen einer Parzelle oder Abteilung.
  static Future<List<pw.Widget>> _ownerBlock(String ownerId) async {
    final db = DbService.instance;
    final out = <pw.Widget>[];

    final stand = await db.stand(ownerId);
    if (stand != null) {
      final lines = <String>[
        if (stand.hauptbaumart.isNotEmpty) 'Hauptbaumart: ${stand.hauptbaumart}',
        if (stand.mischbaumarten.isNotEmpty) 'Mischbaumarten: ${stand.mischbaumarten}',
        if (stand.alter.isNotEmpty) 'Alter: ${stand.alter}',
        if (stand.struktur.isNotEmpty) 'Bestandsstruktur: ${stand.struktur}',
        if (stand.zustand.isNotEmpty) 'Zustand: ${stand.zustand}',
        if (stand.boden.isNotEmpty) 'Boden: ${stand.boden}',
        if (stand.bemerkungen.isNotEmpty) 'Bemerkungen: ${stand.bemerkungen}',
      ];
      if (lines.isNotEmpty) {
        out.add(_h3('Bestandsaufnahme'));
        for (final l in lines) {
          out.add(_p(l));
        }
      }
    }

    final kulturen = await db.kulturen(ownerId);
    if (kulturen.isNotEmpty) {
      out.add(_h3('Kulturen'));
      out.add(
        _table(
          ['Baumarten', 'Fläche (ha)', 'Pflanzjahr', 'Pflege', 'Notiz'],
          [
            for (final k in kulturen)
              [
                k.baumarten,
                k.flaecheHa == null ? '' : k.flaecheHa!.toString().replaceAll('.', ','),
                k.pflanzjahr?.toString() ?? '',
                k.pflegebedarf,
                k.notiz,
              ],
          ],
          widths: [3, 1.5, 1.5, 2, 4],
        ),
      );
    }

    final measures = await db.measures(ownerId: ownerId);
    if (measures.isNotEmpty) {
      out.add(_h3('Maßnahmen'));
      out.add(
        _table(
          ['Zeitraum', 'Art', 'Status', 'Notiz'],
          [
            for (final m in measures) [_range(m.start, m.end), m.art, m.status, m.note],
          ],
          widths: [3, 3, 2, 5],
        ),
      );
    }
    return out;
  }

  static Future<Uint8List> build() async {
    final db = DbService.instance;
    final parcels = await db.parcels();
    final depts = await db.depts();
    final objects = await db.objects();
    final damages = await db.damages();
    final shapes = await db.shapes();
    final measures = await db.measures();
    final pname = {for (final p in parcels) p.id: p.name};
    final dname = {for (final d in depts) d.id: d.name};
    String parcelName(String? id) => id == null ? '' : (pname[id] ?? '');

    final now = DateTime.now();
    final content = <pw.Widget>[];

    // ------------------------------------------------ Deckblatt
    var totalArea = 0.0;
    for (final p in parcels) {
      totalArea += p.area ?? 0;
    }
    content.addAll([
      pw.SizedBox(height: 40),
      pw.Text(_s(kAppName), style: pw.TextStyle(fontSize: 28, fontWeight: pw.FontWeight.bold)),
      pw.Text('Dokumentation des Forstbetriebs', style: const pw.TextStyle(fontSize: 16)),
      pw.SizedBox(height: 8),
      _p('Stand: ${_d(now)}'),
      pw.SizedBox(height: 16),
      _h2('Übersicht'),
      _p('Parzellen: ${parcels.length} (${formatArea(totalArea)})'),
      _p('Abteilungen: ${depts.length}'),
      _p('Jagdeinrichtungen: ${objects.where((o) => o.isJagd).length}'),
      _p('Habitatbäume: ${objects.where((o) => o.kind == 'habitat').length}'),
      _p('Zukunftsbäume (Z-Bäume): ${objects.where((o) => o.isZBaum).length}'),
      _p('Anpflanzungen (Punkte): ${objects.where((o) => o.isPflanz).length}'),
      _p('Flächen und Linien: ${shapes.length}'),
      _p('Maßnahmen: ${measures.length}'),
    ]);

    // ------------------------------------------------ Parzellen je Abteilung
    Future<void> addParcel(Parcel p) async {
      content.add(_h3('Parzelle ${p.name}'));
      content.add(
        _p(
          'Flurstück: ${p.label.isEmpty ? '-' : p.label} | Fläche: ${formatArea(p.area)}'
          '${p.deptId != null && dname[p.deptId] != null ? ' | Abteilung: ${dname[p.deptId]}' : ''}',
        ),
      );
      content.addAll(await _ownerBlock('p:${p.id}'));
    }

    if (depts.isNotEmpty || parcels.isNotEmpty) content.add(_h1('Abteilungen und Parzellen'));
    for (final d in depts) {
      final members = parcels.where((p) => p.deptId == d.id).toList();
      var area = 0.0;
      for (final p in members) {
        area += p.area ?? 0;
      }
      content.add(_h2('Abteilung ${d.name}'));
      content.add(_p('${members.length} Parzellen | ${formatArea(area)}'));
      if (d.note.isNotEmpty) content.add(_p('Notiz: ${d.note}'));
      content.addAll(await _ownerBlock('d:${d.id}'));
      for (final p in members) {
        await addParcel(p);
      }
    }
    final loose = parcels.where((p) => p.deptId == null || dname[p.deptId] == null).toList();
    if (loose.isNotEmpty) {
      content.add(_h2('Parzellen ohne Abteilung'));
      for (final p in loose) {
        await addParcel(p);
      }
    }

    // ------------------------------------------------ Objekte
    content.add(_h1('Jagdeinrichtungen'));
    content.add(
      _table(
        ['Typ', 'Bezeichnung', 'Parzelle', 'Zustand', 'Geprüft', 'Notiz'],
        [
          for (final o in objects.where((o) => o.isJagd))
            [
              kJagdTypen[o.subtype] ?? '',
              o.number,
              parcelName(o.parcelId),
              o.zustand,
              o.checkedOn == null ? '' : _d(o.checkedOn!),
              o.note,
            ],
        ],
        widths: [3, 2, 3, 2, 2, 4],
      ),
    );

    content.add(_h1('Habitatbäume'));
    content.add(
      _table(
        ['Baumart', 'Nummer', 'Parzelle', 'Notiz'],
        [
          for (final o in objects.where((o) => o.kind == 'habitat'))
            [o.subtype, o.number, parcelName(o.parcelId), o.note],
        ],
        widths: [3, 2, 3, 6],
      ),
    );

    content.add(_h1('Zukunftsbäume (Z-Bäume)'));
    content.add(
      _table(
        ['Baumart', 'Nummer', 'BHD (cm)', 'Datum', 'Status', 'Parzelle', 'Notiz'],
        [
          for (final o in objects.where((o) => o.isZBaum))
            [
              o.subtype,
              o.number,
              o.bhd == null ? '' : o.bhd!.toString().replaceAll('.', ','),
              o.checkedOn == null ? '' : _d(o.checkedOn!),
              o.zustand,
              parcelName(o.parcelId),
              o.note,
            ],
        ],
        widths: [2.5, 1.5, 1.5, 2, 2.5, 3, 4],
      ),
    );

    final pflanz = objects.where((o) => o.isPflanz).toList();
    if (pflanz.isNotEmpty) {
      content.add(_h1('Anpflanzungen (Punkte)'));
      content.add(
        _table(
          ['Name', 'Anzahl', 'Datum', 'Status', 'Parzelle', 'Notiz'],
          [
            for (final o in pflanz)
              [
                o.subtype,
                o.number,
                o.checkedOn == null ? '' : _d(o.checkedOn!),
                o.zustand,
                parcelName(o.parcelId),
                o.note,
              ],
          ],
          widths: [3, 1.5, 2, 2.5, 3, 4],
        ),
      );
    }

    // ------------------------------------------------ Flaechen und Linien
    content.add(_h1('Flächen und Linien'));
    content.add(
      _table(
        ['Art', 'Datum', 'Größe', 'Status und Menge', 'Parzellenanteile'],
        [
          for (final s in shapes)
            [
              s.title,
              s.dateOn == null ? '' : _d(s.dateOn!),
              s.isLine
                  ? '${s.lengthM.round()} m, Breite ${s.width.toString().replaceAll('.', ',')} m, ${formatArea(s.areaM2)}'
                  : formatArea(s.areaM2),
              [
                if (s.status.isNotEmpty) s.status,
                if (s.amount != null) s.amount!.toString().replaceAll('.', ','),
              ].join(', '),
              [
                for (final sh in s.shares)
                  '${sh.parcelId.isEmpty ? 'außerhalb' : (pname[sh.parcelId] ?? '?')}: ${formatArea(sh.areaM2)}',
              ].join('; '),
            ],
        ],
        widths: [3, 2, 3, 3, 5],
      ),
    );

    if (damages.isNotEmpty) {
      content.add(_h1('Frühere Schäden (als Punkt erfasst)'));
      content.add(
        _table(
          ['Art', 'Datum', 'Menge', 'Status', 'Parzelle', 'Notiz'],
          [
            for (final d in damages)
              [
                d.title,
                _d(d.foundOn),
                d.amount == null ? '' : d.amount!.toString().replaceAll('.', ','),
                d.status,
                parcelName(d.parcelId),
                d.note,
              ],
          ],
          widths: [3, 2, 1.5, 2.5, 3, 4],
        ),
      );
    }

    // ------------------------------------------------ Massnahmen gesamt
    String owner(String id) {
      if (id.startsWith('p:')) return pname[id.substring(2)] ?? '';
      if (id.startsWith('d:')) return 'Abt. ${dname[id.substring(2)] ?? ''}';
      if (id.startsWith('s:')) {
        for (final s in shapes) {
          if (s.id == id.substring(2)) return s.title;
        }
      }
      return '';
    }

    content.add(_h1('Maßnahmen im Überblick'));
    content.add(
      _table(
        ['Zeitraum', 'Art', 'Zuordnung', 'Status', 'Notiz'],
        [
          for (final m in measures) [_range(m.start, m.end), m.art, owner(m.ownerId), m.status, m.note],
        ],
        widths: [3, 3, 3, 2, 4],
      ),
    );

    // ------------------------------------------------ Quellen
    content.add(pw.SizedBox(height: 16));
    content.add(_h3('Quellen und Hinweise'));
    content.add(_p(attributionText(), size: 8));
    content.add(_p(kSoilAttribution, size: 8));
    content.add(
      _p(
        'Die Flurkarte ist eine Orientierungshilfe und keine rechtsverbindliche '
        'Grenzfeststellung. Flächen und Anteile sind berechnete Näherungswerte.',
        size: 8,
      ),
    );

    final doc = pw.Document();
    doc.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.fromLTRB(36, 36, 36, 40),
        footer: (ctx) => pw.Row(
          mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
          children: [
            pw.Text(_s('$kAppName - Dokumentation ${_d(now)}'), style: _small),
            pw.Text('Seite ${ctx.pageNumber} von ${ctx.pagesCount}', style: _small),
          ],
        ),
        build: (ctx) => content,
      ),
    );
    return doc.save();
  }
}
