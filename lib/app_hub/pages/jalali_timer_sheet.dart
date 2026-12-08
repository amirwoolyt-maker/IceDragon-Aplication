import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../platform/app_hub_platform.dart';
import '../../theme/hub_theme.dart';
import '../hub_strings.dart';

/// Exact Iranian Solar Hijri (Jalali / Shamsi) calendar converter & formatter.
class JalaliDate implements Comparable<JalaliDate> {
  const JalaliDate(this.year, this.month, this.day);

  final int year;
  final int month;
  final int day;

  static const List<String> monthNamesFa = [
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

  static const List<String> monthNamesEn = [
    'Farvardin',
    'Ordibehesht',
    'Khordad',
    'Tir',
    'Mordad',
    'Shahrivar',
    'Mehr',
    'Aban',
    'Azar',
    'Dey',
    'Bahman',
    'Esfand',
  ];

  /// Weekday headers starting from Shanbeh (Saturday = index 0 .. Jomeh = index 6).
  static const List<String> weekDaysShortFa = [
    'ش',
    'ی',
    'د',
    'س',
    'چ',
    'پ',
    'ج',
  ];

  static const List<String> weekDaysFullFa = [
    'شنبه',
    'یکشنبه',
    'دوشنبه',
    'سه‌شنبه',
    'چهارشنبه',
    'پنجشنبه',
    'جمعه',
  ];

  static const List<int> _breaks = [
    -61,
    9,
    38,
    199,
    426,
    686,
    756,
    818,
    1111,
    1181,
    1210,
    1635,
    2060,
    2097,
    2192,
    2262,
    2324,
    2394,
    2456,
    3178,
  ];

  factory JalaliDate.fromDateTime(DateTime dt) {
    final local = dt.toLocal();
    final jdn = _g2d(local.year, local.month, local.day);
    return _d2j(jdn);
  }

  static JalaliDate today() => JalaliDate.fromDateTime(DateTime.now());

  DateTime toDateTime({int hour = 0, int minute = 0, int second = 0}) {
    final jdn = _j2d(year, month, day);
    final g = _d2g(jdn);
    return DateTime(g.$1, g.$2, g.$3, hour, minute, second);
  }

  JalaliDate addDays(int deltaDays) {
    final dt = toDateTime(hour: 12).add(Duration(days: deltaDays));
    return JalaliDate.fromDateTime(dt);
  }

  /// 0 = Saturday (شنبه) .. 6 = Friday (جمعه).
  int get shanbehBasedWeekday {
    final wd = toDateTime(hour: 12).weekday; // Mon=1..Sat=6,Sun=7
    return (wd + 1) % 7;
  }

  String monthName({bool fa = true}) =>
      fa ? monthNamesFa[(month - 1).clamp(0, 11)] : monthNamesEn[(month - 1).clamp(0, 11)];

  String weekdayNameFa() => weekDaysFullFa[shanbehBasedWeekday];

  String formatShort({bool fa = true}) {
    if (fa) {
      return '${toPersianDigits('$day')} ${monthName(fa: true)} ${toPersianDigits('$year')}';
    }
    return '$day ${monthName(fa: false)} $year';
  }

  String formatWithWeekday({bool fa = true}) {
    if (fa) {
      return '${weekdayNameFa()} ${toPersianDigits('$day')} ${monthName(fa: true)}';
    }
    return '$year/${month.toString().padLeft(2, '0')}/${day.toString().padLeft(2, '0')}';
  }

  static String formatEpochMs(int epochMs, {bool fa = true}) {
    if (epochMs <= 0) return '';
    final dt = DateTime.fromMillisecondsSinceEpoch(epochMs).toLocal();
    final j = JalaliDate.fromDateTime(dt);
    final hh = dt.hour.toString().padLeft(2, '0');
    final mm = dt.minute.toString().padLeft(2, '0');
    if (fa) {
      return '${j.day} ${j.monthName(fa: true)} · ${toPersianDigits('$hh:$mm')}';
    }
    return '${j.formatShort(fa: false)} · $hh:$mm';
  }

  static String toPersianDigits(String input) {
    const en = ['0', '1', '2', '3', '4', '5', '6', '7', '8', '9'];
    const fa = ['۰', '۱', '۲', '۳', '۴', '۵', '۶', '۷', '۸', '۹'];
    var out = input;
    for (var i = 0; i < 10; i++) {
      out = out.replaceAll(en[i], fa[i]);
    }
    return out;
  }

  static int monthLength(int jy, int jm) {
    if (jm <= 6) return 31;
    if (jm <= 11) return 30;
    return isLeapJalaliYear(jy) ? 30 : 29;
  }

  static bool isLeapJalaliYear(int jy) => _jalCal(jy).leap == 0;

  static ({int leap, int gy, int march}) _jalCal(int jy) {
    var bl = _breaks.length;
    var gy = jy + 621;
    var leapJ = -14;
    var jp = _breaks[0];
    var jump = 0;
    for (var i = 1; i < bl; i += 1) {
      final jm = _breaks[i];
      jump = jm - jp;
      if (jy < jm) break;
      leapJ = leapJ + (jump ~/ 33) * 8 + ((jump % 33) ~/ 4);
      jp = jm;
    }
    var n = jy - jp;
    leapJ = leapJ + (n ~/ 33) * 8 + (((n % 33) + 3) ~/ 4);
    if ((jump % 33) == 4 && (jump - n) == 4) {
      leapJ += 1;
    }
    final leapG = (gy ~/ 4) - (((gy ~/ 100) + 1) * 3 ~/ 4) - 150;
    final march = 20 + leapJ - leapG;
    if ((jump - n) < 6) {
      n = n - jump + ((jump + 4) ~/ 33) * 33;
    }
    var leap = (((n + 1) % 33) - 1) % 4;
    if (leap == -1) leap = 4;
    return (leap: leap, gy: gy, march: march);
  }

  static int _j2d(int jy, int jm, int jd) {
    final r = _jalCal(jy);
    return _g2d(r.gy, 3, r.march) +
        (jm - 1) * 31 -
        (jm ~/ 7) * (jm - 7) +
        jd -
        1;
  }

  static JalaliDate _d2j(int jdn) {
    final g = _d2g(jdn);
    final gy = g.$1;
    var jy = gy - 621;
    final r = _jalCal(jy);
    final jdn1f = _g2d(gy, 3, r.march);
    var k = jdn - jdn1f;
    if (k >= 0) {
      if (k <= 185) {
        final jm = 1 + (k ~/ 31);
        final jd = (k % 31) + 1;
        return JalaliDate(jy, jm, jd);
      } else {
        k -= 186;
      }
    } else {
      jy -= 1;
      k += 179;
      if (r.leap == 1) k += 1;
    }
    final jm = 7 + (k ~/ 30);
    final jd = (k % 30) + 1;
    return JalaliDate(jy, jm, jd);
  }

  static int _g2d(int gy, int gm, int gd) {
    var d = ((gy + ((gm - 8) ~/ 6) + 100100) * 1461) ~/ 4 +
        (153 * ((gm + 9) % 12) + 2) ~/ 5 +
        gd -
        34840408;
    d = d - ((((gy + 100100 + ((gm - 8) ~/ 6)) ~/ 100) * 3) ~/ 4) + 752;
    return d;
  }

  static (int, int, int) _d2g(int jdn) {
    var j = 4 * jdn + 139361631;
    j = j + ((((4 * jdn + 183187720) ~/ 146097) * 3) ~/ 4) * 4 - 3908;
    final i = ((j % 1461) ~/ 4) * 5 + 308;
    final gd = ((i % 153) ~/ 5) + 1;
    final gm = ((i ~/ 153) % 12) + 1;
    final gy = (j ~/ 1461) - 100100 + ((8 - gm) ~/ 6);
    return (gy, gm, gd);
  }

  @override
  int compareTo(JalaliDate other) {
    if (year != other.year) return year.compareTo(other.year);
    if (month != other.month) return month.compareTo(other.month);
    return day.compareTo(other.day);
  }

  @override
  bool operator ==(Object other) =>
      other is JalaliDate &&
      other.year == year &&
      other.month == month &&
      other.day == day;

  @override
  int get hashCode => Object.hash(year, month, day);
}

class DownloadTimerResult {
  const DownloadTimerResult({
    required this.startEpochMs,
    required this.stopEpochMs,
    this.cleared = false,
  });

  final int startEpochMs;
  final int stopEpochMs;
  final bool cleared;
}

/// Animated Iranian Jalali (Shamsi) Date & Time Scheduler Bottom Sheet.
Future<DownloadTimerResult?> showJalaliDownloadTimerSheet(
  BuildContext context, {
  required String title,
  required String subtitle,
  int initialStartMs = 0,
  int initialStopMs = 0,
  bool canExactAlarms = true,
}) {
  return showModalBottomSheet<DownloadTimerResult>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (ctx) => _JalaliDownloadTimerSheet(
      title: title,
      subtitle: subtitle,
      initialStartMs: initialStartMs,
      initialStopMs: initialStopMs,
      canExactAlarms: canExactAlarms,
    ),
  );
}

class _JalaliDownloadTimerSheet extends StatefulWidget {
  const _JalaliDownloadTimerSheet({
    required this.title,
    required this.subtitle,
    required this.initialStartMs,
    required this.initialStopMs,
    required this.canExactAlarms,
  });

  final String title;
  final String subtitle;
  final int initialStartMs;
  final int initialStopMs;
  final bool canExactAlarms;

  @override
  State<_JalaliDownloadTimerSheet> createState() =>
      _JalaliDownloadTimerSheetState();
}

class _JalaliDownloadTimerSheetState extends State<_JalaliDownloadTimerSheet>
    with SingleTickerProviderStateMixin {
  late final AnimationController _pulseCtrl;
  Timer? _clockTick;

  late JalaliDate _startDate;
  late int _startHour;
  late int _startMinute;

  bool _hasStopTime = false;
  late JalaliDate _stopDate;
  late int _stopHour;
  late int _stopMinute;

  bool _showFullCalendar = false;
  bool _editingStopCalendar = false;
  late int _viewYear;
  late int _viewMonth;

  late FixedExtentScrollController _startHourCtrl;
  late FixedExtentScrollController _startMinCtrl;
  late FixedExtentScrollController _stopHourCtrl;
  late FixedExtentScrollController _stopMinCtrl;

  @override
  void initState() {
    super.initState();
    _pulseCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2200),
    )..repeat(reverse: true);

    final now = DateTime.now();
    final defaultStart = widget.initialStartMs > now.millisecondsSinceEpoch
        ? DateTime.fromMillisecondsSinceEpoch(widget.initialStartMs).toLocal()
        : now.add(const Duration(minutes: 15));

    _startDate = JalaliDate.fromDateTime(defaultStart);
    _startHour = defaultStart.hour;
    _startMinute = defaultStart.minute;

    _hasStopTime = widget.initialStopMs > now.millisecondsSinceEpoch;
    final defaultStop = _hasStopTime
        ? DateTime.fromMillisecondsSinceEpoch(widget.initialStopMs).toLocal()
        : defaultStart.add(const Duration(hours: 2));

    _stopDate = JalaliDate.fromDateTime(defaultStop);
    _stopHour = defaultStop.hour;
    _stopMinute = defaultStop.minute;

    _viewYear = _startDate.year;
    _viewMonth = _startDate.month;

    _startHourCtrl = FixedExtentScrollController(initialItem: _startHour);
    _startMinCtrl = FixedExtentScrollController(initialItem: _startMinute);
    _stopHourCtrl = FixedExtentScrollController(initialItem: _stopHour);
    _stopMinCtrl = FixedExtentScrollController(initialItem: _stopMinute);

    _clockTick = Timer.periodic(const Duration(seconds: 15), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _clockTick?.cancel();
    _pulseCtrl.dispose();
    _startHourCtrl.dispose();
    _startMinCtrl.dispose();
    _stopHourCtrl.dispose();
    _stopMinCtrl.dispose();
    super.dispose();
  }

  DateTime get _computedStartDt =>
      _startDate.toDateTime(hour: _startHour, minute: _startMinute);

  DateTime get _computedStopDt {
    var dt = _stopDate.toDateTime(hour: _stopHour, minute: _stopMinute);
    // If stop is on the same date as start but earlier/equal time (e.g. start 23:00, stop 07:00),
    // automatically roll stop to the next day if stopDate == startDate.
    if (!dt.isAfter(_computedStartDt) && _stopDate == _startDate) {
      dt = _startDate
          .addDays(1)
          .toDateTime(hour: _stopHour, minute: _stopMinute);
    }
    return dt;
  }

  bool get _isStartInPast =>
      !_computedStartDt.isAfter(DateTime.now().subtract(const Duration(seconds: 5)));

  bool get _isStopValid => !_hasStopTime || _computedStopDt.isAfter(_computedStartDt);

  void _applyPreset({
    required DateTime start,
    DateTime? stop,
  }) {
    setState(() {
      _startDate = JalaliDate.fromDateTime(start);
      _startHour = start.hour;
      _startMinute = start.minute;
      _viewYear = _startDate.year;
      _viewMonth = _startDate.month;
      _startHourCtrl.animateToItem(
        _startHour,
        duration: const Duration(milliseconds: 360),
        curve: Curves.easeOutCubic,
      );
      _startMinCtrl.animateToItem(
        _startMinute,
        duration: const Duration(milliseconds: 360),
        curve: Curves.easeOutCubic,
      );
      if (stop != null) {
        _hasStopTime = true;
        _stopDate = JalaliDate.fromDateTime(stop);
        _stopHour = stop.hour;
        _stopMinute = stop.minute;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          if (_stopHourCtrl.hasClients) {
            _stopHourCtrl.animateToItem(
              _stopHour,
              duration: const Duration(milliseconds: 360),
              curve: Curves.easeOutCubic,
            );
          }
          if (_stopMinCtrl.hasClients) {
            _stopMinCtrl.animateToItem(
              _stopMinute,
              duration: const Duration(milliseconds: 360),
              curve: Curves.easeOutCubic,
            );
          }
        });
      }
    });
  }

  void _applyNightlyWindow(int startH, int stopH) {
    final now = DateTime.now();
    var start = DateTime(now.year, now.month, now.day, startH, 0);
    if (!start.isAfter(now)) {
      start = start.add(const Duration(days: 1));
    }
    var stop = DateTime(start.year, start.month, start.day, stopH, 0);
    if (!stop.isAfter(start)) {
      stop = stop.add(const Duration(days: 1));
    }
    _applyPreset(start: start, stop: stop);
  }

  @override
  Widget build(BuildContext context) {
    final s = HubStrings.of(context);
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    final today = JalaliDate.today();
    final hasExisting =
        widget.initialStartMs > 0 || widget.initialStopMs > 0;

    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0.94, end: 1.0),
      duration: const Duration(milliseconds: 280),
      curve: Curves.easeOutCubic,
      builder: (context, scale, child) => Transform.scale(
        scale: scale,
        alignment: Alignment.bottomCenter,
        child: child,
      ),
      child: Container(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.of(context).size.height * 0.90,
        ),
        decoration: BoxDecoration(
          borderRadius: const BorderRadius.vertical(top: Radius.circular(30)),
          gradient: LinearGradient(
            begin: Alignment.topRight,
            end: Alignment.bottomLeft,
            colors: dark
                ? const [Color(0xFF111B2E), Color(0xFF0A101D)]
                : const [Color(0xFFF6F9FF), Color(0xFFFFFFFF)],
          ),
          border: Border.all(
            color: DarkGlassPalette.cyan.withValues(alpha: 0.32),
            width: 1.2,
          ),
          boxShadow: [
            BoxShadow(
              color: DarkGlassPalette.cyan.withValues(alpha: 0.16),
              blurRadius: 32,
              offset: const Offset(0, -6),
            ),
          ],
        ),
        child: SafeArea(
          top: false,
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(18, 12, 18, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Center(
                  child: Container(
                    width: 44,
                    height: 4,
                    margin: const EdgeInsets.only(bottom: 14),
                    decoration: BoxDecoration(
                      color: dark ? Colors.white24 : Colors.black26,
                      borderRadius: BorderRadius.circular(999),
                    ),
                  ),
                ),
                // Animated Header
                Row(
                  children: [
                    AnimatedBuilder(
                      animation: _pulseCtrl,
                      builder: (context, _) {
                        final glow = 0.18 + (_pulseCtrl.value * 0.22);
                        return Container(
                          width: 48,
                          height: 48,
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(16),
                            gradient: const LinearGradient(
                              colors: [
                                DarkGlassPalette.cyan,
                                DarkGlassPalette.purple,
                              ],
                            ),
                            boxShadow: [
                              BoxShadow(
                                color: DarkGlassPalette.cyan.withValues(
                                  alpha: glow,
                                ),
                                blurRadius: 18,
                                spreadRadius: 2,
                              ),
                            ],
                          ),
                          child: Transform.rotate(
                            angle: math.sin(_pulseCtrl.value * math.pi) * 0.08,
                            child: const Icon(
                              Icons.schedule_rounded,
                              color: Colors.white,
                              size: 26,
                            ),
                          ),
                        );
                      },
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            widget.title,
                            style: theme.textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.w900,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            widget.subtitle,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (hasExisting)
                      TextButton.icon(
                        onPressed: () => Navigator.of(context).pop(
                          const DownloadTimerResult(
                            startEpochMs: 0,
                            stopEpochMs: 0,
                            cleared: true,
                          ),
                        ),
                        style: TextButton.styleFrom(
                          foregroundColor: DarkGlassPalette.coral,
                        ),
                        icon: const Icon(Icons.timer_off_outlined, size: 18),
                        label: Text(s.tr('Clear', 'حذف تایمر')),
                      ),
                  ],
                ),
                const SizedBox(height: 14),

                if (!widget.canExactAlarms)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: InkWell(
                      borderRadius: BorderRadius.circular(14),
                      onTap: () =>
                          AppHubPlatformChannel.openExactAlarmSettings(),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 9,
                        ),
                        decoration: BoxDecoration(
                          color: DarkGlassPalette.amber.withValues(alpha: 0.14),
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(
                            color: DarkGlassPalette.amber.withValues(
                              alpha: 0.4,
                            ),
                          ),
                        ),
                        child: Row(
                          children: [
                            const Icon(
                              Icons.alarm_on_rounded,
                              size: 18,
                              color: DarkGlassPalette.amber,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                s.tr(
                                  'Tap to allow Exact Alarms so timers trigger accurately when app is closed.',
                                  'برای اجرای دقیق تایمر هنگام بسته بودن برنامه، مجوز آلارم دقیق را فعال کنید.',
                                ),
                                style: theme.textTheme.bodySmall?.copyWith(
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),

                // Quick Nightly & Relative Presets
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      _PresetChip(
                        icon: Icons.nights_stay_rounded,
                        label: s.tr('Nightly 05:00–07:00', 'شبانه ۵ تا ۷ صبح'),
                        onTap: () => _applyNightlyWindow(5, 7),
                      ),
                      const SizedBox(width: 8),
                      _PresetChip(
                        icon: Icons.bedtime_rounded,
                        label: s.tr('Nightly 02:00–07:00', 'شبانه ۲ تا ۷ صبح'),
                        onTap: () => _applyNightlyWindow(2, 7),
                      ),
                      const SizedBox(width: 8),
                      _PresetChip(
                        icon: Icons.bolt_rounded,
                        label: s.tr('In 30 min', '۳۰ دقیقه دیگر'),
                        onTap: () => _applyPreset(
                          start: DateTime.now().add(
                            const Duration(minutes: 30),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      _PresetChip(
                        icon: Icons.update_rounded,
                        label: s.tr('In 1 hour', '۱ ساعت دیگر'),
                        onTap: () => _applyPreset(
                          start: DateTime.now().add(const Duration(hours: 1)),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 14),

                // Jalali Day Selector (Quick pills + expandable full Jalali calendar)
                _buildDateHeader(
                  s: s,
                  theme: theme,
                  dark: dark,
                  label: s.tr('Start Date (Jalali)', 'تاریخ شروع (تقویم شمسی)'),
                  selectedDate: _startDate,
                  today: today,
                  isEditingThisCalendar:
                      _showFullCalendar && !_editingStopCalendar,
                  onToggleCalendar: () => setState(() {
                    if (_showFullCalendar && !_editingStopCalendar) {
                      _showFullCalendar = false;
                    } else {
                      _editingStopCalendar = false;
                      _viewYear = _startDate.year;
                      _viewMonth = _startDate.month;
                      _showFullCalendar = true;
                    }
                  }),
                  onPickQuickDay: (d) => setState(() {
                    _startDate = d;
                    if (_stopDate.compareTo(_startDate) < 0) {
                      _stopDate = _startDate;
                    }
                  }),
                ),

                AnimatedSize(
                  duration: const Duration(milliseconds: 280),
                  curve: Curves.easeOutCubic,
                  child: (_showFullCalendar && !_editingStopCalendar)
                      ? Padding(
                          padding: const EdgeInsets.only(top: 10),
                          child: _buildJalaliMonthGrid(
                            theme: theme,
                            dark: dark,
                            minDate: today,
                            selectedDate: _startDate,
                            onSelect: (picked) => setState(() {
                              _startDate = picked;
                              if (_stopDate.compareTo(_startDate) < 0) {
                                _stopDate = _startDate;
                              }
                              _showFullCalendar = false;
                            }),
                          ),
                        )
                      : const SizedBox.shrink(),
                ),
                const SizedBox(height: 12),

                // Start Time 3D Drum Wheel
                _buildWheelTimeCard(
                  theme: theme,
                  dark: dark,
                  title: s.tr('Start Time', 'ساعت شروع دانلود'),
                  accent: DarkGlassPalette.cyan,
                  hour: _startHour,
                  minute: _startMinute,
                  hourCtrl: _startHourCtrl,
                  minCtrl: _startMinCtrl,
                  onHourChanged: (h) => setState(() => _startHour = h),
                  onMinChanged: (m) => setState(() => _startMinute = m),
                ),

                if (_isStartInPast)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text(
                      s.tr(
                        'Selected start time is in the past — pick a future time or day.',
                        'زمان انتخاب‌شده در گذشته است؛ ساعت آینده یا روزهای بعدی را انتخاب کنید.',
                      ),
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: DarkGlassPalette.coral,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),

                const SizedBox(height: 12),

                // Optional Auto-Stop / Close Toggle & Time
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    color: (dark ? Colors.white : DarkGlassPalette.purple)
                        .withValues(alpha: 0.06),
                    borderRadius: BorderRadius.circular(18),
                    border: Border.all(
                      color: _hasStopTime
                          ? DarkGlassPalette.purple.withValues(alpha: 0.45)
                          : (dark ? Colors.white12 : Colors.black12),
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      SwitchListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        title: Text(
                          s.tr(
                            'Auto-Stop / Pause Time (Nightly Plan)',
                            'ساعت توقف خودکار (بستن دانلود بدون حذف فایل)',
                          ),
                          style: theme.textTheme.bodyMedium?.copyWith(
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        subtitle: Text(
                          s.tr(
                            'Pauses active downloads at this time without deleting partial data',
                            'در این ساعت دانلودهای فعال متوقف می‌شوند تا از نت عادی مصرف نشود (حذف نمی‌شوند)',
                          ),
                          style: theme.textTheme.bodySmall?.copyWith(
                            fontSize: 11.5,
                          ),
                        ),
                        value: _hasStopTime,
                        onChanged: (v) => setState(() {
                          _hasStopTime = v;
                          if (v && _stopDate.compareTo(_startDate) < 0) {
                            _stopDate = _startDate;
                          }
                        }),
                      ),
                      AnimatedSize(
                        duration: const Duration(milliseconds: 280),
                        curve: Curves.easeOutCubic,
                        child: _hasStopTime
                            ? Padding(
                                padding: const EdgeInsets.only(
                                  top: 6,
                                  bottom: 8,
                                ),
                                child: Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    _buildDateHeader(
                                      s: s,
                                      theme: theme,
                                      dark: dark,
                                      label: s.tr(
                                        'Stop Date (Jalali)',
                                        'تاریخ توقف (شمسی)',
                                      ),
                                      selectedDate: JalaliDate.fromDateTime(
                                        _computedStopDt,
                                      ),
                                      today: _startDate,
                                      isEditingThisCalendar:
                                          _showFullCalendar &&
                                          _editingStopCalendar,
                                      onToggleCalendar: () => setState(() {
                                        if (_showFullCalendar &&
                                            _editingStopCalendar) {
                                          _showFullCalendar = false;
                                        } else {
                                          _editingStopCalendar = true;
                                          final eff = JalaliDate.fromDateTime(
                                            _computedStopDt,
                                          );
                                          _viewYear = eff.year;
                                          _viewMonth = eff.month;
                                          _showFullCalendar = true;
                                        }
                                      }),
                                      onPickQuickDay: (d) =>
                                          setState(() => _stopDate = d),
                                    ),
                                    if (_showFullCalendar &&
                                        _editingStopCalendar)
                                      Padding(
                                        padding: const EdgeInsets.only(top: 8),
                                        child: _buildJalaliMonthGrid(
                                          theme: theme,
                                          dark: dark,
                                          minDate: _startDate,
                                          selectedDate: JalaliDate.fromDateTime(
                                            _computedStopDt,
                                          ),
                                          onSelect: (picked) => setState(() {
                                            _stopDate = picked;
                                            _showFullCalendar = false;
                                          }),
                                        ),
                                      ),
                                    const SizedBox(height: 10),
                                    _buildWheelTimeCard(
                                      theme: theme,
                                      dark: dark,
                                      title: s.tr(
                                        'Stop Time',
                                        'ساعت توقف خودکار',
                                      ),
                                      accent: DarkGlassPalette.purple,
                                      hour: _stopHour,
                                      minute: _stopMinute,
                                      hourCtrl: _stopHourCtrl,
                                      minCtrl: _stopMinCtrl,
                                      onHourChanged: (h) =>
                                          setState(() => _stopHour = h),
                                      onMinChanged: (m) =>
                                          setState(() => _stopMinute = m),
                                    ),
                                  ],
                                ),
                              )
                            : const SizedBox.shrink(),
                      ),
                    ],
                  ),
                ),

                const SizedBox(height: 14),

                // Live Summary Banner
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 10,
                  ),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(16),
                    gradient: LinearGradient(
                      colors: [
                        DarkGlassPalette.cyan.withValues(alpha: 0.14),
                        DarkGlassPalette.purple.withValues(alpha: 0.14),
                      ],
                    ),
                    border: Border.all(
                      color: DarkGlassPalette.cyan.withValues(alpha: 0.28),
                    ),
                  ),
                  child: Text(
                    _buildSummaryText(s),
                    textAlign: TextAlign.center,
                    style: theme.textTheme.bodySmall?.copyWith(
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),

                const SizedBox(height: 14),

                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        onPressed: () => Navigator.of(context).pop(),
                        style: OutlinedButton.styleFrom(
                          padding: const EdgeInsets.symmetric(vertical: 13),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(16),
                          ),
                        ),
                        child: Text(s.cancel),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      flex: 2,
                      child: FilledButton.icon(
                        onPressed: (_isStartInPast || !_isStopValid)
                            ? null
                            : () {
                                Navigator.of(context).pop(
                                  DownloadTimerResult(
                                    startEpochMs:
                                        _computedStartDt.millisecondsSinceEpoch,
                                    stopEpochMs: _hasStopTime
                                        ? _computedStopDt.millisecondsSinceEpoch
                                        : 0,
                                  ),
                                );
                              },
                        style: FilledButton.styleFrom(
                          padding: const EdgeInsets.symmetric(vertical: 13),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(16),
                          ),
                        ),
                        icon: const Icon(Icons.check_circle_rounded, size: 19),
                        label: Text(
                          s.tr('Activate Timer', 'فعال‌سازی تایمر هوشمند'),
                          style: const TextStyle(fontWeight: FontWeight.w800),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  String _buildSummaryText(HubStrings s) {
    final fa = s.isFa;
    final sh = _startHour.toString().padLeft(2, '0');
    final sm = _startMinute.toString().padLeft(2, '0');
    final startStr = fa
        ? 'شروع: ${_startDate.formatWithWeekday(fa: true)} ساعت ${JalaliDate.toPersianDigits("$sh:$sm")}'
        : 'Start: ${_startDate.formatShort(fa: false)} at $sh:$sm';
    if (!_hasStopTime) return startStr;
    final stopJ = JalaliDate.fromDateTime(_computedStopDt);
    final eh = _computedStopDt.hour.toString().padLeft(2, '0');
    final em = _computedStopDt.minute.toString().padLeft(2, '0');
    final stopStr = fa
        ? '  •  توقف: ${stopJ == _startDate ? "" : "${stopJ.formatWithWeekday(fa: true)} "}ساعت ${JalaliDate.toPersianDigits("$eh:$em")}'
        : '  •  Stop: ${stopJ.formatShort(fa: false)} at $eh:$em';
    return '$startStr$stopStr';
  }

  Widget _buildDateHeader({
    required HubStrings s,
    required ThemeData theme,
    required bool dark,
    required String label,
    required JalaliDate selectedDate,
    required JalaliDate today,
    required bool isEditingThisCalendar,
    required VoidCallback onToggleCalendar,
    required ValueChanged<JalaliDate> onPickQuickDay,
  }) {
    final realToday = JalaliDate.today();
    final tomorrow = realToday.addDays(1);
    final dayAfter = realToday.addDays(2);
    final quickDays = [
      (realToday, s.tr('Today', 'امروز')),
      (tomorrow, s.tr('Tomorrow', 'فردا')),
      (dayAfter, s.tr('+2 Days', 'پس‌فردا')),
    ].where((pair) => pair.$1.compareTo(today) >= 0).toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
              label,
              style: theme.textTheme.labelLarge?.copyWith(
                fontWeight: FontWeight.w800,
              ),
            ),
            TextButton.icon(
              style: TextButton.styleFrom(
                visualDensity: VisualDensity.compact,
              ),
              onPressed: onToggleCalendar,
              icon: Icon(
                isEditingThisCalendar
                    ? Icons.expand_less_rounded
                    : Icons.calendar_month_rounded,
                size: 18,
              ),
              label: Text(selectedDate.formatShort(fa: s.isFa)),
            ),
          ],
        ),
        const SizedBox(height: 4),
        Wrap(
          spacing: 8,
          runSpacing: 6,
          children: [
            for (final (d, name) in quickDays)
              ChoiceChip(
                label: Text(
                  '$name (${s.isFa ? JalaliDate.toPersianDigits("${d.day}") : d.day} ${d.monthName(fa: s.isFa)})',
                  style: const TextStyle(fontSize: 12),
                ),
                selected: selectedDate == d,
                onSelected: (_) => onPickQuickDay(d),
              ),
          ],
        ),
      ],
    );
  }

  Widget _buildJalaliMonthGrid({
    required ThemeData theme,
    required bool dark,
    required JalaliDate minDate,
    required JalaliDate selectedDate,
    required ValueChanged<JalaliDate> onSelect,
  }) {
    final firstOfMonth = JalaliDate(_viewYear, _viewMonth, 1);
    final offset = firstOfMonth.shanbehBasedWeekday;
    final daysInMonth = JalaliDate.monthLength(_viewYear, _viewMonth);
    final canPrevMonth =
        _viewYear > minDate.year ||
        (_viewYear == minDate.year && _viewMonth > minDate.month);

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: dark ? const Color(0xFF152238) : const Color(0xFFEEF3FC),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: DarkGlassPalette.cyan.withValues(alpha: 0.28),
        ),
      ),
      child: Column(
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              IconButton(
                visualDensity: VisualDensity.compact,
                onPressed: !canPrevMonth
                    ? null
                    : () => setState(() {
                        if (_viewMonth == 1) {
                          _viewMonth = 12;
                          _viewYear--;
                        } else {
                          _viewMonth--;
                        }
                      }),
                icon: const Icon(Icons.chevron_left_rounded),
              ),
              Text(
                '${JalaliDate.monthNamesFa[(_viewMonth - 1).clamp(0, 11)]} ${JalaliDate.toPersianDigits("$_viewYear")}',
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w900,
                ),
              ),
              IconButton(
                visualDensity: VisualDensity.compact,
                onPressed: () => setState(() {
                  if (_viewMonth == 12) {
                    _viewMonth = 1;
                    _viewYear++;
                  } else {
                    _viewMonth++;
                  }
                }),
                icon: const Icon(Icons.chevron_right_rounded),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              for (final wd in JalaliDate.weekDaysShortFa)
                Expanded(
                  child: Center(
                    child: Text(
                      wd,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 6),
          GridView.builder(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            itemCount: offset + daysInMonth,
            gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 7,
              mainAxisSpacing: 4,
              crossAxisSpacing: 4,
              childAspectRatio: 1.15,
            ),
            itemBuilder: (ctx, idx) {
              if (idx < offset) return const SizedBox.shrink();
              final dayNum = idx - offset + 1;
              final candidate = JalaliDate(_viewYear, _viewMonth, dayNum);
              final isPast = candidate.compareTo(minDate) < 0;
              final isSelected = candidate == selectedDate;
              return InkWell(
                borderRadius: BorderRadius.circular(10),
                onTap: isPast ? null : () => onSelect(candidate),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 180),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(10),
                    gradient: isSelected
                        ? const LinearGradient(
                            colors: [
                              DarkGlassPalette.cyan,
                              DarkGlassPalette.purple,
                            ],
                          )
                        : null,
                    color: isSelected
                        ? null
                        : (isPast
                              ? Colors.transparent
                              : Colors.white.withValues(
                                  alpha: dark ? 0.05 : 0.6,
                                )),
                  ),
                  child: Text(
                    JalaliDate.toPersianDigits('$dayNum'),
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: isSelected
                          ? FontWeight.w900
                          : FontWeight.w600,
                      color: isSelected
                          ? Colors.white
                          : (isPast
                                ? theme.colorScheme.onSurfaceVariant.withValues(
                                    alpha: 0.32,
                                  )
                                : theme.colorScheme.onSurface),
                    ),
                  ),
                ),
              );
            },
          ),
        ],
      ),
    );
  }

  Widget _buildWheelTimeCard({
    required ThemeData theme,
    required bool dark,
    required String title,
    required Color accent,
    required int hour,
    required int minute,
    required FixedExtentScrollController hourCtrl,
    required FixedExtentScrollController minCtrl,
    required ValueChanged<int> onHourChanged,
    required ValueChanged<int> onMinChanged,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: dark ? const Color(0xFF141F33) : const Color(0xFFF1F5FD),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: accent.withValues(alpha: 0.32)),
      ),
      child: Row(
        children: [
          Icon(Icons.access_time_filled_rounded, color: accent, size: 20),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              title,
              style: theme.textTheme.bodyMedium?.copyWith(
                fontWeight: FontWeight.w800,
              ),
            ),
          ),
          Directionality(
            textDirection: TextDirection.ltr,
            child: SizedBox(
              width: 148,
              height: 92,
              child: Stack(
                alignment: Alignment.center,
                children: [
                  Container(
                    height: 36,
                    decoration: BoxDecoration(
                      color: accent.withValues(alpha: 0.16),
                      borderRadius: BorderRadius.circular(11),
                      border: Border.all(color: accent.withValues(alpha: 0.45)),
                    ),
                  ),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      SizedBox(
                        width: 58,
                        child: ListWheelScrollView.useDelegate(
                          controller: hourCtrl,
                          itemExtent: 34,
                          perspective: 0.004,
                          diameterRatio: 1.25,
                          physics: const FixedExtentScrollPhysics(),
                          onSelectedItemChanged: onHourChanged,
                          childDelegate: ListWheelChildBuilderDelegate(
                            childCount: 24,
                            builder: (ctx, i) {
                              final sel = i == hour;
                              return Center(
                                child: Text(
                                  i.toString().padLeft(2, '0'),
                                  style: TextStyle(
                                    fontSize: sel ? 18 : 14,
                                    fontWeight: sel
                                        ? FontWeight.w900
                                        : FontWeight.w500,
                                    color: sel
                                        ? accent
                                        : theme.colorScheme.onSurfaceVariant,
                                  ),
                                ),
                              );
                            },
                          ),
                        ),
                      ),
                      Text(
                        ':',
                        style: TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w900,
                          color: accent,
                        ),
                      ),
                      SizedBox(
                        width: 58,
                        child: ListWheelScrollView.useDelegate(
                          controller: minCtrl,
                          itemExtent: 34,
                          perspective: 0.004,
                          diameterRatio: 1.25,
                          physics: const FixedExtentScrollPhysics(),
                          onSelectedItemChanged: onMinChanged,
                          childDelegate: ListWheelChildBuilderDelegate(
                            childCount: 60,
                            builder: (ctx, i) {
                              final sel = i == minute;
                              return Center(
                                child: Text(
                                  i.toString().padLeft(2, '0'),
                                  style: TextStyle(
                                    fontSize: sel ? 18 : 14,
                                    fontWeight: sel
                                        ? FontWeight.w900
                                        : FontWeight.w500,
                                    color: sel
                                        ? accent
                                        : theme.colorScheme.onSurfaceVariant,
                                  ),
                                ),
                              );
                            },
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _PresetChip extends StatelessWidget {
  const _PresetChip({
    required this.icon,
    required this.label,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return ActionChip(
      avatar: Icon(icon, size: 16, color: DarkGlassPalette.cyan),
      label: Text(
        label,
        style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
      ),
      onPressed: onTap,
    );
  }
}
