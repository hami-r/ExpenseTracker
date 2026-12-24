import 'dart:math' as math;

class LoanCalculationInput {
  final double principal;
  final double annualRate;
  final int tenureValue;
  final String tenureUnit;
  final String interestType;

  const LoanCalculationInput({
    required this.principal,
    required this.annualRate,
    required this.tenureValue,
    required this.tenureUnit,
    this.interestType = 'reducing',
  });
}

class LoanCalculationResult {
  final bool isValid;
  final int tenureMonths;
  final double emi;
  final double totalInterest;
  final double totalPayable;

  const LoanCalculationResult({
    required this.isValid,
    required this.tenureMonths,
    required this.emi,
    required this.totalInterest,
    required this.totalPayable,
  });

  const LoanCalculationResult.invalid()
    : isValid = false,
      tenureMonths = 0,
      emi = 0,
      totalInterest = 0,
      totalPayable = 0;
}

class LoanCalculator {
  static String normalizeInterestType(String? value) {
    final normalized = (value ?? '').trim().toLowerCase();
    if (normalized == 'flat') return 'flat';
    return 'reducing';
  }

  static String normalizeTenureUnit(String? value) {
    final normalized = (value ?? '').trim().toLowerCase();
    if (normalized == 'yrs' ||
        normalized == 'yr' ||
        normalized == 'year' ||
        normalized == 'years' ||
        normalized == 'y') {
      return 'years';
    }
    return 'months';
  }

  static int toTenureMonths(int tenureValue, String tenureUnit) {
    if (tenureValue <= 0) return 0;
    return normalizeTenureUnit(tenureUnit) == 'years'
        ? tenureValue * 12
        : tenureValue;
  }

  /// Interest avoided by paying [amount] on top of the normal instalments.
  ///
  /// [remainingPayable] is what is still due, interest included. Its present
  /// value is the outstanding principal; the extra payment reduces that, and
  /// the instalment stays the same, so the loan ends sooner. Flat-rate interest
  /// is fixed up front, so nothing is saved.
  static double interestSavedByPrepayment({
    required double remainingPayable,
    required double emi,
    required double annualRate,
    required String interestType,
    required double amount,
  }) {
    final rate = annualRate / 1200;
    if (amount <= 0 ||
        remainingPayable <= 0 ||
        emi <= 0 ||
        rate <= 0 ||
        normalizeInterestType(interestType) == 'flat') {
      return 0;
    }

    final months = remainingPayable / emi;
    final principal = emi * (1 - math.pow(1 + rate, -months)) / rate;
    if (amount >= principal) return remainingPayable - principal;

    final newPrincipal = principal - amount;
    final newMonths =
        -math.log(1 - newPrincipal * rate / emi) / math.log(1 + rate);
    return math.max(0.0, remainingPayable - amount - newMonths * emi);
  }

  static LoanCalculationResult calculate(LoanCalculationInput input) {
    final principal = input.principal;
    final annualRate = input.annualRate < 0 ? 0.0 : input.annualRate;
    final tenureMonths = toTenureMonths(input.tenureValue, input.tenureUnit);

    if (principal <= 0 || tenureMonths <= 0) {
      return const LoanCalculationResult.invalid();
    }

    if (annualRate <= 0) {
      final emi = principal / tenureMonths;
      return LoanCalculationResult(
        isValid: true,
        tenureMonths: tenureMonths,
        emi: emi,
        totalInterest: 0,
        totalPayable: principal,
      );
    }

    final interestType = normalizeInterestType(input.interestType);
    if (interestType == 'flat') {
      final totalInterest =
          principal * (annualRate / 100) * (tenureMonths / 12);
      final totalPayable = principal + totalInterest;
      final emi = totalPayable / tenureMonths;
      return LoanCalculationResult(
        isValid: true,
        tenureMonths: tenureMonths,
        emi: emi,
        totalInterest: totalInterest,
        totalPayable: totalPayable,
      );
    }

    final monthlyRate = annualRate / (12 * 100);
    final growthFactor = math.pow(1 + monthlyRate, tenureMonths).toDouble();
    final denominator = growthFactor - 1;
    if (denominator == 0) {
      final emi = principal / tenureMonths;
      return LoanCalculationResult(
        isValid: true,
        tenureMonths: tenureMonths,
        emi: emi,
        totalInterest: 0,
        totalPayable: principal,
      );
    }

    final emi = (principal * monthlyRate * growthFactor) / denominator;
    final totalPayable = emi * tenureMonths;
    final totalInterest = math.max(0.0, totalPayable - principal).toDouble();

    return LoanCalculationResult(
      isValid: true,
      tenureMonths: tenureMonths,
      emi: emi,
      totalInterest: totalInterest,
      totalPayable: totalPayable,
    );
  }
}
