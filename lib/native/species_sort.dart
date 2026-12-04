import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../main.dart' show caps, ink, madder, paper, paperDeep, rule, sepia, serif;
import '../ui/paper_surface.dart';
import 'bird_tags.dart';
import 'plate_library.dart';

/// All sort options shared between "No pecking order", "Index of Species", and
/// the "Codex", in the user's preferred order.
class SortOption {
  const SortOption(this.key, this.label, this.icon, {required this.defaultAsc});

  final String key;
  final String label;
  final IconData icon;

  /// Natural direction when first selected (e.g. A–Z is ascending; Calls is descending).
  final bool defaultAsc;
}

/// Optional collection/scope pill merged into [SpeciesSortBar] (used by Codex
/// so all filtering lives in one unified menu bar).
class FilterScopeOption {
  const FilterScopeOption(this.id, this.label, this.icon, {this.isDefault = false});

  final String id;
  final String label;
  final IconData icon;
  final bool isDefault;
}

/// Compact species count badge next to the filter icon: `20`, `200`, `1.2k`, `10k`, `20k`.
String formatCompactCount(int n) {
  if (n < 1000) return '$n';
  if (n < 10000) {
    final s = (n / 1000).toStringAsFixed(1);
    return s.endsWith('.0') ? '${s.substring(0, s.length - 2)}k' : '${s}k';
  }
  return '${(n / 1000).round()}k';
}

const speciesSortOptions = <SortOption>[
  SortOption('calls', 'Calls', Symbols.graphic_eq, defaultAsc: false),
  SortOption('recent', 'Latest', Symbols.schedule, defaultAsc: false),
  SortOption('family', 'Species', Symbols.workspaces, defaultAsc: true),
  SortOption('name', 'Name', Symbols.sort_by_alpha, defaultAsc: true),
  SortOption('wingspan', 'Wingspan', Symbols.open_in_full, defaultAsc: false),
  SortOption('weight', 'Weight', Symbols.scale, defaultAsc: false),
  SortOption('colour', 'Colour', Symbols.palette, defaultAsc: true),
  SortOption('region', 'Region', Symbols.public, defaultAsc: true),
  SortOption('artist', 'Artist', Symbols.brush, defaultAsc: true),
  SortOption('rare', 'Rarity', Symbols.diamond, defaultAsc: true),
  SortOption('active', 'Active', Symbols.wb_twilight, defaultAsc: true),
  SortOption('likely', 'Likely', Symbols.my_location, defaultAsc: false),
];

/// Extract a clean sortable artist / illustrator name from a plate's credit.
/// Returns '' when no artist is known (so unattributed plates sort to the end).
String artistOfPlate(PlateArt? art) {
  if (art == null) return '';
  final raw = art.credit.trim().replaceFirst(RegExp(r'^After\s+'), '');
  if (raw.isEmpty) return '';
  if (raw.contains('Cut-out from the Fugleramme')) {
    final before = raw.split('.').first.trim();
    if (before.isEmpty || before.startsWith('Cut-out')) return 'Fugleramme';
    final name = before.split(',').first.trim();
    return name.replaceFirst(RegExp(r'^The\s+', caseSensitive: false), '');
  }
  final emDash = raw.split('—');
  if (emDash.length >= 2) {
    return emDash.last.split(',').first.trim();
  }
  return raw.split(',').first.split('.').first.trim();
}

/// Clean, modern, frosted-paper sort & filter control with unified Material
/// Symbols icons.
///
/// Clearly separates:
/// - **Combinable filters** (Search, Labels toggle, Codex Scope, multi-select
///   Bird Tags) — styled as tonal pills that stack together and display as
///   removable active chips next to the filter icon & species count.
/// - **Single-choice Sort** (`Calls`, `Latest`, `Species`, `Name`, … + ↑/↓) —
///   styled with a clean madder bottom underline.
class SpeciesSortBar extends StatelessWidget {
  const SpeciesSortBar({
    super.key,
    required this.open,
    required this.sortKey,
    required this.ascending,
    required this.onToggleOpen,
    required this.onSelect,
    required this.onFlipDirection,
    this.onClose,
    this.onReset,
    this.showLabels,
    this.onToggleLabels,
    this.searchQuery = '',
    this.onSearchChanged,
    this.searchHint = 'Search species, family, region, artist…',
    this.scopeOptions = const [],
    this.selectedScope,
    this.onSelectScope,
    this.availableTags = const [],
    this.selectedTagIds = const {},
    this.onToggleTag,
    this.showLikely = false,
    this.itemCount,
    this.centered = false,
    this.showTrigger = true,
    this.adaptiveTrigger = false,
    this.tapRegionGroupId,
  });

  final bool open;
  final String sortKey;
  final bool ascending;
  final VoidCallback onToggleOpen;
  final VoidCallback? onClose;
  final ValueChanged<String> onSelect;
  final VoidCallback onFlipDirection;
  final VoidCallback? onReset;

  /// Optional name-ticket labels toggle (combinable with all filters).
  final bool? showLabels;
  final VoidCallback? onToggleLabels;

  /// Optional per-view search query inside the filter panel.
  final String searchQuery;
  final ValueChanged<String>? onSearchChanged;
  final String searchHint;

  /// Optional collection/scope pills merged into the unified filter bar (Codex).
  final List<FilterScopeOption> scopeOptions;
  final String? selectedScope;
  final ValueChanged<String>? onSelectScope;

  /// Optional per-view multi-select Bird Tags strip inside the filter panel.
  final List<BirdTag> availableTags;
  final Set<String> selectedTagIds;
  final ValueChanged<String>? onToggleTag;

  /// Whether to include the geomodel "Likely" sort chip.
  final bool showLikely;

  /// Optional live count of visible species shown right next to the filter
  /// icon (e.g. `20`, `200`, `10k`).
  final int? itemCount;

  final bool centered;

  /// When false, renders only the expandable panel (used by [IndexView] which
  /// places the filter icon inline beside the "Index of Species" heading).
  final bool showTrigger;

  /// When true, applies GPU difference inversion to the filter trigger & count
  /// so they stay crisp over dark bird artwork.
  final bool adaptiveTrigger;

  /// Shared [TapRegion] group id so tapping outside both trigger & panel
  /// dismisses the filter panel cleanly.
  final Object? tapRegionGroupId;

  List<({String label, IconData icon, VoidCallback onRemove})> _enabledPills() {
    final pills = <({String label, IconData icon, VoidCallback onRemove})>[];
    // 1. Non-default scope
    if (scopeOptions.isNotEmpty && selectedScope != null && onSelectScope != null) {
      final def = scopeOptions.firstWhere((o) => o.isDefault, orElse: () => scopeOptions.first);
      final cur = scopeOptions.where((o) => o.id == selectedScope).firstOrNull;
      if (cur != null && cur.id != def.id) {
        pills.add((
          label: cur.label,
          icon: cur.icon,
          onRemove: () => onSelectScope!(def.id),
        ));
      }
    }
    // 2. Active Bird Tags (in canonical order)
    if (onToggleTag != null && selectedTagIds.isNotEmpty) {
      for (final tag in allBirdTags) {
        if (selectedTagIds.contains(tag.id)) {
          pills.add((
            label: tag.label,
            icon: tag.icon,
            onRemove: () => onToggleTag!(tag.id),
          ));
        }
      }
    }
    // 3. Active search query
    final q = searchQuery.trim();
    if (q.isNotEmpty && onSearchChanged != null) {
      pills.add((
        label: '"$q"',
        icon: Symbols.search,
        onRemove: () => onSearchChanged!(''),
      ));
    }
    // 4. Labels enabled
    if (showLabels == true && onToggleLabels != null) {
      pills.add((
        label: 'Labels',
        icon: Symbols.label,
        onRemove: onToggleLabels!,
      ));
    }
    return pills;
  }

  @override
  Widget build(BuildContext context) {
    final visibleOptions = [
      for (final o in speciesSortOptions)
        if (o.key != 'likely' || showLikely || sortKey == 'likely') o,
    ];
    final activeSort = visibleOptions.firstWhere(
      (o) => o.key == sortKey,
      orElse: () => visibleOptions.first,
    );
    final splitIdx = visibleOptions.indexWhere((o) => o.key == 'wingspan');
    final row1Options = splitIdx > 0 ? visibleOptions.sublist(0, splitIdx) : visibleOptions;
    final row2Options = splitIdx > 0 ? visibleOptions.sublist(splitIdx) : const <SortOption>[];
    final enabledPills = _enabledPills();
    final hasActiveFilter = enabledPills.isNotEmpty;

    final triggerIcon = Icon(
      open ? Symbols.close : Symbols.filter_alt,
      color: adaptiveTrigger ? adaptiveInkSource : ink,
      size: 22,
    );
    final triggerCount = itemCount == null
        ? null
        : Text(
            formatCompactCount(itemCount!),
            style: TextStyle(
              fontFamily: caps,
              fontSize: 13.5,
              letterSpacing: 0.4,
              color: adaptiveTrigger ? adaptiveInkSource : ink,
            ),
          );

    final triggerButton = Tooltip(
      message: open
          ? 'Hide filters'
          : hasActiveFilter
              ? 'Filters (${enabledPills.length} active · sorted by ${activeSort.label})'
              : 'Filter & sort (${activeSort.label})',
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          borderRadius: BorderRadius.circular(18),
          hoverColor: ink.withValues(alpha: 0.08),
          highlightColor: ink.withValues(alpha: 0.12),
          onTap: () {
            hapticTap();
            onToggleOpen();
          },
          child: SizedBox(
            height: 40,
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: itemCount != null ? 8 : 9),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Stack(
                    clipBehavior: Clip.none,
                    children: [
                      adaptiveTrigger ? AdaptiveContrast(child: triggerIcon) : triggerIcon,
                      if (!open && hasActiveFilter)
                        Positioned(
                          right: -2,
                          top: -2,
                          child: Container(
                            width: 7,
                            height: 7,
                            decoration: const BoxDecoration(color: madder, shape: BoxShape.circle),
                          ),
                        ),
                    ],
                  ),
                  if (triggerCount != null) ...[
                    const SizedBox(width: 5),
                    adaptiveTrigger ? AdaptiveContrast(child: triggerCount) : triggerCount,
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );

    final triggerRow = Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        triggerButton,
        if (!open && enabledPills.isNotEmpty) ...[
          const SizedBox(width: 4),
          Flexible(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (var i = 0; i < enabledPills.length; i++) ...[
                    if (i > 0) const SizedBox(width: 5),
                    _activePill(
                      label: enabledPills[i].label,
                      icon: enabledPills[i].icon,
                      onRemove: enabledPills[i].onRemove,
                      frosted: true,
                    ),
                  ],
                ],
              ),
            ),
          ),
        ],
      ],
    );

    final panel = AnimatedSize(
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
      alignment: centered ? Alignment.topCenter : Alignment.topLeft,
      child: open
          ? PaperSurface(
              margin: const EdgeInsets.only(top: 4),
              padding: const EdgeInsets.fromLTRB(11, 9, 11, 9),
              borderRadius: 16,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: centered ? CrossAxisAlignment.center : CrossAxisAlignment.start,
                children: [
                  // Active filters summary strip (shows every enabled filter at a glance).
                  if (enabledPills.isNotEmpty) ...[
                    Wrap(
                      spacing: 5,
                      runSpacing: 5,
                      alignment: centered ? WrapAlignment.center : WrapAlignment.start,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        const Text(
                          'Active',
                          style: TextStyle(
                            fontFamily: caps,
                            fontSize: 10.5,
                            letterSpacing: 0.6,
                            color: madder,
                          ),
                        ),
                        for (final p in enabledPills)
                          _activePill(label: p.label, icon: p.icon, onRemove: p.onRemove),
                        if (onReset != null)
                          InkWell(
                            borderRadius: BorderRadius.circular(10),
                            hoverColor: ink.withValues(alpha: 0.08),
                            onTap: () {
                              hapticTap();
                              onReset!();
                            },
                            child: const Padding(
                              padding: EdgeInsets.symmetric(horizontal: 6, vertical: 3),
                              child: Text(
                                'Reset all',
                                style: TextStyle(
                                  fontFamily: caps,
                                  fontSize: 10.5,
                                  letterSpacing: 0.4,
                                  color: madder,
                                  decoration: TextDecoration.underline,
                                  decorationColor: madder,
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 7),
                      child: Divider(height: 1, color: rule.withValues(alpha: 0.45)),
                    ),
                  ],

                  // Search + Labels + Reset (combinable controls)
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    alignment: centered ? WrapAlignment.center : WrapAlignment.start,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      if (onSearchChanged != null)
                        ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 280),
                          child: _FilterSearchField(
                            query: searchQuery,
                            hint: searchHint,
                            onChanged: onSearchChanged!,
                          ),
                        ),
                      if (showLabels != null && onToggleLabels != null)
                        _togglePill(
                          icon: Symbols.label,
                          label: 'Labels',
                          selected: showLabels!,
                          onTap: onToggleLabels!,
                        ),
                      if (onReset != null && enabledPills.isEmpty)
                        IconButton(
                          constraints: const BoxConstraints.tightFor(width: 32, height: 32),
                          padding: EdgeInsets.zero,
                          iconSize: 17,
                          tooltip: 'Reset filters & sort',
                          icon: const Icon(Symbols.refresh, color: ink),
                          onPressed: () {
                            hapticTap();
                            onReset!();
                          },
                        ),
                    ],
                  ),

                  // Collection / Scope row (Codex: unified inside the one filter menu)
                  if (scopeOptions.isNotEmpty && onSelectScope != null) ...[
                    const SizedBox(height: 8),
                    _sectionLabel('Show', 'pick one · combines with tags & search'),
                    const SizedBox(height: 4),
                    Wrap(
                      spacing: 5,
                      runSpacing: 5,
                      alignment: centered ? WrapAlignment.center : WrapAlignment.start,
                      children: [
                        for (final sc in scopeOptions)
                          _togglePill(
                            icon: sc.icon,
                            label: sc.label,
                            selected: selectedScope == sc.id,
                            showCheck: false,
                            onTap: () => onSelectScope!(sc.id),
                          ),
                      ],
                    ),
                  ],

                  // Multi-select Bird Tags (can combine multiple together!)
                  if (availableTags.isNotEmpty && onToggleTag != null) ...[
                    const SizedBox(height: 8),
                    _sectionLabel('Filter by tags', 'combine multiple'),
                    const SizedBox(height: 4),
                    SizedBox(
                      height: 30,
                      child: SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            for (var i = 0; i < availableTags.length; i++) ...[
                              if (i > 0) const SizedBox(width: 5),
                              _tagChip(availableTags[i]),
                            ],
                          ],
                        ),
                      ),
                    ),
                  ],

                  // Divider between Combinable Filters and Single-Choice Sort
                  Padding(
                    padding: const EdgeInsets.only(top: 8, bottom: 5),
                    child: Divider(height: 1, color: rule.withValues(alpha: 0.45)),
                  ),

                  // Sort By header + direction toggle
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _sectionLabel('Sort by', 'pick one'),
                      const SizedBox(width: 6),
                      InkWell(
                        borderRadius: BorderRadius.circular(10),
                        hoverColor: ink.withValues(alpha: 0.08),
                        onTap: () {
                          hapticTap();
                          onFlipDirection();
                        },
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                ascending ? Symbols.arrow_upward : Symbols.arrow_downward,
                                size: 15,
                                color: ink,
                              ),
                              const SizedBox(width: 3),
                              Text(
                                ascending ? 'Asc' : 'Desc',
                                style: const TextStyle(
                                  fontFamily: caps,
                                  fontSize: 10.5,
                                  letterSpacing: 0.4,
                                  color: ink,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 2),
                  // 2-line sort options (line 2 starts at Wingspan)
                  Wrap(
                    spacing: 2,
                    runSpacing: 2,
                    alignment: centered ? WrapAlignment.center : WrapAlignment.start,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      for (final opt in row1Options) _chip(opt),
                    ],
                  ),
                  if (row2Options.isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Wrap(
                      spacing: 2,
                      runSpacing: 2,
                      alignment: centered ? WrapAlignment.center : WrapAlignment.start,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        for (final opt in row2Options) _chip(opt),
                      ],
                    ),
                  ],
                ],
              ),
            )
          : const SizedBox.shrink(),
    );

    final body = !showTrigger
        ? panel
        : Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: centered ? CrossAxisAlignment.center : CrossAxisAlignment.start,
            children: [
              triggerRow,
              panel,
            ],
          );
    return TapRegion(
      groupId: tapRegionGroupId ?? this,
      onTapOutside: (_) {
        if (open) (onClose ?? onToggleOpen)();
      },
      child: body,
    );
  }

  Widget _sectionLabel(String title, String hint) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          title,
          style: const TextStyle(
            fontFamily: caps,
            fontSize: 10.5,
            letterSpacing: 0.65,
            color: ink,
          ),
        ),
        const SizedBox(width: 6),
        Text(
          hint,
          style: TextStyle(
            fontFamily: serif,
            fontStyle: FontStyle.italic,
            fontSize: 11.5,
            color: sepia.withValues(alpha: 0.85),
          ),
        ),
      ],
    );
  }

  Widget _activePill({
    required String label,
    required IconData icon,
    required VoidCallback onRemove,
    bool frosted = false,
  }) {
    final content = InkWell(
      borderRadius: BorderRadius.circular(11),
      onTap: () {
        hapticTap();
        onRemove();
      },
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3.5),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 12.5, color: frosted ? madder : paper),
            const SizedBox(width: 4),
            Text(
              label,
              style: TextStyle(
                fontFamily: caps,
                fontSize: 10.5,
                letterSpacing: 0.35,
                color: frosted ? ink : paper,
              ),
            ),
            const SizedBox(width: 3),
            Icon(Symbols.close, size: 12.5, color: frosted ? sepia : paper.withValues(alpha: 0.85)),
          ],
        ),
      ),
    );
    if (frosted) {
      return PaperSurface(
        borderRadius: 12,
        opacity: 0.88,
        child: content,
      );
    }
    return Material(
      color: ink,
      borderRadius: BorderRadius.circular(11),
      clipBehavior: Clip.antiAlias,
      child: content,
    );
  }

  Widget _togglePill({
    required IconData icon,
    required String label,
    required bool selected,
    required VoidCallback onTap,
    bool showCheck = true,
  }) {
    return Material(
      color: selected ? ink : paperDeep.withValues(alpha: 0.50),
      borderRadius: BorderRadius.circular(11),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        borderRadius: BorderRadius.circular(11),
        hoverColor: selected ? null : ink.withValues(alpha: 0.08),
        highlightColor: selected ? null : ink.withValues(alpha: 0.12),
        onTap: () {
          hapticTap();
          onTap();
        },
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5.5),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                icon,
                fill: selected ? 1.0 : 0.0,
                size: 14.5,
                color: selected ? paper : ink,
              ),
              const SizedBox(width: 5),
              Text(
                label,
                style: TextStyle(
                  fontFamily: caps,
                  fontSize: 11.5,
                  letterSpacing: 0.35,
                  color: selected ? paper : ink,
                ),
              ),
              if (showCheck && selected) ...[
                const SizedBox(width: 4),
                const Icon(Symbols.check, size: 13, color: paper),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _chip(SortOption opt) {
    final selected = opt.key == sortKey;
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      hoverColor: ink.withValues(alpha: 0.08),
      highlightColor: ink.withValues(alpha: 0.12),
      onTap: () {
        hapticTap();
        if (selected) {
          onFlipDirection();
        } else {
          onSelect(opt.key);
        }
      },
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5.5),
        decoration: selected
            ? const BoxDecoration(
                border: Border(bottom: BorderSide(color: madder, width: 1.8)),
              )
            : null,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(opt.icon, size: 16.5, color: selected ? madder : ink),
            const SizedBox(width: 4.5),
            Text(
              opt.label,
              style: TextStyle(
                fontFamily: caps,
                fontSize: 12,
                letterSpacing: 0.4,
                color: selected ? ink : sepia,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _tagChip(BirdTag tag) {
    final on = selectedTagIds.contains(tag.id);
    return Material(
      color: on ? ink : paperDeep.withValues(alpha: 0.50),
      borderRadius: BorderRadius.circular(11),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        borderRadius: BorderRadius.circular(11),
        hoverColor: on ? null : ink.withValues(alpha: 0.08),
        onTap: () {
          hapticTap();
          onToggleTag!(tag.id);
        },
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4.5),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(tag.icon, size: 13.5, color: on ? paper : ink),
              const SizedBox(width: 4),
              Text(
                tag.label,
                style: TextStyle(
                  fontFamily: caps,
                  fontSize: 11,
                  letterSpacing: 0.35,
                  color: on ? paper : ink,
                ),
              ),
              if (on) ...[
                const SizedBox(width: 4),
                const Icon(Symbols.check, size: 12.5, color: paper),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// Compact borderless search box inside [SpeciesSortBar], scoped per view.
class _FilterSearchField extends StatefulWidget {
  const _FilterSearchField({
    required this.query,
    required this.hint,
    required this.onChanged,
  });

  final String query;
  final String hint;
  final ValueChanged<String> onChanged;

  @override
  State<_FilterSearchField> createState() => _FilterSearchFieldState();
}

class _FilterSearchFieldState extends State<_FilterSearchField> {
  late final TextEditingController _ctrl = TextEditingController(text: widget.query);

  @override
  void didUpdateWidget(_FilterSearchField old) {
    super.didUpdateWidget(old);
    if (widget.query != _ctrl.text) {
      _ctrl.value = TextEditingValue(
        text: widget.query,
        selection: TextSelection.collapsed(offset: widget.query.length),
      );
    }
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 32,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      decoration: BoxDecoration(
        color: paperDeep.withValues(alpha: 0.50),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        children: [
          const Icon(Symbols.search, size: 16.5, color: ink),
          const SizedBox(width: 6),
          Expanded(
            child: TextField(
              controller: _ctrl,
              onChanged: widget.onChanged,
              style: const TextStyle(fontFamily: serif, fontSize: 13.5, color: ink, height: 1.2),
              decoration: InputDecoration(
                isDense: true,
                border: InputBorder.none,
                contentPadding: EdgeInsets.zero,
                hintText: widget.hint,
                hintStyle: TextStyle(
                  fontFamily: serif,
                  fontStyle: FontStyle.italic,
                  fontSize: 13,
                  color: sepia.withValues(alpha: 0.78),
                ),
              ),
            ),
          ),
          if (widget.query.isNotEmpty)
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () {
                hapticTap();
                _ctrl.clear();
                widget.onChanged('');
              },
              child: const Padding(
                padding: EdgeInsets.only(left: 4),
                child: Icon(Symbols.close, size: 15.5, color: ink),
              ),
            ),
        ],
      ),
    );
  }
}
