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
  });

  final String? sharedText;
  final VoidCallback? onSharedTextConsumed;
  final VoidCallback? onClose;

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
  bool _loading = true;
  bool _adding = false;
  int _section = 0; // 0 = IDM/ABDM, 1 = Telegram TDownloader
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
      _showMessage(strings.downloadTelegramPostLink);
      return;
    }
    setState(() => _adding = true);
    final id = await AppHubPlatformChannel.enqueueDownload(
      uri.toString(),
      title: _nameController.text.trim(),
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

  Future<void> _shareToTelegram() async {
    final strings = HubStrings.of(context);
    final link = _urlController.text.trim();
    if (link.isEmpty) {
      _showMessage(strings.downloadNoLinkToShare);
      return;
    }
    await AppHubPlatformChannel.shareText(
      link,
      subject: strings.downloadsTitle,
    );
  }

  Future<void> _cancel(HubDownloadTask task) async {
    await AppHubPlatformChannel.cancelDownload(task.id);
    await _refresh();
  }

  Future<void> _forget(HubDownloadTask task) async {
    await AppHubPlatformChannel.forgetDownload(task.id);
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
    final active = _tasks.where((task) => task.isActive).length;
    final done = _tasks.where((task) => task.isComplete).length;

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
          title: Text(s.downloadsTitle),
          backgroundColor: Colors.transparent,
          actions: [
            IconButton(
              tooltip: s.refresh,
              onPressed: _refresh,
              icon: const Icon(Icons.refresh_rounded),
            ),
          ],
        ),
        body: RefreshIndicator(
          onRefresh: _refresh,
          child: ListView(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.fromLTRB(14, 4, 14, 28),
            children: [
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: SegmentedButton<int>(
                  segments: [
                    ButtonSegment<int>(
                      value: 0,
                      icon: const Icon(Icons.bolt_rounded, size: 18),
                      label: Text(s.tr('IDM / ABDM', 'دانلودر حرفه‌ای')),
                    ),
                    ButtonSegment<int>(
                      value: 1,
                      icon: const Icon(Icons.telegram_rounded, size: 18),
                      label: Text(s.tr('Telegram', 'تلگرام (نامحدود)')),
                    ),
                  ],
                  selected: {_section},
                  onSelectionChanged: (sel) =>
                      setState(() => _section = sel.first),
                ),
              ),
              if (_section == 1) ...[
                TelegramTdPanel(dark: dark, formatBytes: _formatBytes),
                const SizedBox(height: 60),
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
                                s.downloadsTitle,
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
                      ],
                    ),
                    const SizedBox(height: 18),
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
                    const SizedBox(height: 8),
                    Text(
                      s.downloadDirectLinkNote,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 14),
                    FilledButton.icon(
                      onPressed: _adding ? null : _startDownload,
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
              ),
              const SizedBox(height: 12),
              GlassCard(
                dark: dark,
                accentColor: DarkGlassPalette.purple,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        const Icon(
                          Icons.telegram,
                          color: DarkGlassPalette.cyan,
                          size: 24,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            s.downloadTelegramTitle,
                            style: theme.textTheme.titleSmall?.copyWith(
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 7),
                    Text(
                      s.downloadTelegramBody,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                        height: 1.45,
                      ),
                    ),
                    const SizedBox(height: 10),
                    OutlinedButton.icon(
                      onPressed: _shareToTelegram,
                      icon: const Icon(Icons.ios_share_rounded, size: 18),
                      label: Text(s.downloadShareTelegram),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 18),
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
                  const SizedBox(width: 7),
                  _CountPill(
                    label: s.downloadCompleted,
                    count: done,
                    color: DarkGlassPalette.mint,
                  ),
                ],
              ),
              const SizedBox(height: 10),
              if (_loading)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 36),
                  child: Center(child: CircularProgressIndicator()),
                )
              else if (_tasks.isEmpty)
                _EmptyDownloads(s: s, dark: dark)
              else
                for (final task in _tasks) ...[
                  _DownloadTile(
                    task: task,
                    s: s,
                    dark: dark,
                    speedBytesPerSecond: _speeds[task.id] ?? 0,
                    formatBytes: _formatBytes,
                    statusText: _statusText,
                    onOpen: () => _open(task),
                    onPause: () => _pause(task),
                    onResume: () => _resume(task),
                    onCancel: () => _cancel(task),
                    onRetry: () {
                      _urlController.text = task.url;
                      _startDownload();
                    },
                    onForget: () => _forget(task),
                  ),
                  const SizedBox(height: 8),
                ],
              ],
              const SizedBox(height: 60),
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
      style: Theme.of(context).textTheme.labelSmall
          ?.copyWith(color: color, fontWeight: FontWeight.w800),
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
            style: Theme.of(context).textTheme.titleSmall
                ?.copyWith(fontWeight: FontWeight.w800),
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
    required this.statusText,
    required this.onOpen,
    required this.onPause,
    required this.onResume,
    required this.onCancel,
    required this.onRetry,
    required this.onForget,
  });

  final HubDownloadTask task;
  final HubStrings s;
  final bool dark;
  final int speedBytesPerSecond;
  final String Function(int) formatBytes;
  final String Function(HubStrings, String) statusText;
  final VoidCallback onOpen;
  final VoidCallback onPause;
  final VoidCallback onResume;
  final VoidCallback onCancel;
  final VoidCallback onRetry;
  final VoidCallback onForget;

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
    final details = task.totalBytes > 0
        ? '${formatBytes(task.downloadedBytes)} / ${formatBytes(task.totalBytes)}'
        : formatBytes(task.downloadedBytes);
    final speed = speedBytesPerSecond > 0 && task.status == 'running'
        ? ' · ${formatBytes(speedBytesPerSecond)}/s'
        : '';
    final host = Uri.tryParse(task.url)?.host ?? task.url;

    return GlassCard(
      dark: dark,
      padding: const EdgeInsets.fromLTRB(12, 11, 8, 11),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: statusColor.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(13),
                ),
                child: Icon(
                  task.isComplete
                      ? Icons.task_alt_rounded
                      : Icons.insert_drive_file_outlined,
                  color: statusColor,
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
                      host,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              PopupMenuButton<String>(
                tooltip: s.downloadRemoveHistory,
                onSelected: (_) => onForget(),
                itemBuilder: (_) => [
                  PopupMenuItem(
                    value: 'forget',
                    child: Text(s.downloadRemoveHistory),
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 9),
          if (task.isActive || task.status == 'paused')
            LinearProgressIndicator(
              value: task.status == 'paused' ? percent : percent,
            ),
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
                  '${statusText(s, task.status)} · $details$speed',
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
