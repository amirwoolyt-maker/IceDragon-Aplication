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
  });

  factory HubDownloadTask.fromPlatformMap(Map<Object?, Object?> map) {
    int asInt(Object? value, {int fallback = 0}) =>
        value is num ? value.toInt() : int.tryParse('$value') ?? fallback;

    return HubDownloadTask(
      id: asInt(map['id'], fallback: -1),
      url: '${map['url'] ?? ''}',
      title: '${map['title'] ?? ''}',
      status: '${map['status'] ?? 'failed'}',
      totalBytes: asInt(map['totalBytes'], fallback: -1),
      downloadedBytes: asInt(map['downloadedBytes']),
      reason: asInt(map['reason']),
      reasonText: '${map['reasonText'] ?? ''}',
      supportsRanges: map['supportsRanges'] == true,
      connections: asInt(map['connections'], fallback: 4).clamp(1, 8),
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

  bool get isComplete => status == 'completed';
  bool get isActive => status == 'running' || status == 'pending';
  double? get progress =>
      totalBytes > 0 ? (downloadedBytes / totalBytes).clamp(0.0, 1.0) : null;
}
