import 'dart:convert';
import 'dart:ui' show DartPluginRegistrant;
import 'package:flutter/material.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:timezone/data/latest.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;
import 'package:sqflite/sqflite.dart';
import 'package:path/path.dart' as p;
import 'package:image_picker/image_picker.dart';
import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';
import 'api.dart';
import 'login_page.dart';
import 'caregiver_page.dart';
import 'knowledge_api.dart';
import 'scan_tools.dart';
import 'scan_review.dart';

final notifs = FlutterLocalNotificationsPlugin();
late Database db;

/// Tells the home screen to reload (used when a notification button is tapped).
final dataChanged = ValueNotifier<int>(0);

const maxSnoozes = 3;
String appLang = 'en';

String two(int n) => n.toString().padLeft(2, '0');

String fmt(String iso) {
  final d = DateTime.parse(iso);
  return '${two(d.day)}/${two(d.month)}/${d.year}  ${two(d.hour)}:${two(d.minute)}';
}

// ---------- Sync: send queued doses and missed-dose alerts ----------
var _syncing = false;

Future<bool> syncNow([Database? database]) async {
  if (!Api.isPatient) return true;
  if (_syncing) return false;
  _syncing = true;
  final d = database ?? db;
  try {
    final rows = await d.query('outbox', orderBy: 'id');
    for (final r in rows) {
      final med = r['med_name'] as String;
      final ok = r['kind'] == 'missed'
          ? await Api.sendMissed(med)
          : await Api.sendDose(med, r['created_at'] as String);
      if (!ok) return false;
      await d.delete('outbox', where: 'id = ?', whereArgs: [r['id']]);
    }
    return true;
  } finally {
    _syncing = false;
  }
}

// ---------- Notifications with action buttons ----------
const _texts = <String, Map<String, String>>{
  'en': {
    'title': 'Take your medicine',
    'taken': 'Mark as taken',
    'snooze': 'Snooze 10 min',
    'before': 'Before food',
    'after': 'After food',
    'with': 'With food',
  },
  'ta': {
    'title': 'உங்கள் மருந்தை எடுத்துக்கொள்ளுங்கள்',
    'taken': 'எடுத்துக்கொண்டேன்',
    'snooze': '10 நிமிடம் தள்ளிவை',
    'before': 'உணவுக்கு முன்',
    'after': 'உணவுக்குப் பின்',
    'with': 'உணவுடன்',
  },
};

Map<String, String> textsFor(String lang) => _texts[lang] ?? _texts['en']!;

NotificationDetails _detailsFor(String lang) {
  final t = textsFor(lang);
  return NotificationDetails(
    android: AndroidNotificationDetails(
      'meds',
      'Medicine reminders',
      importance: Importance.max,
      priority: Priority.high,
      actions: <AndroidNotificationAction>[
        AndroidNotificationAction('taken', t['taken']!),
        AndroidNotificationAction('snooze', t['snooze']!),
      ],
    ),
  );
}

String _body(String name, String dosage, String food, String lang) {
  final parts = <String>[name];
  if (dosage.isNotEmpty) parts.add(dosage);
  final f = food.isEmpty ? null : textsFor(lang)[food];
  if (f != null) parts.add(f);
  return parts.join(' — ');
}

String _payload(int id, String name, String dosage, String food, String lang) =>
    jsonEncode(
        {'id': id, 'name': name, 'dosage': dosage, 'food': food, 'lang': lang});

Future<void> scheduleDaily(
    int id, String name, String dosage, String food, int h, int m,
    {String? lang}) async {
  final l = lang ?? appLang;
  final now = tz.TZDateTime.now(tz.local);
  var t = tz.TZDateTime(tz.local, now.year, now.month, now.day, h, m);
  if (t.isBefore(now)) t = t.add(const Duration(days: 1));
  await notifs.zonedSchedule(id, textsFor(l)['title'],
      _body(name, dosage, food, l), t, _detailsFor(l),
      payload: _payload(id, name, dosage, food, l),
      androidScheduleMode: AndroidScheduleMode.exactAllowWhileIdle,
      uiLocalNotificationDateInterpretation:
          UILocalNotificationDateInterpretation.absoluteTime,
      matchDateTimeComponents: DateTimeComponents.time);
}

Future<void> scheduleSnooze(
    int id, String name, String dosage, String food, String lang) async {
  final t = tz.TZDateTime.now(tz.local).add(const Duration(minutes: 10));
  await notifs.zonedSchedule(id + 100000, textsFor(lang)['title'],
      _body(name, dosage, food, lang), t, _detailsFor(lang),
      payload: _payload(id, name, dosage, food, lang),
      androidScheduleMode: AndroidScheduleMode.exactAllowWhileIdle,
      uiLocalNotificationDateInterpretation:
          UILocalNotificationDateInterpretation.absoluteTime);
}

/// Re-creates every daily reminder so it has the buttons, dosage and language.
Future<void> rescheduleAll({String? lang}) async {
  final rows = await db.query('meds');
  for (final m in rows) {
    try {
      await scheduleDaily(
          m['id'] as int,
          m['name'] as String,
          (m['dosage'] as String?) ?? '',
          (m['food'] as String?) ?? '',
          m['hour'] as int,
          m['minute'] as int,
          lang: lang);
    } catch (_) {}
  }
}

Future<void> recordTaken(Database d, int id, String name) async {
  final now = DateTime.now().toIso8601String();
  await d.insert('log', {'med_name': name, 'taken_at': now});
  await d.update('meds', {'snoozes': 0}, where: 'id = ?', whereArgs: [id]);
  await notifs.cancel(id + 100000);
  if (Api.isPatient) {
    await d.insert(
        'outbox', {'kind': 'dose', 'med_name': name, 'created_at': now});
  }
}

/// Returns 'snoozed', 'alerted' or 'alert_queued'.
Future<String> snoozeMedicine(Database d, int id, String name, String dosage,
    String food, String lang) async {
  await scheduleSnooze(id, name, dosage, food, lang);
  final rows = await d.query('meds',
      columns: ['snoozes'], where: 'id = ?', whereArgs: [id]);
  final count =
      (rows.isEmpty ? 0 : ((rows.first['snoozes'] as int?) ?? 0)) + 1;
  if (count < maxSnoozes) {
    await d.update('meds', {'snoozes': count},
        where: 'id = ?', whereArgs: [id]);
    return 'snoozed';
  }
  await d.update('meds', {'snoozes': 0}, where: 'id = ?', whereArgs: [id]);
  if (!Api.isPatient) return 'snoozed';
  await d.insert('outbox', {
    'kind': 'missed',
    'med_name': name,
    'created_at': DateTime.now().toIso8601String(),
  });
  final ok = await syncNow(d);
  return ok ? 'alerted' : 'alert_queued';
}

/// Runs when a button in a notification is tapped.
Future<void> handleNotificationResponse(NotificationResponse r) async {
  final action = r.actionId;
  if (action != 'taken' && action != 'snooze') return;
  final raw = r.payload;
  if (raw == null) return;
  final Map<String, dynamic> data;
  try {
    data = jsonDecode(raw) as Map<String, dynamic>;
  } catch (_) {
    return;
  }
  final id = data['id'] as int;
  final name = data['name'] as String;
  final dosage = (data['dosage'] as String?) ?? '';
  final food = (data['food'] as String?) ?? '';
  final lang = (data['lang'] as String?) ?? 'en';

  tzdata.initializeTimeZones();
  tz.setLocalLocation(tz.getLocation('Asia/Kolkata'));
  await Api.load();
  final d = await openDatabase(p.join(await getDatabasesPath(), 'meds.db'));
  if (action == 'taken') {
    await recordTaken(d, id, name);
    await syncNow(d);
  } else {
    await snoozeMedicine(d, id, name, dosage, food, lang);
  }
  dataChanged.value++;
}

/// Runs when a button is tapped while the app is closed or in the background.
@pragma('vm:entry-point')
Future<void> notificationBackground(NotificationResponse r) async {
  DartPluginRegistrant.ensureInitialized();
  await handleNotificationResponse(r);
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await EasyLocalization.ensureInitialized();
  await Api.load();

  db = await openDatabase(
    p.join(await getDatabasesPath(), 'meds.db'),
    version: 5,
    onCreate: (d, v) async {
      await d.execute(
          "CREATE TABLE meds(id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT, hour INT, minute INT, snoozes INT DEFAULT 0, dosage TEXT DEFAULT '', food TEXT DEFAULT '')");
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
      if (oldV < 4) {
        await d.execute("ALTER TABLE meds ADD COLUMN dosage TEXT DEFAULT ''");
      }
      if (oldV < 5) {
        await d.execute("ALTER TABLE meds ADD COLUMN food TEXT DEFAULT ''");
      }
    },
  );

  tzdata.initializeTimeZones();
  tz.setLocalLocation(tz.getLocation('Asia/Kolkata'));
  await notifs.initialize(
    const InitializationSettings(
        android: AndroidInitializationSettings('@mipmap/ic_launcher')),
    onDidReceiveNotificationResponse: handleNotificationResponse,
    onDidReceiveBackgroundNotificationResponse: notificationBackground,
  );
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

class MyApp extends StatelessWidget {
  const MyApp({super.key});
  @override
  Widget build(BuildContext context) {
    appLang = context.locale.languageCode;
    return MaterialApp(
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
    dataChanged.addListener(load);
    rescheduleAll();
    if (Api.isPatient) syncNow();
  }

  @override
  void dispose() {
    dataChanged.removeListener(load);
    super.dispose();
  }

  Future<void> load() async {
    final r = await db.query('meds', orderBy: 'hour, minute');
    if (mounted) setState(() => meds = r);
  }

  void say(String key) {
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(key.tr())));
  }

  void sayText(String text) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> markTaken(Map<String, dynamic> m) async {
    await recordTaken(db, m['id'], m['name']);
    syncNow();
    if (mounted) say('marked_taken');
    await load();
  }

  Future<void> onSnooze(Map<String, dynamic> m) async {
    final result = await snoozeMedicine(
        db,
        m['id'],
        m['name'],
        (m['dosage'] as String?) ?? '',
        (m['food'] as String?) ?? '',
        appLang);
    if (mounted) say(result);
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
    sayText(err ?? 'linked'.tr());
  }

  // ---------- Scan a prescription ----------
  Future<void> scan() async {
    final source = await showModalBottomSheet<ImageSource>(
      context: context,
      builder: (c) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
            child: Text('scan_tips'.tr(),
                style: Theme.of(c).textTheme.bodySmall),
          ),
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
    if (!mounted) return;

    final rows = mergeRows(result);
    if (rows.isEmpty) {
      say('nothing_found');
      return;
    }

    final found = await serverIdentify(rows.map((r) => r.text).toList());
    final List<ScanItem> items;
    if (found != null) {
      items = itemsFromServer(rows, found);
    } else {
      if (mounted) say('offline_scan');
      items = itemsOffline(rows);
    }
    if (!mounted) return;
    if (items.isEmpty) {
      say('no_medicine');
      return;
    }

    final picks = await Navigator.push<List<ScanPick>>(context,
        MaterialPageRoute(builder: (_) => ScanReviewPage(items: items)));
    if (picks == null || picks.isEmpty || !mounted) return;
    await addMany(picks);
  }

  Future<void> addMany(List<ScanPick> picks) async {
    final proceed =
        await riskCheckMany(context, picks.map((x) => x.name).toList());
    if (!proceed) return;
    var count = 0;
    for (final pk in picks) {
      for (final t in pk.times) {
        final id = await db.insert('meds', {
          'name': pk.name,
          'dosage': pk.dosage,
          'food': pk.food,
          'hour': t.hour,
          'minute': t.minute,
        });
        await scheduleDaily(id, pk.name, pk.dosage, pk.food, t.hour, t.minute);
      }
      count++;
    }
    await load();
    if (mounted) sayText('added_n'.tr(args: ['$count']));
  }

  /// Checks the new medicines against your list and each other.
  /// Returns true if it is fine to save them.
  Future<bool> riskCheckMany(BuildContext ctx, List<String> names) async {
    final existing = meds.map((m) => m['name'] as String).toSet();
    final warnings = <Map<String, dynamic>>[];
    final seenKeys = <String>{};
    var anyFound = false;
    var anyOffline = false;
    var anyUnknown = false;

    for (final n in names) {
      final others = <String>{...existing, ...names};
      others.removeWhere((x) => x.toLowerCase() == n.toLowerCase());
      if (others.isEmpty) continue;
      final res = await serverCheck(n, others.toList());
      if (res == null) {
        anyOffline = true;
        break;
      }
      if (res['found'] != true) {
        anyUnknown = true;
        continue;
      }
      anyFound = true;
      for (final w in (res['warnings'] as List<dynamic>)) {
        final between = (w['between'] as List<dynamic>)
            .map((e) => e.toString())
            .toList()
          ..sort();
        final key = '${w['level']}|${between.join('|')}';
        if (seenKeys.add(key)) {
          warnings.add(Map<String, dynamic>.from(w as Map));
        }
      }
    }

    if (!mounted || !ctx.mounted) return false;
    if (warnings.isEmpty) {
      if (anyOffline) {
        say('check_offline');
      } else if (anyFound) {
        say('check_clear');
      } else if (anyUnknown) {
        say('check_unknown');
      }
      return true;
    }

    final ok = await showDialog<bool>(
      context: ctx,
      builder: (d) => AlertDialog(
        icon: const Icon(Icons.warning_amber, color: Colors.orange, size: 36),
        title: Text('risk_title'.tr()),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ...warnings.map((w) {
                final label = 'level_${w['level']}'.tr();
                final pair = (w['between'] as List<dynamic>).join(' + ');
                return Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: Text('$label: $pair  (${w['with']})'),
                );
              }),
              Text('consult_doctor'.tr(),
                  style: const TextStyle(fontWeight: FontWeight.bold)),
            ],
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(d, false),
              child: Text('cancel'.tr())),
          TextButton(
              onPressed: () => Navigator.pop(d, true),
              child: Text('add_anyway'.tr())),
        ],
      ),
    );
    return ok == true;
  }

  // ---------- Add one medicine by hand ----------
  Future<void> add() async {
    final name = TextEditingController();
    final dosage = TextEditingController();
    var food = '';
    TimeOfDay time = TimeOfDay.now();
    await showDialog(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, set) => AlertDialog(
          title: Text('add'.tr()),
          content: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              TextField(
                  controller: name,
                  decoration: InputDecoration(labelText: 'name'.tr())),
              TextField(
                  controller: dosage,
                  decoration: InputDecoration(labelText: 'dosage'.tr())),
              Align(
                alignment: Alignment.centerLeft,
                child: Padding(
                  padding: const EdgeInsets.only(top: 12, bottom: 4),
                  child: Text('food'.tr(),
                      style: Theme.of(c).textTheme.bodySmall),
                ),
              ),
              Align(
                alignment: Alignment.centerLeft,
                child: Wrap(
                  spacing: 8,
                  children: ['', 'before', 'after', 'with']
                      .map((f) => ChoiceChip(
                            label: Text(foodLabel(f)),
                            selected: food == f,
                            onSelected: (_) => set(() => food = f),
                          ))
                      .toList(),
                ),
              ),
              TextButton(
                onPressed: () async {
                  final t =
                      await showTimePicker(context: c, initialTime: time);
                  if (t != null) set(() => time = t);
                },
                child: Text('${'pick_time'.tr()}: ${time.format(c)}'),
              ),
            ]),
          ),
          actions: [
            TextButton(
              onPressed: () async {
                final n = name.text.trim();
                if (n.isEmpty) return;
                if (!await riskCheckMany(c, [n])) return;
                final dz = dosage.text.trim();
                final id = await db.insert('meds', {
                  'name': n,
                  'dosage': dz,
                  'food': food,
                  'hour': time.hour,
                  'minute': time.minute,
                });
                await scheduleDaily(id, n, dz, food, time.hour, time.minute);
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
            onPressed: () async {
              final next =
                  context.locale.languageCode == 'en' ? 'ta' : 'en';
              await context.setLocale(Locale(next));
              appLang = next;
              await rescheduleAll(lang: next);
            },
            child: Text('lang'.tr()),
          )
        ]),
        floatingActionButton:
            FloatingActionButton(onPressed: add, child: const Icon(Icons.add)),
        body: meds.isEmpty
            ? Center(child: Text('no_meds'.tr()))
            : ListView(
                children: meds.map((m) {
                  final dz = (m['dosage'] as String?) ?? '';
                  final fd = (m['food'] as String?) ?? '';
                  final sub = <String>[
                    '${two(m['hour'])}:${two(m['minute'])}',
                    if (dz.isNotEmpty) dz,
                    if (fd.isNotEmpty) foodLabel(fd),
                  ].join('  •  ');
                  return ListTile(
                    title: Text(m['name']),
                    subtitle: Text(sub),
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
                  );
                }).toList(),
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