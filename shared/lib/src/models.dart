/// Plain data models mirroring the Supabase `public` schema.
/// Field names match the database columns returned by PostgREST / RPCs.

double _toDouble(dynamic v) {
  if (v == null) return 0;
  if (v is num) return v.toDouble();
  return double.tryParse(v.toString()) ?? 0;
}

int _toInt(dynamic v) {
  if (v == null) return 0;
  if (v is num) return v.toInt();
  return int.tryParse(v.toString()) ?? 0;
}

DateTime? _toDateTime(dynamic v) {
  if (v == null) return null;
  return DateTime.tryParse(v.toString())?.toLocal();
}

class Employee {
  final String id;
  final String organizationId;
  final String? profileId;
  final String employeeCode;
  final String fullName;
  final String? phoneNumber;
  final DateTime joiningDate;
  final String employmentStatus;
  final String salaryType;
  final double monthlySalary;
  final double dailySalary;
  final double hourlySalary;
  final double workingDaysPerMonth;

  const Employee({
    required this.id,
    required this.organizationId,
    this.profileId,
    required this.employeeCode,
    required this.fullName,
    this.phoneNumber,
    required this.joiningDate,
    required this.employmentStatus,
    required this.salaryType,
    required this.monthlySalary,
    required this.dailySalary,
    required this.hourlySalary,
    required this.workingDaysPerMonth,
  });

  factory Employee.fromJson(Map<String, dynamic> j) => Employee(
        id: j['id'].toString(),
        organizationId: (j['organization_id'] ?? '').toString(),
        profileId: j['profile_id']?.toString(),
        employeeCode: (j['employee_code'] ?? '').toString(),
        fullName: (j['full_name'] ?? '').toString(),
        phoneNumber: j['phone_number']?.toString(),
        joiningDate:
            DateTime.tryParse((j['joining_date'] ?? '').toString()) ??
                DateTime.now(),
        employmentStatus: (j['employment_status'] ?? 'active').toString(),
        salaryType: (j['salary_type'] ?? 'monthly').toString(),
        monthlySalary: _toDouble(j['monthly_salary']),
        dailySalary: _toDouble(j['daily_salary']),
        hourlySalary: _toDouble(j['hourly_salary']),
        workingDaysPerMonth: _toDouble(j['working_days_per_month']),
      );
}

class AttendanceRecord {
  final String id;
  final String employeeId;
  final String employeeCode;
  final String employeeName;
  final DateTime attendanceDate;
  final DateTime? timeIn;
  final DateTime? timeOut;
  final String status; // present, absent, leave, holiday, weekly_off, half_day
  final String source; // AUTOMATIC, MANUAL, ADMIN
  final String? notes;
  final int lateMinutes;
  final int earlyDepartureMinutes;
  final int workingMinutes;
  final bool isOfflineRecord;
  final DateTime? deviceTimestamp;
  final DateTime? submittedAt;
  final DateTime? syncedAt;

  const AttendanceRecord({
    required this.id,
    required this.employeeId,
    this.employeeCode = '',
    this.employeeName = '',
    required this.attendanceDate,
    this.timeIn,
    this.timeOut,
    required this.status,
    required this.source,
    this.notes,
    required this.lateMinutes,
    required this.earlyDepartureMinutes,
    required this.workingMinutes,
    required this.isOfflineRecord,
    this.deviceTimestamp,
    this.submittedAt,
    this.syncedAt,
  });

  factory AttendanceRecord.fromJson(Map<String, dynamic> j) {
    final emp = j['employees'] is Map
        ? Map<String, dynamic>.from(j['employees'] as Map)
        : const <String, dynamic>{};
    return AttendanceRecord(
      id: (j['id'] ?? '').toString(),
      employeeId: (j['employee_id'] ?? '').toString(),
      employeeCode: (emp['employee_code'] ?? '').toString(),
      employeeName: (emp['full_name'] ?? '').toString(),
      attendanceDate:
          DateTime.tryParse((j['attendance_date'] ?? '').toString()) ??
              DateTime.now(),
      timeIn: _toDateTime(j['time_in']),
      timeOut: _toDateTime(j['time_out']),
      status: (j['status'] ?? 'present').toString(),
      source: (j['source'] ?? 'AUTOMATIC').toString(),
      notes: j['notes']?.toString(),
      lateMinutes: _toInt(j['late_minutes']),
      earlyDepartureMinutes: _toInt(j['early_departure_minutes']),
      workingMinutes: _toInt(j['working_minutes']),
      isOfflineRecord: j['is_offline_record'] == true,
      deviceTimestamp: _toDateTime(j['device_timestamp']),
      submittedAt: _toDateTime(j['submitted_at']),
      syncedAt: _toDateTime(j['synced_at']),
    );
  }

  double get workingHours => workingMinutes / 60.0;
}

class WorkSchedule {
  final String id;
  final String? employeeId;
  final String shiftStart;
  final String shiftEnd;
  final int gracePeriodMinutes;
  final List<int> weeklyOff;
  final DateTime effectiveFrom;
  final DateTime? effectiveTo;

  const WorkSchedule({
    required this.id,
    this.employeeId,
    required this.shiftStart,
    required this.shiftEnd,
    required this.gracePeriodMinutes,
    required this.weeklyOff,
    required this.effectiveFrom,
    this.effectiveTo,
  });

  factory WorkSchedule.fromJson(Map<String, dynamic> j) => WorkSchedule(
        id: (j['id'] ?? '').toString(),
        employeeId: j['employee_id']?.toString(),
        shiftStart: (j['shift_start'] ?? '09:00:00').toString(),
        shiftEnd: (j['shift_end'] ?? '18:00:00').toString(),
        gracePeriodMinutes: _toInt(j['grace_period_minutes']),
        weeklyOff: ((j['weekly_off'] as List?) ?? const [])
            .map((e) => _toInt(e))
            .toList(),
        effectiveFrom:
            DateTime.tryParse((j['effective_from'] ?? '').toString()) ??
                DateTime.now(),
        effectiveTo: j['effective_to'] == null
            ? null
            : DateTime.tryParse(j['effective_to'].toString()),
      );
}

class SalarySetting {
  final String id;
  final String? employeeId;
  final String salaryType;
  final double monthlySalary;
  final double dailySalary;
  final double hourlySalary;
  final double workingDaysPerMonth;
  final String latePolicy;
  final double latePenaltyAmount;
  final String earlyDeparturePolicy;
  final double earlyDeparturePenaltyAmount;
  final bool paidHoliday;
  final bool paidLeave;
  final bool overtimeEnabled;
  final double overtimeMultiplier;
  final DateTime effectiveFrom;

  const SalarySetting({
    required this.id,
    this.employeeId,
    required this.salaryType,
    required this.monthlySalary,
    required this.dailySalary,
    required this.hourlySalary,
    required this.workingDaysPerMonth,
    required this.latePolicy,
    required this.latePenaltyAmount,
    required this.earlyDeparturePolicy,
    required this.earlyDeparturePenaltyAmount,
    required this.paidHoliday,
    required this.paidLeave,
    required this.overtimeEnabled,
    required this.overtimeMultiplier,
    required this.effectiveFrom,
  });

  factory SalarySetting.fromJson(Map<String, dynamic> j) => SalarySetting(
        id: (j['id'] ?? '').toString(),
        employeeId: j['employee_id']?.toString(),
        salaryType: (j['salary_type'] ?? 'monthly').toString(),
        monthlySalary: _toDouble(j['monthly_salary']),
        dailySalary: _toDouble(j['daily_salary']),
        hourlySalary: _toDouble(j['hourly_salary']),
        workingDaysPerMonth: _toDouble(j['working_days_per_month']),
        latePolicy: (j['late_policy'] ?? 'NONE').toString(),
        latePenaltyAmount: _toDouble(j['late_penalty_amount']),
        earlyDeparturePolicy:
            (j['early_departure_policy'] ?? 'NONE').toString(),
        earlyDeparturePenaltyAmount:
            _toDouble(j['early_departure_penalty_amount']),
        paidHoliday: j['paid_holiday'] != false,
        paidLeave: j['paid_leave'] != false,
        overtimeEnabled: j['overtime_enabled'] == true,
        overtimeMultiplier: _toDouble(j['overtime_multiplier']),
        effectiveFrom:
            DateTime.tryParse((j['effective_from'] ?? '').toString()) ??
                DateTime.now(),
      );
}

class SalaryRecord {
  final String id;
  final String employeeId;
  final DateTime salaryMonth;
  final double baseSalary;
  final int presentDays;
  final int absentDays;
  final int paidHolidays;
  final int paidLeaveDays;
  final int unpaidLeaveDays;
  final double absentDeduction;
  final double lateDeduction;
  final double earlyDepartureDeduction;
  final double otherAdjustments;
  final double overtimeAmount;
  final double finalPayable;
  final Map<String, dynamic> breakdown;
  final DateTime? calculatedAt;
  final bool locked;

  const SalaryRecord({
    required this.id,
    required this.employeeId,
    required this.salaryMonth,
    required this.baseSalary,
    required this.presentDays,
    required this.absentDays,
    required this.paidHolidays,
    required this.paidLeaveDays,
    required this.unpaidLeaveDays,
    required this.absentDeduction,
    required this.lateDeduction,
    required this.earlyDepartureDeduction,
    required this.otherAdjustments,
    required this.overtimeAmount,
    required this.finalPayable,
    required this.breakdown,
    this.calculatedAt,
    required this.locked,
  });

  factory SalaryRecord.fromJson(Map<String, dynamic> j) => SalaryRecord(
        id: (j['id'] ?? '').toString(),
        employeeId: (j['employee_id'] ?? '').toString(),
        salaryMonth:
            DateTime.tryParse((j['salary_month'] ?? '').toString()) ??
                DateTime.now(),
        baseSalary: _toDouble(j['base_salary']),
        presentDays: _toInt(j['present_days']),
        absentDays: _toInt(j['absent_days']),
        paidHolidays: _toInt(j['paid_holidays']),
        paidLeaveDays: _toInt(j['paid_leave_days']),
        unpaidLeaveDays: _toInt(j['unpaid_leave_days']),
        absentDeduction: _toDouble(j['absent_deduction']),
        lateDeduction: _toDouble(j['late_deduction']),
        earlyDepartureDeduction: _toDouble(j['early_departure_deduction']),
        otherAdjustments: _toDouble(j['other_adjustments']),
        overtimeAmount: _toDouble(j['overtime_amount']),
        finalPayable: _toDouble(j['final_payable']),
        breakdown: j['breakdown'] is Map
            ? Map<String, dynamic>.from(j['breakdown'] as Map)
            : <String, dynamic>{},
        calculatedAt: _toDateTime(j['calculated_at']),
        locked: j['locked'] == true,
      );
}

class AppVersionInfo {
  final String versionName;
  final int versionCode;
  final String? releaseNotes;
  final String? apkUrl;
  final bool isMandatory;

  const AppVersionInfo({
    required this.versionName,
    required this.versionCode,
    this.releaseNotes,
    this.apkUrl,
    required this.isMandatory,
  });

  factory AppVersionInfo.fromJson(Map<String, dynamic> j) => AppVersionInfo(
        versionName: (j['version_name'] ?? '').toString(),
        versionCode: _toInt(j['version_code']),
        releaseNotes: j['release_notes']?.toString(),
        apkUrl: j['apk_url']?.toString(),
        isMandatory: j['is_mandatory'] == true,
      );
}
