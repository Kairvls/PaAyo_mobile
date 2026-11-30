/// Max lengths for mobile text inputs.
/// Keep in sync with backend InputLimits / form validation.
class InputLimits {
  /// API: employee_id max:20 on verify / forgot-pin.
  static const employeeId = 20;

  /// 6-digit reporter PIN.
  static const pin = 6;

  /// API: equipment_details.* / problem description max:2000.
  static const problemDetails = 2000;

  /// API: equipment_issues.* max:255.
  static const issue = 255;

  /// API: remarks / InputLimits::NOTES.
  static const remarks = 500;

  /// Search boxes (rooms, equipment, tickets).
  static const search = 100;

  /// Online borrow: where equipment will be used.
  static const borrowLocation = 150;

  /// Online borrow: purpose / notes.
  static const borrowPurpose = 2000;

  /// Inspection findings / action taken / maintenance findings.
  static const findings = 5000;

  /// Schedule title.
  static const scheduleTitle = 255;

  /// Equipment name / free-text fields.
  static const equipmentName = 255;

  /// Proof photo max size (bytes) — matches API `max:10240` (KB).
  static const proofImageBytes = 10 * 1024 * 1024;
}
