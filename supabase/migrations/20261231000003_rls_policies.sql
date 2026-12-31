-- ============================================================================
-- ADDENDANCE — Migration 0003: Row Level Security & Privilege Grants
-- Organization isolation + role-based access control enforced in PostgreSQL.
-- ============================================================================

-- Enable RLS on every application table.
ALTER TABLE public.organizations          ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.profiles               ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.employees              ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.work_schedules         ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.attendance             ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.attendance_events      ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.salary_settings        ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.salary_deductions      ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.holidays               ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.leaves                 ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.salary_records         ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.audit_logs             ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.organization_settings  ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.app_versions           ENABLE ROW LEVEL SECURITY;

-- Base grants: anon has NO direct access to application tables.
REVOKE ALL ON ALL TABLES IN SCHEMA public FROM anon;
REVOKE ALL ON ALL TABLES IN SCHEMA public FROM authenticated;

GRANT SELECT, UPDATE ON public.organizations TO authenticated;
GRANT SELECT, UPDATE ON public.profiles TO authenticated;
GRANT SELECT, INSERT, UPDATE ON public.employees TO authenticated;
GRANT SELECT, INSERT, UPDATE ON public.work_schedules TO authenticated;
GRANT SELECT, INSERT, UPDATE ON public.attendance TO authenticated;
GRANT SELECT ON public.attendance_events TO authenticated;
GRANT SELECT, INSERT, UPDATE ON public.salary_settings TO authenticated;
GRANT SELECT, INSERT, UPDATE ON public.salary_deductions TO authenticated;
GRANT SELECT, INSERT, UPDATE ON public.holidays TO authenticated;
GRANT SELECT, INSERT, UPDATE ON public.leaves TO authenticated;
GRANT SELECT, INSERT, UPDATE ON public.salary_records TO authenticated;
GRANT SELECT ON public.audit_logs TO authenticated;
GRANT SELECT, INSERT, UPDATE ON public.organization_settings TO authenticated;
GRANT SELECT ON public.app_versions TO authenticated;

-- ----------------------------------------------------------------------------
-- organizations
-- ----------------------------------------------------------------------------
DROP POLICY IF EXISTS org_select_own ON public.organizations;
CREATE POLICY org_select_own ON public.organizations FOR SELECT TO authenticated
  USING (id = public.current_org_id());
DROP POLICY IF EXISTS org_admin_update ON public.organizations;
CREATE POLICY org_admin_update ON public.organizations FOR UPDATE TO authenticated
  USING (public.is_admin() AND id = public.current_org_id())
  WITH CHECK (public.is_admin() AND id = public.current_org_id());

-- ----------------------------------------------------------------------------
-- profiles
-- ----------------------------------------------------------------------------
DROP POLICY IF EXISTS profiles_select_own_or_admin ON public.profiles;
CREATE POLICY profiles_select_own_or_admin ON public.profiles FOR SELECT TO authenticated
  USING (id = auth.uid() OR (public.is_admin() AND organization_id = public.current_org_id()));
DROP POLICY IF EXISTS profiles_admin_update ON public.profiles;
CREATE POLICY profiles_admin_update ON public.profiles FOR UPDATE TO authenticated
  USING (public.is_admin() AND organization_id = public.current_org_id())
  WITH CHECK (public.is_admin() AND organization_id = public.current_org_id());

-- ----------------------------------------------------------------------------
-- employees
-- ----------------------------------------------------------------------------
DROP POLICY IF EXISTS employees_select_scoped ON public.employees;
CREATE POLICY employees_select_scoped ON public.employees FOR SELECT TO authenticated
  USING (organization_id = public.current_org_id()
         AND (public.is_admin() OR id = public.current_employee_id()));
DROP POLICY IF EXISTS employees_admin_insert ON public.employees;
CREATE POLICY employees_admin_insert ON public.employees FOR INSERT TO authenticated
  WITH CHECK (public.is_admin() AND organization_id = public.current_org_id());
DROP POLICY IF EXISTS employees_admin_update ON public.employees;
CREATE POLICY employees_admin_update ON public.employees FOR UPDATE TO authenticated
  USING (public.is_admin() AND organization_id = public.current_org_id())
  WITH CHECK (public.is_admin() AND organization_id = public.current_org_id());

-- ----------------------------------------------------------------------------
-- work_schedules (employee sees own schedule and org-wide defaults)
-- ----------------------------------------------------------------------------
DROP POLICY IF EXISTS schedules_select_scoped ON public.work_schedules;
CREATE POLICY schedules_select_scoped ON public.work_schedules FOR SELECT TO authenticated
  USING (organization_id = public.current_org_id()
         AND (public.is_admin()
              OR employee_id = public.current_employee_id()
              OR employee_id IS NULL));
DROP POLICY IF EXISTS schedules_admin_insert ON public.work_schedules;
CREATE POLICY schedules_admin_insert ON public.work_schedules FOR INSERT TO authenticated
  WITH CHECK (public.is_admin() AND organization_id = public.current_org_id());
DROP POLICY IF EXISTS schedules_admin_update ON public.work_schedules;
CREATE POLICY schedules_admin_update ON public.work_schedules FOR UPDATE TO authenticated
  USING (public.is_admin() AND organization_id = public.current_org_id())
  WITH CHECK (public.is_admin() AND organization_id = public.current_org_id());

-- ----------------------------------------------------------------------------
-- attendance
-- Direct employee INSERT/UPDATE/DELETE is intentionally NOT granted:
-- all attendance writes go through SECURITY DEFINER RPCs that compute metrics,
-- enforce duplicate/conflict rules and write immutable attendance_events.
-- ----------------------------------------------------------------------------
DROP POLICY IF EXISTS attendance_select_scoped ON public.attendance;
CREATE POLICY attendance_select_scoped ON public.attendance FOR SELECT TO authenticated
  USING (organization_id = public.current_org_id()
         AND (public.is_admin() OR employee_id = public.current_employee_id()));
DROP POLICY IF EXISTS attendance_admin_insert ON public.attendance;
CREATE POLICY attendance_admin_insert ON public.attendance FOR INSERT TO authenticated
  WITH CHECK (public.is_admin() AND organization_id = public.current_org_id());
DROP POLICY IF EXISTS attendance_admin_update ON public.attendance;
CREATE POLICY attendance_admin_update ON public.attendance FOR UPDATE TO authenticated
  USING (public.is_admin() AND organization_id = public.current_org_id())
  WITH CHECK (public.is_admin() AND organization_id = public.current_org_id());

-- ----------------------------------------------------------------------------
-- attendance_events (append-only via RPC; readable by admin and owner)
-- ----------------------------------------------------------------------------
DROP POLICY IF EXISTS events_select_scoped ON public.attendance_events;
CREATE POLICY events_select_scoped ON public.attendance_events FOR SELECT TO authenticated
  USING (organization_id = public.current_org_id()
         AND (public.is_admin() OR employee_id = public.current_employee_id()));

-- ----------------------------------------------------------------------------
-- salary_settings / salary_deductions / salary_records
-- STRICTLY ADMIN ONLY — no policy exists for employee role, so RLS denies all
-- SELECT/INSERT/UPDATE attempts from employee accounts (including direct API).
-- ----------------------------------------------------------------------------
DROP POLICY IF EXISTS salary_settings_admin_all ON public.salary_settings;
CREATE POLICY salary_settings_admin_all ON public.salary_settings FOR ALL TO authenticated
  USING (public.is_admin() AND organization_id = public.current_org_id())
  WITH CHECK (public.is_admin() AND organization_id = public.current_org_id());
DROP POLICY IF EXISTS salary_deductions_admin_all ON public.salary_deductions;
CREATE POLICY salary_deductions_admin_all ON public.salary_deductions FOR ALL TO authenticated
  USING (public.is_admin() AND organization_id = public.current_org_id())
  WITH CHECK (public.is_admin() AND organization_id = public.current_org_id());
DROP POLICY IF EXISTS salary_records_admin_all ON public.salary_records;
CREATE POLICY salary_records_admin_all ON public.salary_records FOR ALL TO authenticated
  USING (public.is_admin() AND organization_id = public.current_org_id())
  WITH CHECK (public.is_admin() AND organization_id = public.current_org_id());

-- ----------------------------------------------------------------------------
-- holidays (readable by employees for their own scope, writable by admin only)
-- ----------------------------------------------------------------------------
DROP POLICY IF EXISTS holidays_select_scoped ON public.holidays;
CREATE POLICY holidays_select_scoped ON public.holidays FOR SELECT TO authenticated
  USING (organization_id = public.current_org_id()
         AND (public.is_admin() OR employee_id IS NULL OR employee_id = public.current_employee_id()));
DROP POLICY IF EXISTS holidays_admin_insert ON public.holidays;
CREATE POLICY holidays_admin_insert ON public.holidays FOR INSERT TO authenticated
  WITH CHECK (public.is_admin() AND organization_id = public.current_org_id());
DROP POLICY IF EXISTS holidays_admin_update ON public.holidays;
CREATE POLICY holidays_admin_update ON public.holidays FOR UPDATE TO authenticated
  USING (public.is_admin() AND organization_id = public.current_org_id())
  WITH CHECK (public.is_admin() AND organization_id = public.current_org_id());

-- ----------------------------------------------------------------------------
-- leaves
-- ----------------------------------------------------------------------------
DROP POLICY IF EXISTS leaves_select_scoped ON public.leaves;
CREATE POLICY leaves_select_scoped ON public.leaves FOR SELECT TO authenticated
  USING (organization_id = public.current_org_id()
         AND (public.is_admin() OR employee_id = public.current_employee_id()));
DROP POLICY IF EXISTS leaves_admin_insert ON public.leaves;
CREATE POLICY leaves_admin_insert ON public.leaves FOR INSERT TO authenticated
  WITH CHECK (public.is_admin() AND organization_id = public.current_org_id());
DROP POLICY IF EXISTS leaves_admin_update ON public.leaves;
CREATE POLICY leaves_admin_update ON public.leaves FOR UPDATE TO authenticated
  USING (public.is_admin() AND organization_id = public.current_org_id())
  WITH CHECK (public.is_admin() AND organization_id = public.current_org_id());

-- ----------------------------------------------------------------------------
-- audit_logs (admin only, append-only via trigger/RPC)
-- ----------------------------------------------------------------------------
DROP POLICY IF EXISTS audit_logs_admin_select ON public.audit_logs;
CREATE POLICY audit_logs_admin_select ON public.audit_logs FOR SELECT TO authenticated
  USING (public.is_admin() AND organization_id = public.current_org_id());

-- ----------------------------------------------------------------------------
-- organization_settings
-- ----------------------------------------------------------------------------
DROP POLICY IF EXISTS org_settings_select_own ON public.organization_settings;
CREATE POLICY org_settings_select_own ON public.organization_settings FOR SELECT TO authenticated
  USING (organization_id = public.current_org_id());
DROP POLICY IF EXISTS org_settings_admin_insert ON public.organization_settings;
CREATE POLICY org_settings_admin_insert ON public.organization_settings FOR INSERT TO authenticated
  WITH CHECK (public.is_admin() AND organization_id = public.current_org_id());
DROP POLICY IF EXISTS org_settings_admin_update ON public.organization_settings;
CREATE POLICY org_settings_admin_update ON public.organization_settings FOR UPDATE TO authenticated
  USING (public.is_admin() AND organization_id = public.current_org_id())
  WITH CHECK (public.is_admin() AND organization_id = public.current_org_id());

-- ----------------------------------------------------------------------------
-- app_versions (version metadata readable by all authenticated clients)
-- ----------------------------------------------------------------------------
DROP POLICY IF EXISTS app_versions_select ON public.app_versions;
CREATE POLICY app_versions_select ON public.app_versions FOR SELECT TO authenticated
  USING (true);
