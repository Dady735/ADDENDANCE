-- ============================================================================
-- ADDENDANCE — Migration 0001: Core Relational Schema
-- PostgreSQL 17 / Supabase
-- Safe additive migration: preserves all existing auth.users and storage data.
-- ============================================================================

CREATE EXTENSION IF NOT EXISTS pgcrypto WITH SCHEMA extensions;

-- ----------------------------------------------------------------------------
-- 1. organizations
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.organizations (
  id            uuid PRIMARY KEY DEFAULT extensions.uuid_generate_v4(),
  code          text NOT NULL UNIQUE CHECK (code ~ '^[A-Z0-9][A-Z0-9-]{2,23}$'),
  name          text NOT NULL CHECK (length(trim(name)) BETWEEN 2 AND 120),
  is_active     boolean NOT NULL DEFAULT true,
  created_at    timestamptz NOT NULL DEFAULT now(),
  updated_at    timestamptz NOT NULL DEFAULT now()
);

-- ----------------------------------------------------------------------------
-- 2. profiles — 1:1 with auth.users, holds role and organization membership
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.profiles (
  id              uuid PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE,
  organization_id uuid NOT NULL REFERENCES public.organizations(id) ON DELETE CASCADE,
  role            text NOT NULL CHECK (role IN ('admin', 'employee')),
  display_name    text NOT NULL,
  email           text NOT NULL,
  is_active       boolean NOT NULL DEFAULT true,
  created_at      timestamptz NOT NULL DEFAULT now(),
  updated_at      timestamptz NOT NULL DEFAULT now()
);

CREATE UNIQUE INDEX IF NOT EXISTS profiles_one_admin_per_org_idx
  ON public.profiles (organization_id) WHERE role = 'admin';
CREATE INDEX IF NOT EXISTS profiles_org_role_idx
  ON public.profiles (organization_id, role);

-- ----------------------------------------------------------------------------
-- 3. employees — payroll / HR record linked to a login profile
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.employees (
  id                   uuid PRIMARY KEY DEFAULT extensions.uuid_generate_v4(),
  organization_id      uuid NOT NULL REFERENCES public.organizations(id) ON DELETE CASCADE,
  profile_id           uuid UNIQUE REFERENCES public.profiles(id) ON DELETE SET NULL,
  employee_code        text NOT NULL CHECK (employee_code ~ '^[A-Za-z0-9][A-Za-z0-9_-]{1,31}$'),
  full_name            text NOT NULL CHECK (length(trim(full_name)) >= 2),
  phone_number         text,
  joining_date         date NOT NULL DEFAULT current_date,
  employment_status    text NOT NULL DEFAULT 'active' CHECK (employment_status IN ('active', 'inactive')),
  salary_type          text NOT NULL DEFAULT 'monthly' CHECK (salary_type IN ('monthly', 'daily', 'hourly')),
  monthly_salary       numeric(14,2) NOT NULL DEFAULT 0 CHECK (monthly_salary >= 0),
  daily_salary         numeric(14,2) NOT NULL DEFAULT 0 CHECK (daily_salary >= 0),
  hourly_salary        numeric(14,2) NOT NULL DEFAULT 0 CHECK (hourly_salary >= 0),
  working_days_per_month numeric(5,2) NOT NULL DEFAULT 26 CHECK (working_days_per_month > 0 AND working_days_per_month <= 31),
  created_at           timestamptz NOT NULL DEFAULT now(),
  updated_at           timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT employees_org_code_unique UNIQUE (organization_id, employee_code)
);

CREATE INDEX IF NOT EXISTS employees_org_status_idx
  ON public.employees (organization_id, employment_status);

-- ----------------------------------------------------------------------------
-- 4. work_schedules — effective-dated, per-employee or org default
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.work_schedules (
  id                    uuid PRIMARY KEY DEFAULT extensions.uuid_generate_v4(),
  organization_id       uuid NOT NULL REFERENCES public.organizations(id) ON DELETE CASCADE,
  employee_id           uuid REFERENCES public.employees(id) ON DELETE CASCADE,
  shift_start           time NOT NULL,
  shift_end             time NOT NULL,
  grace_period_minutes  integer NOT NULL DEFAULT 0 CHECK (grace_period_minutes BETWEEN 0 AND 240),
  weekly_off            integer[] NOT NULL DEFAULT '{}' CHECK (
    cardinality(weekly_off) <= 7 AND weekly_off <@ ARRAY[0,1,2,3,4,5,6]::integer[]
  ),
  effective_from        date NOT NULL DEFAULT current_date,
  effective_to          date,
  created_at            timestamptz NOT NULL DEFAULT now(),
  updated_at            timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT work_schedules_order CHECK (shift_end <> shift_start),
  CONSTRAINT work_schedules_effective_order CHECK (effective_to IS NULL OR effective_to >= effective_from)
);

CREATE INDEX IF NOT EXISTS work_schedules_lookup_idx
  ON public.work_schedules (organization_id, employee_id, effective_from DESC);
CREATE UNIQUE INDEX IF NOT EXISTS work_schedules_employee_effective_unique
  ON public.work_schedules (organization_id, employee_id, effective_from)
  WHERE employee_id IS NOT NULL;

-- ----------------------------------------------------------------------------
-- 5. attendance — one canonical row per (org, employee, date)
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.attendance (
  id                        uuid PRIMARY KEY DEFAULT extensions.uuid_generate_v4(),
  organization_id           uuid NOT NULL REFERENCES public.organizations(id) ON DELETE CASCADE,
  employee_id               uuid NOT NULL REFERENCES public.employees(id) ON DELETE CASCADE,
  attendance_date           date NOT NULL,
  time_in                   timestamptz,
  time_out                  timestamptz,
  status                    text NOT NULL DEFAULT 'present'
    CHECK (status IN ('present', 'absent', 'leave', 'holiday', 'weekly_off', 'half_day')),
  source                    text NOT NULL DEFAULT 'AUTOMATIC'
    CHECK (source IN ('AUTOMATIC', 'MANUAL', 'ADMIN')),
  notes                     text,
  late_minutes              integer NOT NULL DEFAULT 0 CHECK (late_minutes >= 0),
  early_departure_minutes   integer NOT NULL DEFAULT 0 CHECK (early_departure_minutes >= 0),
  working_minutes           integer NOT NULL DEFAULT 0 CHECK (working_minutes >= 0),
  is_offline_record         boolean NOT NULL DEFAULT false,
  device_timestamp          timestamptz,
  submitted_at              timestamptz,
  synced_at                 timestamptz,
  original_entry_date       date,
  original_entry_time       time,
  created_at                timestamptz NOT NULL DEFAULT now(),
  updated_at                timestamptz NOT NULL DEFAULT now(),
  updated_by                uuid REFERENCES public.profiles(id) ON DELETE SET NULL,
  CONSTRAINT attendance_time_order CHECK (time_out IS NULL OR time_in IS NULL OR time_out >= time_in),
  CONSTRAINT attendance_org_date_unique UNIQUE (organization_id, employee_id, attendance_date)
);

CREATE INDEX IF NOT EXISTS attendance_org_date_idx
  ON public.attendance (organization_id, attendance_date DESC);
CREATE INDEX IF NOT EXISTS attendance_employee_date_idx
  ON public.attendance (employee_id, attendance_date DESC);
CREATE INDEX IF NOT EXISTS attendance_status_idx
  ON public.attendance (organization_id, status, attendance_date DESC);
CREATE INDEX IF NOT EXISTS attendance_pending_sync_idx
  ON public.attendance (organization_id, synced_at) WHERE synced_at IS NULL;

-- ----------------------------------------------------------------------------
-- 6. attendance_events — immutable, idempotent sync/event log
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.attendance_events (
  id                  uuid PRIMARY KEY, -- client-generated unique event ID
  organization_id     uuid NOT NULL REFERENCES public.organizations(id) ON DELETE CASCADE,
  employee_id         uuid NOT NULL REFERENCES public.employees(id) ON DELETE CASCADE,
  attendance_id       uuid REFERENCES public.attendance(id) ON DELETE SET NULL,
  event_type          text NOT NULL CHECK (event_type IN ('TIME_IN','TIME_OUT','MANUAL_ENTRY','ADMIN_EDIT')),
  event_timestamp     timestamptz NOT NULL, -- device timestamp; NOT independently verified
  server_timestamp    timestamptz NOT NULL DEFAULT now(), -- server receipt timestamp
  is_offline          boolean NOT NULL DEFAULT false,
  note                text,
  created_at          timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS attendance_events_attendance_idx
  ON public.attendance_events (attendance_id, event_timestamp);
CREATE INDEX IF NOT EXISTS attendance_events_employee_idx
  ON public.attendance_events (employee_id, event_timestamp DESC);

-- ----------------------------------------------------------------------------
-- 7. salary_settings — effective-dated policy per employee (or org default)
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.salary_settings (
  id                             uuid PRIMARY KEY DEFAULT extensions.uuid_generate_v4(),
  organization_id                uuid NOT NULL REFERENCES public.organizations(id) ON DELETE CASCADE,
  employee_id                    uuid REFERENCES public.employees(id) ON DELETE CASCADE,
  salary_type                    text NOT NULL DEFAULT 'monthly'
    CHECK (salary_type IN ('monthly', 'daily', 'hourly')),
  monthly_salary                 numeric(14,2) NOT NULL DEFAULT 0,
  daily_salary                   numeric(14,2) NOT NULL DEFAULT 0,
  hourly_salary                  numeric(14,2) NOT NULL DEFAULT 0,
  working_days_per_month         numeric(5,2) NOT NULL DEFAULT 26,
  late_policy                    text NOT NULL DEFAULT 'NONE'
    CHECK (late_policy IN ('NONE','FIXED','PER_MINUTE','DOUBLE_PER_MINUTE','PER_HOUR')),
  late_penalty_amount            numeric(14,2) NOT NULL DEFAULT 0 CHECK (late_penalty_amount >= 0),
  early_departure_policy         text NOT NULL DEFAULT 'NONE'
    CHECK (early_departure_policy IN ('NONE','FIXED','PER_MINUTE','DOUBLE_PER_MINUTE','PER_HOUR')),
  early_departure_penalty_amount numeric(14,2) NOT NULL DEFAULT 0 CHECK (early_departure_penalty_amount >= 0),
  paid_holiday                   boolean NOT NULL DEFAULT true,
  paid_leave                     boolean NOT NULL DEFAULT true,
  overtime_enabled               boolean NOT NULL DEFAULT false,
  overtime_multiplier            numeric(5,2) NOT NULL DEFAULT 1.0 CHECK (overtime_multiplier >= 0),
  effective_from                 date NOT NULL DEFAULT current_date,
  created_at                     timestamptz NOT NULL DEFAULT now(),
  updated_at                     timestamptz NOT NULL DEFAULT now()
);

CREATE UNIQUE INDEX IF NOT EXISTS salary_settings_employee_effective_unique
  ON public.salary_settings (organization_id, employee_id, effective_from)
  WHERE employee_id IS NOT NULL;
CREATE INDEX IF NOT EXISTS salary_settings_lookup_idx
  ON public.salary_settings (organization_id, employee_id, effective_from DESC);

-- ----------------------------------------------------------------------------
-- 8. salary_deductions — itemized, transparent deductions & adjustments
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.salary_deductions (
  id                  uuid PRIMARY KEY DEFAULT extensions.uuid_generate_v4(),
  organization_id     uuid NOT NULL REFERENCES public.organizations(id) ON DELETE CASCADE,
  employee_id         uuid NOT NULL REFERENCES public.employees(id) ON DELETE CASCADE,
  salary_month        date NOT NULL CHECK (extract(day from salary_month) = 1),
  attendance_id       uuid REFERENCES public.attendance(id) ON DELETE SET NULL,
  deduction_type      text NOT NULL CHECK (deduction_type IN
                        ('LATE','EARLY_DEPARTURE','ABSENT','UNPAID_LEAVE','OTHER','ADJUSTMENT')),
  amount              numeric(14,2) NOT NULL,
  formula_text        text NOT NULL DEFAULT '',
  calculation_breakdown jsonb NOT NULL DEFAULT '{}'::jsonb,
  created_by          uuid REFERENCES public.profiles(id) ON DELETE SET NULL,
  created_at          timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS salary_deductions_month_idx
  ON public.salary_deductions (organization_id, employee_id, salary_month);

-- ----------------------------------------------------------------------------
-- 9. holidays — org-wide or employee-specific, one-time or historical
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.holidays (
  id                  uuid PRIMARY KEY DEFAULT extensions.uuid_generate_v4(),
  organization_id     uuid NOT NULL REFERENCES public.organizations(id) ON DELETE CASCADE,
  employee_id         uuid REFERENCES public.employees(id) ON DELETE CASCADE, -- NULL = all employees
  holiday_date        date NOT NULL,
  name                text NOT NULL,
  holiday_type        text NOT NULL DEFAULT 'ONE_TIME'
    CHECK (holiday_type IN ('ONE_TIME','WEEKLY_OFF','EMPLOYEE_SPECIFIC')),
  is_paid             boolean NOT NULL DEFAULT true,
  created_by          uuid REFERENCES public.profiles(id) ON DELETE SET NULL,
  created_at          timestamptz NOT NULL DEFAULT now(),
  updated_at          timestamptz NOT NULL DEFAULT now()
);

CREATE UNIQUE INDEX IF NOT EXISTS holidays_unique_scope_date
  ON public.holidays (organization_id, COALESCE(employee_id, '00000000-0000-0000-0000-000000000000'::uuid), holiday_date);
CREATE INDEX IF NOT EXISTS holidays_date_idx ON public.holidays (organization_id, holiday_date DESC);

-- ----------------------------------------------------------------------------
-- 10. leaves
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.leaves (
  id                  uuid PRIMARY KEY DEFAULT extensions.uuid_generate_v4(),
  organization_id     uuid NOT NULL REFERENCES public.organizations(id) ON DELETE CASCADE,
  employee_id         uuid NOT NULL REFERENCES public.employees(id) ON DELETE CASCADE,
  start_date          date NOT NULL,
  end_date            date NOT NULL,
  leave_type          text NOT NULL DEFAULT 'PAID' CHECK (leave_type IN ('PAID','UNPAID','SICK','CASUAL')),
  status              text NOT NULL DEFAULT 'APPROVED' CHECK (status IN ('APPROVED','REJECTED','PENDING')),
  reason              text,
  approved_by         uuid REFERENCES public.profiles(id) ON DELETE SET NULL,
  created_at          timestamptz NOT NULL DEFAULT now(),
  updated_at          timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT leaves_date_order CHECK (end_date >= start_date)
);

CREATE INDEX IF NOT EXISTS leaves_employee_dates_idx
  ON public.leaves (employee_id, start_date, end_date);

-- ----------------------------------------------------------------------------
-- 11. salary_records — computed monthly payroll snapshots
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.salary_records (
  id                        uuid PRIMARY KEY DEFAULT extensions.uuid_generate_v4(),
  organization_id           uuid NOT NULL REFERENCES public.organizations(id) ON DELETE CASCADE,
  employee_id               uuid NOT NULL REFERENCES public.employees(id) ON DELETE CASCADE,
  salary_month              date NOT NULL CHECK (extract(day from salary_month) = 1),
  base_salary               numeric(14,2) NOT NULL DEFAULT 0,
  present_days              integer NOT NULL DEFAULT 0,
  absent_days               integer NOT NULL DEFAULT 0,
  paid_holidays             integer NOT NULL DEFAULT 0,
  paid_leave_days           integer NOT NULL DEFAULT 0,
  unpaid_leave_days         integer NOT NULL DEFAULT 0,
  absent_deduction          numeric(14,2) NOT NULL DEFAULT 0,
  late_deduction            numeric(14,2) NOT NULL DEFAULT 0,
  early_departure_deduction numeric(14,2) NOT NULL DEFAULT 0,
  other_adjustments         numeric(14,2) NOT NULL DEFAULT 0,
  overtime_amount           numeric(14,2) NOT NULL DEFAULT 0,
  final_payable             numeric(14,2) NOT NULL DEFAULT 0,
  breakdown                 jsonb NOT NULL DEFAULT '{}'::jsonb,
  calculated_at             timestamptz NOT NULL DEFAULT now(),
  calculated_by             uuid REFERENCES public.profiles(id) ON DELETE SET NULL,
  locked                    boolean NOT NULL DEFAULT false,
  CONSTRAINT salary_records_month_unique UNIQUE (organization_id, employee_id, salary_month)
);

CREATE INDEX IF NOT EXISTS salary_records_month_idx
  ON public.salary_records (organization_id, salary_month DESC);

-- ----------------------------------------------------------------------------
-- 12. audit_logs — append-only change history
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.audit_logs (
  id                      uuid PRIMARY KEY DEFAULT extensions.uuid_generate_v4(),
  organization_id         uuid NOT NULL REFERENCES public.organizations(id) ON DELETE CASCADE,
  table_name              text NOT NULL,
  record_id               uuid,
  action                  text NOT NULL CHECK (action IN ('INSERT','UPDATE','DELETE','RPC')),
  previous_value          jsonb,
  new_value               jsonb,
  modified_by             uuid REFERENCES public.profiles(id) ON DELETE SET NULL,
  modification_timestamp  timestamptz NOT NULL DEFAULT now(),
  reason                  text
);

CREATE INDEX IF NOT EXISTS audit_logs_org_time_idx
  ON public.audit_logs (organization_id, modification_timestamp DESC);
CREATE INDEX IF NOT EXISTS audit_logs_record_idx
  ON public.audit_logs (table_name, record_id, modification_timestamp DESC);

-- ----------------------------------------------------------------------------
-- 13. organization_settings
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.organization_settings (
  id                           uuid PRIMARY KEY DEFAULT extensions.uuid_generate_v4(),
  organization_id              uuid NOT NULL UNIQUE REFERENCES public.organizations(id) ON DELETE CASCADE,
  timezone                     text NOT NULL DEFAULT 'Asia/Karachi',
  currency                     text NOT NULL DEFAULT 'PKR',
  max_manual_entry_days_back   integer NOT NULL DEFAULT 30 CHECK (max_manual_entry_days_back >= 0),
  allow_future_manual_entry    boolean NOT NULL DEFAULT false,
  employee_apk_version         text,
  employee_apk_url             text,
  admin_apk_version            text,
  updated_at                   timestamptz NOT NULL DEFAULT now()
);

-- ----------------------------------------------------------------------------
-- 14. app_versions
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.app_versions (
  id                        uuid PRIMARY KEY DEFAULT extensions.uuid_generate_v4(),
  platform                  text NOT NULL DEFAULT 'android',
  app_type                  text NOT NULL CHECK (app_type IN ('admin', 'employee')),
  version_name              text NOT NULL,
  version_code              integer NOT NULL CHECK (version_code > 0),
  min_supported_version_code integer NOT NULL DEFAULT 1,
  release_notes             text,
  apk_url                   text,
  apk_sha256                text,
  is_mandatory              boolean NOT NULL DEFAULT false,
  released_at               timestamptz NOT NULL DEFAULT now(),
  created_at                timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT app_versions_unique UNIQUE (platform, app_type, version_code)
);

CREATE INDEX IF NOT EXISTS app_versions_latest_idx
  ON public.app_versions (app_type, version_code DESC);

-- ----------------------------------------------------------------------------
-- updated_at maintenance trigger
-- ----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.touch_updated_at()
RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  NEW.updated_at := now();
  RETURN NEW;
END;
$$;

DO $$
DECLARE
  t text;
BEGIN
  FOREACH t IN ARRAY ARRAY[
    'organizations','profiles','employees','work_schedules','attendance',
    'salary_settings','holidays','leaves','organization_settings'
  ] LOOP
    EXECUTE format('DROP TRIGGER IF EXISTS trg_%I_updated_at ON public.%I', t, t);
    EXECUTE format('CREATE TRIGGER trg_%I_updated_at BEFORE UPDATE ON public.%I
                    FOR EACH ROW EXECUTE FUNCTION public.touch_updated_at()', t, t);
  END LOOP;
END;
$$;
