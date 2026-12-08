import 'medicines.dart';

final _numberRe = RegExp(r'^\s*\d+\s*[\.\)]\s+');
final _prefixRe = RegExp(
    r'^\s*(tab(let)?s?|cap(sule)?s?|syp|syr(up)?|inj(ection)?|oint(ment)?|drops?|susp|cream|gel)\b[\.\s:\-]*',
    caseSensitive: false);
final _doseRe =
    RegExp(r'\d+(\.\d+)?\s*(mg|mcg|g|ml|iu)\b', caseSensitive: false);
final _freqRe = RegExp(r'\b\d\s*[-–]\s*\d\s*[-–]\s*\d\b.*$');
final _noiseRe = RegExp(
    r'\b(after|before|food|meals?|daily|morning|night|days?|weeks?)\b',
    caseSensitive: false);

class Candidate {
  final String raw;
  final String name;
  final bool known;
  Candidate(this.raw, this.name, this.known);
}

int _distance(String a, String b) {
  if (a == b) return 0;
  var prev = List<int>.generate(b.length + 1, (i) => i);
  for (var i = 1; i <= a.length; i++) {
    final cur = List<int>.filled(b.length + 1, 0);
    cur[0] = i;
    for (var j = 1; j <= b.length; j++) {
      final cost = a[i - 1] == b[j - 1] ? 0 : 1;
      var best = prev[j] + 1;
      if (cur[j - 1] + 1 < best) best = cur[j - 1] + 1;
      if (prev[j - 1] + cost < best) best = prev[j - 1] + cost;
      cur[j] = best;
    }
    prev = cur;
  }
  return prev[b.length];
}

bool isKnownMedicine(String word) {
  final w = word.toLowerCase().replaceAll(RegExp(r'[^a-z]'), '');
  if (w.length < 4) return false;
  if (knownMedicines.contains(w)) return true;
  if (w.length < 6) return false;
  final allowed = w.length >= 9 ? 2 : 1;
  for (final m in knownMedicines) {
    if ((m.length - w.length).abs() > allowed) continue;
    if (_distance(w, m) <= allowed) return true;
  }
  return false;
}

Candidate? analyse(String raw) {
  var text = raw.trim().replaceFirst(_numberRe, '');
  final hasPrefix = _prefixRe.hasMatch(text);
  text = text.replaceFirst(_prefixRe, '');
  text = text.replaceAll(_freqRe, '').trim();
  final cut = _noiseRe.firstMatch(text);
  if (cut != null && cut.start > 0) text = text.substring(0, cut.start).trim();

  final dose = _doseRe.firstMatch(text)?.group(0);
  for (final token in text.split(RegExp(r'\s+'))) {
    if (isKnownMedicine(token)) {
      final clean = token.replaceAll(RegExp(r'[^A-Za-z\-]'), '');
      return Candidate(raw, dose == null ? clean : '$clean $dose', true);
    }
  }
  if (hasPrefix && RegExp(r'[A-Za-z]{3,}').hasMatch(text)) {
    return Candidate(raw, text, false);
  }
  return null;
}