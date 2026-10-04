import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'api.dart';

class CaregiverPage extends StatefulWidget {
  const CaregiverPage({super.key});
  @override
  State<CaregiverPage> createState() => _CaregiverPageState();
}

class _CaregiverPageState extends State<CaregiverPage> {
  List<dynamic> alerts = [];
  List<dynamic> patients = [];
  bool loading = true;
  bool failed = false;

  @override
  void initState() {
    super.initState();
    refresh();
  }

  Future<void> refresh() async {
    setState(() => loading = true);
    final a = await Api.alerts();
    final p = await Api.patients();
    if (!mounted) return;
    setState(() {
      failed = a == null || p == null;
      alerts = a ?? [];
      patients = p ?? [];
      loading = false;
    });
  }

  Future<void> seen(int id) async {
    await Api.markSeen(id);
    refresh();
  }

  Widget _header(String t) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
        child: Text(t, style: const TextStyle(fontWeight: FontWeight.bold)),
      );

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: Text('app_title'.tr()), actions: [
          IconButton(icon: const Icon(Icons.refresh), onPressed: refresh),
          TextButton(
            onPressed: () => context.setLocale(
                context.locale.languageCode == 'en'
                    ? const Locale('ta')
                    : const Locale('en')),
            child: Text('lang'.tr()),
          ),
          IconButton(
            icon: const Icon(Icons.logout),
            tooltip: 'logout'.tr(),
            onPressed: () async {
              await Api.logout();
              session.value++;
            },
          ),
        ]),
        body: loading
            ? const Center(child: CircularProgressIndicator())
            : ListView(children: [
                if (failed)
                  Padding(
                    padding: const EdgeInsets.all(16),
                    child: Text('no_connection'.tr()),
                  ),
                _header('alerts'.tr()),
                if (alerts.isEmpty) ListTile(title: Text('no_alerts'.tr())),
                ...alerts.map((a) => ListTile(
                      leading:
                          const Icon(Icons.warning_amber, color: Colors.orange),
                      title: Text('${a['patient']}: ${a['med_name']}'),
                      subtitle: Text(fmtDate(a['created_at'])),
                      trailing: TextButton(
                        onPressed: () => seen(a['id']),
                        child: Text('seen'.tr()),
                      ),
                    )),
                _header('patients'.tr()),
                if (patients.isEmpty)
                  ListTile(title: Text('no_patients'.tr())),
                ...patients.map((p) => ListTile(
                      leading: const Icon(Icons.person),
                      title: Text(p['username']),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: () => Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (_) =>
                              PatientPage(id: p['id'], name: p['username']),
                        ),
                      ),
                    )),
              ]),
      );
}

class PatientPage extends StatelessWidget {
  final int id;
  final String name;
  const PatientPage({super.key, required this.id, required this.name});

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: Text(name)),
        body: FutureBuilder<List<dynamic>?>(
          future: Api.patientDoses(id),
          builder: (c, s) {
            if (s.connectionState != ConnectionState.done) {
              return const Center(child: CircularProgressIndicator());
            }
            final rows = s.data;
            if (rows == null) {
              return Center(child: Text('no_connection'.tr()));
            }
            if (rows.isEmpty) return Center(child: Text('no_doses'.tr()));
            return ListView(
              children: rows
                  .map((r) => ListTile(
                        leading: const Icon(Icons.check_circle,
                            color: Colors.teal),
                        title: Text(r['med_name']),
                        subtitle: Text(fmtDate(r['taken_at'])),
                      ))
                  .toList(),
            );
          },
        ),
      );
}