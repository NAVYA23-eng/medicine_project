import 'package:flutter/material.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:timezone/data/latest.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;
import 'package:sqflite/sqflite.dart';
import 'package:path/path.dart' as p;
import 'package:image_picker/image_picker.dart';
import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';
import 'medicines.dart';
import 'api.dart';
import 'login_page.dart';
import 'caregiver_page.dart';

final notifs = FlutterLocalNotificationsPlugin();
late Database db;

const maxSnoozes = 3;

String two(int n) => n.toString().padLeft(2, '0');

String fmt(String iso) {
  final d = DateTime.parse(iso);
  return '${two(d.day)}/${two(d.month)}/${d.year}  ${two(d.hour)}:${two(d.minute)}';
}

// ---------- Prescription line analysis ----------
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

// Returns null when the line does not look like a medicine.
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

// ---------- Sync: send queued doses and missed-dose alerts ----------
var _syncing = false;

Future<bool> syncNow() async {
  if (!Api.isPatient) return true;
  if (_syncing) return false;
  _syncing = true;
  try {
    final rows = await db.query('outbox', orderBy: 'id');
    for (final r in rows) {
      final med = r['med_name'] as String;
      final ok = r['kind'] == 'missed'
          ? await Api.sendMissed(med)
          : await Api.sendDose(med, r['created_at'] as String);
      if (!ok) return false;
      await db.delete('outbox', where: 'id = ?', whereArgs: [r['id']]);
    }
    return true;
  } finally {
    _syncing = false;
  }
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await EasyLocalization.ensureInitialized();
  await Api.load();

  db = await openDatabase(
    p.join(await getDatabasesPath(), 'meds.db'),
    version: 3,
    onCreate: (d, v) async {
      await d.execute(
          'CREATE TABLE meds(id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT, hour INT, minute INT, snoozes INT DEFAULT 0)');
      await d.execute(
          'CREATE TABLE log(id INTEGER PRIMARY KEY AUTOINCREMENT, med_name TEXT, taken_at TEXT)');
      await d.execute(
          'CREATE TABLE outbox(id INTEGER PRIMARY KEY AUTOINCREMENT, kind TEXT, med_name TEXT, created_at TEXT)');
    },
    onUpgrade: (d, oldV, newV) async {
      if (oldV < 2) {
        await d.execute(
            'CREATE TABLE IF NOT EXISTS log(id INTEGER PRIMARY KEY AUTOINCREMENT, med_name TEXT, taken_at TEXT)');
      }
      if (oldV < 3) {
        await d.execute('ALTER TABLE meds ADD COLUMN snoozes INT DEFAULT 0');
        await d.execute(
            'CREATE TABLE IF NOT EXISTS outbox(id INTEGER PRIMARY KEY AUTOINCREMENT, kind TEXT, med_name TEXT, created_at TEXT)');
      }
    },
  );

  tzdata.initializeTimeZones();
  tz.setLocalLocation(tz.getLocation('Asia/Kolkata'));
  await notifs.initialize(const InitializationSettings(
      android: AndroidInitializationSettings('@mipmap/ic_launcher')));
  final android = notifs.resolvePlatformSpecificImplementation<
      AndroidFlutterLocalNotificationsPlugin>();
  await android?.requestNotificationsPermission();
  await android?.requestExactAlarmsPermission();

  runApp(EasyLocalization(
    supportedLocales: const [Locale('en'), Locale('ta')],
    path: 'assets/translations',
    fallbackLocale: const Locale('en'),
    child: const MyApp(),
  ));
}

const _details = NotificationDetails(
    android: AndroidNotificationDetails('meds', 'Medicine reminders',
        importance: Importance.max, priority: Priority.high));

Future<void> scheduleDaily(int id, String name, int h, int m) async {
  final now = tz.TZDateTime.now(tz.local);
  var t = tz.TZDateTime(tz.local, now.year, now.month, now.day, h, m);
  if (t.isBefore(now)) t = t.add(const Duration(days: 1));
  await notifs.zonedSchedule(id, 'take_medicine'.tr(), name, t, _details,
      androidScheduleMode: AndroidScheduleMode.exactAllowWhileIdle,
      uiLocalNotificationDateInterpretation:
          UILocalNotificationDateInterpretation.absoluteTime,
      matchDateTimeComponents: DateTimeComponents.time);
}

Future<void> snooze(int id, String name) async {
  final t = tz.TZDateTime.now(tz.local).add(const Duration(minutes: 10));
  await notifs.zonedSchedule(
      id + 100000, 'take_medicine'.tr(), name, t, _details,
      androidScheduleMode: AndroidScheduleMode.exactAllowWhileIdle,
      uiLocalNotificationDateInterpretation:
          UILocalNotificationDateInterpretation.absoluteTime);
}

class MyApp extends StatelessWidget {
  const MyApp({super.key});
  @override
  Widget build(BuildContext context) => MaterialApp(
        localizationsDelegates: context.localizationDelegates,
        supportedLocales: context.supportedLocales,
        locale: context.locale,
        theme: ThemeData(colorSchemeSeed: Colors.teal, useMaterial3: true),
        home: ValueListenableBuilder<int>(
          valueListenable: session,
          builder: (context, value, child) =>
              Api.isViewer ? const CaregiverPage() : const Home(),
        ),
      );
}

class Home extends StatefulWidget {
  const Home({super.key});
  @override
  State<Home> createState() => _HomeState();
}

class _HomeState extends State<Home> {
  List<Map<String, dynamic>> meds = [];

  @override
  void initState() {
    super.initState();
    load();
    if (Api.isPatient) syncNow();
  }

  Future<void> load() async {
    final r = await db.query('meds');
    if (mounted) setState(() => meds = r);
  }

  void say(String key) {
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(key.tr())));
  }

  Future<void> markTaken(Map<String, dynamic> m) async {
    final now = DateTime.now().toIso8601String();
    await db.insert('log', {'med_name': m['name'], 'taken_at': now});
    await db.update('meds', {'snoozes': 0},
        where: 'id = ?', whereArgs: [m['id']]);
    await notifs.cancel(m['id'] + 100000);
    if (Api.isPatient) {
      await db.insert('outbox',
          {'kind': 'dose', 'med_name': m['name'], 'created_at': now});
      syncNow();
    }
    if (mounted) say('marked_taken');
    await load();
  }

  Future<void> onSnooze(Map<String, dynamic> m) async {
    await snooze(m['id'], m['name']);
    final count = ((m['snoozes'] as int?) ?? 0) + 1;
    if (count >= maxSnoozes) {
      await db.update('meds', {'snoozes': 0},
          where: 'id = ?', whereArgs: [m['id']]);
      if (Api.isPatient) {
        await db.insert('outbox', {
          'kind': 'missed',
          'med_name': m['name'],
          'created_at': DateTime.now().toIso8601String(),
        });
        final ok = await syncNow();
        if (mounted) say(ok ? 'alerted' : 'alert_queued');
      } else if (mounted) {
        say('snoozed');
      }
    } else {
      await db.update('meds', {'snoozes': count},
          where: 'id = ?', whereArgs: [m['id']]);
      if (mounted) say('snoozed');
    }
    await load();
  }

  Future<void> remove(Map<String, dynamic> m) async {
    await notifs.cancel(m['id']);
    await notifs.cancel(m['id'] + 100000);
    await db.delete('meds', where: 'id = ?', whereArgs: [m['id']]);
    await load();
  }

  // ---------- Account menu ----------
  Future<void> onAccount(String v) async {
    if (v == 'login') {
      final ok = await Navigator.push<bool>(
          context, MaterialPageRoute(builder: (_) => const LoginPage()));
      if (ok == true) {
        session.value++;
        syncNow();
        if (mounted) setState(() {});
      }
    } else if (v == 'sync') {
      final ok = await syncNow();
      if (mounted) say(ok ? 'synced' : 'sync_failed');
    } else if (v == 'link') {
      await linkCaregiver();
    } else if (v == 'logout') {
      await Api.logout();
      session.value++;
      if (mounted) setState(() {});
    }
  }

  Future<void> linkCaregiver() async {
    final c = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text('link_caregiver'.tr()),
        content: TextField(
          controller: c,
          autocorrect: false,
          decoration: InputDecoration(labelText: 'their_username'.tr()),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(d, c.text.trim()),
            child: const Text('OK'),
          )
        ],
      ),
    );
    if (name == null || name.isEmpty) return;
    final err = await Api.link(name);
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(err ?? 'linked'.tr())));
  }

  // ---------- OCR: read a prescription photo ----------
  Future<void> scan() async {
    final source = await showModalBottomSheet<ImageSource>(
      context: context,
      builder: (c) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          ListTile(
            leading: const Icon(Icons.camera_alt),
            title: Text('camera'.tr()),
            onTap: () => Navigator.pop(c, ImageSource.camera),
          ),
          ListTile(
            leading: const Icon(Icons.photo_library),
            title: Text('gallery'.tr()),
            onTap: () => Navigator.pop(c, ImageSource.gallery),
          ),
        ]),
      ),
    );
    if (source == null) return;

    final picked = await ImagePicker()
        .pickImage(source: source, imageQuality: 95, maxWidth: 2400);
    if (picked == null) return;

    final recognizer = TextRecognizer(script: TextRecognitionScript.latin);
    final result =
        await recognizer.processImage(InputImage.fromFilePath(picked.path));
    await recognizer.close();

    final seen = <String>{};
    final remaining = <Candidate>[];
    for (final block in result.blocks) {
      for (final line in block.lines) {
        final t = line.text.trim();
        if (t.length < 3) continue;
        final c = analyse(t);
        if (c != null && seen.add(c.name.toLowerCase())) remaining.add(c);
      }
    }
    remaining.sort((a, b) => (b.known ? 1 : 0).compareTo(a.known ? 1 : 0));

    if (!mounted) return;
    if (remaining.isEmpty) {
      say('no_medicine');
      return;
    }

    // Keep showing the list so several medicines can be added from one scan
    while (remaining.isNotEmpty) {
      if (!mounted) return;
      final chosen = await showDialog<Candidate>(
        context: context,
        builder: (c) => AlertDialog(
          title: Text('likely'.tr()),
          content: SizedBox(
            width: double.maxFinite,
            child: ListView(
              shrinkWrap: true,
              children: [
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text('scan_hint'.tr(),
                      style: Theme.of(c).textTheme.bodySmall),
                ),
                ...remaining.map((x) => ListTile(
                      leading: const Icon(Icons.medication, color: Colors.teal),
                      title: Text(x.name),
                      subtitle: x.name == x.raw ? null : Text(x.raw),
                      onTap: () => Navigator.pop(c, x),
                    )),
              ],
            ),
          ),
        ),
      );
      if (chosen == null) break;
      remaining.remove(chosen);
      await add(initialName: chosen.name);
    }
  }

  Future<void> add({String initialName = ''}) async {
    final name = TextEditingController(text: initialName);
    TimeOfDay? time = TimeOfDay.now();
    await showDialog(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, set) => AlertDialog(
          title: Text('add'.tr()),
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            TextField(
                controller: name,
                decoration: InputDecoration(labelText: 'name'.tr())),
            TextButton(
              onPressed: () async {
                final t = await showTimePicker(context: c, initialTime: time!);
                if (t != null) set(() => time = t);
              },
              child: Text('${'pick_time'.tr()}: ${time!.format(c)}'),
            ),
          ]),
          actions: [
            TextButton(
              onPressed: () async {
                if (name.text.trim().isEmpty) return;
                final id = await db.insert('meds', {
                  'name': name.text.trim(),
                  'hour': time!.hour,
                  'minute': time!.minute
                });
                await scheduleDaily(
                    id, name.text.trim(), time!.hour, time!.minute);
                if (c.mounted) Navigator.pop(c);
              },
              child: const Text('OK'),
            )
          ],
        ),
      ),
    );
    await load();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: Text('app_title'.tr()), actions: [
          IconButton(
            icon: const Icon(Icons.document_scanner_outlined),
            tooltip: 'scan'.tr(),
            onPressed: scan,
          ),
          IconButton(
            icon: const Icon(Icons.history),
            tooltip: 'history'.tr(),
            onPressed: () => Navigator.push(context,
                MaterialPageRoute(builder: (_) => const HistoryPage())),
          ),
          PopupMenuButton<String>(
            icon: const Icon(Icons.account_circle_outlined),
            onSelected: onAccount,
            itemBuilder: (_) => Api.loggedIn
                ? [
                    PopupMenuItem(
                        enabled: false,
                        child: Text(
                            '${'logged_in_as'.tr()} ${Api.username ?? ''}')),
                    PopupMenuItem(value: 'sync', child: Text('sync'.tr())),
                    if (Api.isPatient)
                      PopupMenuItem(
                          value: 'link', child: Text('link_caregiver'.tr())),
                    PopupMenuItem(value: 'logout', child: Text('logout'.tr())),
                  ]
                : [PopupMenuItem(value: 'login', child: Text('login'.tr()))],
          ),
          TextButton(
            onPressed: () => context.setLocale(
                context.locale.languageCode == 'en'
                    ? const Locale('ta')
                    : const Locale('en')),
            child: Text('lang'.tr()),
          )
        ]),
        floatingActionButton:
            FloatingActionButton(onPressed: add, child: const Icon(Icons.add)),
        body: meds.isEmpty
            ? Center(child: Text('no_meds'.tr()))
            : ListView(
                children: meds
                    .map((m) => ListTile(
                          title: Text(m['name']),
                          subtitle:
                              Text('${two(m['hour'])}:${two(m['minute'])}'),
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              IconButton(
                                icon: const Icon(Icons.check_circle_outline),
                                tooltip: 'taken'.tr(),
                                onPressed: () => markTaken(m),
                              ),
                              IconButton(
                                icon: const Icon(Icons.snooze),
                                tooltip: 'snooze'.tr(),
                                onPressed: () => onSnooze(m),
                              ),
                              IconButton(
                                icon: const Icon(Icons.delete_outline),
                                tooltip: 'delete'.tr(),
                                onPressed: () => remove(m),
                              ),
                            ],
                          ),
                        ))
                    .toList(),
              ),
      );
}

class HistoryPage extends StatelessWidget {
  const HistoryPage({super.key});
  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: Text('history'.tr())),
        body: FutureBuilder<List<Map<String, dynamic>>>(
          future: db.query('log', orderBy: 'id DESC'),
          builder: (c, s) {
            if (!s.hasData) {
              return const Center(child: CircularProgressIndicator());
            }
            final rows = s.data!;
            if (rows.isEmpty) return Center(child: Text('no_history'.tr()));
            return ListView(
              children: rows
                  .map((r) => ListTile(
                        leading: const Icon(Icons.check_circle,
                            color: Colors.teal),
                        title: Text(r['med_name']),
                        subtitle: Text(fmt(r['taken_at'])),
                      ))
                  .toList(),
            );
          },
        ),
      );
}