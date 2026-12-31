import 'package:supabase_flutter/supabase_flutter.dart';

import 'config.dart';

/// Single entry point to the shared Supabase client.
class SupabaseService {
  SupabaseService._();

  static Future<void> initialize() async {
    if (!AppConfig.fromEnvironment.isConfigured) {
      throw StateError(
        'Supabase is not configured. Build with '
        '--dart-define=SUPABASE_URL=... --dart-define=SUPABASE_ANON_KEY=...',
      );
    }
    await Supabase.initialize(
      url: AppConfig.fromEnvironment.supabaseUrl,
      anonKey: AppConfig.fromEnvironment.supabaseAnonKey,
    );
  }

  static SupabaseClient get client => Supabase.instance.client;

  static User? get currentUser => client.auth.currentUser;
  static bool get isSignedIn => currentUser != null;
}
