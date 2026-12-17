import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../main.dart' show caps, ink, madder, rule, sepia, serif;
import '../ui/paper_surface.dart' show hapticTap;

/// One line of the index.
class IndexEntry {
  const IndexEntry(this.sci, this.common, this.count, {this.valueLabel, this.noPlate = false});

  final String sci;
  final String common;
  final int count;

  /// Optional formatted metric shown instead of [count] when sorted by a
  /// non-count attribute (e.g. `125 cm` for Wingspan, `18 g` for Weight).
  final String? valueLabel;

  /// Looked for and not found: the line says "(no plate)".
  final bool noPlate;
}

/// How the page's index is set out (its sizeIndex()): columns of [colWidth]
/// with [gap] between, as many as fit in [avail], but no more than the list
/// really fills when each column is the same height. A list of seven with
/// room for six becomes four columns of two. Returns the columns used and
/// the lines in each.
({int columns, int perColumn}) indexColumns(int n, double avail, double colWidth, double gap) {
  if (n <= 0) return (columns: 0, perColumn: 0);
  final room = math.max(1, ((avail + gap) / (colWidth + gap)).floor());
  final per = (n / room).ceil();
  return (columns: (n / per).ceil(), perColumn: per);
}

/// 1234 as "1,234", as the page's toLocaleString does.
String thousands(int n) {
  final s = n.abs().toString(), out = StringBuffer(n < 0 ? '-' : '');
  for (var i = 0; i < s.length; i++) {
    if (i > 0 && (s.length - i) % 3 == 0) out.write(',');
    out.write(s[i]);
  }
  return out.toString();
}

/// Temporary test catalogue of 11 *Index of Species* count/marker styles.
typedef IndexHeadingStyle = ({String name, String Function(int count) format});

final indexHeadingStyles = <IndexHeadingStyle>[
  (name: 'Flying dot ·', format: (n) => '· ${thousands(n)}'),
  (name: 'Open diamond ◇', format: (n) => '◇ ${thousands(n)}'),
  (name: 'Solid diamond ◆', format: (n) => '◆ ${thousands(n)}'),
  (name: 'Nested diamond ◈', format: (n) => '◈ ${thousands(n)}'),
  (name: 'Book lozenge ◊', format: (n) => '◊ ${thousands(n)}'),
  (name: 'Four-point ✦', format: (n) => '✦ ${thousands(n)}'),
  (name: 'Tilde ~', format: (n) => '~ ${thousands(n)}'),
  (name: 'Dash -', format: (n) => '- ${thousands(n)}'),
  (name: 'Pipe |', format: (n) => '| ${thousands(n)}'),
  (name: 'Colon :', format: (n) => ': ${thousands(n)}'),
  (name: 'Number only', format: (n) => thousands(n)),
];

/// The web plate's "Index of species" and what the app adds to it, in
/// Flutter. From assets/web/index.html (h2, #index, body.fit) and the app's
/// plate-extras.js and injected styles (.bsIx, .bsIxArrow, .bsStep):
///
/// - the heading in small capitals between two short rules, centred
/// - tap the heading to fold the list away and back (the Flutter plate
///   has no fold arrows; folded, the heading sits in the bottom row)
/// - with more than one session, ‹ and › at the outer ends step between
///   them; one with nowhere to go keeps its place but is not drawn
/// - the list runs down columns of 16rem (11rem fitted on one screen), no
///   wider than the columns it fills, centred
/// - a line is the name, a dotted leader and the count in madder old-style
///   figures; the name underlines under the pointer; its scientific name is
///   the tooltip; "(no plate)" after a name with no picture
/// - the latest heard has its name in madder
/// - fitted on one screen everything is set smaller and closer
class IndexView extends StatelessWidget {
  const IndexView({
    super.key,
    required this.entries,
    required this.width,
    required this.fit,
    required this.narrow,
    required this.folded,
    required this.onFold,
    this.foldable = true,
    this.inline = false,
    this.species = 0,
    required this.newest,
    required this.steps,
    required this.canPrev,
    required this.canNext,
    required this.onStep,
    required this.onOpen,
    this.sortBar,
    this.filterOpen = false,
    this.onToggleFilter,
    this.onCycleFilter,
    this.onResetFilter,
    this.showLabels = false,
    this.onToggleLabels,
    this.filterTapGroupId,
    this.onOpenCalendar,
    this.onOpenSonograph,
    this.onOpenSummary,
    this.headingStyleIndex = 10,
  });

  final List<IndexEntry> entries;

  /// The room across, inside the section's padding.
  final double width;
  final bool fit;

  /// A screen of 720 or less: the page's type drops from 18 to 16.
  final bool narrow;
  final bool folded;
  final VoidCallback onFold;

  /// False for the index alone (view c): nothing to fold it away to, so no
  /// tap, the heading is only a heading.
  final bool foldable;

  /// Folded away, the heading alone, in the row along the bottom of the
  /// screen between the map and share buttons (the Flutter plate's own
  /// design): a tap on it opens the list again. Shorter rules as the room
  /// narrows, but always some, so it reads as something to press.
  final bool inline;

  /// How many species the session heard, for the heading: "Index of
  /// Species | 123" (every species, also beyond a limit on the list).
  final int species;

  /// The latest heard, when it is to be marked.
  final String? newest;

  /// Whether there are sessions to step between.
  final bool steps;
  final bool canPrev;
  final bool canNext;
  final ValueChanged<int> onStep;
  final ValueChanged<IndexEntry> onOpen;

  /// Optional sort panel displayed below the expanded heading when open.
  final Widget? sortBar;

  /// When expanded ([folded] == false), places the filter trigger icon inline
  /// beside the "Index of Species" heading.
  final bool filterOpen;
  final VoidCallback? onToggleFilter;
  final VoidCallback? onCycleFilter;
  final VoidCallback? onResetFilter;
  final bool showLabels;
  final VoidCallback? onToggleLabels;
  final Object? filterTapGroupId;

  /// Calendar trigger placed to the left of the "Index of Species" heading,
  /// always visible whether the index is folded or expanded.
  final VoidCallback? onOpenCalendar;

  /// Full-screen sonograph trigger placed directly to the right of the calendar icon.
  final VoidCallback? onOpenSonograph;

  /// Field Note Summary trigger placed to the left of the "Index of Species" heading.
  final VoidCallback? onOpenSummary;

  /// Active heading marker style index into [indexHeadingStyles].
  final int headingStyleIndex;

  /// Horizontal shift of the `"Index of Species"` heading centre relative to the
  /// row's midpoint when asymmetric side buttons sit beside the heading.
  static double headingCenterOffset({
    required bool inlineMode,
    double? availWidth,
    int leftButtons = 0,
    int rightButtons = 0,
  }) {
    final compact = inlineMode || (availWidth != null && availWidth < 440);
    final btnSize = compact ? 32.0 : 34.0;
    return (leftButtons - rightButtons) * (btnSize + 2.0) / 2.0;
  }

  @override
  Widget build(BuildContext context) {
    if (inline) {
      return Center(
        child: _heading(inlineMode: true),
      );
    }
    // rem is 16 throughout the page
    final colWidth = fit ? 176.0 : 256.0, gap = fit ? 25.6 : 41.6;
    final fontSize = fit ? 13.44 : (narrow ? 16.0 : 18.0);
    final lineHeight = fit ? 1.35 : 1.5;
    final cols = indexColumns(entries.length, width, colWidth, gap);
    // one column on a screen narrower than a column takes what there is
    final each = math.min(colWidth, width);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        _heading(inlineMode: false),
        if (!folded && sortBar != null)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: sortBar!,
          ),
        SizedBox(height: fit ? 10.0 : 20.0),
        if (!folded) ...[
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (var c = 0; c < cols.columns; c++) ...[
                if (c > 0) SizedBox(width: gap),
                SizedBox(
                  width: each,
                  child: Column(
                    children: [
                      for (final e in entries.skip(c * cols.perColumn).take(cols.perColumn))
                        _Line(
                          entry: e,
                          newest: e.sci == newest,
                          width: each,
                          fontSize: fontSize,
                          lineHeight: lineHeight,
                          onTap: () => onOpen(e),
                        ),
                    ],
                  ),
                ),
              ],
            ],
          ),
        ],
      ],
    );
  }

  /// ‹ —— Index of species —— ›
  /// Adapts rule length, spacing and font size to the actual available width
  /// so the heading always fits cleanly on one line on every phone screen.
  Widget _heading({required bool inlineMode}) {
    return LayoutBuilder(builder: (context, box) {
      final avail = box.maxWidth.isFinite ? box.maxWidth : width;
      final compact = inlineMode || avail < 440;
      final rules = avail >= 560 && !inlineMode
          ? 56.0
          : avail >= 400
              ? 22.0
              : avail >= 320
                  ? 14.0
                  : 8.0;
      final gap = compact ? 6.0 : 12.0;
      final stepSize = compact ? 32.0 : 36.0;
      final size = inlineMode
          ? (avail >= 360 ? 15.5 : 14.0)
          : (fit ? (avail < 380 ? 15.0 : 16.0) : (avail < 400 ? 17.0 : 20.0));
      Widget step(int by, IconData icon, String label, bool on) => Visibility(
            visible: on,
            maintainSize: true,
            maintainAnimation: true,
            maintainState: true,
            child: IconButton(
              constraints: BoxConstraints.tightFor(width: stepSize, height: stepSize),
              padding: EdgeInsets.zero,
              iconSize: compact ? 19 : 22,
              tooltip: label,
              color: ink,
              icon: Icon(icon),
              onPressed: on
                  ? () {
                      hapticTap();
                      onStep(by);
                    }
                  : null,
            ),
          );
      return Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          if (steps) step(-1, Symbols.chevron_left, 'Earlier session', canPrev),
          Flexible(
            child: _IndexHeading(
              title: 'Index of Species',
              countLabel: species > 0
                  ? indexHeadingStyles[headingStyleIndex % indexHeadingStyles.length].format(species)
                  : null,
              rules: rules,
              gap: gap,
              size: size,
              compact: compact,
              folded: folded,
              foldable: foldable,
              onFold: () {
                hapticTap();
                onFold();
              },
              onOpenCalendar: onOpenCalendar,
              onOpenSonograph: onOpenSonograph,
              onOpenSummary: onOpenSummary,
              filterOpen: filterOpen,
              onToggleFilter: (!inlineMode && !folded) ? onToggleFilter : null,
              onCycleFilter: onCycleFilter,
              onResetFilter: onResetFilter,
              showLabels: showLabels,
              onToggleLabels: (!inlineMode && !folded) ? onToggleLabels : null,
              filterTapGroupId: filterTapGroupId,
            ),
          ),
          if (steps) step(1, Symbols.chevron_right, 'Later session', canNext),
        ],
      );
    });
  }
}

/// Interactive "Index of Species" heading with hover pill highlight and rule
/// emphasis. When expanded in full, displays the Material Symbols filter
/// button inline beside the heading.
class _IndexHeading extends StatefulWidget {
  const _IndexHeading({
    required this.title,
    this.countLabel,
    required this.rules,
    required this.gap,
    required this.size,
    required this.compact,
    required this.folded,
    required this.foldable,
    required this.onFold,
    this.onOpenCalendar,
    this.onOpenSonograph,
    this.onOpenSummary,
    this.filterOpen = false,
    this.onToggleFilter,
    this.onCycleFilter,
    this.onResetFilter,
    this.showLabels = false,
    this.onToggleLabels,
    this.filterTapGroupId,
  });

  final String title;
  final String? countLabel;
  final double rules;
  final double gap;
  final double size;
  final bool compact;
  final bool folded;
  final bool foldable;
  final VoidCallback onFold;
  final VoidCallback? onOpenCalendar;
  final VoidCallback? onOpenSonograph;
  final VoidCallback? onOpenSummary;
  final bool filterOpen;
  final VoidCallback? onToggleFilter;
  final VoidCallback? onCycleFilter;
  final VoidCallback? onResetFilter;
  final bool showLabels;
  final VoidCallback? onToggleLabels;
  final Object? filterTapGroupId;

  @override
  State<_IndexHeading> createState() => _IndexHeadingState();
}

class _IndexHeadingState extends State<_IndexHeading> {
  bool _hovered = false;
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final active = widget.foldable && (_hovered || _pressed);
    final ruleColor = active ? ink.withValues(alpha: 0.65) : rule;
    final ruleWidth = active ? widget.rules + (widget.compact ? 3 : 6) : widget.rules;
    Widget line() => AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOutCubic,
          width: ruleWidth,
          height: 1,
          color: ruleColor,
        );
    final headingButton = Semantics(
      button: widget.foldable,
      expanded: widget.foldable ? !widget.folded : null,
      child: MouseRegion(
        cursor: widget.foldable ? SystemMouseCursors.click : SystemMouseCursors.basic,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            borderRadius: BorderRadius.circular(14),
            hoverColor: Colors.transparent,
            highlightColor: ink.withValues(alpha: 0.12),
            onHighlightChanged: (v) {
              if (_pressed != v) setState(() => _pressed = v);
            },
            onTap: widget.foldable ? widget.onFold : null,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 180),
              curve: Curves.easeOutCubic,
              padding: EdgeInsets.symmetric(horizontal: widget.compact ? 6 : 10, vertical: 4),
              decoration: BoxDecoration(
                color: _pressed
                    ? ink.withValues(alpha: 0.12)
                    : _hovered && widget.foldable
                        ? ink.withValues(alpha: 0.08)
                        : Colors.transparent,
                borderRadius: BorderRadius.circular(14),
              ),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    line(),
                    SizedBox(width: widget.gap),
                    Text(
                      widget.title,
                      maxLines: 1,
                      softWrap: false,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontFamily: caps,
                        fontSize: widget.size,
                        letterSpacing: widget.size * .05,
                        height: 1.3,
                        color: ink,
                      ),
                    ),
                    if (widget.countLabel != null) ...[
                      const SizedBox(width: 6),
                      Text(
                        widget.countLabel!,
                        style: TextStyle(
                          fontFamily: caps,
                          fontSize: widget.size * 0.9,
                          letterSpacing: widget.size * .04,
                          color: ink,
                        ),
                      ),
                    ],
                    SizedBox(width: widget.gap),
                    line(),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
    if (widget.countLabel == null &&
        widget.onOpenCalendar == null &&
        widget.onOpenSonograph == null &&
        widget.onOpenSummary == null &&
        widget.onToggleFilter == null &&
        widget.onCycleFilter == null &&
        widget.onResetFilter == null &&
        widget.onToggleLabels == null) {
      return headingButton;
    }
    final btnSize = widget.compact ? 32.0 : 34.0;
    final filterBtn = widget.onToggleFilter == null
        ? null
        : IconButton(
            constraints: BoxConstraints.tightFor(width: btnSize, height: btnSize),
            padding: EdgeInsets.zero,
            iconSize: 19,
            tooltip: widget.filterOpen ? 'Hide filters' : 'Filter & sort',
            icon: Icon(
              widget.filterOpen ? Symbols.close : Symbols.filter_list,
              color: ink,
            ),
            onPressed: () {
              hapticTap();
              widget.onToggleFilter!();
            },
          );
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (widget.onOpenCalendar != null) ...[
          IconButton(
            constraints: BoxConstraints.tightFor(width: btnSize, height: btnSize),
            padding: EdgeInsets.zero,
            iconSize: widget.compact ? 18 : 19,
            tooltip: 'Calendar',
            icon: const Icon(Symbols.calendar_today, color: ink),
            onPressed: () {
              hapticTap();
              widget.onOpenCalendar!();
            },
          ),
          const SizedBox(width: 2),
        ],
        if (widget.onOpenSonograph != null) ...[
          IconButton(
            constraints: BoxConstraints.tightFor(width: btnSize, height: btnSize),
            padding: EdgeInsets.zero,
            iconSize: widget.compact ? 19 : 20,
            tooltip: 'Sonograph',
            icon: const Icon(Symbols.graphic_eq, color: ink),
            onPressed: () {
              hapticTap();
              widget.onOpenSonograph!();
            },
          ),
          const SizedBox(width: 2),
        ],
        if (widget.onOpenSummary != null) ...[
          IconButton(
            constraints: BoxConstraints.tightFor(width: btnSize, height: btnSize),
            padding: EdgeInsets.zero,
            iconSize: widget.compact ? 18 : 19,
            tooltip: 'Summary',
            icon: const Icon(Symbols.article, color: ink),
            onPressed: () {
              hapticTap();
              widget.onOpenSummary!();
            },
          ),
          const SizedBox(width: 2),
        ],
        Flexible(child: headingButton),
        if (widget.onCycleFilter != null) ...[
          const SizedBox(width: 2),
          IconButton(
            constraints: BoxConstraints.tightFor(width: btnSize, height: btnSize),
            padding: EdgeInsets.zero,
            iconSize: widget.compact ? 18 : 19,
            tooltip: 'Cycle filter',
            icon: const Icon(Symbols.lens_blur, color: ink),
            onPressed: () {
              hapticTap();
              widget.onCycleFilter!();
            },
          ),
        ],
        if (widget.onResetFilter != null) ...[
          const SizedBox(width: 2),
          IconButton(
            constraints: BoxConstraints.tightFor(width: btnSize, height: btnSize),
            padding: EdgeInsets.zero,
            iconSize: widget.compact ? 18 : 19,
            tooltip: 'Reset filters & sort',
            icon: const Icon(Symbols.refresh, color: ink),
            onPressed: () {
              hapticTap();
              widget.onResetFilter!();
            },
          ),
        ],
        if (widget.onToggleLabels != null) ...[
          const SizedBox(width: 2),
          IconButton(
            constraints: BoxConstraints.tightFor(width: btnSize, height: btnSize),
            padding: EdgeInsets.zero,
            iconSize: widget.compact ? 18 : 19,
            tooltip: widget.showLabels ? 'Hide bird labels' : 'Show bird labels',
            icon: Icon(Symbols.label, fill: widget.showLabels ? 1.0 : 0.0, color: ink),
            onPressed: () {
              hapticTap();
              widget.onToggleLabels!();
            },
          ),
        ],
        if (filterBtn != null) ...[
          const SizedBox(width: 2),
          if (widget.filterTapGroupId != null)
            TapRegion(groupId: widget.filterTapGroupId!, child: filterBtn)
          else
            filterBtn,
        ],
      ],
    );
  }
}

/// A line of the index: name, dotted leader, count.
class _Line extends StatefulWidget {
  const _Line({
    required this.entry,
    required this.newest,
    required this.width,
    required this.fontSize,
    required this.lineHeight,
    required this.onTap,
  });

  final IndexEntry entry;
  final bool newest;

  /// The column's width: a long name wraps before it crowds out the count.
  final double width;
  final double fontSize;
  final double lineHeight;
  final VoidCallback onTap;

  @override
  State<_Line> createState() => _LineState();
}

class _LineState extends State<_Line> {
  bool _over = false;

  @override
  Widget build(BuildContext context) {
    final e = widget.entry, size = widget.fontSize;
    final valText = e.valueLabel ?? thousands(e.count);
    final name = TextStyle(
      fontFamily: serif,
      fontSize: size,
      height: widget.lineHeight,
      color: widget.newest ? madder : ink,
      decoration: _over ? TextDecoration.underline : TextDecoration.none,
      decorationColor: rule,
    );
    return Tooltip(
      message: e.sci,
      waitDuration: const Duration(milliseconds: 600),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _over = true),
        onExit: (_) => setState(() => _over = false),
        child: Semantics(
          button: true,
          label: '${e.common}, $valText${e.noPlate ? ', no plate' : ''}',
          excludeSemantics: true,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: widget.onTap,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 1.3), // .08rem
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.baseline,
                textBaseline: TextBaseline.alphabetic,
                children: [
                  // the name takes what it needs, wrapping only when it must:
                  // room is kept for a short leader and a count / metric
                  ConstrainedBox(
                    constraints: BoxConstraints(maxWidth: math.max(40, widget.width - (valText.length > 5 ? 74 : 56))),
                    child: Text.rich(
                      TextSpan(text: e.common, children: [
                        if (e.noPlate)
                          const TextSpan(
                              text: ' (no plate)',
                              style: TextStyle(
                                  fontStyle: FontStyle.italic,
                                  fontSize: 13.6,
                                  color: sepia,
                                  decoration: TextDecoration.none)),
                      ]),
                      style: name,
                    ),
                  ),
                  const SizedBox(width: 6.4),
                  // the leader: dots along a line a quarter of an em above
                  // the baseline, which sits about the middle of the line
                  Expanded(
                    child: CustomPaint(
                      size: Size(double.infinity, size * widget.lineHeight),
                      painter: _Leader(size * widget.lineHeight * .5 + size * .08),
                    ),
                  ),
                  const SizedBox(width: 6.4),
                  Text(valText,
                      style: TextStyle(
                          fontFamily: serif,
                          fontSize: size,
                          height: widget.lineHeight,
                          color: madder,
                          fontFeatures: const [FontFeature.oldstyleFigures()])),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// border-bottom: 1px dotted, in the rule colour.
class _Leader extends CustomPainter {
  const _Leader(this.y);

  final double y;

  @override
  void paint(Canvas canvas, Size size) {
    final dot = Paint()..color = rule;
    for (var x = 0.0; x + 1 <= size.width; x += 2) {
      canvas.drawRect(Rect.fromLTWH(x, y, 1, 1), dot);
    }
  }

  @override
  bool shouldRepaint(_Leader old) => old.y != y;
}
