import 'dart:convert';
import 'package:http/http.dart' as http;
import 'api.dart';

class ServerMedicine {
  final String raw;
  final String name;
  final String dose;
  final String form;
  final int score;
  final List<String> generics;
  final bool matched;
  ServerMedicine(this.raw, this.name, this.dose, this.form, this.score,
      this.generics, this.matched);
}

Future<List<ServerMedicine>?> serverIdentify(List<String> lines) async {
  try {
    final r = await http
        .post(Uri.parse('${Api.baseUrl}/identify'),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({'lines': lines}))
        .timeout(const Duration(seconds: 20));
    if (r.statusCode != 200) return null;
    return (jsonDecode(r.body) as List<dynamic>)
        .map((e) => ServerMedicine(
              e['raw'] as String,
              e['name'] as String,
              (e['dose'] ?? '') as String,
              (e['form'] ?? '') as String,
              ((e['score'] ?? 0) as num).toInt(),
              ((e['generics'] ?? []) as List<dynamic>)
                  .map((g) => g.toString())
                  .toList(),
              e['matched'] == true,
            ))
        .toList();
  } catch (_) {
    return null;
  }
}

Future<Map<String, dynamic>?> serverCheck(
    String name, List<String> current) async {
  try {
    final r = await http
        .post(Uri.parse('${Api.baseUrl}/check'),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({'new': name, 'current': current}))
        .timeout(const Duration(seconds: 8));
    if (r.statusCode != 200) return null;
    return jsonDecode(r.body) as Map<String, dynamic>;
  } catch (_) {
    return null;
  }
}