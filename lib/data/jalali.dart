/// Solar Hijri (Jalali) date conversion and formatting utility.
class JalaliDate {
  final int year;
  final int month;
  final int day;

  const JalaliDate(this.year, this.month, this.day);

  static const List<String> monthNames = [
    'فروردین',
    'اردیبهشت',
    'خرداد',
    'تیر',
    'مرداد',
    'شهریور',
    'مهر',
    'آبان',
    'آذر',
    'دی',
    'بهمن',
    'اسفند',
  ];

  /// Converts a standard [DateTime] to [JalaliDate].
  ///
  /// Breaks-based algorithm (the `jalaali-js` `jalCal` port): the leap
  /// years follow the official calendar's break points instead of a plain
  /// arithmetic 33-year cycle, which drifts a day around years like
  /// 1403/1404 (1403 is leap, Nowruz 1404 is 21 March 2025).
  factory JalaliDate.fromDateTime(DateTime date) {
    final jdn = _g2d(date.year, date.month, date.day);
    var jy = date.year - 621;
    final r = _jalCal(jy);
    final jdn1f = _g2d(r.gy, 3, r.march);
    var k = jdn - jdn1f;
    if (k >= 0) {
      if (k <= 185) {
        // First six months, 31 days each.
        return JalaliDate(jy, 1 + k ~/ 31, k % 31 + 1);
      }
      k -= 186;
    } else {
      jy -= 1;
      k += 179;
      // r.leap == 1: the previous year was leap, so Esfand had 30 days.
      if (r.leap == 1) k += 1;
    }
    return JalaliDate(jy, 7 + k ~/ 30, k % 30 + 1);
  }

  /// True when [year] is a leap year (Esfand has 30 days).
  static bool isLeapYear(int year) => _jalCal(year).leap == 0;

  /// The official calendar's break years: between two breaks the leap
  /// pattern is a regular 33-year cycle; the breaks are where it shifts.
  static const List<int> _breaks = [
    -61, 9, 38, 199, 426, 686, 756, 818, 1111, 1181, 1210, 1635, 2060,
    2097, 2192, 2262, 2324, 2394, 2456, 3178,
  ];

  /// For Jalali year [jy]: `leap` = years since the last leap year
  /// (0 = [jy] itself is leap), `gy`/`march` = the Gregorian date of
  /// 1 Farvardin (March [march] of [gy]).
  static ({int leap, int gy, int march}) _jalCal(int jy) {
    final gy = jy + 621;
    var leapJ = -14;
    var jp = _breaks.first;
    var jump = 0;
    for (var i = 1; i < _breaks.length; i++) {
      final jm = _breaks[i];
      jump = jm - jp;
      if (jy < jm) break;
      leapJ += _div(jump, 33) * 8 + _div(_mod(jump, 33), 4);
      jp = jm;
    }
    var n = jy - jp;
    leapJ += _div(n, 33) * 8 + _div(_mod(n, 33) + 3, 4);
    if (_mod(jump, 33) == 4 && jump - n == 4) leapJ += 1;
    final leapG = _div(gy, 4) - _div((_div(gy, 100) + 1) * 3, 4) - 150;
    final march = 20 + leapJ - leapG;
    if (jump - n < 6) {
      n = n - jump + _div(jump + 4, 33) * 33;
    }
    var leap = _mod(_mod(n + 1, 33) - 1, 4);
    if (leap == -1) leap = 4;
    return (leap: leap, gy: gy, march: march);
  }

  /// Gregorian date to Julian day number.
  static int _g2d(int gy, int gm, int gd) {
    var d = _div((gy + _div(gm - 8, 6) + 100100) * 1461, 4) +
        _div(153 * _mod(gm + 9, 12) + 2, 5) +
        gd -
        34840408;
    d -= _div(_div(gy + 100100 + _div(gm - 8, 6), 100) * 3, 4) - 752;
    return d;
  }

  /// Truncating division (toward zero), as the reference algorithm uses;
  /// Dart's `~/` floors, which differs for negative operands.
  static int _div(int a, int b) =>
      (a < 0) != (b < 0) ? -((-a).abs() ~/ b.abs()) : a.abs() ~/ b.abs();

  static int _mod(int a, int b) => a - _div(a, b) * b;

  /// Format as numeric string `YYYY/MM/DD`.
  String format() {
    return '$year/${month.toString().padLeft(2, '0')}/${day.toString().padLeft(2, '0')}';
  }

  /// Format as readable Persian string, e.g. `۲۸ مهر ۱۴۰۵`.
  String formatReadable({bool persianDigits = true}) {
    final mName = (month >= 1 && month <= 12) ? monthNames[month - 1] : '';
    final text = '$day $mName $year';
    return persianDigits ? toPersianDigits(text) : text;
  }

  /// Converts Latin digits to Persian digits.
  static String toPersianDigits(String input) {
    const latin = ['0', '1', '2', '3', '4', '5', '6', '7', '8', '9'];
    const persian = ['۰', '۱', '۲', '۳', '۴', '۵', '۶', '۷', '۸', '۹'];
    var output = input;
    for (var i = 0; i < latin.length; i++) {
      output = output.replaceAll(latin[i], persian[i]);
    }
    return output;
  }
}
