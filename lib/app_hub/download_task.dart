import 'dart:convert';

class DiscoveredDownloadLink {
  const DiscoveredDownloadLink({required this.title, required this.url});

  final String title;
  final String url;
}

class HubDownloadTask {
  const HubDownloadTask({
    required this.id,
    required this.url,
    required this.title,
    required this.status,
    required this.totalBytes,
    required this.downloadedBytes,
    required this.reason,
    required this.reasonText,
    this.supportsRanges = false,
    this.connections = 8,
    this.category = 'other',
    this.speedBps = 0,
    this.localUri = '',
    this.discoveredLinks = const [],
    this.sortOrder = 0,
    this.scheduledStartMs = 0,
    this.scheduledStopMs = 0,
  });

  factory HubDownloadTask.fromPlatformMap(Map<Object?, Object?> map) {
    int asInt(Object? value, {int fallback = 0}) =>
        value is num ? value.toInt() : int.tryParse('$value') ?? fallback;

    String normalizeStatus(Object? raw) {
      final s = '${raw ?? 'failed'}'.toLowerCase().trim();
      return switch (s) {
        '1' || 'pending' => 'pending',
        '2' || 'running' => 'running',
        '4' || 'paused' => 'paused',
        '8' || 'successful' || 'completed' => 'completed',
        '16' || 'failed' => 'failed',
        _ => s,
      };
    }

    final links = <DiscoveredDownloadLink>[];
    final rawLinksJson = '${map['discoveredLinksJson'] ?? ''}'.trim();
    if (rawLinksJson.isNotEmpty) {
      try {
        final decoded = jsonDecode(rawLinksJson);
        if (decoded is List) {
          for (final item in decoded) {
            if (item is Map) {
              final url = '${item['url'] ?? ''}'.trim();
              if (url.isNotEmpty) {
                links.add(
                  DiscoveredDownloadLink(
                    title: '${item['title'] ?? url}',
                    url: url,
                  ),
                );
              }
            }
          }
        }
      } on FormatException {
        // Ignore malformed extracted links payload.
      }
    }

    final title = '${map['title'] ?? ''}';
    final url = '${map['url'] ?? ''}';
    final mime = '${map['mediaMimeType'] ?? ''}';
    final rawCat = '${map['category'] ?? ''}'.trim();
    final resolvedCategory = (rawCat.isNotEmpty && rawCat != 'other')
        ? rawCat
        : inferCategory(title: title, url: url, mimeType: mime);

    final rawReason = map['reason'];
    final reasonStr = '${map['reasonText'] ?? ''}'.trim().isNotEmpty
        ? '${map['reasonText']}'
        : (rawReason is String ? rawReason : '');

    return HubDownloadTask(
      id: asInt(map['id'], fallback: -1),
      url: url,
      title: title,
      status: normalizeStatus(map['status']),
      totalBytes: asInt(map['totalBytes'], fallback: -1),
      downloadedBytes: asInt(map['downloadedBytes']),
      reason: rawReason is num ? rawReason.toInt() : 0,
      reasonText: reasonStr,
      supportsRanges: map['supportsRanges'] == true,
      connections: asInt(map['connections'], fallback: 8).clamp(1, 16),
      category: resolvedCategory,
      speedBps: asInt(map['speedBps']),
      localUri: '${map['localUri'] ?? ''}',
      discoveredLinks: links,
      sortOrder: asInt(map['sortOrder']),
      scheduledStartMs: asInt(map['scheduledStartMs']),
      scheduledStopMs: asInt(map['scheduledStopMs']),
    );
  }

  static String inferCategory({
    required String title,
    String url = '',
    String mimeType = '',
  }) {
    String cleanExt(String raw) {
      final base = raw.split('#').first.split('?').first.trim();
      final unnumbered = base.replaceFirst(
        RegExp(r'\s*\(\d+\)(?=\.[^./\\]+$)'),
        '',
      );
      final idx = unnumbered.lastIndexOf('.');
      if (idx < 0 || idx >= unnumbered.length - 1) return '';
      return unnumbered.substring(idx + 1).trim().toLowerCase();
    }

    final exts = <String>[cleanExt(title)];
    final parsed = Uri.tryParse(url);
    if (parsed != null) {
      if (parsed.pathSegments.isNotEmpty) {
        exts.add(cleanExt(parsed.pathSegments.last));
      }
      for (final k in const ['file', 'filename', 'name', 'download']) {
        final v = parsed.queryParameters[k];
        if (v != null && v.isNotEmpty) exts.add(cleanExt(v));
      }
    }
    final m = mimeType.toLowerCase();
    if (m.contains('package-archive')) return 'apk';

    for (final ext in exts) {
      if (ext.isEmpty) continue;
      if (const {'apk', 'apks', 'apkm', 'xapk', 'aab'}.contains(ext)) {
        return 'apk';
      }
      if (const {
        'mp4',
        'mkv',
        'avi',
        'mov',
        'webm',
        'm4v',
        'ts',
        'flv',
        '3gp',
      }.contains(ext)) {
        return 'video';
      }
      if (const {
        'mp3',
        'm4a',
        'flac',
        'wav',
        'ogg',
        'opus',
        'aac',
      }.contains(ext)) {
        return 'audio';
      }
      if (const {
        'zip',
        'rar',
        '7z',
        'tar',
        'gz',
        'bz2',
        'xz',
        'iso',
        'tgz',
      }.contains(ext)) {
        return 'archive';
      }
      if (const {
        'pdf',
        'doc',
        'docx',
        'xls',
        'xlsx',
        'ppt',
        'pptx',
        'txt',
        'epub',
      }.contains(ext)) {
        return 'document';
      }
    }
    if (m.startsWith('video/')) return 'video';
    if (m.startsWith('audio/')) return 'audio';
    if (m.startsWith('text/') || m.contains('pdf')) return 'document';
    return 'other';
  }

  final int id;
  final String url;
  final String title;
  final String status;
  final int totalBytes;
  final int downloadedBytes;
  final int reason;
  final String reasonText;
  final bool supportsRanges;
  final int connections;
  final String category;
  final int speedBps;
  final String localUri;
  final List<DiscoveredDownloadLink> discoveredLinks;
  final int sortOrder;
  final int scheduledStartMs;
  final int scheduledStopMs;

  bool get hasSchedule => scheduledStartMs > 0 || scheduledStopMs > 0;

  bool get isComplete => status == 'completed';
  bool get isActive => status == 'running' || status == 'pending';
  bool get isPaused => status == 'paused';
  bool get isFailed => status == 'failed';
  double? get progress =>
      totalBytes > 0 ? (downloadedBytes / totalBytes).clamp(0.0, 1.0) : null;
}
