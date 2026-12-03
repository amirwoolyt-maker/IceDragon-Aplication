import 'dart:async';

import 'package:flutter/material.dart';

import '../../platform/app_hub_platform.dart';
import '../../theme/hub_theme.dart';
import '../hub_controller.dart';
import '../hub_models.dart';
import '../hub_strings.dart';
import 'app_compare_page.dart';
import 'app_profile_page.dart';
import 'hub_widgets.dart';
import 'storage_cleaner_page.dart';

/// Installed Apps Manager (#1, #2, #4, #5, #6, #7, #11, #13).
class AppsManagerPage extends StatefulWidget {
  const AppsManagerPage({
    super.key,
    required this.hub,
    this.onOpenSettings,
  });

  final HubController hub;
  final VoidCallback? onOpenSettings;

  @override
  State<AppsManagerPage> createState() => _AppsManagerPageState();
}

class _AppsManagerPageState extends State<AppsManagerPage> {
  final _searchCtrl = TextEditingController();
  String _query = '';
  String _selectedCategory = 'all';
  AppSortMode _sortMode = AppSortMode.nameAsc;
  bool _showSystem = false;
  bool _updatesOnly = false;
  bool _multiSelect = false;
  final Set<String> _selected = {};

  @override
  void initState() {
    super.initState();
    unawaited(
      widget.hub.ensureLoaded().then((_) {
        if (mounted) {
          setState(() {
            _sortMode = widget.hub.repo.defaultSortMode;
          });
        }
      }),
    );
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  List<InstalledAppDetail> _filteredApps(
    HubController hub,
    HubStrings s,
    Set<String> updatePkgs,
  ) {
    final q = _query.trim().toLowerCase();
    final catMap = {for (final c in hub.repo.categories) c.id: c};
    final list = [
      for (final app in hub.installedApps)
        if ((_showSystem || !app.system) &&
            (!_updatesOnly || updatePkgs.contains(app.package)) &&
            (_selectedCategory == 'all' ||
                hub.categoriesForApp(app).contains(_selectedCategory)) &&
            (q.isEmpty ||
                app.label.toLowerCase().contains(q) ||
                app.package.toLowerCase().contains(q) ||
                hub.categoriesForApp(app).any((cid) {
                  final cat = catMap[cid];
                  if (cat == null) return false;
                  return cat.nameEn.toLowerCase().contains(q) ||
                      cat.nameFa.toLowerCase().contains(q);
                })))
          app,
    ];

    switch (_sortMode) {
      case AppSortMode.nameAsc:
        list.sort(
          (a, b) => a.label.toLowerCase().compareTo(b.label.toLowerCase()),
        );
      case AppSortMode.nameDesc:
        list.sort(
          (a, b) => b.label.toLowerCase().compareTo(a.label.toLowerCase()),
        );
      case AppSortMode.sizeDesc:
        list.sort((a, b) => b.totalBytes.compareTo(a.totalBytes));
      case AppSortMode.sizeAsc:
        list.sort((a, b) => a.totalBytes.compareTo(b.totalBytes));
      case AppSortMode.updateDesc:
        list.sort((a, b) => b.lastUpdateTime.compareTo(a.lastUpdateTime));
      case AppSortMode.installDesc:
        list.sort((a, b) => b.firstInstallTime.compareTo(a.firstInstallTime));
      case AppSortMode.installAsc:
        list.sort((a, b) => a.firstInstallTime.compareTo(b.firstInstallTime));
    }
    return list;
  }

  Future<void> _batchUninstall(
    HubStrings s,
    List<InstalledAppDetail> visible,
  ) async {
    final targets = [
      for (final a in visible)
        if (_selected.contains(a.package) && !a.system) a,
    ];
    final removedPkgs = <String>[];
    final removedLabels = <String>[];
    for (final app in targets) {
      if (!mounted) return;
      final removed = await widget.hub.platform.uninstallApp(app.package);
      if (removed) {
        removedPkgs.add(app.package);
        removedLabels.add(app.label);
      }
    }
    if (!mounted) return;
    setState(() {
      _selected.clear();
      _multiSelect = false;
    });
    await widget.hub.refreshInstalledApps();
    if (!mounted) return;
    if (targets.isNotEmpty) {
      final messenger = ScaffoldMessenger.maybeOf(context);
      messenger?.hideCurrentSnackBar();
      messenger?.showSnackBar(
        SnackBar(
          content: Text(
            removedPkgs.isEmpty
                ? s.uninstallCanceled
                : s.uninstallBatchResult(removedPkgs.length, targets.length),
          ),
          behavior: SnackBarBehavior.floating,
        ),
      );
      if (removedPkgs.isNotEmpty) {
        await _checkAndCleanResiduals(
          s,
          packages: removedPkgs,
          labels: removedLabels,
        );
      }
    }
  }

  Future<void> _checkAndCleanResiduals(
    HubStrings s, {
    List<String> packages = const [],
    List<String> labels = const [],
    bool showEmptyMessage = false,
  }) async {
    final res = await AppHubPlatformChannel.findResidualFiles(
      packages: packages,
      labels: labels,
    );
    if (!mounted) return;
    final rawItems = (res['items'] as List<Object?>?) ?? const [];
    final items = rawItems.whereType<Map<Object?, Object?>>().toList();
    final hasAllFiles = res['hasAllFilesAccess'] == true;
    if (items.isEmpty) {
      if (showEmptyMessage) {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          SnackBar(
            content: Text(
              s.tr(
                'No leftover cache or residual folders found.',
                'فایل یا کش باقی‌مانده‌ای از برنامه‌های حذف‌شده پیدا نشد.',
              ),
            ),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
      return;
    }

    final selectedPaths = <String>{
      for (final item in items)
        if ('${item['path'] ?? ''}'.isNotEmpty) '${item['path']}',
    };

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlgState) {
          final totalSelectedBytes = items
              .where((i) => selectedPaths.contains('${i['path'] ?? ''}'))
              .fold<int>(
                0,
                (sum, i) => sum + ((i['sizeBytes'] as num?)?.toInt() ?? 0),
              );
          return AlertDialog(
            title: Text(
              s.tr(
                'Leftover Cache & Residual Files (${items.length})',
                'فایل‌ها و کش‌های باقی‌مانده (${items.length})',
              ),
            ),
            content: SizedBox(
              width: double.maxFinite,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (!hasAllFiles)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 10),
                        child: OutlinedButton.icon(
                          onPressed: () async {
                            await AppHubPlatformChannel.openAllFilesAccess();
                          },
                          icon: const Icon(Icons.folder_open_rounded, size: 17),
                          label: Text(
                            s.tr(
                              'Grant All Files Access to auto-delete',
                              'برای حذف خودکار مجوز دسترسی به فایل‌ها را بدهید',
                            ),
                          ),
                        ),
                      ),
                    for (final item in items) ...[
                      CheckboxListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        value: selectedPaths.contains('${item['path'] ?? ''}'),
                        onChanged: (v) => setDlgState(() {
                          final p = '${item['path'] ?? ''}';
                          if (v == true) {
                            selectedPaths.add(p);
                          } else {
                            selectedPaths.remove(p);
                          }
                        }),
                        title: Text(
                          '${item['area'] ?? ''}/${item['name'] ?? ''}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontWeight: FontWeight.w700),
                        ),
                        subtitle: Text(
                          '${formatStorageBytes((item['sizeBytes'] as num?)?.toInt() ?? 0)} · ${item['path'] ?? ''}',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 11),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(),
                child: Text(s.cancel),
              ),
              FilledButton.icon(
                onPressed: selectedPaths.isEmpty
                    ? null
                    : () async {
                        final messenger = ScaffoldMessenger.maybeOf(context);
                        final resDel =
                            await AppHubPlatformChannel.deleteResidualPaths(
                              selectedPaths.toList(),
                            );
                        if (!ctx.mounted) return;
                        Navigator.of(ctx).pop();
                        final delCount =
                            (resDel['deletedCount'] as num?)?.toInt() ?? 0;
                        final freed =
                            (resDel['freedBytes'] as num?)?.toInt() ?? 0;
                        final failed =
                            (resDel['failedPaths'] as List<Object?>?)?.length ??
                            0;
                        messenger?.showSnackBar(
                          SnackBar(
                            content: Text(
                              failed > 0 && delCount == 0
                                  ? s.tr(
                                      'Android blocked direct deletion — grant All Files Access or delete listed paths manually.',
                                      'اندروید اجازه حذف مستقیم نداد؛ دسترسی فایل‌ها را بدهید یا مسیرهای نمایش‌داده‌شده را دستی پاک کنید.',
                                    )
                                  : s.tr(
                                      'Cleaned $delCount residual folders (${formatStorageBytes(freed)})',
                                      '$delCount پوشه باقی‌مانده پاک شد (${formatStorageBytes(freed)})',
                                    ),
                            ),
                            behavior: SnackBarBehavior.floating,
                          ),
                        );
                      },
                icon: const Icon(Icons.cleaning_services_rounded, size: 17),
                label: Text(
                  s.tr(
                    'Clean (${formatStorageBytes(totalSelectedBytes)})',
                    'پاکسازی (${formatStorageBytes(totalSelectedBytes)})',
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  void _compareSelected(HubStrings s, List<InstalledAppDetail> visible) {
    final chosen = [
      for (final a in visible)
        if (_selected.contains(a.package)) a,
    ];
    if (chosen.length != 2) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(
          content: Text(s.pickTwoToCompare),
          behavior: SnackBarBehavior.floating,
        ),
      );
      return;
    }
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => AppComparePage(
          hub: widget.hub,
          initialA: CompareTarget(
            packageName: chosen[0].package,
            installed: chosen[0],
          ),
          initialB: CompareTarget(
            packageName: chosen[1].package,
            installed: chosen[1],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = HubStrings.of(context);
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;

    return ListenableBuilder(
      listenable: widget.hub,
      builder: (context, _) {
        final hub = widget.hub;
        final updatePkgs = hub.updateAvailablePackages;
        final visible = _filteredApps(hub, s, updatePkgs);
        final catMap = {for (final c in hub.repo.categories) c.id: c};

        return IceDragonBackdrop(
          child: Scaffold(
            backgroundColor: Colors.transparent,
            appBar: AppBar(
              title: _multiSelect
                  ? Text(s.selectedCount(_selected.length))
                  : Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          width: 32,
                          height: 32,
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(
                              color: DarkGlassPalette.cyan.withValues(alpha: 0.45),
                            ),
                            boxShadow: [
                              BoxShadow(
                                color: DarkGlassPalette.cyan.withValues(alpha: 0.2),
                                blurRadius: 8,
                              ),
                            ],
                          ),
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(9),
                            child: Image.asset(
                              'assets/omnix_logo.png',
                              fit: BoxFit.cover,
                              errorBuilder: (_, _, _) => const Icon(
                                Icons.bolt_rounded,
                                size: 18,
                                color: DarkGlassPalette.cyan,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 9),
                        Text(
                          s.appTitle,
                          style: theme.textTheme.titleLarge?.copyWith(
                            fontWeight: FontWeight.w900,
                            letterSpacing: 0.3,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: DarkGlassPalette.cyan.withValues(alpha: 0.14),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Text(
                            '${visible.length}',
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: DarkGlassPalette.cyan,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ),
                      ],
                    ),
              actions: [
              IconButton(
                tooltip: s.tr('Phone Speed Boost', 'اسپید بوست گوشی'),
                onPressed: () => showPhoneSpeedBoostDialog(context, hub),
                icon: const Icon(
                  Icons.rocket_launch_rounded,
                  color: DarkGlassPalette.cyan,
                ),
              ),
              IconButton(
                tooltip: s.multiSelect,
                onPressed: () => setState(() {
                  _multiSelect = !_multiSelect;
                  if (!_multiSelect) _selected.clear();
                }),
                icon: Icon(
                  _multiSelect
                      ? Icons.check_box_rounded
                      : Icons.check_box_outlined,
                ),
              ),
              if (widget.onOpenSettings != null)
                IconButton(
                  tooltip: s.navSettings,
                  onPressed: widget.onOpenSettings,
                  icon: const Icon(Icons.settings_outlined),
                ),
              PopupMenuButton<String>(
                tooltip: s.tr('More options', 'گزینه‌های بیشتر'),
                onSelected: (value) async {
                  if (value == 'system') {
                    final next = !_showSystem;
                    setState(() => _showSystem = next);
                    final count = hub.installedApps
                        .where((a) => next || !a.system)
                        .length;
                    if (!context.mounted) return;
                    ScaffoldMessenger.maybeOf(context)?.hideCurrentSnackBar();
                    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
                      SnackBar(
                        content: Text(
                          next
                              ? s.tr(
                                  'System apps shown ($count total apps)',
                                  'برنامه‌های سیستمی فعال شد (تعداد کل: $count برنامه)',
                                )
                              : s.tr(
                                  'System apps hidden ($count user apps)',
                                  'برنامه‌های سیستمی مخفی شد ($count برنامه کاربری)',
                                ),
                        ),
                        behavior: SnackBarBehavior.floating,
                      ),
                    );
                  } else if (value == 'scan_updates' && !hub.scanningUpdates) {
                    final found = await hub.scanUpdates(
                      hl: s.isFa ? 'fa' : 'en',
                    );
                    if (!context.mounted) return;
                    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
                      SnackBar(
                        content: Text(s.updatesFoundCount(found.length)),
                        behavior: SnackBarBehavior.floating,
                      ),
                    );
                  } else if (value == 'new_cat') {
                    showCreateCategoryDialog(context, hub);
                  } else if (value == 'storage') {
                    Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => StorageCleanerPage(hub: hub),
                      ),
                    );
                  } else if (value == 'residuals') {
                    await _checkAndCleanResiduals(s, showEmptyMessage: true);
                  } else if (value == 'categorize' && !hub.categorizing) {
                    final count = await hub.autoCategorizeFromStores(
                      hl: s.isFa ? 'fa' : 'en',
                    );
                    if (!context.mounted) return;
                    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
                      SnackBar(
                        content: Text(s.autoCategorizedDone(count)),
                        behavior: SnackBarBehavior.floating,
                      ),
                    );
                  } else if (value == 'refresh') {
                    await hub.refreshInstalledApps();
                    if (!context.mounted) return;
                    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
                      SnackBar(
                        content: Text(
                          s.tr(
                            'Reloaded ${hub.installedApps.length} installed packages',
                            'لیست برنامه‌ها بازخوانی شد (${hub.installedApps.length} پکیج)',
                          ),
                        ),
                        behavior: SnackBarBehavior.floating,
                      ),
                    );
                  }
                },
                itemBuilder: (ctx) => [
                  PopupMenuItem<String>(
                    value: 'system',
                    child: Row(
                      children: [
                        Icon(
                          _showSystem
                              ? Icons.check_circle_rounded
                              : Icons.android_rounded,
                          size: 19,
                          color: _showSystem
                              ? DarkGlassPalette.mint
                              : Theme.of(ctx).colorScheme.onSurfaceVariant,
                        ),
                        const SizedBox(width: 10),
                        Expanded(child: Text(s.systemApps)),
                        if (_showSystem)
                          const Icon(
                            Icons.check_rounded,
                            size: 17,
                            color: DarkGlassPalette.mint,
                          ),
                      ],
                    ),
                  ),
                  PopupMenuItem<String>(
                    value: 'residuals',
                    child: Row(
                      children: [
                        const Icon(Icons.cleaning_services_rounded, size: 19),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            s.tr(
                              'Clean Leftover Files',
                              'پاکسازی باقی‌مانده برنامه‌ها',
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  PopupMenuItem<String>(
                    value: 'scan_updates',
                    child: Row(
                      children: [
                        const Icon(Icons.system_update_alt_rounded, size: 19),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            '${s.scanUpdates} (${updatePkgs.length})',
                          ),
                        ),
                      ],
                    ),
                  ),
                  PopupMenuItem<String>(
                    value: 'storage',
                    child: Row(
                      children: [
                        const Icon(Icons.cleaning_services_rounded, size: 19),
                        const SizedBox(width: 10),
                        Expanded(child: Text(s.manageStorageAction)),
                      ],
                    ),
                  ),
                  PopupMenuItem<String>(
                    value: 'categorize',
                    child: Row(
                      children: [
                        const Icon(Icons.auto_fix_high_rounded, size: 19),
                        const SizedBox(width: 10),
                        Expanded(child: Text(s.autoCategorize)),
                      ],
                    ),
                  ),
                  PopupMenuItem<String>(
                    value: 'new_cat',
                    child: Row(
                      children: [
                        const Icon(Icons.create_new_folder_outlined, size: 19),
                        const SizedBox(width: 10),
                        Expanded(child: Text(s.newCategory)),
                      ],
                    ),
                  ),
                  PopupMenuItem<String>(
                    value: 'refresh',
                    child: Row(
                      children: [
                        const Icon(Icons.refresh_rounded, size: 19),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            s.tr('Reload app list', 'بازخوانی لیست اپ‌ها'),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ],
          ),
          body: Column(
            children: [
              // Frosted Search & category filter bar
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 6, 14, 10),
                child: GlassCard(
                  dark: dark,
                  padding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
                  radius: 22,
                  child: Column(
                    children: [
                      TextField(
                        controller: _searchCtrl,
                        decoration: InputDecoration(
                          isDense: true,
                          prefixIcon: const Icon(Icons.search_rounded),
                          hintText: s.searchAppsHint,
                          suffixIcon: _query.isNotEmpty
                              ? IconButton(
                                  icon: const Icon(Icons.close_rounded, size: 18),
                                  onPressed: () {
                                    _searchCtrl.clear();
                                    setState(() => _query = '');
                                  },
                                )
                              : null,
                        ),
                        onChanged: (v) => setState(() => _query = v),
                      ),
                      const SizedBox(height: 10),
                      SizedBox(
                        height: 40,
                        child: ListView(
                          scrollDirection: Axis.horizontal,
                          children: [
                            Padding(
                              padding: const EdgeInsetsDirectional.only(end: 6),
                              child: ChoiceChip(
                                label: Text(s.all),
                                selected:
                                    _selectedCategory == 'all' && !_updatesOnly,
                                onSelected: (_) => setState(() {
                                  _selectedCategory = 'all';
                                  _updatesOnly = false;
                                }),
                              ),
                            ),
                            Padding(
                              padding: const EdgeInsetsDirectional.only(end: 6),
                              child: FilterChip(
                                label: Text(
                                  '${s.updatesOnly} (${updatePkgs.length})',
                                ),
                                selected: _updatesOnly,
                                onSelected: (v) =>
                                    setState(() => _updatesOnly = v),
                              ),
                            ),
                            Padding(
                              padding: const EdgeInsetsDirectional.only(end: 6),
                              child: FilterChip(
                                label: Text(s.systemApps),
                                selected: _showSystem,
                                onSelected: (v) =>
                                    setState(() => _showSystem = v),
                              ),
                            ),
                            for (final cat in hub.repo.categories)
                              Padding(
                                padding: const EdgeInsetsDirectional.only(end: 6),
                                child: ChoiceChip(
                                  avatar: CircleAvatar(
                                    backgroundColor: Color(cat.colorValue),
                                    radius: 5,
                                  ),
                                  label: Text(cat.label(fa: s.isFa)),
                                  selected: _selectedCategory == cat.id,
                                  onSelected: (_) => setState(() {
                                    _selectedCategory =
                                        _selectedCategory == cat.id
                                            ? 'all'
                                            : cat.id;
                                  }),
                                ),
                              ),
                            ActionChip(
                              avatar: const Icon(Icons.add_rounded, size: 16),
                              label: Text(s.newCategory),
                              onPressed: () =>
                                  showCreateCategoryDialog(context, hub),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              // Sorting & app counter bar
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 2),
                child: Row(
                  children: [
                    Text(
                      s.appsFoundCount(visible.length),
                      style: theme.textTheme.labelMedium?.copyWith(
                        color: DarkGlassPalette.muted,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const Spacer(),
                    PopupMenuButton<AppSortMode>(
                      tooltip: s.sortBy,
                      onSelected: (mode) {
                        setState(() => _sortMode = mode);
                        widget.hub.setDefaultSortMode(mode);
                      },
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 5,
                        ),
                        decoration: BoxDecoration(
                          color: (dark
                                  ? Colors.white
                                  : DarkGlassPalette.purple)
                              .withValues(alpha: dark ? 0.08 : 0.09),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(
                            color: (dark
                                    ? Colors.white
                                    : DarkGlassPalette.purple)
                                .withValues(alpha: 0.16),
                          ),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.sort_rounded,
                              size: 16,
                              color: dark
                                  ? DarkGlassPalette.cyan
                                  : theme.colorScheme.primary,
                            ),
                            const SizedBox(width: 5),
                            Text(
                              _sortMode.label(fa: s.isFa),
                              style: theme.textTheme.labelSmall?.copyWith(
                                fontWeight: FontWeight.w700,
                                color: dark
                                    ? Colors.white
                                    : theme.colorScheme.primary,
                              ),
                            ),
                          ],
                        ),
                      ),
                      itemBuilder: (ctx) => [
                        for (final mode in AppSortMode.values)
                          PopupMenuItem<AppSortMode>(
                            value: mode,
                            child: Row(
                              children: [
                                if (_sortMode == mode)
                                  const Icon(
                                    Icons.check_rounded,
                                    size: 16,
                                    color: DarkGlassPalette.cyan,
                                  )
                                else
                                  const SizedBox(width: 16),
                                const SizedBox(width: 8),
                                Text(mode.label(fa: s.isFa)),
                              ],
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
              if (hub.loadingApps && hub.installedApps.isEmpty)
                const Expanded(
                  child: Center(child: CircularProgressIndicator()),
                )
              else if (visible.isEmpty)
                Expanded(
                  child: Center(
                    child: Text(
                      s.noAppsFound,
                      style: theme.textTheme.bodyLarge?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                )
              else
                Expanded(
                  child: ListView.separated(
                    padding: EdgeInsets.fromLTRB(
                      16,
                      4,
                      16,
                      24 + MediaQuery.paddingOf(context).bottom,
                    ),
                    itemCount: visible.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 8),
                    itemBuilder: (context, i) {
                      final app = visible[i];
                      final hasUpdate = updatePkgs.contains(app.package);
                      final isSel = _selected.contains(app.package);
                      final cats = hub.categoriesForApp(app);
                      final catText = [
                        for (final cid in cats.take(3))
                          if (catMap[cid] case final c?) c.label(fa: s.isFa),
                      ].join(' · ');

                      return GlassCard(
                        dark: dark,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 11,
                        ),
                        accentColor: isSel
                            ? theme.colorScheme.primary
                            : (hasUpdate ? DarkGlassPalette.amber : null),
                        borderColor: isSel
                            ? theme.colorScheme.primary
                            : null,
                        onTap: () {
                          if (_multiSelect) {
                            setState(() {
                              if (!isSel) {
                                _selected.add(app.package);
                              } else {
                                _selected.remove(app.package);
                              }
                            });
                          } else {
                            Navigator.of(context).push(
                              MaterialPageRoute<void>(
                                builder: (_) => AppProfilePage(
                                  hub: hub,
                                  packageName: app.package,
                                  installed: app,
                                ),
                              ),
                            );
                          }
                        },
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onLongPress: () => setState(() {
                            _multiSelect = true;
                            _selected.add(app.package);
                          }),
                          child: Row(
                            children: [
                              if (_multiSelect) ...[
                                Checkbox(
                                  value: isSel,
                                  onChanged: (v) => setState(() {
                                    if (v == true) {
                                      _selected.add(app.package);
                                    } else {
                                      _selected.remove(app.package);
                                    }
                                  }),
                                ),
                              ],
                              AppIconBadge(
                                iconFuture: hub.iconFor(app.package),
                                initialBytes: hub.cachedIconBytes(app.package),
                                size: 48,
                                hasUpdate: hasUpdate,
                                updateTooltip: s.updateAvailableBadge,
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      app.label,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: theme.textTheme.titleSmall
                                          ?.copyWith(fontWeight: FontWeight.w800),
                                    ),
                                    const SizedBox(height: 5),
                                    Wrap(
                                      spacing: 5,
                                      runSpacing: 4,
                                      crossAxisAlignment:
                                          WrapCrossAlignment.center,
                                      children: [
                                        if (app.versionName.isNotEmpty)
                                          IcePillBadge(
                                            text: 'v${app.versionName}',
                                            color: theme.colorScheme.primary,
                                          ),
                                        if (app.totalBytes > 0)
                                          IcePillBadge(
                                            text: app.cacheBytes > 0
                                                ? '${formatStorageBytes(app.totalBytes)} (${s.tr("Cache", "کش")} ${formatStorageBytes(app.cacheBytes)})'
                                                : formatStorageBytes(
                                                    app.totalBytes,
                                                  ),
                                            color: DarkGlassPalette.cyan,
                                          ),
                                        if (catText.isNotEmpty)
                                          Text(
                                            catText,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: theme.textTheme.labelSmall
                                                ?.copyWith(
                                                  color: theme
                                                      .colorScheme
                                                      .onSurfaceVariant,
                                                ),
                                          ),
                                      ],
                                    ),
                                  ],
                                ),
                              ),
                              if (app.launcher) ...[
                                const SizedBox(width: 4),
                                DecoratedBox(
                                  decoration: BoxDecoration(
                                    color: DarkGlassPalette.cyan.withValues(
                                      alpha: dark ? 0.14 : 0.10,
                                    ),
                                    shape: BoxShape.circle,
                                    border: Border.all(
                                      color: DarkGlassPalette.cyan.withValues(
                                        alpha: 0.30,
                                      ),
                                    ),
                                  ),
                                  child: IconButton(
                                    tooltip: s.boostAndLaunch,
                                    visualDensity: VisualDensity.compact,
                                    onPressed: () =>
                                        boostAndLaunchApp(context, hub, app),
                                    icon: Icon(
                                      Icons.rocket_launch_rounded,
                                      size: 19,
                                      color: dark
                                          ? DarkGlassPalette.cyan
                                          : theme.colorScheme.secondary,
                                    ),
                                  ),
                                ),
                              ],
                              PopupMenuButton<String>(
                                onSelected: (action) async {
                                  switch (action) {
                                    case 'settings':
                                      await hub.platform.openAppSettings(
                                        app.package,
                                      );
                                    case 'uninstall':
                                      final removed = await hub.platform
                                          .uninstallApp(app.package);
                                      if (context.mounted) {
                                        if (removed) {
                                          await hub.refreshInstalledApps();
                                          if (context.mounted) {
                                            await _checkAndCleanResiduals(
                                              s,
                                              packages: [app.package],
                                              labels: [app.label],
                                            );
                                          }
                                        } else {
                                          ScaffoldMessenger.maybeOf(
                                            context,
                                          )?.showSnackBar(
                                            SnackBar(
                                              content: Text(
                                                s.uninstallCanceled,
                                              ),
                                              behavior:
                                                  SnackBarBehavior.floating,
                                            ),
                                          );
                                        }
                                      }
                                    case 'categories':
                                      await showAssignCategoriesSheet(
                                        context,
                                        hub,
                                        [app.package],
                                      );
                                    case 'collection':
                                      await showAddToCollectionSheet(
                                        context,
                                        hub,
                                        [
                                          CollectionAppEntry(
                                            packageName: app.package,
                                            title: app.label,
                                          ),
                                        ],
                                      );
                                    case 'share':
                                      await hub.platform.shareText(
                                        '${app.label} (${app.package})',
                                        subject: app.label,
                                      );
                                  }
                                },
                                itemBuilder: (ctx) => [
                                  PopupMenuItem(
                                    value: 'settings',
                                    child: Text(s.appSettings),
                                  ),
                                  PopupMenuItem(
                                    value: 'categories',
                                    child: Text(s.assignCategories),
                                  ),
                                  PopupMenuItem(
                                    value: 'collection',
                                    child: Text(s.addToCollection),
                                  ),
                                  PopupMenuItem(
                                    value: 'share',
                                    child: Text(s.share),
                                  ),
                                  if (!app.system)
                                    PopupMenuItem(
                                      value: 'uninstall',
                                      child: Text(s.uninstall),
                                    ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
                ),
            ],
          ),
          bottomNavigationBar: _multiSelect && _selected.isNotEmpty
              ? SafeArea(
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
                    ),
                    decoration: BoxDecoration(
                      color: theme.colorScheme.surfaceContainerHigh,
                      border: Border(
                        top: BorderSide(color: theme.colorScheme.outlineVariant),
                      ),
                    ),
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children: [
                          TextButton(
                            onPressed: () => setState(() {
                              _selected
                                ..clear()
                                ..addAll(visible.map((e) => e.package));
                            }),
                            child: Text(s.selectAll),
                          ),
                          TextButton(
                            onPressed: () => setState(() => _selected.clear()),
                            child: Text(s.clearSelection),
                          ),
                          const SizedBox(width: 6),
                          FilledButton.tonalIcon(
                            onPressed: () => showAssignCategoriesSheet(
                              context,
                              hub,
                              _selected.toList(),
                            ),
                            icon: const Icon(Icons.label_outline, size: 17),
                            label: Text(s.categories),
                          ),
                          const SizedBox(width: 6),
                          FilledButton.tonalIcon(
                            onPressed: () {
                              final map = {
                                for (final a in hub.installedApps) a.package: a,
                              };
                              showAddToCollectionSheet(context, hub, [
                                for (final p in _selected)
                                  CollectionAppEntry(
                                    packageName: p,
                                    title: map[p]?.label ?? p,
                                  ),
                              ]);
                            },
                            icon: const Icon(Icons.bookmark_add_outlined, size: 17),
                            label: Text(s.collectionsTab),
                          ),
                          const SizedBox(width: 6),
                          if (_selected.length == 2) ...[
                            FilledButton.icon(
                              onPressed: () => _compareSelected(s, visible),
                              icon: const Icon(
                                Icons.compare_arrows_rounded,
                                size: 17,
                              ),
                              label: Text(s.compare),
                            ),
                            const SizedBox(width: 6),
                          ],
                          OutlinedButton.icon(
                            onPressed: () => _batchUninstall(s, visible),
                            icon: const Icon(
                              Icons.delete_outline_rounded,
                              size: 17,
                            ),
                            label: Text(s.batchUninstall),
                          ),
                        ],
                      ),
                    ),
                  ),
                )
              : null,
          ),
        );
      },
    );
  }
}
