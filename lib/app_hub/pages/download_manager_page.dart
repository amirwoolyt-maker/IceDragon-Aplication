import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../platform/app_hub_platform.dart';
import '../../theme/hub_theme.dart';
import '../download_task.dart';
import '../hub_strings.dart';
import 'telegram_td_panel.dart';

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
  List<HubDownloadTask> _tasks = const [];
  Timer? _poller;
  bool _loading = false;
  bool _adding = false;
  int _section = 0; // 0 = Download Manager (ABDM/IDM), 1 = Telegram Downloader
  int _connections = 4; // 1, 4, 8
  String _queueFilter = 'all'; // all | active | paused | completed | failed
  String? _lastSharedText;

  @override
  void initState() {
    super.initState();
    _acceptSharedText(widget.sharedText);
    unawaited(_refresh());
    _poller = Timer.periodic(const Duration(seconds: 1), (_) => _refresh());
  }

  @override
  void didUpdateWidget(covariant DownloadManagerPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.sharedText != oldWidget.sharedText) {
      _acceptSharedText(widget.sharedText);
    }
  }

  void _acceptSharedText(String? text) {
    final value = text?.trim() ?? '';
    if (value.isEmpty || value == _lastSharedText) return;
    _lastSharedText = value;
    final match = RegExp(
      r'https?://[^\s<>"\]\[)]+',
      caseSensitive: false,
    ).firstMatch(value);
    _urlController.text = (match?.group(0) ?? value).replaceFirst(
      RegExp(r'[.,;!?]+$'),
      '',
    );
    widget.onSharedTextConsumed?.call();
  }

  Future<void> _refresh() async {
    final raw = await AppHubPlatformChannel.listDownloads();
    if (!mounted) return;
    final now = DateTime.now();
    final items = raw.map(HubDownloadTask.fromPlatformMap).toList();
    for (final item in items) {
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
    final existing = items.map((item) => item.id).toSet();
    _samples.removeWhere((id, _) => !existing.contains(id));
    _speeds.removeWhere((id, _) => !existing.contains(id));
    if (!_loading && items.isEmpty && _tasks.isEmpty) return;
    setState(() {
      _tasks = items;
      _loading = false;
    });
  }

  Future<void> _startDownload() async {
    final strings = HubStrings.of(context);
    final raw = _urlController.text.trim();
    final uri = Uri.tryParse(raw);
    if (uri == null ||
        !const {'http', 'https'}.contains(uri.scheme.toLowerCase()) ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty) {
      _showMessage(strings.downloadInvalidUrl);
      return;
    }
    final host = uri.host.toLowerCase();
    if (host == 't.me' ||
        host.endsWith('.t.me') ||
        host == 'telegram.me' ||
        host.endsWith('.telegram.me')) {
      setState(() => _section = 1);
      _showMessage(strings.downloadTelegramPostLink);
      return;
    }
    setState(() => _adding = true);
    final id = await AppHubPlatformChannel.enqueueDownload(
      uri.toString(),
      title: _nameController.text.trim(),
      connections: _connections,
    );
    if (!mounted) return;
    setState(() => _adding = false);
    if (id == null) {
      _showMessage(strings.downloadEnqueueFailed);
      return;
    }
    _urlController.clear();
    _nameController.clear();
    _showMessage(strings.downloadQueued);
    await _refresh();
  }

  Future<void> _pasteLink() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text?.trim() ?? '';
    if (text.isEmpty || !mounted) return;
    final match = RegExp(
      r'https?://[^\s<>"\]\[)]+',
      caseSensitive: false,
    ).firstMatch(text);
    _urlController.text = match?.group(0) ?? text;
  }

  Future<void> _cancel(HubDownloadTask task) async {
    await AppHubPlatformChannel.cancelDownload(task.id);
    await _refresh();
  }

  Future<void> _forget(HubDownloadTask task) async {
    await AppHubPlatformChannel.forgetDownload(task.id);
    await _refresh();
  }

  Future<void> _clearCompleted() async {
    for (final t in _tasks.where((e) => e.isComplete)) {
      await AppHubPlatformChannel.forgetDownload(t.id);
    }
    await _refresh();
  }

  Future<void> _pause(HubDownloadTask task) async {
    await AppHubPlatformChannel.pauseDownload(task.id);
    await _refresh();
  }

  Future<void> _resume(HubDownloadTask task) async {
    await AppHubPlatformChannel.resumeDownload(task.id);
    await _refresh();
  }

  Future<void> _open(HubDownloadTask task) async {
    if (!await AppHubPlatformChannel.openDownload(task.id) && mounted) {
      _showMessage(HubStrings.of(context).downloadOpenFailed);
    }
  }

  Future<void> _copyLink(HubDownloadTask task) async {
    await Clipboard.setData(ClipboardData(text: task.url));
    if (mounted) {
      _showMessage(HubStrings.of(context).tr('Link copied.', 'لینک کپی شد.'));
    }
  }

  void _showMessage(String text) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(text), behavior: SnackBarBehavior.floating),
    );
  }

  String _formatBytes(int bytes) {
    if (bytes < 0) return '—';
    if (bytes < 1024) return '$bytes B';
    const units = ['KB', 'MB', 'GB', 'TB'];
    var size = bytes / 1024;
    var unit = 0;
    while (size >= 1024 && unit < units.length - 1) {
      size /= 1024;
      unit++;
    }
    return '${size.toStringAsFixed(size >= 100 ? 0 : 1)} ${units[unit]}';
  }

  String _formatEta(int remainingBytes, int speedBps) {
    if (remainingBytes <= 0 || speedBps <= 0) return '';
    final sec = (remainingBytes / speedBps).ceil();
    if (sec < 60) return '${sec}s';
    final min = sec ~/ 60;
    if (min < 60) return '${min}m ${sec % 60}s';
    return '${min ~/ 60}h ${min % 60}m';
  }

  String _statusText(HubStrings s, String status) => switch (status) {
    'pending' => s.downloadPending,
    'running' => s.downloadRunning,
    'paused' => s.downloadPaused,
    'completed' => s.downloadCompleted,
    _ => s.downloadFailed,
  };

  @override
  void dispose() {
    _poller?.cancel();
    _urlController.dispose();
    _nameController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = HubStrings.of(context);
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    final bottomPad = MediaQuery.paddingOf(context).bottom;
    final active = _tasks.where((task) => task.isActive).length;
    final done = _tasks.where((task) => task.isComplete).length;
    final totalSpeed = _tasks
        .where((t) => t.status == 'running')
        .fold<int>(0, (sum, t) => sum + (_speeds[t.id] ?? 0));

    final visibleTasks = [
      for (final t in _tasks)
        if (_queueFilter == 'all' ||
            (_queueFilter == 'active' && t.isActive) ||
            t.status == _queueFilter)
          t,
    ];

    return IceDragonBackdrop(
      child: Scaffold(
        backgroundColor: Colors.transparent,
        appBar: AppBar(
          leading: widget.onClose == null
              ? null
              : IconButton(
                  tooltip: s.close,
                  onPressed: widget.onClose,
                  icon: const Icon(Icons.arrow_back_rounded),
                ),
          title: Text(
            _section == 0
                ? s.tr('Download Manager', 'دانلود منیجر')
                : s.tr('Telegram Downloader', 'دانلودر تلگرام'),
          ),
          backgroundColor: Colors.transparent,
          actions: [
            IconButton(
              tooltip: s.refresh,
              onPressed: _refresh,
              icon: const Icon(Icons.refresh_rounded),
            ),
            if (widget.onOpenSettings != null)
              IconButton(
                tooltip: s.appHubSettingsTitle,
                onPressed: widget.onOpenSettings,
                icon: const Icon(Icons.settings_outlined),
              ),
          ],
        ),
        body: RefreshIndicator(
          onRefresh: _refresh,
          child: ListView(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: EdgeInsets.fromLTRB(14, 4, 14, 24 + bottomPad),
            children: [
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: SegmentedButton<int>(
                  showSelectedIcon: false,
                  segments: [
                    ButtonSegment<int>(
                      value: 0,
                      icon: const Icon(Icons.bolt_rounded, size: 18),
                      label: Text(s.tr('Download Manager', 'دانلود منیجر')),
                    ),
                    ButtonSegment<int>(
                      value: 1,
                      icon: const Icon(Icons.telegram_rounded, size: 18),
                      label: Text(
                        s.tr('Telegram Downloader', 'دانلودر تلگرام'),
                      ),
                    ),
                  ],
                  selected: {_section},
                  onSelectionChanged: (sel) =>
                      setState(() => _section = sel.first),
                ),
              ),
              if (_section == 1) ...[
                TelegramTdPanel(dark: dark, formatBytes: _formatBytes),
                const SizedBox(height: 24),
              ] else ...[
                GlassCard(
                  dark: dark,
                  accentColor: DarkGlassPalette.cyan,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          Container(
                            width: 46,
                            height: 46,
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(15),
                              gradient: const LinearGradient(
                                colors: [
                                  DarkGlassPalette.cyan,
                                  DarkGlassPalette.purple,
                                ],
                              ),
                            ),
                            child: const Icon(
                              Icons.downloading_rounded,
                              color: Colors.white,
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  s.tr('Download Manager', 'دانلود منیجر'),
                                  style: theme.textTheme.titleMedium?.copyWith(
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                                const SizedBox(height: 3),
                                Text(
                                  s.downloadsSubtitle,
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: theme.colorScheme.onSurfaceVariant,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          if (totalSpeed > 0)
                            _CountPill(
                              label: '${_formatBytes(totalSpeed)}/s',
                              count: active,
                              color: DarkGlassPalette.mint,
                            ),
                        ],
                      ),
                      const SizedBox(height: 16),
                      TextField(
                        controller: _urlController,
                        keyboardType: TextInputType.url,
                        textInputAction: TextInputAction.next,
                        minLines: 1,
                        maxLines: 3,
                        decoration: InputDecoration(
                          labelText: s.downloadUrlLabel,
                          hintText: s.downloadUrlHint,
                          prefixIcon: const Icon(Icons.link_rounded),
                          suffixIcon: IconButton(
                            tooltip: s.paste,
                            onPressed: _pasteLink,
                            icon: const Icon(Icons.content_paste_rounded),
                          ),
                        ),
                      ),
                      const SizedBox(height: 10),
                      TextField(
                        controller: _nameController,
                        textInputAction: TextInputAction.done,
                        onSubmitted: (_) => _startDownload(),
                        decoration: InputDecoration(
                          labelText: s.downloadNameLabel,
                          hintText: s.downloadNameHint,
                          prefixIcon: const Icon(
                            Icons.drive_file_rename_outline_rounded,
                          ),
                        ),
                      ),
                      const SizedBox(height: 10),
                      // ABDM / IDM multi-connection selector
                      Row(
                        children: [
                          const Icon(
                            Icons.hub_rounded,
                            size: 16,
                            color: DarkGlassPalette.cyan,
                          ),
                          const SizedBox(width: 6),
                          Text(
                            s.tr('Connections:', 'اتصال همزمان:'),
                            style: theme.textTheme.labelMedium?.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(width: 8),
                          for (final count in [1, 4, 8])
                            Padding(
                              padding: const EdgeInsetsDirectional.only(end: 6),
                              child: ChoiceChip(
                                visualDensity: VisualDensity.compact,
                                label: Text('${count}x'),
                                selected: _connections == count,
                                onSelected: (_) =>
                                    setState(() => _connections = count),
                              ),
                            ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      FilledButton.icon(
                        onPressed: _adding ? null : _startDownload,
                        icon: _adding
                            ? const SizedBox.square(
                                dimension: 18,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : const Icon(Icons.download_rounded),
                        label: Text(s.downloadStart),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 16),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        s.downloadQueue,
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                    _CountPill(
                      label: s.downloadActive,
                      count: active,
                      color: DarkGlassPalette.cyan,
                    ),
                    const SizedBox(width: 6),
                    _CountPill(
                      label: s.downloadCompleted,
                      count: done,
                      color: DarkGlassPalette.mint,
                    ),
                  ],
                ),
                if (_tasks.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  SizedBox(
                    height: 36,
                    child: ListView(
                      scrollDirection: Axis.horizontal,
                      children: [
                        for (final (key, label) in [
                          ('all', s.all),
                          ('active', s.downloadActive),
                          ('paused', s.tr('Paused', 'مکث')),
                          ('completed', s.downloadCompleted),
                          ('failed', s.downloadFailed),
                        ])
                          Padding(
                            padding: const EdgeInsetsDirectional.only(end: 6),
                            child: ChoiceChip(
                              label: Text(label),
                              selected: _queueFilter == key,
                              onSelected: (_) =>
                                  setState(() => _queueFilter = key),
                            ),
                          ),
                        if (done > 0)
                          ActionChip(
                            avatar: const Icon(
                              Icons.cleaning_services_outlined,
                              size: 15,
                            ),
                            label: Text(s.tr('Clear done', 'پاک‌سازی')),
                            onPressed: _clearCompleted,
                          ),
                      ],
                    ),
                  ),
                ],
                const SizedBox(height: 10),
                if (_loading)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 36),
                    child: Center(child: CircularProgressIndicator()),
                  )
                else if (visibleTasks.isEmpty)
                  _EmptyDownloads(s: s, dark: dark)
                else
                  for (final task in visibleTasks) ...[
                    _DownloadTile(
                      task: task,
                      s: s,
                      dark: dark,
                      speedBytesPerSecond: _speeds[task.id] ?? 0,
                      formatBytes: _formatBytes,
                      etaText: (task.status == 'running' &&
                              task.totalBytes > task.downloadedBytes)
                          ? _formatEta(
                              task.totalBytes - task.downloadedBytes,
                              _speeds[task.id] ?? 0,
                            )
                          : '',
                      statusText: _statusText,
                      onOpen: () => _open(task),
                      onPause: () => _pause(task),
                      onResume: () => _resume(task),
                      onCancel: () => _cancel(task),
                      onRetry: () => _resume(task),
                      onCopyLink: () => _copyLink(task),
                      onForget: () => _forget(task),
                    ),
                    const SizedBox(height: 8),
                  ],
              ],
            ],
          ),
        ),
      ),
    );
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
    padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
    decoration: BoxDecoration(
      color: color.withValues(alpha: 0.12),
      borderRadius: BorderRadius.circular(20),
      border: Border.all(color: color.withValues(alpha: 0.25)),
    ),
    child: Text(
      '$label $count',
      style: Theme.of(context).textTheme.labelSmall?.copyWith(
        color: color,
        fontWeight: FontWeight.w800,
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
      padding: const EdgeInsets.symmetric(vertical: 22, horizontal: 8),
      child: Column(
        children: [
          const Icon(
            Icons.cloud_download_outlined,
            size: 40,
            color: DarkGlassPalette.cyan,
          ),
          const SizedBox(height: 10),
          Text(
            s.downloadEmpty,
            style: Theme.of(
              context,
            ).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w800),
          ),
          const SizedBox(height: 5),
          Text(
            s.downloadEmptyHint,
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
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
    required this.speedBytesPerSecond,
    required this.formatBytes,
    required this.etaText,
    required this.statusText,
    required this.onOpen,
    required this.onPause,
    required this.onResume,
    required this.onCancel,
    required this.onRetry,
    required this.onCopyLink,
    required this.onForget,
  });

  final HubDownloadTask task;
  final HubStrings s;
  final bool dark;
  final int speedBytesPerSecond;
  final String Function(int) formatBytes;
  final String etaText;
  final String Function(HubStrings, String) statusText;
  final VoidCallback onOpen;
  final VoidCallback onPause;
  final VoidCallback onResume;
  final VoidCallback onCancel;
  final VoidCallback onRetry;
  final VoidCallback onCopyLink;
  final VoidCallback onForget;

  String _extBadge() {
    final name = task.title;
    final dot = name.lastIndexOf('.');
    if (dot <= 0 || dot >= name.length - 1) return '';
    final ext = name.substring(dot + 1).toUpperCase();
    return ext.length <= 5 ? ext : '';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final statusColor = switch (task.status) {
      'completed' => DarkGlassPalette.mint,
      'failed' => DarkGlassPalette.coral,
      'running' => DarkGlassPalette.cyan,
      _ => DarkGlassPalette.amber,
    };
    final percent = task.progress;
    final pctLabel = percent != null ? '${(percent * 100).round()}%' : '';
    final details = task.totalBytes > 0
        ? '${formatBytes(task.downloadedBytes)} / ${formatBytes(task.totalBytes)}'
        : formatBytes(task.downloadedBytes);
    final speed = speedBytesPerSecond > 0 && task.status == 'running'
        ? ' · ${formatBytes(speedBytesPerSecond)}/s'
        : '';
    final eta = etaText.isNotEmpty ? ' · $etaText' : '';
    final host = Uri.tryParse(task.url)?.host ?? task.url;
    final ext = _extBadge();

    return GlassCard(
      dark: dark,
      padding: const EdgeInsets.fromLTRB(12, 11, 8, 11),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Container(
                width: 42,
                height: 42,
                decoration: BoxDecoration(
                  color: statusColor.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(13),
                  border: Border.all(
                    color: statusColor.withValues(alpha: 0.30),
                  ),
                ),
                child: Center(
                  child: ext.isNotEmpty && !task.isComplete
                      ? Text(
                          ext,
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: statusColor,
                            fontWeight: FontWeight.w900,
                            fontSize: 10,
                          ),
                        )
                      : Icon(
                          task.isComplete
                              ? Icons.task_alt_rounded
                              : Icons.insert_drive_file_outlined,
                          color: statusColor,
                        ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      task.title.isEmpty ? host : task.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    Text(
                      '$host${task.connections > 1 ? ' · ${task.connections}x' : ''}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              if (pctLabel.isNotEmpty && !task.isComplete)
                Padding(
                  padding: const EdgeInsetsDirectional.only(end: 4),
                  child: Text(
                    pctLabel,
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: statusColor,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
              PopupMenuButton<String>(
                tooltip: s.downloadRemoveHistory,
                onSelected: (v) {
                  if (v == 'copy') {
                    onCopyLink();
                  } else {
                    onForget();
                  }
                },
                itemBuilder: (_) => [
                  PopupMenuItem(
                    value: 'copy',
                    child: Text(s.tr('Copy link', 'کپی لینک')),
                  ),
                  PopupMenuItem(
                    value: 'forget',
                    child: Text(s.downloadRemoveHistory),
                  ),
                ],
              ),
            ],
          ),
          if (task.isActive || task.status == 'paused') ...[
            const SizedBox(height: 9),
            ClipRRect(
              borderRadius: BorderRadius.circular(6),
              child: LinearProgressIndicator(value: percent, minHeight: 6),
            ),
          ],
          const SizedBox(height: 7),
          Row(
            children: [
              Container(
                width: 7,
                height: 7,
                decoration: BoxDecoration(
                  color: statusColor,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  '${statusText(s, task.status)} · $details$speed$eta',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
              if (task.isComplete)
                IconButton(
                  tooltip: s.downloadOpen,
                  onPressed: onOpen,
                  icon: const Icon(Icons.open_in_new_rounded, size: 20),
                )
              else if (task.status == 'failed') ...[
                IconButton(
                  tooltip: s.downloadRetry,
                  onPressed: onRetry,
                  icon: const Icon(Icons.refresh_rounded, size: 20),
                ),
                IconButton(
                  tooltip: s.downloadRemoveHistory,
                  onPressed: onForget,
                  icon: const Icon(Icons.close_rounded, size: 20),
                ),
              ] else if (task.status == 'paused') ...[
                IconButton(
                  tooltip: s.downloadRetry,
                  onPressed: onResume,
                  icon: const Icon(Icons.play_arrow_rounded, size: 22),
                ),
                IconButton(
                  tooltip: s.downloadCancel,
                  onPressed: onCancel,
                  icon: const Icon(Icons.close_rounded, size: 20),
                ),
              ] else ...[
                IconButton(
                  tooltip: s.downloadPaused,
                  onPressed: onPause,
                  icon: const Icon(Icons.pause_rounded, size: 20),
                ),
                IconButton(
                  tooltip: s.downloadCancel,
                  onPressed: onCancel,
                  icon: const Icon(Icons.close_rounded, size: 20),
                ),
              ],
            ],
          ),
          if (task.status == 'failed' &&
              (task.reason != 0 || task.reasonText.isNotEmpty))
            Text(
              task.reasonText.isEmpty
                  ? 'Android download error ${task.reason}'
                  : task.reasonText,
              style: theme.textTheme.labelSmall?.copyWith(
                color: DarkGlassPalette.coral,
              ),
            ),
        ],
      ),
    );
  }
}
