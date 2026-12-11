import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../main.dart' show caps, ink, madder, paper, rule, sepia, serif;
import '../ui/format.dart' show day, sameDay;
import '../ui/paper_surface.dart';

/// An inclusive local-calendar date range `[start .. end]`.
typedef DateRangeSelection = ({DateTime start, DateTime end});

DateTime _dateOnly(DateTime t) => DateTime(t.year, t.month, t.day);

const _monthNames = [
  'January', 'February', 'March', 'April', 'May', 'June',
  'July', 'August', 'September', 'October', 'November', 'December',
];

const _weekdays = ['M', 'T', 'W', 'T', 'F', 'S', 'S'];

/// Reusable vintage-paper custom date-range chooser dialog.
///
/// Intentionally independent of remote station state so both Remote and Local
/// views can open it directly whenever a user or ecologist needs to inspect an
/// arbitrary inclusive date range.
class DateRangeDialog extends StatefulWidget {
  const DateRangeDialog({
    super.key,
    required this.initialStart,
    required this.initialEnd,
    this.firstDate,
    this.lastDate,
    this.hasData,
    this.title = 'Custom date range',
  });

  final DateTime initialStart;
  final DateTime initialEnd;
  final DateTime? firstDate;
  final DateTime? lastDate;
  final bool Function(DateTime d)? hasData;
  final String title;

  static Future<DateRangeSelection?> show(
    BuildContext context, {
    required DateTime initialStart,
    required DateTime initialEnd,
    DateTime? firstDate,
    DateTime? lastDate,
    bool Function(DateTime d)? hasData,
    String title = 'Custom date range',
  }) =>
      showDialog<DateRangeSelection>(
        context: context,
        barrierColor: ink.withValues(alpha: 0.32),
        builder: (_) => DateRangeDialog(
          initialStart: initialStart,
          initialEnd: initialEnd,
          firstDate: firstDate,
          lastDate: lastDate,
          hasData: hasData,
          title: title,
        ),
      );

  @override
  State<DateRangeDialog> createState() => _DateRangeDialogState();
}

class _DateRangeDialogState extends State<DateRangeDialog> {
  late final DateTime _first;
  late final DateTime _last;
  late DateTime _start;
  late DateTime _end;
  late DateTime _month;
  bool _pickingEnd = false;

  @override
  void initState() {
    super.initState();
    final today = _dateOnly(DateTime.now());
    _last = _dateOnly(widget.lastDate ?? today);
    final rawFirst = _dateOnly(widget.firstDate ?? DateTime(2015));
    _first = rawFirst.isAfter(_last) ? _last : rawFirst;
    var s = _clamp(_dateOnly(widget.initialStart));
    var e = _clamp(_dateOnly(widget.initialEnd));
    if (s.isAfter(e)) {
      final tmp = s;
      s = e;
      e = tmp;
    }
    _start = s;
    _end = e;
    _month = DateTime(_end.year, _end.month, 1);
  }

  DateTime _clamp(DateTime d) {
    if (d.isBefore(_first)) return _first;
    if (d.isAfter(_last)) return _last;
    return d;
  }

  bool _isSelectable(DateTime d) => !d.isBefore(_first) && !d.isAfter(_last);

  bool get _canPrevMonth =>
      DateTime(_month.year, _month.month, 1).isAfter(DateTime(_first.year, _first.month, 1));

  bool get _canNextMonth =>
      DateTime(_month.year, _month.month, 1).isBefore(DateTime(_last.year, _last.month, 1));

  int get _dayCount =>
      DateTime.utc(_end.year, _end.month, _end.day)
          .difference(DateTime.utc(_start.year, _start.month, _start.day))
          .inDays +
      1;

  List<({String label, DateTime start, DateTime end})> _presets() {
    final anchor = _last;
    final candidates = <({String label, DateTime start, DateTime end})>[
      (label: 'Last 7 days', start: DateTime(anchor.year, anchor.month, anchor.day - 6), end: anchor),
      (label: 'Last 14 days', start: DateTime(anchor.year, anchor.month, anchor.day - 13), end: anchor),
      (label: 'Last 30 days', start: DateTime(anchor.year, anchor.month, anchor.day - 29), end: anchor),
      (label: 'This month', start: DateTime(anchor.year, anchor.month, 1), end: anchor),
      (
        label: 'Last month',
        start: DateTime(anchor.year, anchor.month - 1, 1),
        end: DateTime(anchor.year, anchor.month, 0),
      ),
      (label: 'This year', start: DateTime(anchor.year, 1, 1), end: anchor),
    ];
    final out = <({String label, DateTime start, DateTime end})>[];
    for (final c in candidates) {
      if (c.end.isBefore(_first) || c.start.isAfter(_last)) continue;
      final s = _clamp(c.start);
      final e = _clamp(c.end);
      if (!s.isAfter(e)) out.add((label: c.label, start: s, end: e));
    }
    return out;
  }

  void _applyPreset(DateTime start, DateTime end) {
    hapticTap();
    setState(() {
      _start = start;
      _end = end;
      _pickingEnd = false;
      _month = DateTime(end.year, end.month, 1);
    });
  }

  void _tapDay(DateTime d) {
    hapticTap();
    setState(() {
      if (!_pickingEnd) {
        _start = d;
        _end = d;
        _pickingEnd = true;
      } else {
        if (d.isBefore(_start)) {
          _end = _start;
          _start = d;
        } else {
          _end = d;
        }
        _pickingEnd = false;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final presets = _presets();
    final today = _dateOnly(DateTime.now());
    final firstOfMonth = DateTime(_month.year, _month.month, 1);
    final daysInMonth = DateTime(_month.year, _month.month + 1, 0).day;
    final leadingBlanks = (firstOfMonth.weekday - DateTime.monday) % 7;
    final totalCells = leadingBlanks + daysInMonth;
    final rows = (totalCells / 7).ceil();
    final rangeText = sameDay(_start, _end) ? day(_start) : '${day(_start)} – ${day(_end)}';
    final countText = _dayCount == 1 ? '1 day' : '$_dayCount days';

    return Dialog(
      backgroundColor: Colors.transparent,
      insetPadding: const EdgeInsets.symmetric(horizontal: 18, vertical: 24),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: PaperSurface(
          borderRadius: 18,
          opacity: 0.96,
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 16),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        widget.title,
                        style: const TextStyle(
                          fontFamily: caps,
                          fontSize: 18,
                          letterSpacing: 0.9,
                          color: ink,
                        ),
                      ),
                    ),
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints.tightFor(width: 32, height: 32),
                      iconSize: 19,
                      color: sepia,
                      icon: const Icon(Symbols.close),
                      onPressed: () => Navigator.of(context).pop(),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  decoration: BoxDecoration(
                    color: paper.withValues(alpha: 0.7),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: rule.withValues(alpha: 0.45)),
                  ),
                  child: Row(
                    children: [
                      const Icon(Symbols.date_range, size: 17, color: ink),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          rangeText,
                          style: const TextStyle(
                            fontFamily: serif,
                            fontSize: 14.5,
                            color: ink,
                          ),
                        ),
                      ),
                      Text(
                        countText,
                        style: const TextStyle(
                          fontFamily: serif,
                          fontStyle: FontStyle.italic,
                          fontSize: 13.5,
                          color: madder,
                        ),
                      ),
                    ],
                  ),
                ),
                if (presets.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final p in presets)
                        _PresetChip(
                          label: p.label,
                          selected: !_pickingEnd && sameDay(_start, p.start) && sameDay(_end, p.end),
                          onTap: () => _applyPreset(p.start, p.end),
                        ),
                    ],
                  ),
                ],
                const SizedBox(height: 12),
                Divider(height: 1, color: rule.withValues(alpha: 0.4)),
                const SizedBox(height: 8),
                Row(
                  children: [
                    IconButton(
                      constraints: const BoxConstraints.tightFor(width: 34, height: 34),
                      padding: EdgeInsets.zero,
                      iconSize: 20,
                      color: ink,
                      icon: const Icon(Symbols.chevron_left),
                      onPressed: _canPrevMonth
                          ? () {
                              hapticTap();
                              setState(() => _month = DateTime(_month.year, _month.month - 1, 1));
                            }
                          : null,
                    ),
                    Expanded(
                      child: Text(
                        '${_monthNames[_month.month - 1]} ${_month.year}',
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          fontFamily: caps,
                          fontSize: 15,
                          letterSpacing: 0.7,
                          color: ink,
                        ),
                      ),
                    ),
                    IconButton(
                      constraints: const BoxConstraints.tightFor(width: 34, height: 34),
                      padding: EdgeInsets.zero,
                      iconSize: 20,
                      color: ink,
                      icon: const Icon(Symbols.chevron_right),
                      onPressed: _canNextMonth
                          ? () {
                              hapticTap();
                              setState(() => _month = DateTime(_month.year, _month.month + 1, 1));
                            }
                          : null,
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Row(
                  children: [
                    for (final wd in _weekdays)
                      Expanded(
                        child: Text(
                          wd,
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontFamily: caps,
                            fontSize: 11,
                            color: sepia.withValues(alpha: 0.75),
                          ),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 4),
                for (var r = 0; r < rows; r++)
                  Row(
                    children: [
                      for (var c = 0; c < 7; c++)
                        Expanded(
                          child: () {
                            final idx = r * 7 + c - leadingBlanks + 1;
                            if (idx < 1 || idx > daysInMonth) return const SizedBox(height: 36);
                            final d = DateTime(_month.year, _month.month, idx);
                            final ok = _isSelectable(d);
                            final isStart = sameDay(d, _start);
                            final isEnd = sameDay(d, _end);
                            final inRange = !d.isBefore(_start) && !d.isAfter(_end);
                            final isToday = sameDay(d, today);
                            final dot = widget.hasData?.call(d) ?? false;
                            return _DayCell(
                              dayNumber: idx,
                              selectable: ok,
                              isStart: isStart,
                              isEnd: isEnd,
                              inRange: inRange,
                              isToday: isToday,
                              hasDot: dot,
                              onTap: ok ? () => _tapDay(d) : null,
                            );
                          }(),
                        ),
                    ],
                  ),
                const SizedBox(height: 6),
                Text(
                  _pickingEnd ? 'Now tap an end date' : 'Tap any date to choose a new range',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontFamily: serif,
                    fontStyle: FontStyle.italic,
                    fontSize: 12.5,
                    color: sepia.withValues(alpha: 0.85),
                  ),
                ),
                const SizedBox(height: 12),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    TextButton(
                      style: TextButton.styleFrom(
                        foregroundColor: sepia,
                        textStyle: const TextStyle(fontFamily: caps, fontSize: 13.5, letterSpacing: 0.6),
                      ),
                      onPressed: () => Navigator.of(context).pop(),
                      child: const Text('Cancel'),
                    ),
                    const SizedBox(width: 8),
                    FilledButton(
                      style: FilledButton.styleFrom(
                        backgroundColor: madder,
                        foregroundColor: paper,
                        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
                        textStyle: const TextStyle(fontFamily: caps, fontSize: 13.5, letterSpacing: 0.7),
                      ),
                      onPressed: () {
                        hapticTap();
                        Navigator.of(context).pop((start: _start, end: _end));
                      },
                      child: const Text('Apply'),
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
}

class _PresetChip extends StatelessWidget {
  const _PresetChip({required this.label, required this.selected, required this.onTap});

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: selected ? madder : paper.withValues(alpha: 0.65),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: selected ? madder : rule.withValues(alpha: 0.55)),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontFamily: caps,
            fontSize: 11.5,
            letterSpacing: 0.5,
            color: selected ? paper : ink,
          ),
        ),
      ),
    );
  }
}

class _DayCell extends StatelessWidget {
  const _DayCell({
    required this.dayNumber,
    required this.selectable,
    required this.isStart,
    required this.isEnd,
    required this.inRange,
    required this.isToday,
    required this.hasDot,
    required this.onTap,
  });

  final int dayNumber;
  final bool selectable;
  final bool isStart;
  final bool isEnd;
  final bool inRange;
  final bool isToday;
  final bool hasDot;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final endpoint = isStart || isEnd;
    final single = isStart && isEnd;
    BorderRadius? bandRadius;
    if (inRange && !single) {
      if (isStart) {
        bandRadius = const BorderRadius.horizontal(left: Radius.circular(16));
      } else if (isEnd) {
        bandRadius = const BorderRadius.horizontal(right: Radius.circular(16));
      }
    }
    return SizedBox(
      height: 36,
      child: Stack(
        alignment: Alignment.center,
        children: [
          if (inRange && !single)
            Positioned.fill(
              top: 3,
              bottom: 7,
              child: Container(
                decoration: BoxDecoration(
                  color: madder.withValues(alpha: 0.14),
                  borderRadius: bandRadius,
                ),
              ),
            ),
          InkWell(
            borderRadius: BorderRadius.circular(16),
            hoverColor: ink.withValues(alpha: 0.08),
            onTap: onTap,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Container(
                  width: 26,
                  height: 26,
                  alignment: Alignment.center,
                  decoration: endpoint
                      ? const BoxDecoration(color: ink, shape: BoxShape.circle)
                      : isToday
                          ? BoxDecoration(
                              shape: BoxShape.circle,
                              border: Border.all(color: ink.withValues(alpha: 0.45)),
                            )
                          : null,
                  child: Text(
                    '$dayNumber',
                    style: TextStyle(
                      fontFamily: serif,
                      fontSize: 13.5,
                      color: endpoint
                          ? paper
                          : selectable
                              ? ink
                              : sepia.withValues(alpha: 0.35),
                    ),
                  ),
                ),
                SizedBox(
                  height: 4,
                  child: hasDot && !endpoint
                      ? Center(
                          child: Container(
                            width: 3.5,
                            height: 3.5,
                            decoration: const BoxDecoration(color: ink, shape: BoxShape.circle),
                          ),
                        )
                      : null,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
