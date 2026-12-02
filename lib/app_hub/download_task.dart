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
    this.connections = 4,
    this.category = 'other',
    this.speedBps = 0,
    this.localUri = '',
    this.proxySpec = '',
    this.discoveredLinks = const [],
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

    final rawReason = map['reason'];
    final reasonStr = '${map['reasonText'] ?? ''}'.trim().isNotEmpty
        ? '${map['reasonText']}'
        : (rawReason is String ? rawReason : '');

    return HubDownloadTask(
      id: asInt(map['id'], fallback: -1),
      url: '${map['url'] ?? ''}',
      title: '${map['title'] ?? ''}',
      status: normalizeStatus(map['status']),
      totalBytes: asInt(map['totalBytes'], fallback: -1),
      downloadedBytes: asInt(map['downloadedBytes']),
      reason: rawReason is num ? rawReason.toInt() : 0,
      reasonText: reasonStr,
      supportsRanges: map['supportsRanges'] == true,
      connections: asInt(map['connections'], fallback: 4).clamp(1, 16),
      category: '${map['category'] ?? 'other'}'.trim().ifEmpty('other'),
      speedBps: asInt(map['speedBps']),
      localUri: '${map['localUri'] ?? ''}',
      proxySpec: '${map['proxySpec'] ?? ''}',
      discoveredLinks: links,
    );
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
  final String proxySpec;
  final List<DiscoveredDownloadLink> discoveredLinks;

  bool get isComplete => status == 'completed';
  bool get isActive => status == 'running' || status == 'pending';
  bool get isPaused => status == 'paused';
  bool get isFailed => status == 'failed';
  double? get progress =>
      totalBytes > 0 ? (downloadedBytes / totalBytes).clamp(0.0, 1.0) : null;
}

extension on String {
  String ifEmpty(String fallback) => isEmpty ? fallback : this;
}
