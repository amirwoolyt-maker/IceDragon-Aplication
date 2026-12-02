import 'package:flutter/material.dart';

import '../../theme/hub_theme.dart';
import '../app_intelligence.dart';
import '../hub_controller.dart';
import '../hub_models.dart';
import '../hub_strings.dart';
import 'app_compare_page.dart';
import 'app_profile_page.dart';
import 'hub_widgets.dart';

/// Unified Multi-Store Smart Search & AI App Finder across Google Play,
/// Cafe Bazaar, Myket, F-Droid, APKPure, and Apple App Store.
class StoreHubPage extends StatefulWidget {
  const StoreHubPage({
    super.key,
    required this.hub,
    this.onOpenSettings,
  });

  final HubController hub;
  final VoidCallback? onOpenSettings;

  @override
  State<StoreHubPage> createState() => _StoreHubPageState();
}

class _StoreHubPageState extends State<StoreHubPage> {
  final _searchCtrl = TextEditingController();
  final _aiCtrl = TextEditingController();
  bool _aiMode = false;
  StoreSortMode _sort = StoreSortMode.relevance;
  bool _freeOnly = false;
  bool _compatibleOnly = false;
  StoreId? _storeFilter;

  @override
  void initState() {
    super.initState();
    Future.microtask(() => widget.hub.ensureLoaded());
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    _aiCtrl.dispose();
    super.dispose();
  }

  Future<void> _runSearch(String query) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return;
    _searchCtrl.text = trimmed;
    setState(() => _aiMode = false);
    final hl = HubStrings.of(context).isFa ? 'fa' : 'en';
    await widget.hub.searchStores(trimmed, hl: hl);
  }

  List<UnifiedAppResult> _sortedAndFiltered(
    List<UnifiedAppResult> raw,
    DeviceEnvironment device,
  ) {
    final list = [
      for (final item in raw)
        if ((!_freeOnly || item.isFreeAnywhere) &&
            (!_compatibleOnly || item.isCompatibleWith(device)) &&
            (_storeFilter == null || item.listings.containsKey(_storeFilter)))
          item,
    ];

    switch (_sort) {
      case StoreSortMode.relevance:
        break;
      case StoreSortMode.popularity:
        list.sort((a, b) {
          final rc = b.bestRating.compareTo(a.bestRating);
          if (rc != 0) return rc;
          return b.totalRatingCount.compareTo(a.totalRatingCount);
        });
      case StoreSortMode.sizeAsc:
        list.sort((a, b) {
          final sa = a.smallestSizeBytes;
          final sb = b.smallestSizeBytes;
          if (sa == 0 && sb == 0) return 0;
          if (sa == 0) return 1;
          if (sb == 0) return -1;
          return sa.compareTo(sb);
        });
      case StoreSortMode.sizeDesc:
        list.sort(
          (a, b) => b.smallestSizeBytes.compareTo(a.smallestSizeBytes),
        );
      case StoreSortMode.storeCount:
        list.sort((a, b) => b.listings.length.compareTo(a.listings.length));
    }
    return list;
  }

  @override
  Widget build(BuildContext context) {
    final s = HubStrings.of(context);
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    final bottomPad = MediaQuery.paddingOf(context).bottom;

    return ListenableBuilder(
      listenable: widget.hub,
      builder: (context, _) {
        final hub = widget.hub;
        final resp = hub.searchResponse;
        final items = _sortedAndFiltered(
          resp?.results ?? const [],
          hub.device,
        );

        return IceDragonBackdrop(
          child: Scaffold(
            backgroundColor: Colors.transparent,
            appBar: AppBar(
              title: Text(s.storesTitle),
              actions: [
                if (widget.onOpenSettings != null)
                  IconButton(
                    tooltip: s.navSettings,
                    onPressed: widget.onOpenSettings,
                    icon: const Icon(Icons.settings_outlined),
                  ),
              ],
            ),
            body: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(14, 6, 14, 10),
                  child: GlassCard(
                    dark: dark,
                    padding: const EdgeInsets.fromLTRB(12, 12, 12, 10),
                    radius: 22,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        SegmentedButton<bool>(
                          showSelectedIcon: false,
                          segments: [
                            ButtonSegment(
                              value: false,
                              icon: const Icon(Icons.travel_explore_rounded, size: 17),
                              label: Text(s.searchTab),
                            ),
                            ButtonSegment(
                              value: true,
                              icon: const Icon(Icons.auto_awesome_rounded, size: 17),
                              label: Text(s.aiTab),
                            ),
                          ],
                          selected: {_aiMode},
                          onSelectionChanged: (v) =>
                              setState(() => _aiMode = v.first),
                        ),
                        if (!_aiMode) ...[
                          const SizedBox(height: 10),
                          Row(
                            children: [
                              Expanded(
                                child: TextField(
                                  controller: _searchCtrl,
                                  textInputAction: TextInputAction.search,
                                  onSubmitted: _runSearch,
                                  onChanged: (_) => setState(() {}),
                                  decoration: InputDecoration(
                                    isDense: true,
                                    prefixIcon: const Icon(
                                      Icons.search_rounded,
                                    ),
                                    hintText: s.smartSearchHint,
                                    suffixIcon: _searchCtrl.text.isNotEmpty
                                        ? IconButton(
                                            icon: const Icon(
                                              Icons.close_rounded,
                                              size: 18,
                                            ),
                                            onPressed: () =>
                                                setState(_searchCtrl.clear),
                                          )
                                        : null,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              FilledButton(
                                onPressed: hub.searchingStores
                                    ? null
                                    : () => _runSearch(_searchCtrl.text),
                                child: Text(s.search),
                              ),
                            ],
                          ),
                          if (resp != null) ...[
                            const SizedBox(height: 8),
                            Wrap(
                              spacing: 6,
                              runSpacing: 6,
                              children: [
                                for (final e in resp.storeReachable.entries)
                                  IcePillBadge(
                                    text: e.key.label(fa: s.isFa),
                                    icon: e.value
                                        ? Icons.check_circle_rounded
                                        : Icons.error_outline_rounded,
                                    color: e.value
                                        ? DarkGlassPalette.mint
                                        : DarkGlassPalette.coral,
                                  ),
                              ],
                            ),
                          ],
                          const SizedBox(height: 8),
                          SizedBox(
                            height: 38,
                            child: ListView(
                              scrollDirection: Axis.horizontal,
                              children: [
                                Padding(
                                  padding: const EdgeInsetsDirectional.only(
                                    end: 6,
                                  ),
                                  child: DropdownButtonHideUnderline(
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 10,
                                      ),
                                      decoration: BoxDecoration(
                                        color: dark
                                            ? Colors.white.withValues(alpha: 0.05)
                                            : Colors.white,
                                        borderRadius: BorderRadius.circular(12),
                                        border: Border.all(
                                          color: theme.colorScheme.outlineVariant,
                                        ),
                                      ),
                                      child: DropdownButton<StoreSortMode>(
                                        value: _sort,
                                        isDense: true,
                                        items: [
                                          DropdownMenuItem(
                                            value: StoreSortMode.relevance,
                                            child: Text(s.sortRelevance),
                                          ),
                                          DropdownMenuItem(
                                            value: StoreSortMode.popularity,
                                            child: Text(s.sortPopularity),
                                          ),
                                          DropdownMenuItem(
                                            value: StoreSortMode.sizeAsc,
                                            child: Text(s.sortSizeAsc),
                                          ),
                                          DropdownMenuItem(
                                            value: StoreSortMode.sizeDesc,
                                            child: Text(s.sortSizeDesc),
                                          ),
                                          DropdownMenuItem(
                                            value: StoreSortMode.storeCount,
                                            child: Text(s.sortStoreCount),
                                          ),
                                        ],
                                        onChanged: (v) {
                                          if (v != null) {
                                            setState(() => _sort = v);
                                          }
                                        },
                                      ),
                                    ),
                                  ),
                                ),
                                Padding(
                                  padding: const EdgeInsetsDirectional.only(
                                    end: 6,
                                  ),
                                  child: FilterChip(
                                    label: Text(s.filterFreeOnly),
                                    selected: _freeOnly,
                                    onSelected: (v) =>
                                        setState(() => _freeOnly = v),
                                  ),
                                ),
                                Padding(
                                  padding: const EdgeInsetsDirectional.only(
                                    end: 6,
                                  ),
                                  child: FilterChip(
                                    label: Text(s.filterCompatibleOnly),
                                    selected: _compatibleOnly,
                                    onSelected: (v) =>
                                        setState(() => _compatibleOnly = v),
                                  ),
                                ),
                                for (final st in [
                                  StoreId.googlePlay,
                                  StoreId.bazaar,
                                  StoreId.myket,
                                  StoreId.fdroid,
                                  StoreId.apkpure,
                                  StoreId.appStore,
                                ])
                                  Padding(
                                    padding: const EdgeInsetsDirectional.only(
                                      end: 6,
                                    ),
                                    child: ChoiceChip(
                                      label: Text(st.label(fa: s.isFa)),
                                      selected: _storeFilter == st,
                                      onSelected: (_) => setState(() {
                                        _storeFilter =
                                            _storeFilter == st ? null : st;
                                      }),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
                if (_aiMode)
                  Expanded(
                    child: _AiStoreFinder(
                      hub: hub,
                      s: s,
                      controller: _aiCtrl,
                      theme: theme,
                      bottomPad: bottomPad,
                      onOpenSettings: widget.onOpenSettings,
                    ),
                  )
                else if (hub.searchingStores)
                  Expanded(
                    child: Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const CircularProgressIndicator(),
                          const SizedBox(height: 12),
                          Text(
                            s.searchingStores,
                            style: theme.textTheme.bodyMedium,
                          ),
                        ],
                      ),
                    ),
                  )
                else if (items.isEmpty)
                  Expanded(
                    child: Center(
                      child: Padding(
                        padding: const EdgeInsets.all(20),
                        child: GlassCard(
                          dark: dark,
                          accentColor: DarkGlassPalette.cyan,
                          padding: const EdgeInsets.all(22),
                          child: SingleChildScrollView(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                            children: [
                              Container(
                                width: 68,
                                height: 68,
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  gradient: LinearGradient(
                                    colors: [
                                      DarkGlassPalette.cyan.withValues(alpha: 0.24),
                                      DarkGlassPalette.purple.withValues(alpha: 0.24),
                                    ],
                                  ),
                                  border: Border.all(
                                    color: DarkGlassPalette.cyan.withValues(
                                      alpha: 0.36,
                                    ),
                                  ),
                                ),
                                child: const Icon(
                                  Icons.travel_explore_rounded,
                                  size: 34,
                                  color: DarkGlassPalette.cyan,
                                ),
                              ),
                              const SizedBox(height: 14),
                              Text(
                                s.noStoreResults,
                                textAlign: TextAlign.center,
                                style: theme.textTheme.bodyMedium?.copyWith(
                                  color: theme.colorScheme.onSurfaceVariant,
                                ),
                              ),
                              const SizedBox(height: 16),
                              Wrap(
                                spacing: 8,
                                runSpacing: 8,
                                alignment: WrapAlignment.center,
                                children: [
                                  for (final sample in s.isFa
                                      ? const [
                                          'برنامه ویرایش عکس',
                                          'ادیت ویدئو',
                                          'هوش مصنوعی',
                                        ]
                                      : const [
                                          'photo editor',
                                          'video editor',
                                          'AI assistant',
                                          'christmas',
                                          'halloween',
                                        ])
                                    ActionChip(
                                      label: Text(sample),
                                      onPressed: () => _runSearch(sample),
                                    ),
                                  ActionChip(
                                    avatar: const Icon(
                                      Icons.park_rounded,
                                      size: 16,
                                    ),
                                    label: Text(s.seasonalStoresTitle),
                                    onPressed: () =>
                                        _runSearch('christmas halloween'),
                                  ),
                                ],
                              ),
                            ],
                          ),
                          ),
                        ),
                      ),
                    ),
                  )
                else
                  Expanded(
                    child: ListView.separated(
                      padding: EdgeInsets.fromLTRB(16, 4, 16, 20 + bottomPad),
                      itemCount: items.length,
                      separatorBuilder: (_, _) => const SizedBox(height: 10),
                      itemBuilder: (context, i) {
                        final app = items[i];
                        final compatible = app.isCompatibleWith(hub.device);
                        final installed = hub.findInstalled(app.packageName);

                        return GlassCard(
                          dark: dark,
                          onTap: () => Navigator.of(context).push(
                            MaterialPageRoute<void>(
                              builder: (_) => AppProfilePage(
                                hub: hub,
                                packageName: app.packageName,
                                installed: installed,
                                initialUnified: app,
                              ),
                            ),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  AppIconBadge(
                                    iconFuture: installed != null
                                        ? hub.iconFor(installed.package)
                                        : null,
                                    initialBytes: installed != null
                                        ? hub.cachedIconBytes(installed.package)
                                        : null,
                                    iconUrl: app.iconUrl,
                                    size: 52,
                                    hasUpdate: hub.updateAvailablePackages
                                        .contains(app.packageName),
                                    updateTooltip: s.updateAvailableBadge,
                                  ),
                                  const SizedBox(width: 12),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          app.displayTitle,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: theme.textTheme.titleMedium
                                              ?.copyWith(
                                                fontWeight: FontWeight.w800,
                                              ),
                                        ),
                                        if (app.developer.isNotEmpty)
                                          Text(
                                            app.developer,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: theme.textTheme.bodySmall
                                                ?.copyWith(
                                                  color: theme.colorScheme.primary,
                                                ),
                                          ),
                                        const SizedBox(height: 4),
                                        Wrap(
                                          spacing: 6,
                                          runSpacing: 4,
                                          children: [
                                            if (app.bestRating > 0)
                                              _MetaBadge(
                                                text:
                                                    '${app.bestRating.toStringAsFixed(1)} ★',
                                                color: DarkGlassPalette.amber,
                                              ),
                                            _MetaBadge(
                                              text: !app.hasKnownPrice
                                                  ? s.unknown
                                                  : (app.isFreeAnywhere
                                                        ? s.free
                                                        : (app.primary?.priceLabel ??
                                                              s.paid)),
                                              color: !app.hasKnownPrice
                                                  ? Colors.blueGrey
                                                  : (app.isFreeAnywhere
                                                        ? DarkGlassPalette.mint
                                                        : DarkGlassPalette.coral),
                                            ),
                                            if (app.bestSizeLabel.isNotEmpty)
                                              _MetaBadge(
                                                text: app.bestSizeLabel,
                                                color: DarkGlassPalette.cyan,
                                              ),
                                            if (app.minAndroidLabel.isNotEmpty)
                                              _MetaBadge(
                                                text: app.minAndroidLabel,
                                                color: compatible
                                                    ? DarkGlassPalette.mint
                                                    : DarkGlassPalette.coral,
                                              ),
                                            if (installed != null)
                                              _MetaBadge(
                                                text: s.installedBadge,
                                                color: theme.colorScheme.primary,
                                              ),
                                          ],
                                        ),
                                      ],
                                    ),
                                  ),
                                  IconButton(
                                    tooltip: s.compare,
                                    visualDensity: VisualDensity.compact,
                                    onPressed: () => Navigator.of(context).push(
                                      MaterialPageRoute<void>(
                                        builder: (_) => AppComparePage(
                                          hub: hub,
                                          initialA: CompareTarget(
                                            packageName: app.packageName,
                                            installed: installed,
                                            unified: app,
                                          ),
                                        ),
                                      ),
                                    ),
                                    icon: const Icon(
                                      Icons.compare_arrows_rounded,
                                      size: 20,
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 10),
                              Wrap(
                                spacing: 6,
                                runSpacing: 6,
                                children: [
                                  for (final l in app.listings.values)
                                    StoreChip(
                                      store: l.store,
                                      fa: s.isFa,
                                      compact: true,
                                      onTap: () => hub.platform.openStore(
                                        app.packageName,
                                        l.store.key,
                                        fallbackUrl: l.storeUrl,
                                      ),
                                    ),
                                ],
                              ),
                              if (app.listings.values.any(
                                (l) =>
                                    l.versionName.isNotEmpty ||
                                    l.sizeLabel.isNotEmpty,
                              )) ...[
                                const SizedBox(height: 6),
                                Text(
                                  [
                                    for (final l in app.listings.values)
                                      if (l.versionName.isNotEmpty ||
                                          l.sizeLabel.isNotEmpty)
                                        '${l.store.label(fa: s.isFa)}: '
                                            '${[if (l.versionName.isNotEmpty) 'v${l.versionName}', if (l.sizeLabel.isNotEmpty) l.sizeLabel].join(' · ')}',
                                  ].join('  |  '),
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.labelSmall?.copyWith(
                                    color: theme.colorScheme.onSurfaceVariant,
                                  ),
                                ),
                              ],
                            ],
                          ),
                        );
                      },
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _AiStoreFinder extends StatelessWidget {
  const _AiStoreFinder({
    required this.hub,
    required this.s,
    required this.controller,
    required this.theme,
    required this.bottomPad,
    this.onOpenSettings,
  });

  final HubController hub;
  final HubStrings s;
  final TextEditingController controller;
  final ThemeData theme;
  final double bottomPad;
  final VoidCallback? onOpenSettings;

  @override
  Widget build(BuildContext context) {
    final dark = theme.brightness == Brightness.dark;
    final hasKey = hub.repo.geminiApiKey.trim().isNotEmpty;
    final res = hub.aiResult;
    final providerInfo = supportedAiProviders.firstWhere(
      (p) => p.id == hub.repo.aiProviderId,
      orElse: () => supportedAiProviders.first,
    );

    return ListView(
      padding: EdgeInsets.fromLTRB(16, 4, 16, 24 + bottomPad),
      children: [
        GlassCard(
          dark: dark,
          accentColor: DarkGlassPalette.mint,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  const Icon(
                    Icons.auto_awesome_rounded,
                    color: DarkGlassPalette.mint,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      hasKey ? providerInfo.label : s.aiModeLocal,
                      style: theme.textTheme.labelLarge?.copyWith(
                        color: DarkGlassPalette.mint,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  if (onOpenSettings != null)
                    TextButton.icon(
                      onPressed: onOpenSettings,
                      icon: const Icon(Icons.tune_rounded, size: 16),
                      label: Text(s.tr('AI Key', 'کلید هوش مصنوعی')),
                    ),
                ],
              ),
              const SizedBox(height: 6),
              Text(s.aiIntro, style: theme.textTheme.bodySmall),
              const SizedBox(height: 12),
              TextField(
                controller: controller,
                maxLines: 2,
                decoration: InputDecoration(hintText: s.aiInputHint),
              ),
              const SizedBox(height: 10),
              FilledButton.icon(
                onPressed: hub.runningAi
                    ? null
                    : () => hub.runAiRecommendation(
                        controller.text,
                        fa: s.isFa,
                      ),
                icon: hub.runningAi
                    ? const SizedBox.square(
                        dimension: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.psychology_rounded, size: 18),
                label: Text(s.askAi),
              ),
            ],
          ),
        ),
        if (hub.lastError.isNotEmpty) ...[
          const SizedBox(height: 12),
          GlassCard(
            dark: dark,
            borderColor: DarkGlassPalette.coral.withValues(alpha: 0.45),
            child: Row(
              children: [
                const Icon(
                  Icons.error_outline_rounded,
                  color: DarkGlassPalette.coral,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    s.aiErrorSummary(hub.lastError),
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: DarkGlassPalette.coral,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
        if (res != null) ...[
          const SizedBox(height: 12),
          if (res.summary.isNotEmpty)
            GlassCard(
              dark: dark,
              borderColor: DarkGlassPalette.purple.withValues(alpha: 0.45),
              child: Text(res.summary, style: theme.textTheme.bodyMedium),
            ),
          if (res.apps.isEmpty) ...[
            const SizedBox(height: 10),
            GlassCard(
              dark: dark,
              child: Row(
                children: [
                  const Icon(Icons.search_off_rounded),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      s.aiNoMatches,
                      style: theme.textTheme.bodySmall,
                    ),
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 10),
          for (final app in res.apps) ...[
            GlassCard(
              dark: dark,
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => AppProfilePage(
                    hub: hub,
                    packageName: app.packageName,
                    installed: hub.findInstalled(app.packageName),
                    initialUnified: app,
                  ),
                ),
              ),
              child: Row(
                children: [
                  AppIconBadge(iconUrl: app.iconUrl, size: 46),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          app.displayTitle,
                          style: theme.textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        Text(
                          [
                            if (app.bestRating > 0)
                              '${app.bestRating.toStringAsFixed(1)} ★',
                            !app.hasKnownPrice
                                ? s.unknown
                                : (app.isFreeAnywhere ? s.free : s.paid),
                            if (app.bestSizeLabel.isNotEmpty) app.bestSizeLabel,
                            s.availableInStores(app.listings.length),
                          ].join(' · '),
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const Icon(Icons.chevron_right_rounded),
                ],
              ),
            ),
            const SizedBox(height: 8),
          ],
        ],
      ],
    );
  }
}

class _MetaBadge extends StatelessWidget {
  const _MetaBadge({required this.text, required this.color});

  final String text;
  final Color color;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
    decoration: BoxDecoration(
      color: color.withValues(alpha: 0.14),
      borderRadius: BorderRadius.circular(8),
    ),
    child: Text(
      text,
      style: Theme.of(context).textTheme.labelSmall?.copyWith(
        color: color,
        fontWeight: FontWeight.w700,
      ),
    ),
  );
}
