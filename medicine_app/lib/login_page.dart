import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';
import 'api.dart';

class LoginPage extends StatefulWidget {
  const LoginPage({super.key});
  @override
  State<LoginPage> createState() => _LoginPageState();
}

class _LoginPageState extends State<LoginPage> {
  final server = TextEditingController(text: Api.baseUrl);
  final user = TextEditingController();
  final pass = TextEditingController();
  String role = 'patient';
  bool busy = false;
  String? error;

  Future<void> submit(bool register) async {
    if (user.text.trim().isEmpty || pass.text.isEmpty) {
      setState(() => error = 'need_fields'.tr());
      return;
    }
    setState(() {
      busy = true;
      error = null;
    });
    final err = register
        ? await Api.register(server.text, user.text, pass.text, role)
        : await Api.login(server.text, user.text, pass.text);
    if (!mounted) return;
    if (err == null) {
      Navigator.pop(context, true);
    } else {
      setState(() {
        busy = false;
        error = err;
      });
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: Text('account'.tr())),
        body: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            TextField(
              controller: server,
              keyboardType: TextInputType.url,
              decoration: InputDecoration(labelText: 'server'.tr()),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: user,
              autocorrect: false,
              decoration: InputDecoration(labelText: 'username'.tr()),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: pass,
              obscureText: true,
              decoration: InputDecoration(labelText: 'password'.tr()),
            ),
            const SizedBox(height: 16),
            Text('role'.tr()),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              children: ['patient', 'caregiver', 'doctor']
                  .map((r) => ChoiceChip(
                        label: Text(r.tr()),
                        selected: role == r,
                        onSelected: (_) => setState(() => role = r),
                      ))
                  .toList(),
            ),
            const SizedBox(height: 16),
            if (error != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Text(error!,
                    style:
                        TextStyle(color: Theme.of(context).colorScheme.error)),
              ),
            FilledButton(
              onPressed: busy ? null : () => submit(false),
              child: busy
                  ? const SizedBox(
                      height: 18,
                      width: 18,
                      child: CircularProgressIndicator(strokeWidth: 2))
                  : Text('login'.tr()),
            ),
            const SizedBox(height: 8),
            OutlinedButton(
              onPressed: busy ? null : () => submit(true),
              child: Text('register'.tr()),
            ),
            TextButton(
              onPressed: busy ? null : () => Navigator.pop(context, false),
              child: Text('skip'.tr()),
            ),
          ],
        ),
      );
}