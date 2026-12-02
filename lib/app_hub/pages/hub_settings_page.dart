import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

import '../../hub_settings.dart';
import '../../platform/app_hub_platform.dart';
import '../../theme/hub_theme.dart';
import '../app_intelligence.dart';
import '../hub_controller.dart';
import '../hub_models.dart';
import '../hub_strings.dart';
import 'hub_widgets.dart';

/// Standalone App Hub preferences page (#5, #8, #12, #16, download storage & appearance).
class HubSettingsPage extends StatefulWidget {
  const HubSettingsPage({
    super.key,
    required this.hub,
    required this.settings,
  });

  final HubController hub;
  final HubAppSettings settings;

  @override
  State<HubSettingsPage> createState() => _HubSettingsPageState();
}

class _HubSettingsPageState extends State<HubSettingsPage> {
  late final TextEditingController _keyCtrl;
  late final TextEditingController _customPathCtrl;
  bool _obscureKey = true;
  String? _pathError;

  @override
  void initState() {
    super.initState();
    _keyCtrl = TextEditingController(text: widget.hub.repo.geminiApiKey);
    _customPathCtrl = TextEditingController(
      text: widget.hub.repo.customDownloadPath,
    );
    unawaited(
      Future.microtask(() async {
        await widget.hub.ensureLoaded();
        if (!mounted) return;
        setState(() {
          if (_keyCtrl.text != widget.hub.repo.geminiApiKey) {
            _keyCtrl.text = widget.hub.repo.geminiApiKey;
          }
          if (_customPathCtrl.text != widget.hub.repo.customDownloadPath) {
            _customPathCtrl.text = widget.hub.repo.customDownloadPath;
          }
        });
      }),
    );
  }

  @override
  void dispose() {
    _keyCtrl.dispose();
    _customPathCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = HubStrings.of(context);
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;

    return ListenableBuilder(
      listenable: Listenable.merge([widget.hub, widget.settings]),
      builder: (context, _) {
        final hub = widget.hub;
        return ListView(
          padding: const EdgeInsets.fromLTRB(14, 10, 14, 24),
          children: [
            GlassCard(
              dark: dark,
              accentColor: DarkGlassPalette.cyan,
              child: Row(
                children: [
                  Container(
                    width: 48,
                    height: 48,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(15),
                      gradient: const LinearGradient(
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                        colors: [DarkGlassPalette.cyan, DarkGlassPalette.purple],
                      ),
                    ),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(12),
                      child: Image.asset(
                        'assets/omnix_logo.png',
                        width: 48,
                        height: 48,
                        fit: BoxFit.cover,
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          s.appTitle,
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          s.appHubTagline,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  const IcePillBadge(
                    text: 'v1.0.0',
                    color: DarkGlassPalette.cyan,
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            GlassCard(
              dark: dark,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    s.quickLanguageLabel,
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 10),
                  SegmentedButton<String>(
                    showSelectedIcon: false,
                    segments: const [
                      ButtonSegment(value: 'fa', label: Text('فارسی')),
                      ButtonSegment(value: 'en', label: Text('English')),
                    ],
                    selected: {
                      widget.settings.language == 'fa' ||
                              (widget.settings.language.isEmpty && s.isFa)
                          ? 'fa'
                          : 'en',
                    },
                    onSelectionChanged: (v) =>
                        widget.settings.update(language: v.first),
                  ),
                  const SizedBox(height: 14),
                  Text(
                    s.themeLabel,
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final opt in [
                        (
                          theme: AppVisualTheme.midnight,
                          label: s.themeDark,
                          icon: Icons.dark_mode_rounded,
                        ),
                        (
                          theme: AppVisualTheme.light,
                          label: s.themeLight,
                          icon: Icons.light_mode_rounded,
                        ),
                        (
                          theme: AppVisualTheme.system,
                          label: s.themeSystem,
                          icon: Icons.brightness_auto_rounded,
                        ),
                        (
                          theme: AppVisualTheme.christmas,
                          label: s.themeChristmas,
                          icon: Icons.park_rounded,
                        ),
                        (
                          theme: AppVisualTheme.halloween,
                          label: s.themeHalloween,
                          icon: Icons.nights_stay_rounded,
                        ),
                      ])
                        ChoiceChip(
                          avatar: Icon(opt.icon, size: 16),
                          label: Text(opt.label),
                          selected: widget.settings.visualTheme == opt.theme,
                          onSelected: (_) =>
                              widget.settings.update(visualTheme: opt.theme),
                        ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            GlassCard(
              dark: dark,
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Column(
                children: [
                  SwitchListTile(
                    secondary: const Icon(Icons.rocket_launch_rounded),
                    title: Text(s.boostBeforeLaunchLabel),
                    subtitle: Text(
                      s.speedBoostHonestNote,
                      style: theme.textTheme.bodySmall,
                    ),
                    value: hub.repo.boostBeforeLaunch,
                    onChanged: hub.setBoostBeforeLaunch,
                  ),
                  if (Platform.isAndroid) ...[
                    const Divider(height: 1),
                    ListTile(
                      leading: const Icon(
                        Icons.verified_user_rounded,
                        color: DarkGlassPalette.mint,
                      ),
                      title: Text(s.zeroPermsTitle),
                      subtitle: Text(
                        hub.device.freeStorageBytes > 0
                            ? '${s.zeroPermsDesc}\n${s.freeStorage}: ${formatStorageBytes(hub.device.freeStorageBytes)}'
                            : s.zeroPermsDesc,
                      ),
                      trailing: const Icon(
                        Icons.check_circle_outline_rounded,
                        color: DarkGlassPalette.mint,
                        size: 20,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 12),
            GlassCard(
              dark: dark,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      const Icon(
                        Icons.folder_outlined,
                        color: DarkGlassPalette.cyan,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          s.downloadLocationTitle,
                          style: theme.textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(
                    s.downloadLocationSubtitle,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 10),
                  // ignore: deprecated_member_use
                  RadioListTile<DownloadLocationType>(
                    contentPadding: EdgeInsets.zero,
                    title: Text(s.downloadLocationRecommended),
                    value: DownloadLocationType.recommended,
                    // ignore: deprecated_member_use
                    groupValue: hub.repo.downloadLocation,
                    // ignore: deprecated_member_use
                    onChanged: (v) {
                      if (v != null) hub.setDownloadLocation(v);
                    },
                  ),
                  // ignore: deprecated_member_use
                  RadioListTile<DownloadLocationType>(
                    contentPadding: EdgeInsets.zero,
                    title: Text(s.downloadLocationPublic),
                    value: DownloadLocationType.publicDownloads,
                    // ignore: deprecated_member_use
                    groupValue: hub.repo.downloadLocation,
                    // ignore: deprecated_member_use
                    onChanged: (v) {
                      if (v != null) hub.setDownloadLocation(v);
                    },
                  ),
                  // ignore: deprecated_member_use
                  RadioListTile<DownloadLocationType>(
                    contentPadding: EdgeInsets.zero,
                    title: Text(s.downloadLocationCustom),
                    value: DownloadLocationType.custom,
                    // ignore: deprecated_member_use
                    groupValue: hub.repo.downloadLocation,
                    // ignore: deprecated_member_use
                    onChanged: (v) {
                      if (v != null) hub.setDownloadLocation(v);
                    },
                  ),
                  if (hub.repo.downloadLocation ==
                      DownloadLocationType.custom) ...[
                    const SizedBox(height: 6),
                    TextField(
                      controller: _customPathCtrl,
                      onChanged: (_) {
                        if (_pathError != null) {
                          setState(() => _pathError = null);
                        } else {
                          setState(() {});
                        }
                      },
                      decoration: InputDecoration(
                        isDense: true,
                        labelText: s.downloadLocationCustom,
                        hintText: s.customDownloadPathHint,
                        errorText: _pathError,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: [
                        if (_customPathCtrl.text.isNotEmpty)
                          TextButton(
                            onPressed: () async {
                              setState(() {
                                _customPathCtrl.clear();
                                _pathError = null;
                              });
                              await hub.setDownloadLocation(
                                DownloadLocationType.recommended,
                                '',
                              );
                            },
                            child: Text(s.delete),
                          ),
                        const SizedBox(width: 8),
                        FilledButton.tonal(
                          onPressed: () async {
                            final raw = _customPathCtrl.text.trim();
                            if (raw.isEmpty) {
                              setState(() => _pathError = s.customPathInvalid);
                              return;
                            }
                            await hub.setDownloadLocation(
                              DownloadLocationType.custom,
                              raw,
                            );
                            if (!context.mounted) return;
                            setState(() => _pathError = null);
                            ScaffoldMessenger.maybeOf(context)?.showSnackBar(
                              SnackBar(
                                content: Text(s.downloadPathSaved),
                                behavior: SnackBarBehavior.floating,
                              ),
                            );
                          },
                          child: Text(s.save),
                        ),
                      ],
                    ),
                  ],
                  const Divider(height: 22),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(
                      s.tr(
                        'Remove 3-Download Concurrency Limit',
                        'برداشتن محدودیت ۳ دانلود همزمان',
                      ),
                    ),
                    subtitle: Text(
                      s.tr(
                        'By default, at most 3 files download simultaneously so speed stays at maximum. Extras wait in queue.',
                        'به‌طور پیش‌فرض حداکثر ۳ فایل همزمان دانلود می‌شوند تا نهایت سرعت حفظ شود و بقیه در صف می‌مانند.',
                      ),
                      style: theme.textTheme.bodySmall,
                    ),
                    value: hub.repo.unlimitedConcurrentDownloads,
                    onChanged: (next) async {
                      if (!next) {
                        await hub.setUnlimitedConcurrentDownloads(false);
                        return;
                      }
                      final confirmed = await showDialog<bool>(
                        context: context,
                        builder: (ctx) => AlertDialog(
                          icon: Icon(
                            Icons.warning_amber_rounded,
                            color: DarkGlassPalette.amber,
                            size: 32,
                          ),
                          title: Text(
                            s.tr(
                              'Download Speed Warning',
                              'هشدار کاهش سرعت دانلود',
                            ),
                          ),
                          content: Text(
                            s.tr(
                              'Downloading more than 3 files at the same time splits your bandwidth and reduces speed on every file. It is recommended to keep the 3-file limit enabled.',
                              'با برداشتن این محدودیت، پهنای‌باند بین چندین فایل تقسیم می‌شود و سرعت دانلود کاهش می‌یابد. پیشنهاد می‌شود این گزینه را تغییر ندهید و روی حداکثر ۳ دانلود همزمان نگه دارید.',
                            ),
                          ),
                          actions: [
                            FilledButton(
                              onPressed: () => Navigator.of(ctx).pop(false),
                              child: Text(
                                s.tr('Keep Recommended (Max 3)', 'نگهداری حالت پیشنهادی'),
                              ),
                            ),
                            TextButton(
                              onPressed: () => Navigator.of(ctx).pop(true),
                              child: Text(
                                s.tr('Remove Limit Anyway', 'برداشتن محدودیت'),
                              ),
                            ),
                          ],
                        ),
                      );
                      if (confirmed == true) {
                        await hub.setUnlimitedConcurrentDownloads(true);
                      }
                    },
                  ),
                  const SizedBox(height: 6),
                  Align(
                    alignment: AlignmentDirectional.centerEnd,
                    child: OutlinedButton.icon(
                      onPressed: () => AppHubPlatformChannel
                          .openBatteryOptimizationSettings(),
                      icon: const Icon(
                        Icons.battery_charging_full_rounded,
                        size: 17,
                      ),
                      label: Text(
                        s.tr(
                          'Background Battery Exemption',
                          'تنظیم باتری پس‌زمینه (ضد قطع شدن)',
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            GlassCard(
              dark: dark,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    s.tr('AI Provider & API Key (Top 10 AIs)', 'ارائه‌دهنده هوش مصنوعی و کلید API (۱۰ هوش مصنوعی برتر)'),
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    s.geminiApiKeyHint,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 10),
                  DropdownButtonFormField<String>(
                    initialValue: aiProviderById(hub.repo.aiProviderId).id,
                    decoration: InputDecoration(
                      isDense: true,
                      labelText: s.tr('AI Provider', 'سرویس هوش مصنوعی'),
                    ),
                    items: [
                      for (final p in supportedAiProviders)
                        DropdownMenuItem(value: p.id, child: Text(p.label)),
                    ],
                    onChanged: (id) async {
                      if (id == null) return;
                      await hub.setAiProvider(id);
                      if (mounted) {
                        setState(() => _keyCtrl.text = hub.repo.geminiApiKey);
                      }
                    },
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: _keyCtrl,
                    obscureText: _obscureKey,
                    onChanged: (_) => setState(() {}),
                    decoration: InputDecoration(
                      isDense: true,
                      hintText: aiProviderById(hub.repo.aiProviderId).keyHint,
                      suffixIcon: IconButton(
                        onPressed: () =>
                            setState(() => _obscureKey = !_obscureKey),
                        icon: Icon(
                          _obscureKey
                              ? Icons.visibility_outlined
                              : Icons.visibility_off_outlined,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  Builder(
                    builder: (_) {
                      final provider = aiProviderById(hub.repo.aiProviderId);
                      final modelIds = <String>{
                        'auto',
                        if (hub.repo.aiModel.isNotEmpty) hub.repo.aiModel,
                        ...(hub.discoveredAiModels[hub.repo.aiProviderId] ??
                            const <String>[]),
                        ...provider.fallbackModels,
                      }.toList(growable: false);
                      final selectedModel =
                          modelIds.contains(hub.repo.aiModel)
                          ? hub.repo.aiModel
                          : 'auto';
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          DropdownButtonFormField<String>(
                            initialValue: selectedModel,
                            isExpanded: true,
                            decoration: InputDecoration(
                              isDense: true,
                              labelText: s.aiModelLabel,
                            ),
                            items: [
                              for (final m in modelIds)
                                DropdownMenuItem(
                                  value: m,
                                  child: Text(
                                    m == 'auto' ? s.aiAutoBestModel : m,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                            ],
                            onChanged: (v) {
                              if (v != null) hub.setAiModel(v);
                            },
                          ),
                          const SizedBox(height: 8),
                          Wrap(
                            alignment: WrapAlignment.end,
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              if (_keyCtrl.text.trim().isNotEmpty)
                                OutlinedButton.icon(
                                  onPressed: hub.loadingAiModels
                                      ? null
                                      : () async {
                                          await hub.setGeminiApiKey(
                                            _keyCtrl.text,
                                          );
                                          await hub.discoverAiModels();
                                        },
                                  icon: hub.loadingAiModels
                                      ? const SizedBox(
                                          width: 14,
                                          height: 14,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 2,
                                          ),
                                        )
                                      : const Icon(
                                          Icons.auto_awesome_rounded,
                                          size: 16,
                                        ),
                                  label: Text(s.aiRefreshModels),
                                ),
                              if (_keyCtrl.text.isNotEmpty)
                                TextButton(
                                  onPressed: () async {
                                    setState(() => _keyCtrl.clear());
                                    await hub.setGeminiApiKey('');
                                  },
                                  child: Text(s.delete),
                                ),
                              FilledButton(
                                onPressed: () async {
                                  await hub.setGeminiApiKey(_keyCtrl.text);
                                  if (!context.mounted) return;
                                  ScaffoldMessenger.maybeOf(
                                    context,
                                  )?.showSnackBar(
                                    SnackBar(
                                      content: Text(s.done),
                                      behavior: SnackBarBehavior.floating,
                                    ),
                                  );
                                },
                                child: Text(s.save),
                              ),
                            ],
                          ),
                        ],
                      );
                    },
                  ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }
}
