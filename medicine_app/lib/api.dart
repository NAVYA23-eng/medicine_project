import 'dart:convert';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

/// Bump this number to tell the app that login/logout happened.
final session = ValueNotifier<int>(0);

String _two(int n) => n.toString().padLeft(2, '0');

String fmtDate(String iso) {
  final d = DateTime.parse(iso);
  return '${_two(d.day)}/${_two(d.month)}/${d.year}  ${_two(d.hour)}:${_two(d.minute)}';
}

class Api {
  static String baseUrl = 'http://127.0.0.1:8000';
  static String? token;
  static String? role;
  static String? username;

  static const _timeout = Duration(seconds: 8);

  static bool get loggedIn => token != null;
  static bool get isPatient => loggedIn && role == 'patient';
  static bool get isViewer =>
      loggedIn && (role == 'caregiver' || role == 'doctor');

  static Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    baseUrl = prefs.getString('server') ?? baseUrl;
    token = prefs.getString('token');
    role = prefs.getString('role');
    username = prefs.getString('username');
  }

  static Future<void> _store() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('server', baseUrl);
    if (token == null) {
      await prefs.remove('token');
      await prefs.remove('role');
      await prefs.remove('username');
    } else {
      await prefs.setString('token', token!);
      await prefs.setString('role', role ?? '');
      await prefs.setString('username', username ?? '');
    }
  }

  static Future<void> logout() async {
    token = null;
    role = null;
    username = null;
    await _store();
  }

  static String _clean(String s) {
    var u = s.trim().replaceAll(RegExp(r'/+$'), '');
    if (!u.startsWith('http')) u = 'http://$u';
    return u;
  }

  static Uri _uri(String path) => Uri.parse('$baseUrl$path');
  static Map<String, String> get _auth => {'Authorization': 'Bearer $token'};
  static Map<String, String> get _json =>
      {..._auth, 'Content-Type': 'application/json'};

  static String _error(http.Response r) {
    try {
      final d = jsonDecode(r.body)['detail'];
      if (d is String) return d;
    } catch (_) {}
    return 'Error ${r.statusCode}';
  }

  /// Returns null on success, or an error message.
  static Future<String?> login(String server, String user, String pass) async {
    baseUrl = _clean(server);
    try {
      final r = await http.post(_uri('/login'),
          body: {'username': user.trim(), 'password': pass}).timeout(_timeout);
      if (r.statusCode != 200) return _error(r);
      final d = jsonDecode(r.body);
      token = d['access_token'];
      role = d['role'];
      username = user.trim().toLowerCase();
      await _store();
      return null;
    } catch (_) {
      return 'no_connection'.tr();
    }
  }

  static Future<String?> register(
      String server, String user, String pass, String role) async {
    baseUrl = _clean(server);
    try {
      final r = await http
          .post(_uri('/register'),
              headers: {'Content-Type': 'application/json'},
              body: jsonEncode(
                  {'username': user.trim(), 'password': pass, 'role': role}))
          .timeout(_timeout);
      if (r.statusCode != 200) return _error(r);
    } catch (_) {
      return 'no_connection'.tr();
    }
    return login(server, user, pass);
  }

  static Future<bool> sendDose(String med, String takenAt) async {
    try {
      final r = await http
          .post(_uri('/doses'),
              headers: _json,
              body: jsonEncode({'med_name': med, 'taken_at': takenAt}))
          .timeout(_timeout);
      return r.statusCode == 200;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> sendMissed(String med) async {
    try {
      final r = await http
          .post(_uri('/missed'),
              headers: _json, body: jsonEncode({'med_name': med}))
          .timeout(_timeout);
      return r.statusCode == 200;
    } catch (_) {
      return false;
    }
  }

  static Future<String?> link(String name) async {
    try {
      final r = await http
          .post(_uri('/links'),
              headers: _json, body: jsonEncode({'username': name}))
          .timeout(_timeout);
      return r.statusCode == 200 ? null : _error(r);
    } catch (_) {
      return 'no_connection'.tr();
    }
  }

  static Future<List<dynamic>?> _getList(String path) async {
    try {
      final r = await http.get(_uri(path), headers: _auth).timeout(_timeout);
      if (r.statusCode != 200) return null;
      return jsonDecode(r.body) as List<dynamic>;
    } catch (_) {
      return null;
    }
  }

  static Future<List<dynamic>?> alerts() => _getList('/alerts');
  static Future<List<dynamic>?> patients() => _getList('/patients');
  static Future<List<dynamic>?> patientDoses(int id) =>
      _getList('/patients/$id/doses');

  static Future<void> markSeen(int id) async {
    try {
      await http
          .post(_uri('/alerts/$id/seen'), headers: _auth)
          .timeout(_timeout);
    } catch (_) {}
  }
}