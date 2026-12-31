/// Shared code for the ADDENDANCE Admin and Employee applications:
/// Supabase configuration/client, database models, the SQLite offline
/// outbox and the idempotent synchronization service.
library attendance_shared;

export 'src/config.dart';
export 'src/format.dart';
export 'src/local_db.dart';
export 'src/models.dart';
export 'src/responsive.dart';
export 'src/supabase_service.dart';
export 'src/sync_service.dart';
