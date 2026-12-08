import 'package:flutter/services.dart';

/// MethodChannel bridge for the standalone Android App Hub project.
class AppHubPlatformChannel {
  static const MethodChannel _channel = MethodChannel(
    'icedragon.apphub/android',
  );

  /// App internal files directory path on Android.
  static Future<String> dataDir() async {
    try {
      return await _channel.invokeMethod<String>('dataDir') ?? '';
    } on MissingPluginException {
      return '';
    } on PlatformException {
      return '';
    }
  }

  /// Registers the shell callback for links shared into IceDragon from Android.
  static void setSharedTextHandler(void Function(String text)? handler) {
    _channel.setMethodCallHandler(
      handler == null
          ? null
          : (call) async {
              if (call.method == 'sharedTextReceived' &&
                  call.arguments is String) {
                handler(call.arguments as String);
              }
            },
    );
  }

  static Future<String> takeSharedText() async {
    try {
      return await _channel.invokeMethod<String>('takeSharedText') ?? '';
    } on MissingPluginException {
      return '';
    } on PlatformException {
      return '';
    }
  }

  static Future<int?> enqueueDownload(
    String url, {
    String title = '',
    int connections = 8,
    String category = '',
    bool startImmediately = false,
    int scheduledStartMs = 0,
    int scheduledStopMs = 0,
  }) async {
    try {
      return await _channel.invokeMethod<int>('downloadEnqueue', {
        'url': url,
        'title': title,
        'connections': connections,
        'category': category,
        'startImmediately': startImmediately,
        'scheduledStartMs': scheduledStartMs,
        'scheduledStopMs': scheduledStopMs,
      });
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  static Future<bool> setDownloadConcurrency(bool unlimited) async {
    try {
      return await _channel.invokeMethod<bool>('setDownloadConcurrency', {
            'unlimited': unlimited,
          }) ??
          false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  static Future<bool> openBatteryOptimizationSettings() async {
    try {
      return await _channel.invokeMethod<bool>(
            'openBatteryOptimizationSettings',
          ) ??
          false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  static Future<int?> enqueueDownloadSystem(
    String url, {
    String title = '',
  }) async {
    try {
      return await _channel.invokeMethod<int>('downloadEnqueueSystem', {
        'url': url,
        'title': title,
      });
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  static Future<bool> renameDownload(int id, String title) async {
    try {
      return await _channel.invokeMethod<bool>('downloadRename', {
            'id': id,
            'title': title,
          }) ??
          false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  static Future<bool> setDownloadCategory(int id, String category) async {
    try {
      return await _channel.invokeMethod<bool>('downloadSetCategory', {
            'id': id,
            'category': category,
          }) ??
          false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  static Future<int> pauseAllDownloads() async {
    try {
      return await _channel.invokeMethod<int>('downloadPauseAll') ?? 0;
    } on MissingPluginException {
      return 0;
    } on PlatformException {
      return 0;
    }
  }

  static Future<int> resumeAllDownloads() async {
    try {
      return await _channel.invokeMethod<int>('downloadResumeAll') ?? 0;
    } on MissingPluginException {
      return 0;
    } on PlatformException {
      return 0;
    }
  }

  static Future<bool> deleteDownloadAndFile(int id) async {
    try {
      return await _channel.invokeMethod<bool>('downloadDeleteWithFile', {
            'id': id,
          }) ??
          false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  static Future<List<Map<Object?, Object?>>> listDownloads() async {
    try {
      return await _channel.invokeListMethod<Map<Object?, Object?>>(
            'downloadList',
          ) ??
          const [];
    } on MissingPluginException {
      return const [];
    } on PlatformException {
      return const [];
    }
  }

  static Future<bool> cancelDownload(int id) async {
    try {
      return await _channel.invokeMethod<bool>('downloadCancel', {'id': id}) ??
          false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  static Future<bool> pauseDownload(int id) async {
    try {
      return await _channel.invokeMethod<bool>('downloadPause', {'id': id}) ??
          false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  static Future<bool> resumeDownload(int id) async {
    try {
      return await _channel.invokeMethod<bool>('downloadResume', {'id': id}) ??
          false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  static Future<Map<String, dynamic>> tgState() async {
    try {
      final raw = await _channel.invokeMapMethod<Object?, Object?>('tgState');
      if (raw == null) return const {};
      return raw.map((k, v) => MapEntry('$k', v));
    } on MissingPluginException {
      return const {};
    } on PlatformException {
      return const {};
    }
  }

  static Future<Map<String, dynamic>> tgStart(
    int apiId,
    String apiHash,
  ) async {
    try {
      final raw = await _channel.invokeMapMethod<Object?, Object?>('tgStart', {
        'apiId': apiId,
        'apiHash': apiHash,
      });
      if (raw == null) return const {};
      return raw.map((k, v) => MapEntry('$k', v));
    } on MissingPluginException {
      return const {};
    } on PlatformException {
      return const {};
    }
  }

  static Future<String?> tgSendPhone(String phone) async {
    try {
      return await _channel.invokeMethod<String>('tgSendPhone', {
        'phone': phone,
      });
    } on MissingPluginException {
      return null;
    } on PlatformException catch (e) {
      return e.message;
    }
  }

  static Future<String?> tgSendCode(String code) async {
    try {
      return await _channel.invokeMethod<String>('tgSendCode', {
        'code': code,
      });
    } on MissingPluginException {
      return null;
    } on PlatformException catch (e) {
      return e.message;
    }
  }

  static Future<String?> tgResendCode() async {
    try {
      return await _channel.invokeMethod<String>('tgResendCode');
    } on MissingPluginException {
      return null;
    } on PlatformException catch (e) {
      return e.message;
    }
  }

  static Future<bool> tgResetAuth() async {
    try {
      return await _channel.invokeMethod<bool>('tgResetAuth') ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  static Future<String?> tgSetProxy({
    required String type,
    required String server,
    required int port,
    String username = '',
    String password = '',
    String secret = '',
  }) async {
    try {
      return await _channel.invokeMethod<String>('tgSetProxy', {
        'type': type,
        'server': server,
        'port': port,
        'username': username,
        'password': password,
        'secret': secret,
      });
    } on MissingPluginException {
      return null;
    } on PlatformException catch (e) {
      return e.message;
    }
  }

  static Future<String?> tgSendPassword(String password) async {
    try {
      return await _channel.invokeMethod<String>('tgSendPassword', {
        'password': password,
      });
    } on MissingPluginException {
      return null;
    } on PlatformException catch (e) {
      return e.message;
    }
  }

  static Future<bool> tgLogout() async {
    try {
      return await _channel.invokeMethod<bool>('tgLogout') ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  static Future<List<Map<Object?, Object?>>> tgListFiles({
    String chatMode = 'bot',
  }) async {
    try {
      return await _channel.invokeListMethod<Map<Object?, Object?>>(
            'tgListFiles',
            {'chatMode': chatMode},
          ) ??
          const [];
    } on MissingPluginException {
      return const [];
    } on PlatformException {
      return const [];
    }
  }

  static Future<bool> tgDownloadFile(int fileId, String fileName) async {
    try {
      return await _channel.invokeMethod<bool>('tgDownloadFile', {
            'fileId': fileId,
            'fileName': fileName,
          }) ??
          false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  static Future<bool> tgCancelDownload(int fileId) async {
    try {
      return await _channel.invokeMethod<bool>('tgCancelDownload', {
            'fileId': fileId,
          }) ??
          false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  static Future<bool> tgOpenFile(String localUri, String fileName) async {
    try {
      return await _channel.invokeMethod<bool>('tgOpenFile', {
            'localUri': localUri,
            'fileName': fileName,
          }) ??
          false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  static Future<bool> forgetDownload(int id) async {
    try {
      return await _channel.invokeMethod<bool>('downloadForget', {'id': id}) ??
          false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  static Future<bool> openDownload(int id) async {
    try {
      return await _channel.invokeMethod<bool>('downloadOpen', {'id': id}) ??
          false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  /// Small PNG bytes for [package]'s launcher icon.
  static Future<Uint8List?> appIcon(String package) async {
    try {
      return await _channel.invokeMethod<Uint8List>('appIcon', {
        'package': package,
      });
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  /// Full package metadata for installed apps (permissions, size, version,
  /// timestamps, category, installer).
  static Future<List<Map<Object?, Object?>>> installedAppsDetailed() async {
    try {
      return await _channel.invokeListMethod<Map<Object?, Object?>>(
            'installedAppsDetailed',
          ) ??
          const [];
    } on MissingPluginException {
      return const [];
    } on PlatformException {
      return const [];
    }
  }

  /// Device hardware, OS API level, memory, storage, and Usage Access state.
  static Future<Map<Object?, Object?>> deviceInfo() async {
    try {
      return await _channel.invokeMapMethod<Object?, Object?>('deviceInfo') ??
          const {};
    } on MissingPluginException {
      return const {};
    } on PlatformException {
      return const {};
    }
  }

  /// Opens the Android system App Info screen for [package].
  static Future<bool> openAppSettings(String package) async {
    try {
      return await _channel.invokeMethod<bool>('openAppSettings', {
            'package': package,
          }) ??
          false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  /// Opens Android's native uninstall dialog and waits for completion result.
  static Future<bool> uninstallApp(String package) async {
    try {
      return await _channel.invokeMethod<bool>('uninstallApp', {
            'package': package,
          }) ??
          false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  /// Launches [package] directly from inside the app.
  static Future<bool> launchApp(String package) async {
    try {
      return await _channel.invokeMethod<bool>('launchApp', {
            'package': package,
          }) ??
          false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  /// Signals allowed background processes and measures available RAM before/after.
  static Future<Map<Object?, Object?>> boostMemory({
    List<String> exclude = const [],
  }) async {
    try {
      return await _channel.invokeMapMethod<Object?, Object?>('boostMemory', {
            'exclude': exclude,
          }) ??
          const {};
    } on MissingPluginException {
      return const {};
    } on PlatformException {
      return const {};
    }
  }

  /// Opens Android's Usage Access settings so exact app data/cache sizes load.
  static Future<bool> openUsageAccessSettings() async {
    try {
      return await _channel.invokeMethod<bool>('openUsageAccessSettings') ??
          false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  /// Opens the Android share sheet for [text].
  static Future<bool> shareText(String text, {String subject = ''}) async {
    try {
      return await _channel.invokeMethod<bool>('shareText', {
            'text': text,
            'subject': subject,
          }) ??
          false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  /// Opens [package] in [store] (`bazaar`, `myket`, `googlePlay`) or falls back
  /// to validated `https://` [fallbackUrl].
  static Future<bool> openStore(
    String package,
    String store, {
    String fallbackUrl = '',
  }) async {
    try {
      return await _channel.invokeMethod<bool>('openStore', {
            'package': package,
            'store': store,
            'fallbackUrl': fallbackUrl,
          }) ??
          false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  /// Stores a secret string encrypted via Android Keystore AES-256-GCM.
  static Future<bool> saveSecret(String key, String value) async {
    try {
      return await _channel.invokeMethod<bool>('saveSecret', {
            'key': key,
            'value': value,
          }) ??
          false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  /// Reads a secret string encrypted via Android Keystore AES-256-GCM.
  static Future<String> readSecret(String key) async {
    try {
      return await _channel.invokeMethod<String>('readSecret', {'key': key}) ??
          '';
    } on MissingPluginException {
      return '';
    } on PlatformException {
      return '';
    }
  }

  static Future<bool> requestMediaPermissions() async {
    try {
      return await _channel.invokeMethod<bool>('requestMediaPermissions') ??
          false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  /// Scans device storage breakdown across images, videos, audio, documents, apps & system.
  static Future<Map<Object?, Object?>> scanStorageBreakdown() async {
    try {
      return await _channel.invokeMapMethod<Object?, Object?>(
            'scanStorageBreakdown',
          ) ??
          const {};
    } on MissingPluginException {
      return const {};
    } on PlatformException {
      return const {};
    }
  }

  /// Queries media and large files by category (`images`, `videos`, `audio`, `documents`, `large`).
  static Future<List<Map<Object?, Object?>>> getMediaFiles({
    required String category,
    int minBytes = 0,
    int limit = 100,
  }) async {
    try {
      return await _channel.invokeListMethod<Map<Object?, Object?>>(
            'getMediaFiles',
            {'category': category, 'minBytes': minBytes, 'limit': limit},
          ) ??
          const [];
    } on MissingPluginException {
      return const [];
    } on PlatformException {
      return const [];
    }
  }

  /// Deletes selected files on disk and via MediaStore ContentResolver.
  static Future<Map<Object?, Object?>> deleteFiles({
    List<String> paths = const [],
    List<String> uris = const [],
  }) async {
    try {
      return await _channel.invokeMapMethod<Object?, Object?>('deleteFiles', {
            'paths': paths,
            'uris': uris,
          }) ??
          const {};
    } on MissingPluginException {
      return const {};
    } on PlatformException {
      return const {};
    }
  }

  /// Opens a video, photo or document via Android Intent.ACTION_VIEW.
  static Future<bool> openFile({
    required String path,
    required String uri,
    required String mimeType,
  }) async {
    try {
      return await _channel.invokeMethod<bool>('openFile', {
            'path': path,
            'uri': uri,
            'mimeType': mimeType,
          }) ??
          false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  /// Configures native HTTP & Telegram download storage folder preference.
  static Future<bool> setDownloadStorage(
    String locationType, {
    String customPath = '',
  }) async {
    try {
      return await _channel.invokeMethod<bool>('setDownloadStorage', {
            'locationType': locationType,
            'customPath': customPath,
          }) ??
          false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  static Future<bool> tgDeleteFile(int fileId, String localUri) async {
    try {
      return await _channel.invokeMethod<bool>('tgDeleteFile', {
            'fileId': fileId,
            'localUri': localUri,
          }) ??
          false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  static Future<List<Map<Object?, Object?>>> tgAddProxyLinks(
    String rawText,
  ) async {
    try {
      return await _channel.invokeListMethod<Map<Object?, Object?>>(
            'tgAddProxyLinks',
            {'rawText': rawText},
          ) ??
          const [];
    } on MissingPluginException {
      return const [];
    } on PlatformException {
      return const [];
    }
  }

  static Future<List<Map<Object?, Object?>>> tgListProxies() async {
    try {
      return await _channel.invokeListMethod<Map<Object?, Object?>>(
            'tgListProxies',
          ) ??
          const [];
    } on MissingPluginException {
      return const [];
    } on PlatformException {
      return const [];
    }
  }

  static Future<Map<String, dynamic>> tgTestProxies() async {
    try {
      final raw = await _channel.invokeMapMethod<Object?, Object?>(
        'tgTestProxies',
      );
      if (raw == null) return const {};
      return raw.map((k, v) => MapEntry(k.toString(), v));
    } on MissingPluginException {
      return const {};
    } on PlatformException {
      return const {};
    }
  }

  static Future<bool> tgActivateProxy(String id) async {
    try {
      return await _channel.invokeMethod<bool>('tgActivateProxy', {
            'id': id,
          }) ??
          false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  static Future<bool> tgRemoveProxy(String id) async {
    try {
      return await _channel.invokeMethod<bool>('tgRemoveProxy', {
            'id': id,
          }) ??
          false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  static Future<String> tgGetProxyChannel() async {
    try {
      return await _channel.invokeMethod<String>('tgGetProxyChannel') ?? '';
    } on MissingPluginException {
      return '';
    } on PlatformException {
      return '';
    }
  }

  static Future<Map<String, dynamic>> tgFetchChannelProxies(
    String channel,
  ) async {
    try {
      final raw = await _channel.invokeMethod<dynamic>(
        'tgFetchChannelProxies',
        {'channel': channel},
      );
      if (raw is Map) {
        return raw.map((k, v) => MapEntry(k.toString(), v));
      }
      return const {};
    } on MissingPluginException {
      return const {};
    } on PlatformException catch (e) {
      return {'error': e.message ?? e.code};
    }
  }

  static Future<Map<String, dynamic>> findResidualFiles({
    List<String> packages = const [],
    List<String> labels = const [],
  }) async {
    try {
      final raw = await _channel.invokeMethod<dynamic>('findResidualFiles', {
        'packages': packages,
        'labels': labels,
      });
      if (raw is Map) {
        return raw.map((k, v) => MapEntry(k.toString(), v));
      }
      return const {};
    } on MissingPluginException {
      return const {};
    } on PlatformException {
      return const {};
    }
  }

  static Future<Map<String, dynamic>> deleteResidualPaths(
    List<String> paths,
  ) async {
    try {
      final raw = await _channel.invokeMethod<dynamic>('deleteResidualPaths', {
        'paths': paths,
      });
      if (raw is Map) {
        return raw.map((k, v) => MapEntry(k.toString(), v));
      }
      return const {};
    } on MissingPluginException {
      return const {};
    } on PlatformException {
      return const {};
    }
  }

  static Future<bool> openAllFilesAccess() async {
    try {
      return await _channel.invokeMethod<bool>('openAllFilesAccess') ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  static Future<bool> setDownloadSpeedLimit(int kbps) async {
    try {
      return await _channel.invokeMethod<bool>('setDownloadSpeedLimit', {
            'kbps': kbps,
          }) ??
          false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  static Future<int> getDownloadSpeedLimit() async {
    try {
      return await _channel.invokeMethod<int>('getDownloadSpeedLimit') ?? 0;
    } on MissingPluginException {
      return 0;
    } on PlatformException {
      return 0;
    }
  }

  static Future<bool> setDownloadWifiOnly(bool enabled) async {
    try {
      return await _channel.invokeMethod<bool>('setDownloadWifiOnly', {
            'enabled': enabled,
          }) ??
          false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  static Future<bool> getDownloadWifiOnly() async {
    try {
      return await _channel.invokeMethod<bool>('getDownloadWifiOnly') ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  static Future<bool> reorderDownloads(List<int> orderedIds) async {
    try {
      return await _channel.invokeMethod<bool>('downloadReorder', {
            'orderedIds': orderedIds,
          }) ??
          false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  static Future<bool> setDownloadItemSchedule({
    required int id,
    required int startMs,
    required int stopMs,
  }) async {
    try {
      return await _channel.invokeMethod<bool>('downloadSetItemSchedule', {
            'id': id,
            'startMs': startMs,
            'stopMs': stopMs,
          }) ??
          false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  static Future<bool> setDownloadGlobalSchedule({
    required int startMs,
    required int stopMs,
  }) async {
    try {
      return await _channel.invokeMethod<bool>('downloadSetGlobalSchedule', {
            'startMs': startMs,
            'stopMs': stopMs,
          }) ??
          false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  static Future<bool> tgReorderFiles(List<int> orderedIds) async {
    try {
      return await _channel.invokeMethod<bool>('tgReorderFiles', {
            'orderedIds': orderedIds,
          }) ??
          false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  static Future<int> tgPauseAll() async {
    try {
      return await _channel.invokeMethod<int>('tgPauseAll') ?? 0;
    } on MissingPluginException {
      return 0;
    } on PlatformException {
      return 0;
    }
  }

  static Future<bool> tgSetItemSchedule({
    required int fileId,
    required String fileName,
    required int startMs,
    required int stopMs,
  }) async {
    try {
      return await _channel.invokeMethod<bool>('tgSetItemSchedule', {
            'fileId': fileId,
            'fileName': fileName,
            'startMs': startMs,
            'stopMs': stopMs,
          }) ??
          false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  static Future<bool> tgSetGlobalSchedule({
    required int startMs,
    required int stopMs,
    List<Map<String, Object>> files = const [],
  }) async {
    try {
      return await _channel.invokeMethod<bool>('tgSetGlobalSchedule', {
            'startMs': startMs,
            'stopMs': stopMs,
            'files': files,
          }) ??
          false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  static Future<Map<String, dynamic>> getSchedulesSnapshot() async {
    try {
      final raw = await _channel.invokeMethod<dynamic>('getSchedulesSnapshot');
      if (raw is Map) {
        return raw.map((k, v) => MapEntry(k.toString(), v));
      }
      return const {};
    } on MissingPluginException {
      return const {};
    } on PlatformException {
      return const {};
    }
  }

  static Future<bool> openExactAlarmSettings() async {
    try {
      return await _channel.invokeMethod<bool>('openExactAlarmSettings') ??
          false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  static Future<bool> openExternalUrl(String url) async {
    try {
      return await _channel.invokeMethod<bool>('openExternalUrl', {
            'url': url,
          }) ??
          false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }
}
