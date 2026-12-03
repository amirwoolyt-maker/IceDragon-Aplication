import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../platform/app_hub_platform.dart';
import '../../theme/hub_theme.dart';
import '../download_task.dart';
import '../hub_strings.dart';
import 'telegram_td_panel.dart';

const bool kMyketEdition = bool.fromEnvironment(
  'MYKET_EDITION',
  defaultValue: false,
);

/// ABDM / IDM / TDownloader inspired Download Manager with two separated views:
/// 0) Direct Multi-Connection HTTP(S) Download Manager (1x..16x threads, categories,
///    rename, Start All / Pause All, multi-select batch, partial/full storage cleanup,
///    proxy routing, webpage asset grabber & persistent foreground service),
/// 1) Telegram Downloader (direct TDLib up to 4 GB).
class DownloadManagerPage extends StatefulWidget {
  const DownloadManagerPage({
    super.key,
    this.sharedText,
    this.onSharedTextConsumed,
    this.onClose,
    this.onOpenSettings,
  });

  final String? sharedText;
  final VoidCallback? onSharedTextConsumed;
  final VoidCallback? onClose;
  final VoidCallback? onOpenSettings;

  @override
  State<DownloadManagerPage> createState() => _DownloadManagerPageState();
}

class _DownloadManagerPageState extends State<DownloadManagerPage> {
  final _urlController = TextEditingController();
  final _nameController = TextEditingController();
  final Map<int, (int, DateTime)> _samples = {};
  final Map<int, int> _speeds = {};
  final Set<int> _selectedIds = {};

  List<HubDownloadTask> _tasks = const [];
  Timer? _poller;
  bool _loading = false;
  bool _adding = false;
  bool _multiSelect = false;
  int _section = 0; // 0 = Download Manager, 1 = Telegram Downloader
  String _queueFilter = 'all'; // all | active | paused | completed | failed
  String _categoryFilter = 'all';
  String _selectedNewCategory = ''; // '' = Auto
  String? _lastSharedText;
  String _searchQuery = '';
  String _sortMode = 'newest'; // newest | size | name
  int _speedLimitKbps = 0;
  bool _wifiOnly = false;
  final Set<int> _scheduledIds = {};
  TimeOfDay? _scheduleStart;
  TimeOfDay? _scheduleStop;
  Timer? _scheduleTimer;

  static const _presetCategories = [
    'apk',
    'video',
    'audio',
    'archive',
    'document',
    'other',
  ];

  @override
  void initState() {
    super.initState();
    _acceptSharedText(widget.sharedText);
    unawaited(_refresh(silent: true));
    unawaited(_loadDownloaderPrefs());
    _poller = Timer.periodic(const Duration(milliseconds: 1400), (_) {
      if (_tasks.any((t) => t.isActive)) {
        unawaited(_refresh(silent: true));
      }
    });
    _scheduleTimer = Timer.periodic(const Duration(seconds: 20), (_) {
      unawaited(_checkScheduleTick());
    });
  }

  @override
  void didUpdateWidget(covariant DownloadManagerPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.sharedText != oldWidget.sharedText) {
      _acceptSharedText(widget.sharedText);
    }
  }

  @override
  void dispose() {
    _poller?.cancel();
    _scheduleTimer?.cancel();
    _urlController.dispose();
    _nameController.dispose();
    super.dispose();
  }

  void _acceptSharedText(String? text) {
    final trimmed = text?.trim() ?? '';
    if (trimmed.isEmpty || trimmed == _lastSharedText) return;
    _lastSharedText = trimmed;
    _urlController.text = _extractFirstUrl(trimmed) ?? trimmed;
    widget.onSharedTextConsumed?.call();
  }

  Future<void> _refresh({bool silent = false}) async {
    if (!silent && mounted) setState(() => _loading = true);
    try {
      final raw = await AppHubPlatformChannel.listDownloads();
      if (!mounted) return;

      final now = DateTime.now();
      final items = raw.map(HubDownloadTask.fromPlatformMap).toList();
      for (final item in items) {
        if (item.speedBps > 0) {
          _speeds[item.id] = item.speedBps;
          continue;
        }
        final old = _samples[item.id];
        if (old != null && item.downloadedBytes >= old.$1) {
          final seconds = now.difference(old.$2).inMilliseconds / 1000;
          if (seconds > 0.2) {
            _speeds[item.id] = ((item.downloadedBytes - old.$1) / seconds)
                .round();
          }
        }
        _samples[item.id] = (item.downloadedBytes, now);
      }
      setState(() {
        _tasks = items;
        _loading = false;
      });
    } finally {
      if (mounted && _loading) setState(() => _loading = false);
    }
  }

  Future<void> _startDownload({String? urlOverride, String? titleOverride}) async {
    final strings = HubStrings.of(context);
    var raw = (urlOverride ?? _urlController.text).trim();
    if (raw.isEmpty) {
      _showMessage(strings.downloadInvalidUrl);
      return;
    }
    if (urlOverride == null) {
      final multiUrls = _extractAllUrls(raw);
      if (multiUrls.length >= 2) {
        await _showBatchLinksDialog(strings, multiUrls);
        return;
      }
    }
    if (!raw.contains('://') && raw.contains('.')) {
      raw = 'https://$raw';
    }
    final uri = Uri.tryParse(raw);
    if (uri == null ||
        !const {'http', 'https'}.contains(uri.scheme.toLowerCase()) ||
        uri.host.isEmpty) {
      _showMessage(strings.downloadInvalidUrl);
      return;
    }

    final host = uri.host.toLowerCase();
    if (host == 't.me' ||
        host.endsWith('.t.me') ||
        host == 'telegram.me' ||
        host.endsWith('.telegram.me')) {
      if (!raw.contains('proxy?') && !raw.contains('socks?')) {
        if (!kMyketEdition) {
          setState(() => _section = 1);
        }
        _showMessage(strings.downloadTelegramPostLink);
        return;
      }
    }

    setState(() => _adding = true);
    final id = await AppHubPlatformChannel.enqueueDownload(
      uri.toString(),
      title: (titleOverride ?? _nameController.text).trim(),
      category: _selectedNewCategory,
    );
    if (!mounted) return;
    setState(() => _adding = false);
    if (id == null) {
      _showMessage(strings.downloadEnqueueFailed);
      return;
    }
    if (urlOverride == null) {
      _urlController.clear();
      _nameController.clear();
    }
    _showMessage(strings.downloadQueued);
    await _refresh(silent: true);
  }

  Future<void> _loadDownloaderPrefs() async {
    final limit = await AppHubPlatformChannel.getDownloadSpeedLimit();
    final wifi = await AppHubPlatformChannel.getDownloadWifiOnly();
    if (!mounted) return;
    setState(() {
      _speedLimitKbps = limit;
      _wifiOnly = wifi;
    });
  }

  Future<void> _checkScheduleTick() async {
    if (!mounted) return;
    final now = TimeOfDay.fromDateTime(DateTime.now());
    final nowMin = now.hour * 60 + now.minute;
    if (_scheduleStart != null && _scheduledIds.isNotEmpty) {
      final startMin = _scheduleStart!.hour * 60 + _scheduleStart!.minute;
      if (nowMin == startMin) {
        final ids = _scheduledIds.toList();
        _scheduledIds.clear();
        _scheduleStart = null;
        for (final id in ids) {
          await AppHubPlatformChannel.resumeDownload(id);
        }
        if (mounted) setState(() {});
        await _refresh(silent: true);
      }
    }
    if (_scheduleStop != null) {
      final stopMin = _scheduleStop!.hour * 60 + _scheduleStop!.minute;
      if (nowMin == stopMin) {
        _scheduleStop = null;
        await AppHubPlatformChannel.pauseAllDownloads();
        if (mounted) setState(() {});
        await _refresh(silent: true);
      }
    }
  }

  Future<void> _showSpeedAndWifiSheet(HubStrings s) async {
    int tempLimit = _speedLimitKbps;
    bool tempWifi = _wifiOnly;
    await showModalBottomSheet<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheet) => Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                s.tr('Speed Limit & Wi-Fi Only', 'محدودیت سرعت و حالت وای‌فای'),
                style: Theme.of(ctx).textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final entry in <(int, String)>[
                    (0, s.tr('Unlimited', 'نامحدود')),
                    (512, '512 KB/s'),
                    (1000, '1 MB/s'),
                    (2000, '2 MB/s'),
                    (5000, '5 MB/s'),
                  ])
                    ChoiceChip(
                      label: Text(entry.$2),
                      selected: tempLimit == entry.$1,
                      onSelected: (_) async {
                        setSheet(() => tempLimit = entry.$1);
                        await AppHubPlatformChannel.setDownloadSpeedLimit(
                          entry.$1,
                        );
                        if (mounted) setState(() => _speedLimitKbps = entry.$1);
                      },
                    ),
                ],
              ),
              const SizedBox(height: 12),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(s.tr('Download on Wi-Fi only', 'دانلود فقط با وای‌فای')),
                subtitle: Text(
                  s.tr(
                    'Pauses active downloads if switched to mobile data',
                    'در صورت قطع وای‌فای، دانلودها متوقف می‌شوند',
                  ),
                ),
                value: tempWifi,
                onChanged: (v) async {
                  setSheet(() => tempWifi = v);
                  await AppHubPlatformChannel.setDownloadWifiOnly(v);
                  if (mounted) setState(() => _wifiOnly = v);
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _showSchedulerDialog(HubStrings s) async {
    final candidates = _tasks.where((t) => !t.isComplete).toList();
    if (candidates.isEmpty) {
      _showMessage(
        s.tr('No pending or paused downloads to schedule.', 'فایلی در صف برای زمان‌بندی وجود ندارد.'),
      );
      return;
    }
    final pickedIds = <int>{
      for (final t in candidates) t.id,
    };
    TimeOfDay start = _scheduleStart ?? TimeOfDay.now();
    TimeOfDay? stop = _scheduleStop;

    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          title: Text(s.tr('Download Scheduler', 'زمان‌بندی دانلودها')),
          content: SizedBox(
            width: double.maxFinite,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    s.tr(
                      'Order: FIFO queue (max 3 concurrent). When one finishes, the next starts automatically.',
                      'ترتیب دانلود: به ترتیب صف (FIFO) و حداکثر ۳ فایل همزمان؛ با اتمام هر فایل، بعدی خودکار شروع می‌شود.',
                    ),
                    style: Theme.of(ctx).textTheme.bodySmall,
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: () async {
                            final t = await showTimePicker(
                              context: ctx,
                              initialTime: start,
                            );
                            if (t != null) setDlg(() => start = t);
                          },
                          icon: const Icon(Icons.schedule_rounded, size: 17),
                          label: Text(
                            '${s.tr("Start", "شروع")}: ${start.format(ctx)}',
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: () async {
                            final t = await showTimePicker(
                              context: ctx,
                              initialTime: stop ?? start,
                            );
                            if (t != null) setDlg(() => stop = t);
                          },
                          icon: const Icon(Icons.timer_off_rounded, size: 17),
                          label: Text(
                            stop == null
                                ? s.tr('Stop (Optional)', 'توقف (اختیاری)')
                                : '${s.tr("Stop", "توقف")}: ${stop!.format(ctx)}',
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  for (final t in candidates)
                    CheckboxListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      value: pickedIds.contains(t.id),
                      onChanged: (v) => setDlg(() {
                        if (v == true) {
                          pickedIds.add(t.id);
                        } else {
                          pickedIds.remove(t.id);
                        }
                      }),
                      title: Text(
                        t.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: Text(s.cancel),
            ),
            FilledButton(
              onPressed: pickedIds.isEmpty
                  ? null
                  : () => Navigator.of(ctx).pop(true),
              child: Text(s.tr('Save Schedule', 'ثبت زمان‌بندی')),
            ),
          ],
        ),
      ),
    );
    if (saved == true && mounted) {
      setState(() {
        _scheduledIds
          ..clear()
          ..addAll(pickedIds);
        _scheduleStart = start;
        _scheduleStop = stop;
      });
      _showMessage(
        s.tr(
          'Scheduled ${pickedIds.length} files for ${start.format(context)}',
          '${pickedIds.length} فایل برای ساعت ${start.format(context)} زمان‌بندی شد',
        ),
      );
    }
  }

  Future<void> _pasteUrl() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text?.trim() ?? '';
    if (text.isEmpty || !mounted) return;
    final urls = _extractAllUrls(text);
    if (urls.length >= 2) {
      _urlController.text = text;
      await _showBatchLinksDialog(HubStrings.of(context), urls);
      return;
    }
    _urlController.text = _extractFirstUrl(text) ?? text;
  }

  Future<void> _showBatchLinksDialog(HubStrings s, List<String> urls) async {
    final selected = List<bool>.filled(urls.length, true);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlgState) {
          final count = selected.where((v) => v).length;
          return AlertDialog(
            title: Text(
              s.tr(
                '${urls.length} Download Links Detected',
                '${urls.length} فایل شناسایی شد — دانلود شوند؟',
              ),
            ),
            content: SizedBox(
              width: double.maxFinite,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        s.tr(
                          '$count of ${urls.length} selected',
                          '$count از ${urls.length} انتخاب شده',
                        ),
                        style: Theme.of(ctx).textTheme.bodySmall,
                      ),
                      TextButton(
                        onPressed: () => setDlgState(() {
                          final allOn = selected.every((v) => v);
                          for (var i = 0; i < selected.length; i++) {
                            selected[i] = !allOn;
                          }
                        }),
                        child: Text(
                          selected.every((v) => v)
                              ? s.clearSelection
                              : s.selectAll,
                        ),
                      ),
                    ],
                  ),
                  Flexible(
                    child: ListView.builder(
                      shrinkWrap: true,
                      itemCount: urls.length,
                      itemBuilder: (ctx, i) {
                        final u = Uri.tryParse(urls[i]);
                        final segs = u?.pathSegments ?? const <String>[];
                        final name = segs.isNotEmpty && segs.last.isNotEmpty
                            ? Uri.decodeComponent(segs.last)
                            : (u?.host ?? urls[i]);
                        return CheckboxListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          value: selected[i],
                          onChanged: (v) =>
                              setDlgState(() => selected[i] = v ?? false),
                          title: Text(
                            name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontWeight: FontWeight.w700),
                          ),
                          subtitle: Text(
                            u?.host ?? urls[i],
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 11),
                          ),
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(false),
                child: Text(s.tr('No', 'خیر')),
              ),
              FilledButton.icon(
                onPressed: count == 0
                    ? null
                    : () => Navigator.of(ctx).pop(true),
                icon: const Icon(Icons.download_rounded, size: 17),
                label: Text(
                  s.tr('Yes, Download ($count)', 'بله، دانلود ($count)'),
                ),
              ),
            ],
          );
        },
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _adding = true);
    var added = 0;
    for (var i = 0; i < urls.length; i++) {
      if (!selected[i]) continue;
      final id = await AppHubPlatformChannel.enqueueDownload(
        urls[i],
        category: _selectedNewCategory,
      );
      if (id != null) added++;
    }
    if (!mounted) return;
    setState(() => _adding = false);
    if (added > 0) {
      _urlController.clear();
      _nameController.clear();
      _showMessage(
        s.tr(
          'Queued $added files (3 concurrent)',
          '$added فایل به صف اضافه شد (۳ دانلود همزمان)',
        ),
      );
      await _refresh(silent: true);
    }
  }

  Future<void> _promptRenameTask(HubDownloadTask task) async {
    final s = HubStrings.of(context);
    final ctrl = TextEditingController(text: task.title);
    final updated = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(s.tr('Rename File', 'تغییر نام فایل')),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: InputDecoration(labelText: s.downloadNameLabel),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: Text(s.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(ctrl.text.trim()),
            child: Text(s.save),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (updated == null || updated.isEmpty) return;
    await AppHubPlatformChannel.renameDownload(task.id, updated);
    await _refresh(silent: true);
  }

  Future<void> _promptCategoryForTasks(List<int> ids) async {
    final s = HubStrings.of(context);
    final customCtrl = TextEditingController();
    final chosen = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(s.assignCategories),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final c in _presetCategories)
                    ActionChip(
                      label: Text(_catLabel(s, c)),
                      onPressed: () => Navigator.of(ctx).pop(c),
                    ),
                ],
              ),
              const SizedBox(height: 12),
              TextField(
                controller: customCtrl,
                decoration: InputDecoration(
                  isDense: true,
                  labelText: s.tr('Custom category name', 'نام دسته‌بندی دلخواه'),
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: Text(s.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(customCtrl.text.trim()),
            child: Text(s.apply),
          ),
        ],
      ),
    );
    customCtrl.dispose();
    if (chosen == null || chosen.isEmpty) return;
    for (final id in ids) {
      await AppHubPlatformChannel.setDownloadCategory(id, chosen);
    }
    await _refresh(silent: true);
  }

  void _showMessage(String message) {
    if (!mounted) return;
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(content: Text(message), behavior: SnackBarBehavior.floating),
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = HubStrings.of(context);
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;

    final allCats = <String>{
      'all',
      'apk',
      'video',
      'audio',
      'archive',
      'document',
      for (final t in _tasks) t.category,
    };

    final activeCount = _tasks.where((t) => t.isActive).length;
    final completedCount = _tasks.where((t) => t.isComplete).length;
    final totalActiveSpeed = _tasks
        .where((t) => t.isActive)
        .fold<int>(0, (sum, t) => sum + (_speeds[t.id] ?? 0));

    final filtered = _tasks.where((t) {
      if (_categoryFilter != 'all' && t.category != _categoryFilter) {
        return false;
      }
      if (_searchQuery.trim().isNotEmpty) {
        final q = _searchQuery.trim().toLowerCase();
        if (!t.title.toLowerCase().contains(q) &&
            !t.url.toLowerCase().contains(q)) {
          return false;
        }
      }
      return switch (_queueFilter) {
        'active' => t.isActive,
        'paused' => t.isPaused,
        'completed' => t.isComplete,
        'failed' => t.isFailed,
        _ => true,
      };
    }).toList();
    if (_sortMode == 'size') {
      filtered.sort((a, b) => b.totalBytes.compareTo(a.totalBytes));
    } else if (_sortMode == 'name') {
      filtered.sort(
        (a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()),
      );
    }

    return Scaffold(
      body: IceDragonBackdrop(
        child: SafeArea(
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
                child: Row(
                  children: [
                    if (widget.onClose != null)
                      IconButton(
                        tooltip: s.close,
                        onPressed: widget.onClose,
                        icon: const Icon(Icons.arrow_back_rounded),
                      ),
                    Expanded(
                      child: Text(
                        _section == 0
                            ? s.tr('Download Manager', 'دانلود منیجر')
                            : s.tr('Telegram Downloader', 'دانلودر تلگرام'),
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                    if (_section == 0 && totalActiveSpeed > 0)
                      Padding(
                        padding: const EdgeInsetsDirectional.only(end: 6),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 4,
                          ),
                          decoration: BoxDecoration(
                            color: DarkGlassPalette.mint.withValues(
                              alpha: 0.16,
                            ),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Text(
                            '${_formatBytes(totalActiveSpeed)}/s',
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: DarkGlassPalette.mint,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ),
                      ),
                    IconButton(
                      tooltip: s.refresh,
                      onPressed: () => _refresh(),
                      icon: _loading
                          ? const SizedBox.square(
                              dimension: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.refresh_rounded),
                    ),
                    if (widget.onOpenSettings != null)
                      IconButton(
                        tooltip: s.navSettings,
                        onPressed: widget.onOpenSettings,
                        icon: const Icon(Icons.settings_outlined),
                      ),
                  ],
                ),
              ),
              if (!kMyketEdition)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                  child: SegmentedButton<int>(
                    segments: [
                      ButtonSegment(
                        value: 0,
                        icon: const Icon(Icons.bolt_rounded, size: 18),
                        label: Text(s.tr('Download Manager', 'دانلود منیجر')),
                      ),
                      ButtonSegment(
                        value: 1,
                        icon: const Icon(Icons.telegram, size: 18),
                        label: Text(
                          s.tr('Telegram Downloader', 'دانلودر تلگرام'),
                        ),
                      ),
                    ],
                    selected: {_section},
                    onSelectionChanged: (v) => setState(() => _section = v.first),
                  ),
                ),
              Expanded(
                child: (_section == 1 && !kMyketEdition)
                    ? SingleChildScrollView(
                        padding: const EdgeInsets.fromLTRB(16, 4, 16, 28),
                        child: TelegramTdPanel(
                          dark: dark,
                          formatBytes: _formatBytes,
                        ),
                      )
                    : RefreshIndicator(
                        onRefresh: _refresh,
                        child: ListView(
                          padding: const EdgeInsets.fromLTRB(16, 4, 16, 28),
                          children: [
                            _buildNewDownloadCard(s, theme, dark),
                            const SizedBox(height: 14),
                            _buildQueueHeaderBar(
                              s,
                              theme,
                              activeCount,
                              completedCount,
                            ),
                            if (_tasks.isNotEmpty) ...[
                              const SizedBox(height: 8),
                              SizedBox(
                                height: 34,
                                child: ListView(
                                  scrollDirection: Axis.horizontal,
                                  children: [
                                    for (final cat in allCats)
                                      Padding(
                                        padding:
                                            const EdgeInsetsDirectional.only(
                                              end: 6,
                                            ),
                                        child: ChoiceChip(
                                          visualDensity: VisualDensity.compact,
                                          label: Text(_catLabel(s, cat)),
                                          selected: _categoryFilter == cat,
                                          onSelected: (_) => setState(
                                            () => _categoryFilter = cat,
                                          ),
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                              const SizedBox(height: 6),
                              SizedBox(
                                height: 34,
                                child: ListView(
                                  scrollDirection: Axis.horizontal,
                                  children: [
                                    for (final (key, label) in [
                                      ('all', s.all),
                                      ('active', s.downloadActive),
                                      ('paused', s.tr('Paused', 'متوقف‌شده')),
                                      ('completed', s.downloadCompleted),
                                      ('failed', s.downloadFailed),
                                    ])
                                      Padding(
                                        padding:
                                            const EdgeInsetsDirectional.only(
                                              end: 6,
                                            ),
                                        child: ChoiceChip(
                                          visualDensity: VisualDensity.compact,
                                          label: Text(label),
                                          selected: _queueFilter == key,
                                          onSelected: (_) => setState(
                                            () => _queueFilter = key,
                                          ),
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                            ],
                            if (_multiSelect && filtered.isNotEmpty)
                              _buildBatchToolbar(s, theme, filtered),
                            const SizedBox(height: 10),
                            if (filtered.isEmpty)
                              _EmptyDownloads(s: s, dark: dark)
                            else
                              for (final task in filtered) ...[
                                _DownloadTile(
                                  task: task,
                                  s: s,
                                  dark: dark,
                                  multiSelect: _multiSelect,
                                  selected: _selectedIds.contains(task.id),
                                  onToggleSelect: () => setState(() {
                                    if (_selectedIds.contains(task.id)) {
                                      _selectedIds.remove(task.id);
                                    } else {
                                      _selectedIds.add(task.id);
                                    }
                                  }),
                                  speedBytesPerSecond: _speeds[task.id] ?? 0,
                                  formatBytes: _formatBytes,
                                  catLabel: _catLabel(s, task.category),
                                  etaText: _etaText(task),
                                  statusText: _statusText(s, task),
                                  onPause: () async {
                                    await AppHubPlatformChannel.pauseDownload(
                                      task.id,
                                    );
                                    await _refresh(silent: true);
                                  },
                                  onResume: () async {
                                    await AppHubPlatformChannel.resumeDownload(
                                      task.id,
                                    );
                                    await _refresh(silent: true);
                                  },
                                  onRename: () => _promptRenameTask(task),
                                  onChangeCategory: () =>
                                      _promptCategoryForTasks([task.id]),
                                  onFallbackSystem: () async {
                                    await AppHubPlatformChannel.enqueueDownloadSystem(
                                      task.url,
                                      title: task.title,
                                    );
                                    _showMessage(stringsQueued(s));
                                    await _refresh(silent: true);
                                  },
                                  onDownloadExtractedLink: (link) =>
                                      _startDownload(
                                        urlOverride: link.url,
                                        titleOverride: link.title,
                                      ),
                                  onForgetListOnly: () async {
                                    await AppHubPlatformChannel.forgetDownload(
                                      task.id,
                                    );
                                    await _refresh(silent: true);
                                  },
                                  onDeleteFromStorage: () async {
                                    await AppHubPlatformChannel.deleteDownloadAndFile(
                                      task.id,
                                    );
                                    _showMessage(
                                      s.tr(
                                        'Deleted file & partial data from storage',
                                        'فایل و بخش‌های ناقص به‌طور کامل از حافظه پاک شد',
                                      ),
                                    );
                                    await _refresh(silent: true);
                                  },
                                  onOpen: () async {
                                    final opened =
                                        await AppHubPlatformChannel.openDownload(
                                          task.id,
                                        );
                                    if (!opened && mounted) {
                                      _showMessage(s.downloadOpenFailed);
                                    }
                                  },
                                ),
                                const SizedBox(height: 10),
                              ],
                          ],
                        ),
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  String stringsQueued(HubStrings s) => s.downloadQueued;

  Widget _buildNewDownloadCard(HubStrings s, ThemeData theme, bool dark) {
    return GlassCard(
      dark: dark,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  gradient: const LinearGradient(
                    colors: [DarkGlassPalette.cyan, DarkGlassPalette.purple],
                  ),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: const Icon(Icons.bolt_rounded, color: Colors.white),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      s.tr(
                        'Multi-Stream Pro Downloader',
                        'دانلود منیجر چندکاناله و پس‌زمینه',
                      ),
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    Text(
                      s.tr(
                        'Auto-resume · Background service · Direct links & HTML pages',
                        'ادامه خودکار · بدون قطع شدن در پس‌زمینه · استخراج خودکار لینک',
                      ),
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _urlController,
            keyboardType: TextInputType.url,
            decoration: InputDecoration(
              labelText: s.downloadUrlLabel,
              hintText: 'https://example.com/app.apk',
              prefixIcon: const Icon(Icons.link_rounded),
              suffixIcon: IconButton(
                tooltip: s.paste,
                onPressed: _pasteUrl,
                icon: const Icon(Icons.content_paste_rounded),
              ),
              filled: true,
              fillColor: theme.colorScheme.surface.withValues(alpha: 0.4),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(14),
              ),
            ),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                flex: 3,
                child: TextField(
                  controller: _nameController,
                  decoration: InputDecoration(
                    isDense: true,
                    labelText: s.downloadNameLabel,
                    hintText: s.downloadNameHint,
                    prefixIcon: const Icon(
                      Icons.drive_file_rename_outline_rounded,
                      size: 18,
                    ),
                    filled: true,
                    fillColor: theme.colorScheme.surface.withValues(alpha: 0.4),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                flex: 2,
                child: DropdownButtonFormField<String>(
                  initialValue: _selectedNewCategory,
                  isDense: true,
                  decoration: InputDecoration(
                    isDense: true,
                    labelText: s.categoryColumn,
                    filled: true,
                    fillColor: theme.colorScheme.surface.withValues(alpha: 0.4),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  items: [
                    DropdownMenuItem(
                      value: '',
                      child: Text(s.tr('Auto', 'خودکار')),
                    ),
                    for (final c in _presetCategories)
                      DropdownMenuItem(value: c, child: Text(_catLabel(s, c))),
                  ],
                  onChanged: (v) =>
                      setState(() => _selectedNewCategory = v ?? ''),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          FilledButton.icon(
            onPressed: _adding ? null : () => _startDownload(),
            icon: _adding
                ? const SizedBox.square(
                    dimension: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.download_rounded),
            label: Text(s.downloadStart),
          ),
        ],
      ),
    );
  }

  Widget _buildQueueHeaderBar(
    HubStrings s,
    ThemeData theme,
    int active,
    int completed,
  ) {
    return Wrap(
      alignment: WrapAlignment.spaceBetween,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 6,
      runSpacing: 6,
      children: [
        Text(
          s.downloadQueue,
          style: theme.textTheme.titleMedium?.copyWith(
            fontWeight: FontWeight.w800,
          ),
        ),
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            _CountPill(
              label: s.downloadActive,
              count: active,
              color: DarkGlassPalette.cyan,
            ),
            const SizedBox(width: 6),
            _CountPill(
              label: s.downloadCompleted,
              count: completed,
              color: DarkGlassPalette.mint,
            ),
            if (_tasks.isNotEmpty) ...[
              const SizedBox(width: 4),
              IconButton(
                visualDensity: VisualDensity.compact,
                tooltip: s.tr('Start All', 'شروع همه'),
                onPressed: () async {
                  await AppHubPlatformChannel.resumeAllDownloads();
                  await _refresh(silent: true);
                },
                icon: Icon(
                  Icons.play_arrow_rounded,
                  color: DarkGlassPalette.mint,
                ),
              ),
              IconButton(
                visualDensity: VisualDensity.compact,
                tooltip: s.tr('Pause All', 'توقف همه'),
                onPressed: () async {
                  await AppHubPlatformChannel.pauseAllDownloads();
                  await _refresh(silent: true);
                },
                icon: Icon(
                  Icons.pause_rounded,
                  color: DarkGlassPalette.amber,
                ),
              ),
              IconButton(
                visualDensity: VisualDensity.compact,
                tooltip: s.tr('Scheduler', 'زمان‌بندی'),
                onPressed: () => _showSchedulerDialog(s),
                icon: Icon(
                  Icons.schedule_rounded,
                  color: _scheduleStart != null ? DarkGlassPalette.cyan : null,
                ),
              ),
              IconButton(
                visualDensity: VisualDensity.compact,
                tooltip: s.tr('Speed Limit & Wi-Fi', 'محدودیت سرعت و وای‌فای'),
                onPressed: () => _showSpeedAndWifiSheet(s),
                icon: Icon(
                  Icons.speed_rounded,
                  color: (_speedLimitKbps > 0 || _wifiOnly)
                      ? DarkGlassPalette.cyan
                      : null,
                ),
              ),
              IconButton(
                visualDensity: VisualDensity.compact,
                tooltip: s.multiSelect,
                onPressed: () => setState(() {
                  _multiSelect = !_multiSelect;
                  _selectedIds.clear();
                }),
                icon: Icon(
                  _multiSelect
                      ? Icons.check_box_rounded
                      : Icons.check_box_outline_blank_rounded,
                  color: _multiSelect ? DarkGlassPalette.cyan : null,
                ),
              ),
            ],
          ],
        ),
        if (_tasks.isNotEmpty) ...[
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: TextField(
                  onChanged: (v) => setState(() => _searchQuery = v),
                  decoration: InputDecoration(
                    isDense: true,
                    prefixIcon: const Icon(Icons.search_rounded, size: 18),
                    hintText: s.tr('Search downloads…', 'جستجو در دانلودها…'),
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 8,
                    ),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              PopupMenuButton<String>(
                tooltip: s.tr('Sort', 'مرتب‌سازی'),
                initialValue: _sortMode,
                onSelected: (v) => setState(() => _sortMode = v),
                itemBuilder: (ctx) => [
                  PopupMenuItem(
                    value: 'newest',
                    child: Text(s.tr('Newest', 'جدیدترین')),
                  ),
                  PopupMenuItem(
                    value: 'size',
                    child: Text(s.tr('Largest', 'بزرگ‌ترین')),
                  ),
                  PopupMenuItem(
                    value: 'name',
                    child: Text(s.tr('Name', 'نام')),
                  ),
                ],
                child: Chip(
                  avatar: const Icon(Icons.sort_rounded, size: 16),
                  label: Text(
                    _sortMode == 'size'
                        ? s.tr('Size', 'حجم')
                        : _sortMode == 'name'
                        ? s.tr('Name', 'نام')
                        : s.tr('Newest', 'جدیدترین'),
                    style: const TextStyle(fontSize: 12),
                  ),
                ),
              ),
            ],
          ),
        ],
      ],
    );
  }

  Widget _buildBatchToolbar(
    HubStrings s,
    ThemeData theme,
    List<HubDownloadTask> filtered,
  ) {
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: DarkGlassPalette.purple.withValues(alpha: 0.16),
          borderRadius: BorderRadius.circular(14),
        ),
        child: Wrap(
          spacing: 6,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            TextButton(
              onPressed: () => setState(() {
                if (_selectedIds.length == filtered.length) {
                  _selectedIds.clear();
                } else {
                  _selectedIds
                    ..clear()
                    ..addAll(filtered.map((t) => t.id));
                }
              }),
              child: Text(
                _selectedIds.length == filtered.length
                    ? s.clearSelection
                    : s.selectAll,
              ),
            ),
            FilledButton.tonalIcon(
              onPressed: _selectedIds.isEmpty
                  ? null
                  : () async {
                      for (final id in _selectedIds) {
                        await AppHubPlatformChannel.resumeDownload(id);
                      }
                      await _refresh(silent: true);
                    },
              icon: const Icon(Icons.play_arrow_rounded, size: 16),
              label: Text(s.tr('Start', 'شروع')),
            ),
            FilledButton.tonalIcon(
              onPressed: _selectedIds.isEmpty
                  ? null
                  : () async {
                      for (final id in _selectedIds) {
                        await AppHubPlatformChannel.pauseDownload(id);
                      }
                      await _refresh(silent: true);
                    },
              icon: const Icon(Icons.pause_rounded, size: 16),
              label: Text(s.tr('Pause', 'توقف')),
            ),
            FilledButton.tonalIcon(
              onPressed: _selectedIds.isEmpty
                  ? null
                  : () => _promptCategoryForTasks(_selectedIds.toList()),
              icon: const Icon(Icons.folder_outlined, size: 16),
              label: Text(s.categories),
            ),
            FilledButton.tonalIcon(
              onPressed: _selectedIds.isEmpty
                  ? null
                  : () async {
                      for (final id in _selectedIds) {
                        await AppHubPlatformChannel.deleteDownloadAndFile(id);
                      }
                      setState(() => _selectedIds.clear());
                      await _refresh(silent: true);
                    },
              icon: Icon(
                Icons.delete_forever_rounded,
                size: 16,
                color: DarkGlassPalette.coral,
              ),
              label: Text(s.tr('Delete Files', 'حذف از حافظه')),
            ),
          ],
        ),
      ),
    );
  }

  String _catLabel(HubStrings s, String cat) => switch (cat) {
    'all' => s.all,
    'apk' => 'APK',
    'video' => s.tr('Video', 'ویدیو'),
    'audio' => s.tr('Music', 'موزیک'),
    'archive' => s.tr('Archive', 'فشرده'),
    'document' => s.tr('Docs', 'اسناد'),
    'other' => s.tr('Other', 'سایر'),
    _ => cat,
  };

  String _statusText(HubStrings s, HubDownloadTask task) =>
      switch (task.status) {
        'pending' => s.downloadPending,
        'running' => s.downloadRunning,
        'paused' => s.downloadPaused,
        'completed' => s.downloadCompleted,
        _ => s.downloadFailed,
      };

  String _etaText(HubDownloadTask task) {
    final speed = _speeds[task.id] ?? 0;
    if (!task.isActive || speed <= 0 || task.totalBytes <= task.downloadedBytes) {
      return '';
    }
    final remaining = (task.totalBytes - task.downloadedBytes) / speed;
    if (remaining < 60) return '${remaining.round()}s';
    final minutes = remaining ~/ 60;
    final secs = (remaining % 60).round();
    return '${minutes}m ${secs}s';
  }

  static List<String> _extractAllUrls(String text) {
    final matches = RegExp(
      r'https?://[^\s<>"\x27()\[\]]+',
      caseSensitive: false,
    ).allMatches(text);
    final seen = <String>{};
    final out = <String>[];
    for (final m in matches) {
      final cleaned = m.group(0)!.replaceAll(RegExp(r'[.,;]+$'), '');
      if (cleaned.isNotEmpty && seen.add(cleaned)) {
        out.add(cleaned);
      }
    }
    return out;
  }

  static String? _extractFirstUrl(String text) {
    final match = RegExp(
      r'https?://[^\s<>"\x27()]+',
      caseSensitive: false,
    ).firstMatch(text);
    return match?.group(0);
  }

  static String _formatBytes(int bytes) {
    if (bytes <= 0) return '0 B';
    const units = ['B', 'KB', 'MB', 'GB'];
    var value = bytes.toDouble();
    var idx = 0;
    while (value >= 1000 && idx < units.length - 1) {
      value /= 1000;
      idx++;
    }
    return '${value.toStringAsFixed(idx == 0 ? 0 : (idx >= 3 ? 2 : 1))} ${units[idx]}';
  }
}

class _CountPill extends StatelessWidget {
  const _CountPill({
    required this.label,
    required this.count,
    required this.color,
  });

  final String label;
  final int count;
  final Color color;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
    decoration: BoxDecoration(
      color: color.withValues(alpha: 0.16),
      borderRadius: BorderRadius.circular(999),
      border: Border.all(color: color.withValues(alpha: 0.4)),
    ),
    child: Text(
      '$label $count',
      style: TextStyle(
        color: color,
        fontSize: 11.5,
        fontWeight: FontWeight.w700,
      ),
    ),
  );
}

class _EmptyDownloads extends StatelessWidget {
  const _EmptyDownloads({required this.s, required this.dark});

  final HubStrings s;
  final bool dark;

  @override
  Widget build(BuildContext context) => GlassCard(
    dark: dark,
    child: Padding(
      padding: const EdgeInsets.symmetric(vertical: 20),
      child: Column(
        children: [
          Icon(
            Icons.download_for_offline_outlined,
            size: 44,
            color: dark ? DarkGlassPalette.cyan : Theme.of(context).primaryColor,
          ),
          const SizedBox(height: 10),
          Text(
            s.downloadEmpty,
            style: Theme.of(
              context,
            ).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w800),
          ),
          const SizedBox(height: 4),
          Text(
            s.downloadEmptyHint,
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ],
      ),
    ),
  );
}

class _DownloadTile extends StatelessWidget {
  const _DownloadTile({
    required this.task,
    required this.s,
    required this.dark,
    required this.multiSelect,
    required this.selected,
    required this.onToggleSelect,
    required this.speedBytesPerSecond,
    required this.formatBytes,
    required this.catLabel,
    required this.etaText,
    required this.statusText,
    required this.onPause,
    required this.onResume,
    required this.onRename,
    required this.onChangeCategory,
    required this.onFallbackSystem,
    required this.onDownloadExtractedLink,
    required this.onForgetListOnly,
    required this.onDeleteFromStorage,
    required this.onOpen,
  });

  final HubDownloadTask task;
  final HubStrings s;
  final bool dark;
  final bool multiSelect;
  final bool selected;
  final VoidCallback onToggleSelect;
  final int speedBytesPerSecond;
  final String Function(int) formatBytes;
  final String catLabel;
  final String etaText;
  final String statusText;
  final VoidCallback onPause;
  final VoidCallback onResume;
  final VoidCallback onRename;
  final VoidCallback onChangeCategory;
  final VoidCallback onFallbackSystem;
  final ValueChanged<DiscoveredDownloadLink> onDownloadExtractedLink;
  final VoidCallback onForgetListOnly;
  final VoidCallback onDeleteFromStorage;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final accent = switch (task.status) {
      'completed' => DarkGlassPalette.mint,
      'failed' => DarkGlassPalette.coral,
      'paused' => DarkGlassPalette.amber,
      _ => DarkGlassPalette.cyan,
    };

    final icon = switch (task.category) {
      'apk' => Icons.android_rounded,
      'video' => Icons.movie_rounded,
      'audio' => Icons.music_note_rounded,
      'archive' => Icons.folder_zip_rounded,
      _ => Icons.insert_drive_file_rounded,
    };

    final host = Uri.tryParse(task.url)?.host ?? '';

    return GlassCard(
      dark: dark,
      child: InkWell(
        onTap: multiSelect ? onToggleSelect : null,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                if (multiSelect)
                  Checkbox(
                    value: selected,
                    onChanged: (_) => onToggleSelect(),
                  ),
                Container(
                  width: 42,
                  height: 42,
                  decoration: BoxDecoration(
                    color: accent.withValues(alpha: 0.16),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Icon(icon, color: accent),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        task.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          InkWell(
                            onTap: onChangeCategory,
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: DarkGlassPalette.purple.withValues(
                                  alpha: 0.18,
                                ),
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: Text(
                                catLabel,
                                style: const TextStyle(
                                  fontSize: 10,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                          ),
                          if (host.isNotEmpty)
                            Text(
                              host,
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
                PopupMenuButton<String>(
                  onSelected: (action) {
                    switch (action) {
                      case 'rename':
                        onRename();
                      case 'cat':
                        onChangeCategory();
                      case 'forget':
                        onForgetListOnly();
                      case 'wipe':
                        onDeleteFromStorage();
                    }
                  },
                  itemBuilder: (_) => [
                    PopupMenuItem(
                      value: 'rename',
                      child: Row(
                        children: [
                          const Icon(
                            Icons.drive_file_rename_outline_rounded,
                            size: 18,
                          ),
                          const SizedBox(width: 8),
                          Text(s.tr('Rename', 'تغییر نام')),
                        ],
                      ),
                    ),
                    PopupMenuItem(
                      value: 'cat',
                      child: Row(
                        children: [
                          const Icon(Icons.folder_outlined, size: 18),
                          const SizedBox(width: 8),
                          Text(s.assignCategories),
                        ],
                      ),
                    ),
                    PopupMenuItem(
                      value: 'forget',
                      child: Row(
                        children: [
                          const Icon(Icons.playlist_remove_rounded, size: 18),
                          const SizedBox(width: 8),
                          Text(s.tr('Remove from list', 'حذف فقط از لیست')),
                        ],
                      ),
                    ),
                    PopupMenuItem(
                      value: 'wipe',
                      child: Row(
                        children: [
                          Icon(
                            Icons.delete_forever_rounded,
                            size: 18,
                            color: DarkGlassPalette.coral,
                          ),
                          const SizedBox(width: 8),
                          Text(
                            s.tr(
                              'Delete from storage',
                              'حذف کامل از حافظه گوشی',
                            ),
                            style: TextStyle(color: DarkGlassPalette.coral),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ],
            ),
            const SizedBox(height: 8),
            ClipRRect(
              borderRadius: BorderRadius.circular(999),
              child: LinearProgressIndicator(
                value: task.isComplete ? 1.0 : task.progress,
                minHeight: 7,
                backgroundColor: Colors.white12,
                color: accent,
              ),
            ),
            const SizedBox(height: 6),
            Row(
              children: [
                Expanded(
                  child: Text(
                    '$statusText · ${formatBytes(task.downloadedBytes)}'
                    '${task.totalBytes > 0 ? ' / ${formatBytes(task.totalBytes)} (${((task.progress ?? 0) * 100).round()}%)' : ''}'
                    '${speedBytesPerSecond > 0 ? ' · ⚡ ${formatBytes(speedBytesPerSecond)}/s' : ''}'
                    '${etaText.isNotEmpty ? ' · ⏱ $etaText' : ''}',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
                if (task.isComplete)
                  FilledButton.tonalIcon(
                    onPressed: onOpen,
                    icon: const Icon(Icons.open_in_new_rounded, size: 16),
                    label: Text(s.open),
                  )
                else if (task.isActive)
                  IconButton.filledTonal(
                    tooltip: s.tr('Pause', 'مکث'),
                    onPressed: onPause,
                    icon: const Icon(Icons.pause_rounded),
                  )
                else
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (task.isFailed)
                        TextButton(
                          onPressed: onFallbackSystem,
                          child: Text(
                            s.tr('System DL', 'دانلودر سیستم'),
                          ),
                        ),
                      IconButton.filledTonal(
                        tooltip: s.downloadRetry,
                        onPressed: onResume,
                        icon: const Icon(Icons.play_arrow_rounded),
                      ),
                    ],
                  ),
              ],
            ),
            if (task.isFailed && task.reasonText.isNotEmpty) ...[
              const SizedBox(height: 4),
              Text(
                task.reasonText,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: DarkGlassPalette.coral,
                ),
              ),
            ],
            if (task.discoveredLinks.isNotEmpty) ...[
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final link in task.discoveredLinks.take(6))
                    ActionChip(
                      avatar: const Icon(Icons.download_rounded, size: 15),
                      label: Text(
                        link.title,
                        overflow: TextOverflow.ellipsis,
                      ),
                      onPressed: () => onDownloadExtractedLink(link),
                    ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}
