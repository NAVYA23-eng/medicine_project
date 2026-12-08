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
  final confirm = TextEditingController();
  String role = 'patient';
  bool registering = false;
  bool hidePass = true;
  bool busy = false;
  String? error;

  Future<void> submit() async {
    final u = user.text.trim().toLowerCase();
    if (u.isEmpty || pass.text.isEmpty) {
      setState(() => error = 'need_fields'.tr());
      return;
    }
    if (registering && pass.text != confirm.text) {
      setState(() => error = 'password_mismatch'.tr());
      return;
    }
    setState(() {
      busy = true;
      error = null;
    });
    final err = registering
        ? await Api.register(server.text, u, pass.text, role)
        : await Api.login(server.text, u, pass.text);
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
              enableSuggestions: false,
              textCapitalization: TextCapitalization.none,
              decoration: InputDecoration(labelText: 'username'.tr()),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: pass,
              obscureText: hidePass,
              autocorrect: false,
              enableSuggestions: false,
              textCapitalization: TextCapitalization.none,
              keyboardType: TextInputType.visiblePassword,
              decoration: InputDecoration(
                labelText: 'password'.tr(),
                suffixIcon: IconButton(
                  icon: Icon(
                      hidePass ? Icons.visibility : Icons.visibility_off),
                  onPressed: () => setState(() => hidePass = !hidePass),
                ),
              ),
            ),
            if (registering) ...[
              const SizedBox(height: 12),
              TextField(
                controller: confirm,
                obscureText: hidePass,
                autocorrect: false,
                enableSuggestions: false,
                textCapitalization: TextCapitalization.none,
                keyboardType: TextInputType.visiblePassword,
                decoration:
                    InputDecoration(labelText: 'confirm_password'.tr()),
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
            ],
            const SizedBox(height: 16),
            if (error != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Text(error!,
                    style:
                        TextStyle(color: Theme.of(context).colorScheme.error)),
              ),
            FilledButton(
              onPressed: busy ? null : submit,
              child: busy
                  ? const SizedBox(
                      height: 18,
                      width: 18,
                      child: CircularProgressIndicator(strokeWidth: 2))
                  : Text(registering ? 'register'.tr() : 'login'.tr()),
            ),
            const SizedBox(height: 8),
            OutlinedButton(
              onPressed: busy
                  ? null
                  : () => setState(() {
                        registering = !registering;
                        error = null;
                      }),
              child: Text(registering ? 'have_account'.tr() : 'new_here'.tr()),
            ),
            TextButton(
              onPressed: busy ? null : () => Navigator.pop(context, false),
              child: Text('skip'.tr()),
            ),
          ],
        ),
      );
}