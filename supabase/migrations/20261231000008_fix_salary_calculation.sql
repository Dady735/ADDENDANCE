-- ============================================================================
-- ADDENDANCE — Migration 0008: Fix monthly salary calculation window/policy
--  * Calculation loop starts at GREATEST(month_start, joining_date) so days
--    before an employee joined are never counted as absences.
--  * Base salary settings resolve as of period end (mid-month creations
--    are found); late/early policies resolve per attendance day.
-- ============================================================================

CREATE OR REPLACE FUNCTION public.calculate_monthly_salary(
  p_employee_id uuid,
  p_salary_month date
)
RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, extensions
AS $$
DECLARE
  v_org_id uuid := public.current_org_id();
  v_month_start date := date_trunc('month', p_salary_month)::date;
  v_month_end date := (date_trunc('month', p_salary_month) + interval '1 month - 1 day')::date;
  v_period_end date := least(v_month_end, current_date);
  v_emp public.employees;
  v_settings public.salary_settings;
  v_daily_rate numeric(14,2);
  v_hourly_rate numeric(14,2);
  v_late_policy text;
  v_late_amount numeric(14,2);
  v_early_policy text;
  v_early_amount numeric(14,2);
  v_paid_holiday boolean;
  v_paid_leave boolean;
  v_ot_enabled boolean;
  v_ot_multiplier numeric(5,2);
  v_sched public.work_schedules;
  v_att public.attendance;
  v_leave public.leaves;
  v_day date;
  v_present integer := 0;
  v_absent integer := 0;
  v_paid_holidays integer := 0;
  v_paid_leave_days integer := 0;
  v_unpaid_leave_days integer := 0;
  v_weekly_off_days integer := 0;
  v_absent_ded numeric(14,2) := 0;
  v_late_ded numeric(14,2) := 0;
  v_early_ded numeric(14,2) := 0;
  v_adjustments numeric(14,2) := 0;
  v_overtime numeric(14,2) := 0;
  v_total_hours numeric(14,2) := 0;
  v_base_salary numeric(14,2) := 0;
  v_final numeric(14,2) := 0;
  v_dow integer;
  v_entry numeric(14,2);
  v_loop_start date;
  v_day_settings public.salary_settings;
  v_d_late_policy text;
  v_d_late_amount numeric(14,2);
  v_d_early_policy text;
  v_d_early_amount numeric(14,2);
  v_breakdown jsonb;
  v_record_id uuid;
BEGIN
  IF NOT public.is_admin() THEN RAISE EXCEPTION 'Administrator access required'; END IF;
  SELECT * INTO v_emp FROM public.employees WHERE id = p_employee_id AND organization_id = v_org_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Employee not found in your organization'; END IF;

  IF EXISTS (SELECT 1 FROM public.salary_records
              WHERE organization_id = v_org_id AND employee_id = p_employee_id
                AND salary_month = v_month_start AND locked) THEN
    RAISE EXCEPTION 'Salary record is locked for %', v_month_start;
  END IF;

  v_loop_start := GREATEST(v_month_start, v_emp.joining_date);
  v_settings := public.resolve_salary_settings(v_org_id, p_employee_id, GREATEST(v_period_end, v_month_start));
  v_late_policy := coalesce(v_settings.late_policy, 'NONE');
  v_late_amount := coalesce(v_settings.late_penalty_amount, 0);
  v_early_policy := coalesce(v_settings.early_departure_policy, 'NONE');
  v_early_amount := coalesce(v_settings.early_departure_penalty_amount, 0);
  v_paid_holiday := coalesce(v_settings.paid_holiday, true);
  v_paid_leave := coalesce(v_settings.paid_leave, true);
  v_ot_enabled := coalesce(v_settings.overtime_enabled, false);
  v_ot_multiplier := coalesce(v_settings.overtime_multiplier, 1.0);

  IF coalesce(v_settings.salary_type, v_emp.salary_type) = 'hourly' THEN
    v_hourly_rate := coalesce(v_settings.hourly_salary, v_emp.hourly_salary);
    v_daily_rate := v_hourly_rate * 8;
    v_base_salary := 0;
  ELSIF coalesce(v_settings.salary_type, v_emp.salary_type) = 'daily' THEN
    v_daily_rate := coalesce(v_settings.daily_salary, v_emp.daily_salary);
    v_hourly_rate := v_daily_rate / 8.0;
    v_base_salary := 0;
  ELSE
    v_base_salary := coalesce(v_settings.monthly_salary, v_emp.monthly_salary);
    v_daily_rate := v_base_salary / coalesce(v_settings.working_days_per_month, v_emp.working_days_per_month, 26);
    v_hourly_rate := v_daily_rate / 8.0;
  END IF;

  DELETE FROM public.salary_deductions
   WHERE organization_id = v_org_id AND employee_id = p_employee_id
     AND salary_month = v_month_start
     AND deduction_type IN ('LATE','EARLY_DEPARTURE','ABSENT','UNPAID_LEAVE');
  -- Manual adjustments (OTHER, ADJUSTMENT) are preserved.
  SELECT coalesce(sum(amount), 0) INTO v_adjustments FROM public.salary_deductions
   WHERE organization_id = v_org_id AND employee_id = p_employee_id
     AND salary_month = v_month_start AND deduction_type IN ('OTHER','ADJUSTMENT');

  IF v_period_end >= v_loop_start THEN
    v_day := v_loop_start;
    WHILE v_day <= v_period_end LOOP
      v_dow := extract(dow from v_day)::integer;
      v_sched := public.resolve_schedule(v_org_id, p_employee_id, v_day);
      SELECT * INTO v_att FROM public.attendance
       WHERE organization_id = v_org_id AND employee_id = p_employee_id AND attendance_date = v_day;
      SELECT * INTO v_leave FROM public.leaves
       WHERE organization_id = v_org_id AND employee_id = p_employee_id AND status = 'APPROVED'
         AND v_day BETWEEN start_date AND end_date LIMIT 1;

      IF v_att.attendance_date IS NOT NULL AND v_att.status = 'holiday'
         OR EXISTS (SELECT 1 FROM public.holidays h WHERE h.organization_id = v_org_id
                     AND h.holiday_date = v_day
                     AND (h.employee_id IS NULL OR h.employee_id = p_employee_id)) THEN
        IF v_paid_holiday THEN v_paid_holidays := v_paid_holidays + 1; END IF;

      ELSIF v_att.attendance_date IS NOT NULL AND v_att.status = 'weekly_off'
         OR (v_sched IS NOT NULL AND v_sched.weekly_off @> ARRAY[v_dow]) THEN
        v_weekly_off_days := v_weekly_off_days + 1;

      ELSIF v_att.attendance_date IS NOT NULL AND v_att.status = 'leave' OR FOUND THEN
        IF v_leave.leave_type = 'UNPAID' OR NOT v_paid_leave THEN
          v_unpaid_leave_days := v_unpaid_leave_days + 1;
          v_absent_ded := v_absent_ded + v_daily_rate;
          INSERT INTO public.salary_deductions (
            organization_id, employee_id, salary_month, attendance_id, deduction_type,
            amount, formula_text, calculation_breakdown, created_by
          ) VALUES (v_org_id, p_employee_id, v_month_start, v_att.id, 'UNPAID_LEAVE',
            v_daily_rate, format('Unpaid leave %s × daily rate %s', v_day, v_daily_rate),
            jsonb_build_object('date', v_day, 'daily_rate', v_daily_rate), auth.uid());
        ELSE
          v_paid_leave_days := v_paid_leave_days + 1;
        END IF;

      ELSIF v_att.attendance_date IS NOT NULL AND v_att.status IN ('present','half_day') THEN
        v_present := v_present + 1;
        v_total_hours := v_total_hours + coalesce(v_att.working_minutes, 0) / 60.0;

        v_day_settings := public.resolve_salary_settings(v_org_id, p_employee_id, v_day);
        v_d_late_policy := coalesce(v_day_settings.late_policy, v_late_policy);
        v_d_late_amount := coalesce(v_day_settings.late_penalty_amount, v_late_amount);
        v_d_early_policy := coalesce(v_day_settings.early_departure_policy, v_early_policy);
        v_d_early_amount := coalesce(v_day_settings.early_departure_penalty_amount, v_early_amount);
        v_entry := public.compute_penalty(v_d_late_policy, v_d_late_amount, v_att.late_minutes);
        v_late_ded := v_late_ded + v_entry;
        IF v_entry > 0 THEN
          INSERT INTO public.salary_deductions (
            organization_id, employee_id, salary_month, attendance_id, deduction_type,
            amount, formula_text, calculation_breakdown, created_by
          ) VALUES (v_org_id, p_employee_id, v_month_start, v_att.id, 'LATE',
            v_entry, public.penalty_formula_text(v_d_late_policy, v_d_late_amount, v_att.late_minutes),
            jsonb_build_object('date', v_day, 'late_minutes', v_att.late_minutes,
              'policy', v_d_late_policy, 'rate', v_d_late_amount), auth.uid());
        END IF;

        v_entry := public.compute_penalty(v_d_early_policy, v_d_early_amount, v_att.early_departure_minutes);
        v_early_ded := v_early_ded + v_entry;
        IF v_entry > 0 THEN
          INSERT INTO public.salary_deductions (
            organization_id, employee_id, salary_month, attendance_id, deduction_type,
            amount, formula_text, calculation_breakdown, created_by
          ) VALUES (v_org_id, p_employee_id, v_month_start, v_att.id, 'EARLY_DEPARTURE',
            v_entry, public.penalty_formula_text(v_d_early_policy, v_d_early_amount, v_att.early_departure_minutes),
            jsonb_build_object('date', v_day, 'early_minutes', v_att.early_departure_minutes,
              'policy', v_d_early_policy, 'rate', v_d_early_amount), auth.uid());
        END IF;

        IF v_ot_enabled AND v_sched IS NOT NULL
           AND coalesce(v_att.working_minutes, 0) > (EXTRACT(EPOCH FROM (v_sched.shift_end - v_sched.shift_start)) / 60.0) THEN
          v_overtime := v_overtime
            + ((coalesce(v_att.working_minutes, 0) - (EXTRACT(EPOCH FROM (v_sched.shift_end - v_sched.shift_start)) / 60.0)) / 60.0)
              * v_hourly_rate * v_ot_multiplier;
        END IF;

      ELSE
        v_absent := v_absent + 1;
        v_absent_ded := v_absent_ded + v_daily_rate;
        INSERT INTO public.salary_deductions (
          organization_id, employee_id, salary_month, attendance_id, deduction_type,
          amount, formula_text, calculation_breakdown, created_by
        ) VALUES (v_org_id, p_employee_id, v_month_start, v_att.id, 'ABSENT',
          v_daily_rate, format('Absent %s × daily rate %s', v_day, v_daily_rate),
          jsonb_build_object('date', v_day, 'daily_rate', v_daily_rate), auth.uid());
      END IF;
      v_day := v_day + 1;
    END LOOP;
  END IF;

  IF coalesce(v_settings.salary_type, v_emp.salary_type) = 'hourly' THEN
    v_base_salary := v_total_hours * v_hourly_rate;
  ELSIF coalesce(v_settings.salary_type, v_emp.salary_type) = 'daily' THEN
    v_base_salary := (v_present + v_paid_holidays + v_paid_leave_days) * v_daily_rate;
  END IF;

  v_final := GREATEST(0, v_base_salary - v_absent_ded - v_late_ded - v_early_ded + v_adjustments + v_overtime);

  v_breakdown := jsonb_build_object(
    'salary_type', coalesce(v_settings.salary_type, v_emp.salary_type),
    'period_start', v_month_start, 'period_end', v_period_end, 'joining_date', v_emp.joining_date, 'loop_start', v_loop_start,
    'daily_rate', v_daily_rate, 'hourly_rate', v_hourly_rate,
    'total_working_hours', round(v_total_hours::numeric, 2),
    'weekly_off_days', v_weekly_off_days,
    'late_policy', v_late_policy, 'late_rate', v_late_amount,
    'early_departure_policy', v_early_policy, 'early_departure_rate', v_early_amount,
    'absent_deduction', v_absent_ded, 'late_deduction', v_late_ded,
    'early_departure_deduction', v_early_ded, 'other_adjustments', v_adjustments,
    'overtime_amount', round(v_overtime, 2), 'final_payable', v_final
  );

  INSERT INTO public.salary_records (
    organization_id, employee_id, salary_month, base_salary, present_days, absent_days,
    paid_holidays, paid_leave_days, unpaid_leave_days, absent_deduction, late_deduction,
    early_departure_deduction, other_adjustments, overtime_amount, final_payable,
    breakdown, calculated_by
  ) VALUES (
    v_org_id, p_employee_id, v_month_start, v_base_salary, v_present, v_absent,
    v_paid_holidays, v_paid_leave_days, v_unpaid_leave_days, v_absent_ded, v_late_ded,
    v_early_ded, v_adjustments, round(v_overtime, 2), v_final, v_breakdown, auth.uid()
  )
  ON CONFLICT (organization_id, employee_id, salary_month)
  DO UPDATE SET
    base_salary = EXCLUDED.base_salary, present_days = EXCLUDED.present_days,
    absent_days = EXCLUDED.absent_days, paid_holidays = EXCLUDED.paid_holidays,
    paid_leave_days = EXCLUDED.paid_leave_days, unpaid_leave_days = EXCLUDED.unpaid_leave_days,
    absent_deduction = EXCLUDED.absent_deduction, late_deduction = EXCLUDED.late_deduction,
    early_departure_deduction = EXCLUDED.early_departure_deduction,
    other_adjustments = EXCLUDED.other_adjustments, overtime_amount = EXCLUDED.overtime_amount,
    final_payable = EXCLUDED.final_payable, breakdown = EXCLUDED.breakdown,
    calculated_at = now(), calculated_by = auth.uid()
  RETURNING id INTO v_record_id;

  RETURN v_breakdown || jsonb_build_object('salary_record_id', v_record_id);
END;
$$;
