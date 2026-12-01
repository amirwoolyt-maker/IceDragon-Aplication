import 'dart:async';

import 'package:flutter/material.dart';

import '../../platform/app_hub_platform.dart';
import '../../theme/hub_theme.dart';
import '../hub_strings.dart';

/// Direct Telegram MTProto (TDLib) downloader card for Saved Messages files
/// without the 20 MB / 50 MB Bot API limit.
class TelegramTdPanel extends StatefulWidget {
  const TelegramTdPanel({
    super.key,
    required this.dark,
    required this.formatBytes,
  });

  final bool dark;
  final String Function(int) formatBytes;

  @override
  State<TelegramTdPanel> createState() => _TelegramTdPanelState();
}

class _TelegramTdPanelState extends State<TelegramTdPanel> {
  final _apiIdController = TextEditingController();
  final _apiHashController = TextEditingController();
  final _phoneController = TextEditingController();
  final _codeController = TextEditingController();
  final _passwordController = TextEditingController();

  Timer? _poller;
  String _authState = 'unconfigured';
  String _error = '';
  String _meName = '';
  bool _busy = false;
  List<Map<Object?, Object?>> _files = const [];

  @override
  void initState() {
    super.initState();
    unawaited(_refreshState());
    _poller = Timer.periodic(const Duration(seconds: 2), (_) => _poll());
  }

  Future<void> _poll() async {
    if (!mounted) return;
    await _refreshState(refreshFiles: _authState == 'ready');
  }

  Future<void> _refreshState({bool refreshFiles = false}) async {
    final state = await AppHubPlatformChannel.tgState();
    if (!mounted || state.isEmpty) return;
    final nextAuth = '${state['authState'] ?? 'unconfigured'}';
    final nextErr = '${state['error'] ?? ''}';
    final nextMe = '${state['meName'] ?? ''}';
    final savedId = state['apiId'];
    if (savedId is num && savedId > 0 && _apiIdController.text.isEmpty) {
      _apiIdController.text = '${savedId.toInt()}';
    }
    List<Map<Object?, Object?>> files = _files;
    if (nextAuth == 'ready' && (refreshFiles || _authState != 'ready')) {
      files = await AppHubPlatformChannel.tgListFiles();
      if (!mounted) return;
    }
    setState(() {
      _authState = nextAuth;
      _error = nextErr;
      _meName = nextMe;
      _files = files;
    });
  }

  Future<void> _connect() async {
    final apiId = int.tryParse(_apiIdController.text.trim()) ?? 0;
    final apiHash = _apiHashController.text.trim();
    if (apiId <= 0 || apiHash.isEmpty) {
      _toast(
        HubStrings.of(context).tr(
          'Enter valid Telegram API ID and API Hash.',
          'مقدار معتبر API ID و API Hash تلگرام را وارد کنید.',
        ),
      );
      return;
    }
    setState(() => _busy = true);
    await AppHubPlatformChannel.tgStart(apiId, apiHash);
    if (!mounted) return;
    setState(() => _busy = false);
    await _refreshState();
  }

  Future<void> _sendPhone() async {
    final phone = _phoneController.text.trim();
    if (phone.isEmpty) return;
    setState(() => _busy = true);
    final err = await AppHubPlatformChannel.tgSendPhone(phone);
    if (!mounted) return;
    setState(() => _busy = false);
    if (err != null && err.isNotEmpty) _toast(err);
    await _refreshState();
  }

  Future<void> _sendCode() async {
    final code = _codeController.text.trim();
    if (code.isEmpty) return;
    setState(() => _busy = true);
    final err = await AppHubPlatformChannel.tgSendCode(code);
    if (!mounted) return;
    setState(() => _busy = false);
    if (err != null && err.isNotEmpty) _toast(err);
    await _refreshState();
  }

  Future<void> _sendPassword() async {
    final pass = _passwordController.text;
    if (pass.isEmpty) return;
    setState(() => _busy = true);
    final err = await AppHubPlatformChannel.tgSendPassword(pass);
    if (!mounted) return;
    setState(() => _busy = false);
    if (err != null && err.isNotEmpty) _toast(err);
    await _refreshState();
  }

  Future<void> _logout() async {
    setState(() => _busy = true);
    await AppHubPlatformChannel.tgLogout();
    if (!mounted) return;
    setState(() {
      _busy = false;
      _files = const [];
    });
    await _refreshState();
  }

  void _toast(String text) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(text), behavior: SnackBarBehavior.floating),
    );
  }

  @override
  void dispose() {
    _poller?.cancel();
    _apiIdController.dispose();
    _apiHashController.dispose();
    _phoneController.dispose();
    _codeController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = HubStrings.of(context);
    final theme = Theme.of(context);
    final isReady = _authState == 'ready';

    return GlassCard(
      dark: widget.dark,
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(
                Icons.telegram_rounded,
                color: isReady ? DarkGlassPalette.mint : DarkGlassPalette.cyan,
                size: 20,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  s.tr(
                    'Telegram Unlimited (TDLib)',
                    'تلگرام نامحدود (TDLib · تا ۴ گیگابایت)',
                  ),
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              if (isReady) ...[
                IconButton(
                  tooltip: s.tr('Refresh Saved Messages', 'بروزرسانی فایل‌ها'),
                  onPressed: () => _refreshState(refreshFiles: true),
                  icon: const Icon(Icons.refresh_rounded, size: 20),
                ),
                IconButton(
                  tooltip: s.tr('Sign out', 'خروج'),
                  onPressed: _busy ? null : _logout,
                  icon: const Icon(Icons.logout_rounded, size: 18),
                ),
              ],
            ],
          ),
          const SizedBox(height: 6),
          Text(
            isReady
                ? s.tr(
                    'Connected${_meName.isNotEmpty ? ' as $_meName' : ''}. Forward any file to Saved Messages in Telegram and download it here with no 20 MB limit.',
                    'متصل شد${_meName.isNotEmpty ? ' ($_meName)' : ''}. هر فایلی را در تلگرام به Saved Messages فوروارد کنید تا اینجا بدون محدودیت ۲۰ مگابایت دانلود شود.',
                  )
                : s.tr(
                    'Sign in once with your Telegram API ID & Hash (from my.telegram.org) to download Saved Messages files up to 2–4 GB directly.',
                    'یک بار با API ID و API Hash خودتان وارد شوید تا فایل‌های Saved Messages را مستقیم و بدون محدودیت حجم دانلود کنید.',
                  ),
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          if (_error.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              _error,
              style: theme.textTheme.labelSmall?.copyWith(
                color: DarkGlassPalette.coral,
              ),
            ),
          ],
          const SizedBox(height: 10),
          if (_authState == 'unconfigured' ||
              _authState == 'closed' ||
              _authState == 'error') ...[
            TextField(
              controller: _apiIdController,
              keyboardType: TextInputType.number,
              decoration: InputDecoration(
                labelText: 'API ID',
                hintText: '11667095',
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _apiHashController,
              decoration: InputDecoration(
                labelText: 'API Hash',
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
            ),
            const SizedBox(height: 8),
            FilledButton.icon(
              onPressed: _busy ? null : _connect,
              icon: const Icon(Icons.bolt_rounded),
              label: Text(s.tr('Connect Telegram', 'اتصال به تلگرام')),
            ),
          ] else if (_authState == 'wait_phone') ...[
            TextField(
              controller: _phoneController,
              keyboardType: TextInputType.phone,
              decoration: InputDecoration(
                labelText: s.tr('Phone (+98...)', 'شماره موبایل (+98...)'),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
            ),
            const SizedBox(height: 8),
            FilledButton(
              onPressed: _busy ? null : _sendPhone,
              child: Text(s.tr('Send Login Code', 'ارسال کد ورود')),
            ),
          ] else if (_authState == 'wait_code') ...[
            TextField(
              controller: _codeController,
              keyboardType: TextInputType.number,
              decoration: InputDecoration(
                labelText: s.tr('Telegram Code', 'کد تأیید تلگرام'),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
            ),
            const SizedBox(height: 8),
            FilledButton(
              onPressed: _busy ? null : _sendCode,
              child: Text(s.tr('Verify Code', 'تأیید کد')),
            ),
          ] else if (_authState == 'wait_password') ...[
            TextField(
              controller: _passwordController,
              obscureText: true,
              decoration: InputDecoration(
                labelText: s.tr('2FA Password', 'رمز دو مرحله‌ای'),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
            ),
            const SizedBox(height: 8),
            FilledButton(
              onPressed: _busy ? null : _sendPassword,
              child: Text(s.tr('Unlock Account', 'تأیید رمز')),
            ),
          ] else if (_authState == 'connecting') ...[
            const Center(
              child: Padding(
                padding: EdgeInsets.symmetric(vertical: 10),
                child: CircularProgressIndicator(),
              ),
            ),
          ] else if (isReady) ...[
            if (_files.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 12),
                child: Text(
                  s.tr(
                    'No media files found in Saved Messages yet.',
                    'هنوز فایل یا رسانه‌ای در Saved Messages پیدا نشد.',
                  ),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              )
            else
              for (final item in _files) _buildFileRow(context, item, s),
          ],
        ],
      ),
    );
  }

  Widget _buildFileRow(
    BuildContext context,
    Map<Object?, Object?> item,
    HubStrings s,
  ) {
    final fileId = (item['fileId'] as num?)?.toInt() ?? 0;
    final name = '${item['fileName'] ?? 'file'}';
    final size = (item['size'] as num?)?.toInt() ?? 0;
    final downloaded = (item['downloadedSize'] as num?)?.toInt() ?? 0;
    final isDownloading = item['isDownloading'] == true;
    final isCompleted = item['isCompleted'] == true;
    final localUri = '${item['localUri'] ?? ''}';
    final progress = size > 0 ? (downloaded / size).clamp(0.0, 1.0) : null;

    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    Text(
                      '${widget.formatBytes(downloaded)} / ${widget.formatBytes(size)}',
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              if (isCompleted && localUri.isNotEmpty)
                IconButton(
                  tooltip: s.downloadOpen,
                  onPressed: () => AppHubPlatformChannel.tgOpenFile(localUri, name),
                  icon: const Icon(Icons.open_in_new_rounded, size: 20),
                )
              else if (isDownloading)
                IconButton(
                  tooltip: s.downloadCancel,
                  onPressed: () => AppHubPlatformChannel.tgCancelDownload(fileId),
                  icon: const Icon(Icons.close_rounded, size: 20),
                )
              else
                IconButton(
                  tooltip: s.downloadStart,
                  onPressed: () async {
                    await AppHubPlatformChannel.tgDownloadFile(fileId, name);
                    await _refreshState(refreshFiles: true);
                  },
                  icon: const Icon(Icons.download_rounded, size: 22),
                ),
            ],
          ),
          if (isDownloading)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: LinearProgressIndicator(value: progress),
            ),
        ],
      ),
    );
  }
}
