import 'dart:math' as math;
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';
import 'knowledge_api.dart';
import 'offline_scan.dart';

class ScanRow {
  final String text;
  final double confidence; // 0 = unknown
  ScanRow(this.text, this.confidence);
}

/// Joins text pieces that sit on the same row of the page.
List<ScanRow> mergeRows(RecognizedText result) {
  final lines = <TextLine>[];
  for (final block in result.blocks) {
    lines.addAll(block.lines);
  }
  lines.sort((a, b) => a.boundingBox.top.compareTo(b.boundingBox.top));

  final groups = <List<TextLine>>[];
  for (final l in lines) {
    final box = l.boundingBox;
    List<TextLine>? target;
    for (final g in groups) {
      final ref = g.first.boundingBox;
      final overlap =
          math.min(box.bottom, ref.bottom) - math.max(box.top, ref.top);
      final smaller = math.min(box.height, ref.height);
      if (smaller > 0 && overlap / smaller > 0.5) {
        target = g;
        break;
      }
    }
    if (target == null) {
      groups.add([l]);
    } else {
      target.add(l);
    }
  }

  final rows = <ScanRow>[];
  for (final g in groups) {
    g.sort((a, b) => a.boundingBox.left.compareTo(b.boundingBox.left));
    final text =
        g.map((l) => l.text.trim()).where((t) => t.isNotEmpty).join('   ');
    if (text.length < 3) continue;
    final confs =
        g.map((l) => l.confidence ?? 0.0).where((c) => c > 0).toList();
    rows.add(ScanRow(text, confs.isEmpty ? 0.0 : confs.reduce(math.min)));
  }
  return rows;
}

// ---------- Reading "1-0-1", "BD", "after food", "5 days" ----------
const _slot3 = <TimeOfDay>[
  TimeOfDay(hour: 8, minute: 0),
  TimeOfDay(hour: 14, minute: 0),
  TimeOfDay(hour: 21, minute: 0),
];
const _slot4 = <TimeOfDay>[
  TimeOfDay(hour: 8, minute: 0),
  TimeOfDay(hour: 13, minute: 0),
  TimeOfDay(hour: 18, minute: 0),
  TimeOfDay(hour: 21, minute: 0),
];

final _slotsRe = RegExp(
    r'(?<!\d)(\d)\s*[-–—~/.xX]\s*(\d)\s*[-–—~/.xX]\s*(\d)(?:\s*[-–—~/.xX]\s*(\d))?(?!\d)');
final _codeRe =
    RegExp(r'\b(od|bd|bid|tds|tid|qid|hs|sos)\b', caseSensitive: false);
final _wordRe = RegExp(r'\b(once|twice|thrice|three times|four times)\b',
    caseSensitive: false);
final _foodRe = RegExp(
    r'\b(after|post|before|pre|with)[\s\-]*(?:food|meals?)\b|\bempty stomach\b|\b([ab])\s*/\s*f\b',
    caseSensitive: false);
final _durRe =
    RegExp(r'\b(\d{1,3})\s*(days?|weeks?|months?)\b', caseSensitive: false);

/// Returns '' (any time), 'before', 'after' or 'with'.
String parseFood(String text) {
  final m = _foodRe.firstMatch(text);
  if (m == null) return '';
  final word = (m.group(1) ?? m.group(2) ?? '').toLowerCase();
  if (word == 'after' || word == 'post' || word == 'a') return 'after';
  if (word == 'before' || word == 'pre' || word == 'b') return 'before';
  if (word == 'with') return 'with';
  return 'before'; // "empty stomach"
}

/// Text shown to the user for a food code.
String foodLabel(String code) => 'food_${code.isEmpty ? 'any' : code}'.tr();

class Plan {
  final List<TimeOfDay> times;
  final List<int> qty;
  final String note;
  final String food;
  Plan(this.times, this.qty, this.note, this.food);
}

Plan parsePlan(String text) {
  final times = <TimeOfDay>[];
  final qty = <int>[];
  var pattern = '';
  var key = '';

  final m = _slotsRe.firstMatch(text);
  if (m != null) {
    final digits = <int>[
      for (var i = 1; i <= 4; i++)
        if (m.group(i) != null) int.parse(m.group(i)!)
    ];
    final table = digits.length == 4 ? _slot4 : _slot3;
    for (var i = 0; i < digits.length; i++) {
      if (digits[i] > 0) {
        times.add(table[i]);
        qty.add(digits[i]);
      }
    }
    pattern = digits.join('-');
  } else {
    key = (_codeRe.firstMatch(text)?.group(1) ??
            _wordRe.firstMatch(text)?.group(1) ??
            '')
        .toLowerCase();
    switch (key) {
      case 'od':
      case 'once':
        times.add(_slot3[0]);
      case 'bd':
      case 'bid':
      case 'twice':
        times.addAll([_slot3[0], _slot3[2]]);
      case 'tds':
      case 'tid':
      case 'thrice':
      case 'three times':
        times.addAll(_slot3);
      case 'qid':
      case 'four times':
        times.addAll(_slot4);
      case 'hs':
        times.add(_slot3[2]);
    }
  }
  if (times.isEmpty && key != 'sos') times.add(_slot3[0]);

  final parts = <String>[];
  final dur = _durRe.firstMatch(text);
  if (dur != null) parts.add('${dur.group(1)} ${dur.group(2)!.toLowerCase()}');
  if (pattern.isNotEmpty && qty.toSet().length > 1) {
    parts.add('pattern $pattern');
  }
  if (key == 'sos') parts.add('when needed');
  return Plan(times, qty, parts.join(', '), parseFood(text));
}

String composeDosage(Plan plan, String strength, String form) {
  final parts = <String>[];
  final isSolid = form == 'tablet' || form == 'capsule';
  if (isSolid && plan.qty.isNotEmpty && plan.qty.toSet().length == 1) {
    final q = plan.qty.first;
    parts.add('$q $form${q > 1 ? 's' : ''}');
  }
  if (strength.isNotEmpty) parts.add('($strength)');
  var s = parts.join(' ');
  if (plan.note.isNotEmpty) s = s.isEmpty ? plan.note : '$s, ${plan.note}';
  return s;
}

// ---------- Items shown on the review screen ----------
class ScanItem {
  final TextEditingController name;
  final TextEditingController dosage;
  final List<TimeOfDay> times;
  String food;
  bool selected;
  final bool matched;
  final String raw;
  final String info;
  final double ocrConf;
  final int match;
  ScanItem({
    required this.name,
    required this.dosage,
    required this.times,
    required this.food,
    required this.selected,
    required this.matched,
    required this.raw,
    required this.info,
    required this.ocrConf,
    required this.match,
  });
}

class ScanPick {
  final String name;
  final String dosage;
  final String food;
  final List<TimeOfDay> times;
  ScanPick(this.name, this.dosage, this.food, this.times);
}

/// The medicine's row plus up to two following rows that belong to it.
String contextFor(int idx, Set<int> starts, List<ScanRow> rows) {
  final b = StringBuffer(rows[idx].text);
  for (var j = idx + 1; j < rows.length && j <= idx + 2; j++) {
    if (starts.contains(j)) break;
    b.write('   ${rows[j].text}');
  }
  return b.toString();
}

/// "Dolo" + a row containing "Dolo 650" -> "Dolo 650".
String nameWithNumber(String raw, String name) {
  final words = name.split(' ');
  final re = RegExp(
      RegExp.escape(words.first) +
          r'\s+(?:[A-Za-z]+\s+)?(\d{2,4})\b(?!\s*(?:mg|mcg|ml|gm|g|iu)\b)',
      caseSensitive: false);
  final m = re.firstMatch(raw);
  if (m == null) return name;
  final rest = words.skip(1).join(' ');
  return '${words.first} ${m.group(1)} $rest'.trim();
}

ScanItem buildItem({
  required String raw,
  required String ctx,
  required String name,
  required String strength,
  required String form,
  required bool matched,
  required String info,
  required double ocrConf,
  required int match,
}) {
  final plan = parsePlan(ctx);
  return ScanItem(
    name: TextEditingController(text: name),
    dosage: TextEditingController(text: composeDosage(plan, strength, form)),
    times: List.of(plan.times),
    food: plan.food,
    selected: matched,
    matched: matched,
    raw: raw,
    info: info,
    ocrConf: ocrConf,
    match: match,
  );
}

List<ScanItem> itemsFromServer(
    List<ScanRow> rows, List<ServerMedicine> found) {
  final starts = <int>{};
  for (final m in found) {
    final i = rows.indexWhere((r) => r.text == m.raw);
    if (i >= 0) starts.add(i);
  }
  final items = <ScanItem>[];
  final seen = <String>{};
  for (final m in found) {
    final i = rows.indexWhere((r) => r.text == m.raw);
    final name = m.matched ? nameWithNumber(m.raw, m.name) : m.name;
    if (!seen.add(name.toLowerCase())) continue;
    items.add(buildItem(
      raw: m.raw,
      ctx: i < 0 ? m.raw : contextFor(i, starts, rows),
      name: name,
      strength: m.dose.replaceAll(' ', ''),
      form: m.form,
      matched: m.matched,
      info: m.generics.isEmpty
          ? ''
          : '${'contains'.tr()}: ${m.generics.join(', ')}',
      ocrConf: i < 0 ? 0.0 : rows[i].confidence,
      match: m.matched ? m.score : 0,
    ));
  }
  return items;
}

/// Used when the server cannot be reached (small built-in list).
List<ScanItem> itemsOffline(List<ScanRow> rows) {
  final cands = <int, Candidate>{};
  for (var i = 0; i < rows.length; i++) {
    final c = analyse(rows[i].text);
    if (c != null) cands[i] = c;
  }
  final starts = cands.keys.toSet();
  final items = <ScanItem>[];
  final seen = <String>{};
  for (final e in cands.entries) {
    final c = e.value;
    if (!seen.add(c.name.toLowerCase())) continue;
    items.add(buildItem(
      raw: rows[e.key].text,
      ctx: contextFor(e.key, starts, rows),
      name: c.name,
      strength: '',
      form: '',
      matched: c.known,
      info: '',
      ocrConf: rows[e.key].confidence,
      match: c.known ? 100 : 0,
    ));
  }
  return items;
}