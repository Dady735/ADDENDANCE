import 'package:attendance_shared/attendance_shared.dart';
import 'package:flutter/material.dart';

/// First-run setup: creates the organization, its settings row and the
/// first administrator in one server-side transaction
/// (`bootstrap_admin` RPC). It refuses to run once any organization
/// exists. After setup, log in with the admin email/password.
class BootstrapScreen extends StatefulWidget {
  const BootstrapScreen({super.key});

  @override
  State<BootstrapScreen> createState() => _BootstrapScreenState();
}

class _BootstrapScreenState extends State<BootstrapScreen> {
  final _formKey = GlobalKey<FormState>();
  final _autofillKey = GlobalKey<AutofillGroupState>();
  final _orgNameCtrl = TextEditingController();
  final _orgCodeCtrl = TextEditingController();
  final _adminNameCtrl = TextEditingController();
  final _adminEmailCtrl = TextEditingController();
  final _adminPassCtrl = TextEditingController();
  bool _busy = false;
  String? _error;
  String? _successCode;

  @override
  void dispose() {
    _orgNameCtrl.dispose();
    _orgCodeCtrl.dispose();
    _adminNameCtrl.dispose();
    _adminEmailCtrl.dispose();
    _adminPassCtrl.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (!_formKey.currentState!.validate()) return;
    try {
      _autofillKey.currentState?.finishAutofillContext();
    } catch (_) {}
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final res = await SupabaseService.client.rpc('bootstrap_admin', params: {
        'p_org_name': _orgNameCtrl.text.trim(),
        'p_org_code': _orgCodeCtrl.text.trim().toUpperCase(),
        'p_admin_email': _adminEmailCtrl.text.trim(),
        'p_admin_password': _adminPassCtrl.text,
        'p_admin_name': _adminNameCtrl.text.trim(),
      });
      final code = res is Map ? res['organization_code']?.toString() : null;
      setState(() => _successCode = code ?? _orgCodeCtrl.text.trim().toUpperCase());
    } catch (e) {
      setState(() {
        _error = e.toString().replaceFirst('Exception: ', '');
        if (_error!.contains('Bootstrap already completed')) {
          _error =
              'An organization already exists in this project. Log in as the administrator instead.';
        }
      });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Create Organization (First Setup)')),
      body: ResponsiveCenter(
        maxWidth: 640,
        child: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          const Text(
            'This runs once. It creates your organization and the first '
            'administrator account. Employees will pair their (common) Employee '
            'APK with the Organization Code you choose here.',
          ),
          const SizedBox(height: 20),
          if (_successCode != null) ...[
            Card(
              color: Theme.of(context).colorScheme.primaryContainer,
              child: ListTile(
                leading: const Icon(Icons.check_circle),
                title: Text('Organization created: $_successCode'),
                subtitle: const Text(
                    'Write this Organization Code down — employees need it to log in. Now go back and log in with the admin email/password.'),
              ),
            ),
            const SizedBox(height: 16),
            FilledButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('Back to login'),
            ),
          ] else ...[
            Form(
              key: _formKey,
              child: AutofillGroup(
                key: _autofillKey,
                child: Column(
                children: [
                  _field(_orgNameCtrl, 'Organization Name', Icons.business,
                      autofillHints: const [AutofillHints.organizationName]),
                  _field(_orgCodeCtrl, 'Organization Code (e.g. METTWEAR)',
                      Icons.tag,
                      hint: '3–24 characters: A–Z, 0–9, hyphens'),
                  _field(_adminNameCtrl, 'Administrator Full Name', Icons.person,
                      autofillHints: const [AutofillHints.name]),
                  _field(_adminEmailCtrl, 'Administrator Email', Icons.email,
                      keyboard: TextInputType.emailAddress,
                      autofillHints: const [AutofillHints.username, AutofillHints.email]),
                  _field(_adminPassCtrl, 'Administrator Password', Icons.lock,
                      obscure: true, hint: 'At least 8 characters',
                      autofillHints: const [AutofillHints.newPassword]),
                ],
              ),
              ),
            ),
            if (_error != null) ...[
              const SizedBox(height: 12),
              Text(_error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error)),
            ],
            const SizedBox(height: 20),
            FilledButton(
              onPressed: _busy ? null : _submit,
              style:
                  FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
              child: _busy
                  ? const SizedBox(
                      width: 22,
                      height: 22,
                      child: CircularProgressIndicator(strokeWidth: 2))
                  : const Text('Create Organization & Admin'),
            ),
          ],
        ],
        ),
      ),
    );
  }

  Widget _field(TextEditingController c, String label, IconData icon,
      {String? hint, bool obscure = false, TextInputType? keyboard, List<String>? autofillHints}) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: TextFormField(
        controller: c,
        obscureText: obscure,
        keyboardType: keyboard,
        autofillHints: autofillHints,
        textCapitalization: label.contains('Code')
            ? TextCapitalization.characters
            : TextCapitalization.none,
        decoration: InputDecoration(
          labelText: label,
          hintText: hint,
          prefixIcon: Icon(icon),
          border: const OutlineInputBorder(),
        ),
        validator: (v) {
          if (v == null || v.trim().isEmpty) return 'Required';
          if (label.contains('Password') && v.length < 8) {
            return 'At least 8 characters';
          }
          if (label.contains('Email') && !v.contains('@')) {
            return 'Enter a valid email';
          }
          if (label.contains('Code') &&
              !RegExp(r'^[A-Za-z0-9-]{3,24}$').hasMatch(v.trim())) {
            return '3–24 characters: letters, digits, hyphens';
          }
          return null;
        },
      ),
    );
  }
}
