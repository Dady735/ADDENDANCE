import 'package:attendance_shared/attendance_shared.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../providers.dart';
import 'home_screen.dart';

/// Employee login = Organization Code + Employee ID + Password.
/// The organization code pairs this (common) APK with the employee's
/// organization; the server resolves it to the deterministic auth email
/// via the `employee_login_identifier` RPC, then Supabase Auth verifies
/// the password. No salary data is ever requested by this app.
class LoginScreen extends ConsumerStatefulWidget {
  const LoginScreen({super.key});

  @override
  ConsumerState<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends ConsumerState<LoginScreen> {
  final _formKey = GlobalKey<FormState>();
  final _autofillKey = GlobalKey<AutofillGroupState>();
  final _orgCtrl = TextEditingController();
  final _empCtrl = TextEditingController();
  final _passCtrl = TextEditingController();
  bool _busy = false;
  bool _obscure = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _prefill();
  }

  Future<void> _prefill() async {
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    setState(() {
      _orgCtrl.text = prefs.getString('last_org_code') ?? '';
      _empCtrl.text = prefs.getString('last_employee_code') ?? '';
    });
  }

  @override
  void dispose() {
    _orgCtrl.dispose();
    _empCtrl.dispose();
    _passCtrl.dispose();
    super.dispose();
  }

  Future<void> _login() async {
    if (!_formKey.currentState!.validate()) return;
    try {
      _autofillKey.currentState?.finishAutofillContext();
    } catch (_) {}
    setState(() {
      _busy = true;
      _error = null;
    });
    final orgCode = _orgCtrl.text.trim().toUpperCase();
    final empCode = _empCtrl.text.trim();
    try {
      final email = await SupabaseService.client.rpc(
        'employee_login_identifier',
        params: {'p_org_code': orgCode, 'p_employee_code': empCode},
      );
      await SupabaseService.client.auth.signInWithPassword(
        email: email.toString(),
        password: _passCtrl.text,
      );
      final user = SupabaseService.currentUser;
      if (user == null) throw Exception('Login failed. Please try again.');
      final empRow = await SupabaseService.client
          .from('employees')
          .select()
          .eq('profile_id', user.id)
          .maybeSingle();
      if (empRow == null) {
        await SupabaseService.client.auth.signOut();
        throw Exception(
            'This account is not linked to an employee record. Contact your administrator.');
      }
      // Pairing data for offline sync (org + employee codes).
      await LocalAttendanceDb.instance.setMeta('org_code', orgCode);
      await LocalAttendanceDb.instance.setMeta(
          'employee_code', empRow['employee_code'].toString());
      await LocalAttendanceDb.instance.setMeta(
          'employee_id', empRow['id'].toString());
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('last_org_code', orgCode);
      await prefs.setString('last_employee_code', empCode);

      if (!mounted) return;
      ref.invalidate(myEmployeeProvider);
      bumpAttendance(ref);
      Navigator.of(context).pushReplacement(
        MaterialPageRoute(builder: (_) => const HomeScreen()),
      );
    } catch (e) {
      setState(() => _error = _friendlyError(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _friendlyError(Object e) {
    final s = e.toString();
    if (s.contains('Invalid login credentials')) {
      return 'Invalid Employee ID / organization / password combination.';
    }
    return s.replaceFirst('Exception: ', '');
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(
                maxWidth: Responsive.formMaxWidth),
            child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: Form(
              key: _formKey,
              child: AutofillGroup(
              key: _autofillKey,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.fingerprint,
                      size: 72, color: Theme.of(context).colorScheme.primary),
                  const SizedBox(height: 16),
                  Text('ADDENDANCE',
                      textAlign: TextAlign.center,
                      style: Theme.of(context)
                          .textTheme
                          .headlineMedium
                          ?.copyWith(fontWeight: FontWeight.bold)),
                  const SizedBox(height: 4),
                  Text('Employee Login',
                      textAlign: TextAlign.center,
                      style: Theme.of(context).textTheme.titleMedium),
                  const SizedBox(height: 32),
                  TextFormField(
                    controller: _orgCtrl,
                    textCapitalization: TextCapitalization.characters,
                    decoration: const InputDecoration(
                      labelText: 'Organization Code',
                      hintText: 'Given by your administrator',
                      prefixIcon: Icon(Icons.business),
                      border: OutlineInputBorder(),
                    ),
                    validator: (v) =>
                        (v == null || v.trim().isEmpty) ? 'Required' : null,
                  ),
                  const SizedBox(height: 16),
                  TextFormField(
                    controller: _empCtrl,
                    autofillHints: const [AutofillHints.username],
                    decoration: const InputDecoration(
                      labelText: 'Employee ID',
                      prefixIcon: Icon(Icons.badge),
                      border: OutlineInputBorder(),
                    ),
                    validator: (v) =>
                        (v == null || v.trim().isEmpty) ? 'Required' : null,
                  ),
                  const SizedBox(height: 16),
                  TextFormField(
                    controller: _passCtrl,
                    obscureText: _obscure,
                    autofillHints: const [AutofillHints.password],
                    decoration: InputDecoration(
                      labelText: 'Password',
                      prefixIcon: const Icon(Icons.lock),
                      border: const OutlineInputBorder(),
                      suffixIcon: IconButton(
                        icon: Icon(
                            _obscure ? Icons.visibility : Icons.visibility_off),
                        onPressed: () =>
                            setState(() => _obscure = !_obscure),
                      ),
                    ),
                    validator: (v) =>
                        (v == null || v.isEmpty) ? 'Required' : null,
                    onFieldSubmitted: (_) => _login(),
                  ),
                  if (_error != null) ...[
                    const SizedBox(height: 16),
                    Text(_error!,
                        style: TextStyle(
                            color: Theme.of(context).colorScheme.error)),
                  ],
                  const SizedBox(height: 24),
                  FilledButton(
                    onPressed: _busy ? null : _login,
                    style: FilledButton.styleFrom(
                        minimumSize: const Size.fromHeight(52)),
                    child: _busy
                        ? const SizedBox(
                            width: 22,
                            height: 22,
                            child: CircularProgressIndicator(strokeWidth: 2))
                        : const Text('Login'),
                  ),
                  const SizedBox(height: 16),
                  const Text(
                    'Your administrator creates your Employee ID and password. '
                    'You can clock in/out and add manual attendance even without internet — '
                    'records sync automatically when a connection returns.',
                    textAlign: TextAlign.center,
                  ),
                ],
              ),
              ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
