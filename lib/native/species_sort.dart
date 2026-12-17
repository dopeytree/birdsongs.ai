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
  SortOption('visits', 'Visits', Symbols.repeat, defaultAsc: false),
  SortOption('calls', 'Calls', Symbols.graphic_eq, defaultAsc: false),
  SortOption('recent', 'Latest', Symbols.schedule, defaultAsc: false),
  SortOption('family', 'Species', Symbols.workspaces, defaultAsc: true),
  SortOption('name', 'Name', Symbols.sort_by_alpha, defaultAsc: true),
  SortOption('wingspan', 'Wingspan', Symbols.arrow_range, defaultAsc: false),
  SortOption('weight', 'Weight', Symbols.scale, defaultAsc: false),
  SortOption('rare', 'Rarity', Symbols.diamond, defaultAsc: true),
  SortOption('active', 'Active', Symbols.wb_twilight, defaultAsc: true),
  SortOption('likely', 'Likely', Symbols.visibility, defaultAsc: false),
  SortOption('region', 'Region', Symbols.public, defaultAsc: true),
  SortOption('colour', 'Colour', Symbols.palette, defaultAsc: true),
  SortOption('artist', 'Artist', Symbols.brush, defaultAsc: true),
];

/// One-tap filter + sort preset shown in [SpeciesSortBar].
class FilterPreset {
  const FilterPreset({
    required this.id,
    required this.label,
    required this.countBy,
    required this.sortKey,
    required this.ascending,
    this.tagIds = const {},
    this.icon,
    this.speciesTagId,
  });

  final String id;
  final String label;
  final String countBy;
  final String sortKey;
  final bool ascending;
  final Set<String> tagIds;
  final IconData? icon;
  final String? speciesTagId;
}

/// Extract a clean sortable artist / illustrator name from a plate's credit.
/// Returns '' when no artist is known (so unattributed plates sort to the end).
String artistOfPlate(PlateArt? art) {
  if (art == null) return '';
  final raw = art.credit.trim().replaceFirst(RegExp(r'^After\s+'), '');
  if (raw.isEmpty) return '';
  if (raw.contains('→')) {
    final last = raw.split('→').last.trim();
    if (last.isEmpty) return '';
    return last.replaceFirst(RegExp(r'^The\s+', caseSensitive: false), '');
  }
  if (raw.startsWith(PlateLibrary.bundledBatAuthor)) {
    return PlateLibrary.bundledBatAuthor;
  }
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
    this.countBy,
    this.onSelectCountBy,
    this.presets = const [],
    this.onTogglePreset,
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
    this.modal = false,
    this.modalTitle,
    this.adaptiveTrigger = false,
    this.tapRegionGroupId,
    this.extraTriggerAction,
  });

  final bool open;
  final String sortKey;
  final bool ascending;
  final VoidCallback onToggleOpen;
  final VoidCallback? onClose;
  final ValueChanged<String> onSelect;
  final VoidCallback onFlipDirection;
  final VoidCallback? onReset;

  /// Primary counting mode pill toggle (`'visits'` or `'calls'`), decoupled
  /// from sort order for Index of Species.
  final String? countBy;
  final ValueChanged<String>? onSelectCountBy;

  /// One-tap smart filter/sort presets shown near the top of the panel.
  final List<FilterPreset> presets;
  final ValueChanged<FilterPreset>? onTogglePreset;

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

  /// When true, renders as a centred modal sheet with a title & close button,
  /// relying on the parent backdrop overlay for outside-tap dismissal.
  final bool modal;

  /// Optional heading shown at the top when [modal] is true.
  final String? modalTitle;

  /// When true, applies GPU difference inversion to the filter trigger & count
  /// so they stay crisp over dark bird artwork.
  final bool adaptiveTrigger;

  /// Shared [TapRegion] group id so tapping outside both trigger & panel
  /// dismisses the filter panel cleanly.
  final Object? tapRegionGroupId;

  /// Optional extra icon action placed directly beside the filter trigger button.
  final Widget? extraTriggerAction;

  List<({String label, IconData icon, VoidCallback onRemove, BirdTag? tag})> _enabledPills() {
    final pills = <({String label, IconData icon, VoidCallback onRemove, BirdTag? tag})>[];
    // 1. Non-default scope
    if (scopeOptions.isNotEmpty && selectedScope != null && onSelectScope != null) {
      final def = scopeOptions.firstWhere((o) => o.isDefault, orElse: () => scopeOptions.first);
      final cur = scopeOptions.where((o) => o.id == selectedScope).firstOrNull;
      if (cur != null && cur.id != def.id) {
        pills.add((
          label: cur.label,
          icon: cur.icon,
          onRemove: () => onSelectScope!(def.id),
          tag: null,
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
            tag: tag,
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
        tag: null,
      ));
    }
    // 4. Labels enabled
    if (showLabels == true && onToggleLabels != null) {
      pills.add((
        label: 'Labels',
        icon: Symbols.label,
        onRemove: onToggleLabels!,
        tag: null,
      ));
    }
    return pills;
  }

  @override
  Widget build(BuildContext context) {
    final visibleOptions = [
      for (final o in speciesSortOptions)
        if ((o.key != 'likely' || showLikely || sortKey == 'likely') &&
            (countBy == null ||
                (countBy == 'visits' && o.key != 'calls') ||
                (countBy == 'calls' && o.key != 'visits')))
          o,
    ];
    final activeSort = visibleOptions.firstWhere(
      (o) => o.key == sortKey,
      orElse: () => visibleOptions.first,
    );
    const highlightKeys = {'wingspan', 'weight', 'rare'};
    final mainSortOptions = [
      for (final o in visibleOptions)
        if (!highlightKeys.contains(o.key)) o,
    ];
    final highlightSortOptions = [
      for (final o in visibleOptions)
        if (highlightKeys.contains(o.key)) o,
    ];
    final enabledPills = _enabledPills();
    final hasActiveFilter = enabledPills.isNotEmpty;

    final triggerIcon = Icon(
      open ? Symbols.close : (hasActiveFilter ? Symbols.filter_alt : Symbols.filter_list),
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
        if (extraTriggerAction != null) ...[
          const SizedBox(width: 2),
          extraTriggerAction!,
        ],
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
                      tag: enabledPills[i].tag,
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

    final conservationTags = [
      for (final t in availableTags)
        if (t.id == 'bocc_red' || t.id == 'bocc_amber') t,
    ];
    final scopeIds = {for (final s in scopeOptions) s.id};
    final contextTags = [
      for (final t in availableTags)
        if (t.isContext &&
            t.id != 'bocc_red' &&
            t.id != 'bocc_amber' &&
            !(t.id == 'likely' && scopeIds.contains('likely')) &&
            !(t.id == 'heard' && scopeIds.contains('heard')))
          t,
    ];
    final groupTags = [
      for (final t in availableTags)
        if (!t.isContext) t,
    ];
    final hasCustomSection =
        onSearchChanged != null || (scopeOptions.isNotEmpty && onSelectScope != null);
    final hasLabelsToggle = showLabels != null && onToggleLabels != null;

    final panel = AnimatedSize(
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
      alignment: centered ? Alignment.topCenter : Alignment.topLeft,
      child: open
          ? PaperSurface(
              margin: modal ? EdgeInsets.zero : const EdgeInsets.only(top: 4),
              padding: EdgeInsets.fromLTRB(modal ? 14 : 11, modal ? 11 : 9, modal ? 14 : 11, modal ? 12 : 9),
              borderRadius: 16,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: centered ? CrossAxisAlignment.center : CrossAxisAlignment.start,
                children: [
                  if (modal) ...[
                    Row(
                      children: [
                        Text(
                          modalTitle ?? 'Filters',
                          style: const TextStyle(
                            fontFamily: caps,
                            fontSize: 15.5,
                            fontWeight: FontWeight.w600,
                            letterSpacing: 0.9,
                            color: ink,
                          ),
                        ),
                        if ((countBy != null && onSelectCountBy != null) || hasLabelsToggle) ...[
                          const SizedBox(width: 12),
                          Expanded(
                            child: Wrap(
                              spacing: 8,
                              runSpacing: 6,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                if (countBy != null && onSelectCountBy != null)
                                  _countToggle(countBy!, onSelectCountBy!),
                                if (hasLabelsToggle)
                                  _togglePill(
                                    icon: Symbols.label,
                                    label: 'Labels',
                                    selected: showLabels!,
                                    onTap: onToggleLabels!,
                                  ),
                              ],
                            ),
                          ),
                        ] else
                          const Spacer(),
                        IconButton(
                          constraints: const BoxConstraints.tightFor(width: 32, height: 32),
                          padding: EdgeInsets.zero,
                          iconSize: 18,
                          tooltip: 'Close',
                          icon: const Icon(Symbols.close, color: ink),
                          onPressed: () {
                            hapticTap();
                            (onClose ?? onToggleOpen)();
                          },
                        ),
                      ],
                    ),
                    Padding(
                      padding: const EdgeInsets.only(top: 4, bottom: 7),
                      child: Divider(height: 1, color: rule.withValues(alpha: 0.45)),
                    ),
                  ],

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
                            fontSize: 12.0,
                            fontWeight: FontWeight.w600,
                            letterSpacing: 0.6,
                            color: madder,
                          ),
                        ),
                        for (final p in enabledPills)
                          _activePill(label: p.label, icon: p.icon, onRemove: p.onRemove, tag: p.tag),
                      ],
                    ),
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 7),
                      child: Divider(height: 1, color: rule.withValues(alpha: 0.45)),
                    ),
                  ],

                  if (!modal && ((countBy != null && onSelectCountBy != null) || hasLabelsToggle)) ...[
                    Row(
                      children: [
                        if (countBy != null && onSelectCountBy != null) ...[
                          const Text(
                            'Count',
                            style: TextStyle(
                              fontFamily: caps,
                              fontSize: 13.0,
                              fontWeight: FontWeight.w600,
                              letterSpacing: 0.7,
                              color: ink,
                            ),
                          ),
                          const SizedBox(width: 10),
                        ],
                        Expanded(
                          child: Wrap(
                            spacing: 8,
                            runSpacing: 6,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              if (countBy != null && onSelectCountBy != null)
                                _countToggle(countBy!, onSelectCountBy!),
                              if (hasLabelsToggle)
                                _togglePill(
                                  icon: Symbols.label,
                                  label: 'Labels',
                                  selected: showLabels!,
                                  onTap: onToggleLabels!,
                                ),
                            ],
                          ),
                        ),
                        if (countBy != null && onSelectCountBy != null) ...[
                          const SizedBox(width: 10),
                          Text(
                            'index figures',
                            textAlign: TextAlign.right,
                            style: TextStyle(
                              fontFamily: serif,
                              fontStyle: FontStyle.italic,
                              fontSize: 12.5,
                              color: sepia.withValues(alpha: 0.88),
                            ),
                          ),
                        ],
                      ],
                    ),
                    Padding(
                      padding: const EdgeInsets.only(top: 8, bottom: 7),
                      child: Divider(height: 1, color: rule.withValues(alpha: 0.45)),
                    ),
                  ],

                  // Quick Presets (combinable one-tap views)
                  if (presets.isNotEmpty && onTogglePreset != null) ...[
                    _sectionLabel('Presets', 'tap to toggle'),
                    const SizedBox(height: 5),
                    Wrap(
                      spacing: 5,
                      runSpacing: 5,
                      alignment: centered ? WrapAlignment.center : WrapAlignment.start,
                      children: [
                        for (final preset in presets)
                          _presetChip(
                            preset,
                            selected: (countBy ?? preset.countBy) == preset.countBy &&
                                sortKey == preset.sortKey &&
                                ascending == preset.ascending &&
                                selectedTagIds.length == preset.tagIds.length &&
                                selectedTagIds.containsAll(preset.tagIds),
                          ),
                      ],
                    ),
                    Padding(
                      padding: const EdgeInsets.only(top: 8, bottom: 6),
                      child: Divider(height: 1, color: rule.withValues(alpha: 0.45)),
                    ),
                  ],

                  // 1. Sort By (at the top) + direction toggle
                  Row(
                    children: [
                      const Text(
                        'Sort by',
                        style: TextStyle(
                          fontFamily: caps,
                          fontSize: 13.0,
                          fontWeight: FontWeight.w600,
                          letterSpacing: 0.7,
                          color: ink,
                        ),
                      ),
                      const SizedBox(width: 8),
                      InkWell(
                        borderRadius: BorderRadius.circular(10),
                        hoverColor: ink.withValues(alpha: 0.08),
                        onTap: () {
                          hapticTap();
                          onFlipDirection();
                        },
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                ascending ? Symbols.arrow_upward : Symbols.arrow_downward,
                                size: 16,
                                color: ink,
                              ),
                              const SizedBox(width: 3),
                              Text(
                                ascending ? 'Asc' : 'Desc',
                                style: const TextStyle(
                                  fontFamily: caps,
                                  fontSize: 12.0,
                                  fontWeight: FontWeight.w600,
                                  letterSpacing: 0.4,
                                  color: ink,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'pick one',
                          textAlign: TextAlign.right,
                          style: TextStyle(
                            fontFamily: serif,
                            fontStyle: FontStyle.italic,
                            fontSize: 12.5,
                            color: sepia.withValues(alpha: 0.88),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 2),
                  Wrap(
                    spacing: 2,
                    runSpacing: 2,
                    alignment: centered ? WrapAlignment.center : WrapAlignment.start,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      for (final opt in mainSortOptions) _chip(opt),
                    ],
                  ),

                  // 2. Conservation / Rarity filters (UK BoCC5 tiers present in this view)
                  if (conservationTags.isNotEmpty && onToggleTag != null) ...[
                    Padding(
                      padding: const EdgeInsets.only(top: 8, bottom: 6),
                      child: Divider(height: 1, color: rule.withValues(alpha: 0.45)),
                    ),
                    _sectionLabel('Conservation status', 'Red & Amber list (UK BoCC5)'),
                    const SizedBox(height: 5),
                    Wrap(
                      spacing: 5,
                      runSpacing: 5,
                      alignment: centered ? WrapAlignment.center : WrapAlignment.start,
                      children: [
                        for (final t in conservationTags) _tagChip(t),
                      ],
                    ),
                  ],

                  // 3. Highlights: Wingspan, Weight, Rarity & Nocturnal
                  if (highlightSortOptions.isNotEmpty || (contextTags.isNotEmpty && onToggleTag != null)) ...[
                    Padding(
                      padding: const EdgeInsets.only(top: 8, bottom: 6),
                      child: Divider(height: 1, color: rule.withValues(alpha: 0.45)),
                    ),
                    _sectionLabel('Highlights', 'favourites, traits & nocturnal'),
                    const SizedBox(height: 5),
                    Wrap(
                      spacing: 5,
                      runSpacing: 5,
                      alignment: centered ? WrapAlignment.center : WrapAlignment.start,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        for (final opt in highlightSortOptions) _chip(opt),
                        if (onToggleTag != null)
                          for (final t in contextTags) _tagChip(t),
                      ],
                    ),
                  ],

                  // 4. Species types (wrapped cleanly, showing only types present in this session)
                  if (groupTags.isNotEmpty && onToggleTag != null) ...[
                    Padding(
                      padding: const EdgeInsets.only(top: 8, bottom: 6),
                      child: Divider(height: 1, color: rule.withValues(alpha: 0.45)),
                    ),
                    _sectionLabel('Species types', 'in this view'),
                    const SizedBox(height: 5),
                    Wrap(
                      spacing: 5,
                      runSpacing: 5,
                      alignment: centered ? WrapAlignment.center : WrapAlignment.start,
                      children: [
                        for (final t in groupTags) _tagChip(t),
                      ],
                    ),
                  ],

                  // 5. Custom: Search, Scope (always at the bottom)
                  if (hasCustomSection) ...[
                    Padding(
                      padding: const EdgeInsets.only(top: 8, bottom: 6),
                      child: Divider(height: 1, color: rule.withValues(alpha: 0.45)),
                    ),
                    _sectionLabel(
                      'Custom',
                      scopeOptions.isNotEmpty && onSelectScope != null
                          ? 'search & view'
                          : 'search',
                    ),
                    const SizedBox(height: 5),
                    if (onSearchChanged != null)
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 280),
                        child: _FilterSearchField(
                          query: searchQuery,
                          hint: searchHint,
                          onChanged: onSearchChanged!,
                        ),
                      ),
                    if (scopeOptions.isNotEmpty && onSelectScope != null) ...[
                      if (onSearchChanged != null) const SizedBox(height: 7),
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
                  ],

                  if (onReset != null) ...[
                    const SizedBox(height: 6),
                    Align(
                      alignment: Alignment.centerRight,
                      child: IconButton(
                        constraints: const BoxConstraints.tightFor(width: 32, height: 32),
                        padding: EdgeInsets.zero,
                        iconSize: 18,
                        tooltip: 'Reset all',
                        icon: const Icon(Symbols.refresh, color: ink),
                        onPressed: () {
                          hapticTap();
                          onReset!();
                        },
                      ),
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
    if (modal) return body;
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
      children: [
        Text(
          title,
          style: const TextStyle(
            fontFamily: caps,
            fontSize: 13.0,
            fontWeight: FontWeight.w600,
            letterSpacing: 0.7,
            color: ink,
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Text(
            hint,
            textAlign: TextAlign.right,
            style: TextStyle(
              fontFamily: serif,
              fontStyle: FontStyle.italic,
              fontSize: 12.5,
              color: sepia.withValues(alpha: 0.88),
            ),
          ),
        ),
      ],
    );
  }

  Widget _countToggle(String current, ValueChanged<String> onSelect) {
    Widget half(String id, String label, IconData icon, BorderRadius radius) {
      final selected = current == id;
      return Material(
        color: selected ? ink : Colors.transparent,
        borderRadius: radius,
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () {
            if (selected) return;
            hapticTap();
            onSelect(id);
          },
          hoverColor: ink.withValues(alpha: 0.08),
          highlightColor: ink.withValues(alpha: 0.12),
          child: SizedBox(
            height: 28,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 11),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(icon, size: 15, color: selected ? paper : ink.withValues(alpha: 0.65)),
                  const SizedBox(width: 5),
                  Text(
                    label,
                    style: TextStyle(
                      fontFamily: caps,
                      fontSize: 12.0,
                      letterSpacing: 0.45,
                      color: selected ? paper : ink.withValues(alpha: 0.65),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    return Container(
      decoration: BoxDecoration(
        color: paper.withValues(alpha: 0.85),
        border: Border.all(color: ink.withValues(alpha: 0.45)),
        borderRadius: BorderRadius.circular(15),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          half('visits', 'Visits', Symbols.repeat, const BorderRadius.horizontal(left: Radius.circular(14))),
          half('calls', 'Calls', Symbols.graphic_eq, const BorderRadius.horizontal(right: Radius.circular(14))),
        ],
      ),
    );
  }

  Widget _presetChip(FilterPreset preset, {required bool selected}) {
    final fg = selected ? paper : ink;
    final speciesTag = birdTagById(preset.speciesTagId);
    return Tooltip(
      message: preset.label,
      child: Semantics(
        label: preset.label,
        button: true,
        selected: selected,
        child: Material(
          color: selected ? ink : paperDeep.withValues(alpha: 0.55),
          borderRadius: BorderRadius.circular(12),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            borderRadius: BorderRadius.circular(12),
            hoverColor: selected ? null : ink.withValues(alpha: 0.08),
            onTap: () {
              hapticTap();
              onTogglePreset!(preset);
            },
            child: Container(
              width: 44,
              height: 36,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(12),
                border: selected ? null : Border.all(color: rule.withValues(alpha: 0.45), width: 0.8),
              ),
              child: speciesTag != null
                  ? BirdTagIcon(tag: speciesTag, size: 22, color: fg)
                  : Icon(preset.icon ?? Symbols.tune, size: 19, color: fg),
            ),
          ),
        ),
      ),
    );
  }

  Widget _activePill({
    required String label,
    required IconData icon,
    required VoidCallback onRemove,
    BirdTag? tag,
    bool frosted = false,
  }) {
    final iconColor = frosted ? ink : paper;
    final content = InkWell(
      borderRadius: BorderRadius.circular(11),
      onTap: () {
        hapticTap();
        onRemove();
      },
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (tag != null)
              BirdTagIcon(
                tag: tag,
                size: tag.isContext ? 13.5 : 15.5,
                color: iconColor,
                fill: tag.id == 'starred' ? 1.0 : 0.0,
              )
            else
              Icon(icon, size: 13.5, color: iconColor),
            if (tag?.id != 'starred') ...[
              const SizedBox(width: 4.5),
              Text(
                label,
                style: TextStyle(
                  fontFamily: caps,
                  fontSize: 11.5,
                  letterSpacing: 0.35,
                  color: frosted ? ink : paper,
                ),
              ),
            ],
            const SizedBox(width: 3.5),
            Icon(Symbols.close, size: 13.5, color: frosted ? sepia : paper.withValues(alpha: 0.85)),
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
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                icon,
                fill: selected ? 1.0 : 0.0,
                size: 15.5,
                color: selected ? paper : ink,
              ),
              const SizedBox(width: 5.5),
              Text(
                label,
                style: TextStyle(
                  fontFamily: caps,
                  fontSize: 12.5,
                  letterSpacing: 0.35,
                  color: selected ? paper : ink,
                ),
              ),
              if (showCheck && selected) ...[
                const SizedBox(width: 4),
                const Icon(Symbols.check, size: 14, color: paper),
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
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
        decoration: selected
            ? const BoxDecoration(
                border: Border(bottom: BorderSide(color: madder, width: 1.8)),
              )
            : null,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(opt.icon, size: 17.5, color: ink),
            const SizedBox(width: 5),
            Text(
              opt.label,
              style: TextStyle(
                fontFamily: caps,
                fontSize: 13.0,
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
    final iconOnly = tag.id == 'starred';
    return Tooltip(
      message: tag.label,
      child: Material(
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
            padding: EdgeInsets.symmetric(horizontal: iconOnly ? 10 : 9.5, vertical: 5.5),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                BirdTagIcon(
                  tag: tag,
                  size: tag.isContext ? 15.5 : 18.0,
                  color: on ? paper : ink,
                  fill: iconOnly && on ? 1.0 : 0.0,
                ),
                if (!iconOnly) ...[
                  const SizedBox(width: 5),
                  Text(
                    tag.label,
                    style: TextStyle(
                      fontFamily: caps,
                      fontSize: 12.5,
                      letterSpacing: 0.35,
                      color: on ? paper : ink,
                    ),
                  ),
                  if (on) ...[
                    const SizedBox(width: 4.5),
                    const Icon(Symbols.check, size: 14, color: paper),
                  ],
                ],
              ],
            ),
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
