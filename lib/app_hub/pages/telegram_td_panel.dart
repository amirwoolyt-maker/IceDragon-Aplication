import 'dart:async';

import 'package:flutter/material.dart';

import '../../platform/app_hub_platform.dart';
import '../../theme/hub_theme.dart';
import '../hub_strings.dart';
import 'hub_widgets.dart';

/// Direct Telegram MTProto (TDLib) downloader UI inspired by TDownloader,
/// supporting @Omnixapp_bot and Saved Messages up to 4 GB without Bot API caps.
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

  final _proxyServerController = TextEditingController();
  final _proxyPortController = TextEditingController();
  final _proxyUserController = TextEditingController();
  final _proxyPassController = TextEditingController();
  final _proxySecretController = TextEditingController();

  final Map<int, (int, DateTime)> _speedSamples = {};
  final Map<int, int> _speeds = {};

  Timer? _poller;
  String _authState = 'unconfigured';
  String _connState = 'connecting';
  String _error = '';
  String _meName = '';
  String _chatMode = 'bot'; // 'bot' | 'saved'
  String _kindFilter = 'all'; // all | video | document | audio | photo
  String _proxyType = 'socks5'; // socks5 | http | mtproto | none
  bool _hasProxy = false;
  bool _showProxyForm = false;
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
    final nextConn = '${state['connectionState'] ?? 'connecting'}';
    final nextErr = '${state['error'] ?? ''}';
    final nextMe = '${state['meName'] ?? ''}';
    final hasProxy = state['hasProxy'] == true;
    final pServer = '${state['proxyServer'] ?? ''}';
    final pPort = (state['proxyPort'] as num?)?.toInt() ?? 0;
    final pType = '${state['proxyType'] ?? ''}';

    final savedId = state['apiId'];
    if (savedId is num && savedId > 0 && _apiIdController.text.isEmpty) {
      _apiIdController.text = '${savedId.toInt()}';
    }
    if (pServer.isNotEmpty && _proxyServerController.text.isEmpty) {
      _proxyServerController.text = pServer;
    }
    if (pPort > 0 && _proxyPortController.text.isEmpty) {
      _proxyPortController.text = '$pPort';
    }
    if (pType.isNotEmpty && pType != 'none') {
      _proxyType = pType;
    }

    var files = _files;
    if (nextAuth == 'ready' && (refreshFiles || _authState != 'ready')) {
      files = await AppHubPlatformChannel.tgListFiles(chatMode: _chatMode);
      if (!mounted) return;
      _updateSpeeds(files);
    }

    setState(() {
      _authState = nextAuth;
      _connState = nextConn;
      if (nextErr.isNotEmpty || _authState == 'ready') {
        _error = nextErr;
      }
      _meName = nextMe;
      _hasProxy = hasProxy;
      _files = files;
    });
  }

  void _updateSpeeds(List<Map<Object?, Object?>> files) {
    final now = DateTime.now();
    final activeIds = <int>{};
    for (final item in files) {
      final fid = (item['fileId'] as num?)?.toInt() ?? 0;
      final dl = (item['downloadedSize'] as num?)?.toInt() ?? 0;
      final downloading = item['isDownloading'] == true;
      if (fid <= 0) continue;
      activeIds.add(fid);
      final prev = _speedSamples[fid];
      if (downloading && prev != null && dl >= prev.$1) {
        final dt = now.difference(prev.$2).inMilliseconds / 1000.0;
        if (dt > 0.25) {
          _speeds[fid] = ((dl - prev.$1) / dt).round();
        }
      } else if (!downloading) {
        _speeds.remove(fid);
      }
      _speedSamples[fid] = (dl, now);
    }
    _speedSamples.removeWhere((k, _) => !activeIds.contains(k));
    _speeds.removeWhere((k, _) => !activeIds.contains(k));
  }

  String _previewNormalizedPhone(String raw) {
    var s = raw.trim().replaceAll(RegExp(r'[\s\-()._]'), '');
    if (s.isEmpty) return '';
    const fa = '۰۱۲۳۴۵۶۷۸۹';
    const ar = '٠١٢٣٤٥٦٧٨٩';
    final buf = StringBuffer();
    for (final rune in s.runes) {
      final ch = String.fromCharCode(rune);
      final faIdx = fa.indexOf(ch);
      if (faIdx >= 0) {
        buf.write(faIdx);
      } else {
        final arIdx = ar.indexOf(ch);
        buf.write(arIdx >= 0 ? arIdx : ch);
      }
    }
    s = buf.toString();
    if (s.startsWith('00')) s = '+${s.substring(2)}';
    if (RegExp(r'^9\d{9}$').hasMatch(s)) return '+98$s';
    if (RegExp(r'^09\d{9}$').hasMatch(s)) return '+98${s.substring(1)}';
    if (RegExp(r'^989\d{9}$').hasMatch(s)) return '+$s';
    if (!s.startsWith('+') && RegExp(r'^\d{10,15}$').hasMatch(s)) return '+$s';
    return s;
  }

  Future<void> _connect() async {
    final s = HubStrings.of(context);
    final apiId = int.tryParse(_apiIdController.text.trim()) ?? 0;
    final apiHash = _apiHashController.text.trim();
    if (apiId <= 0 || apiHash.isEmpty) {
      setState(() {
        _error = s.tr(
          'Enter valid Telegram API ID and API Hash.',
          'مقدار معتبر API ID و API Hash تلگرام را وارد کنید.',
        );
      });
      return;
    }
    setState(() {
      _busy = true;
      _error = '';
    });
    try {
      await AppHubPlatformChannel.tgStart(apiId, apiHash);
      if (!mounted) return;
      await _refreshState();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _sendPhone() async {
    final phone = _phoneController.text.trim();
    if (phone.isEmpty) {
      setState(() {
        _error = HubStrings.of(context).tr(
          'Enter your Telegram phone number first.',
          'ابتدا شماره موبایل تلگرام خود را وارد کنید.',
        );
      });
      return;
    }
    setState(() {
      _busy = true;
      _error = '';
    });
    try {
      final err = await AppHubPlatformChannel.tgSendPhone(phone);
      if (!mounted) return;
      if (err != null && err.isNotEmpty) {
        setState(() => _error = err);
        _toast(err);
      }
      await _refreshState();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _sendCode() async {
    final code = _codeController.text.trim();
    if (code.isEmpty) return;
    setState(() {
      _busy = true;
      _error = '';
    });
    try {
      final err = await AppHubPlatformChannel.tgSendCode(code);
      if (!mounted) return;
      if (err != null && err.isNotEmpty) {
        setState(() => _error = err);
        _toast(err);
      }
      await _refreshState();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _resendCode() async {
    setState(() {
      _busy = true;
      _error = '';
    });
    try {
      final err = await AppHubPlatformChannel.tgResendCode();
      if (!mounted) return;
      if (err != null && err.isNotEmpty) {
        setState(() => _error = err);
        _toast(err);
      } else {
        _toast(
          HubStrings.of(context).tr(
            'Verification code resent.',
            'کد تأیید دوباره ارسال شد.',
          ),
        );
      }
      await _refreshState();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _resetAuth() async {
    setState(() {
      _busy = true;
      _error = '';
    });
    try {
      await AppHubPlatformChannel.tgResetAuth();
      _codeController.clear();
      _passwordController.clear();
      if (!mounted) return;
      await _refreshState();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _sendPassword() async {
    final pass = _passwordController.text;
    if (pass.isEmpty) return;
    setState(() {
      _busy = true;
      _error = '';
    });
    try {
      final err = await AppHubPlatformChannel.tgSendPassword(pass);
      if (!mounted) return;
      if (err != null && err.isNotEmpty) {
        setState(() => _error = err);
        _toast(err);
      }
      await _refreshState();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _saveProxy({bool disable = false}) async {
    final s = HubStrings.of(context);
    final server = _proxyServerController.text.trim();
    final port = int.tryParse(_proxyPortController.text.trim()) ?? 0;
    if (!disable && (server.isEmpty || port <= 0)) {
      _toast(
        s.tr('Enter valid proxy server and port.', 'آدرس سرور و پورت معتبر وارد کنید.'),
      );
      return;
    }
    setState(() {
      _busy = true;
      _error = '';
    });
    try {
      final err = await AppHubPlatformChannel.tgSetProxy(
        type: disable ? 'none' : _proxyType,
        server: server,
        port: port,
        username: _proxyUserController.text.trim(),
        password: _proxyPassController.text,
        secret: _proxySecretController.text.trim(),
      );
      if (!mounted) return;
      if (err != null && err.isNotEmpty) {
        setState(() => _error = err);
        _toast(err);
      } else {
        setState(() => _showProxyForm = false);
        _toast(
          disable
              ? s.tr('Telegram proxy disabled.', 'پروکسی تلگرام غیرفعال شد.')
              : s.tr('Telegram proxy enabled.', 'پروکسی تلگرام فعال شد.'),
        );
      }
      await _refreshState();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _logout() async {
    setState(() => _busy = true);
    try {
      await AppHubPlatformChannel.tgLogout();
      if (!mounted) return;
      setState(() => _files = const []);
      await _refreshState();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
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
    _proxyServerController.dispose();
    _proxyPortController.dispose();
    _proxyUserController.dispose();
    _proxyPassController.dispose();
    _proxySecretController.dispose();
    super.dispose();
  }

  (String, Color) _connLabel(HubStrings s) => switch (_connState) {
    'ready' => (s.tr('Connected', 'متصل'), DarkGlassPalette.mint),
    'updating' => (s.tr('Syncing…', 'همگام‌سازی…'), DarkGlassPalette.cyan),
    'connecting_proxy' => (
      s.tr('Connecting via proxy…', 'اتصال با پروکسی…'),
      DarkGlassPalette.amber,
    ),
    'waiting_network' => (s.tr('No network', 'بدون اینترنت'), DarkGlassPalette.coral),
    _ => (s.tr('Connecting…', 'در حال اتصال…'), DarkGlassPalette.amber),
  };

  @override
  Widget build(BuildContext context) {
    final s = HubStrings.of(context);
    final theme = Theme.of(context);
    final isReady = _authState == 'ready';
    final (connText, connColor) = _connLabel(s);
    final phonePreview = _previewNormalizedPhone(_phoneController.text);

    final filteredFiles = [
      for (final f in _files)
        if (_kindFilter == 'all' || '${f['kind'] ?? ''}' == _kindFilter) f,
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        GlassCard(
          dark: widget.dark,
          accentColor: DarkGlassPalette.cyan,
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Container(
                    width: 44,
                    height: 44,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(14),
                      gradient: const LinearGradient(
                        colors: [Color(0xFF2AABEE), DarkGlassPalette.purple],
                      ),
                    ),
                    child: const Icon(
                      Icons.telegram_rounded,
                      color: Colors.white,
                      size: 24,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          s.tr('Telegram Downloader', 'دانلودر تلگرام'),
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        const SizedBox(height: 3),
                        Wrap(
                          spacing: 6,
                          runSpacing: 4,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            IcePillBadge(
                              text: connText,
                              icon: Icons.circle,
                              color: connColor,
                            ),
                            if (isReady && _meName.isNotEmpty)
                              IcePillBadge(
                                text: _meName,
                                icon: Icons.verified_user_rounded,
                                color: DarkGlassPalette.cyan,
                              ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: s.tr('Telegram Proxy', 'تنظیمات پروکسی'),
                    onPressed: () =>
                        setState(() => _showProxyForm = !_showProxyForm),
                    icon: Icon(
                      Icons.vpn_lock_rounded,
                      size: 21,
                      color: _hasProxy ? DarkGlassPalette.mint : null,
                    ),
                  ),
                  if (isReady) ...[
                    IconButton(
                      tooltip: s.tr('Refresh files', 'بروزرسانی فایل‌ها'),
                      onPressed: () => _refreshState(refreshFiles: true),
                      icon: const Icon(Icons.refresh_rounded, size: 21),
                    ),
                    IconButton(
                      tooltip: s.tr('Sign out', 'خروج'),
                      onPressed: _busy ? null : _logout,
                      icon: const Icon(Icons.logout_rounded, size: 19),
                    ),
                  ],
                ],
              ),
              const SizedBox(height: 8),
              Text(
                isReady
                    ? s.tr(
                        'Forward files up to 4 GB to @Omnixapp_bot or Saved Messages, then download directly in high speed.',
                        'هر فایل یا ویدیویی تا ۴ گیگابایت را به ربات @Omnixapp_bot یا Saved Messages فوروارد کنید تا مستقیم دانلود شود.',
                      )
                    : s.tr(
                        'Sign in once with your Telegram number to browse and download files up to 4 GB without Bot API limits.',
                        'یک‌بار با شماره تلگرام وارد شوید تا فایل‌های @Omnixapp_bot و Saved Messages تا ۴ گیگابایت بدون محدودیت دانلود شوند.',
                      ),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                  height: 1.4,
                ),
              ),

              if (_error.isNotEmpty) ...[
                const SizedBox(height: 10),
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: DarkGlassPalette.coral.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: DarkGlassPalette.coral.withValues(alpha: 0.45),
                    ),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Icon(
                        Icons.error_outline_rounded,
                        size: 18,
                        color: DarkGlassPalette.coral,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          _error,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: DarkGlassPalette.coral,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],

              if (_showProxyForm) ...[
                const SizedBox(height: 12),
                _buildProxyEditor(s, theme),
              ],

              const SizedBox(height: 12),

              if (_authState == 'unconfigured' ||
                  _authState == 'closed' ||
                  _authState == 'error') ...[
                TextField(
                  controller: _apiIdController,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                    labelText: 'API ID',
                    hintText: '32956672',
                  ),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: _apiHashController,
                  decoration: const InputDecoration(labelText: 'API Hash'),
                ),
                const SizedBox(height: 10),
                FilledButton.icon(
                  onPressed: _busy ? null : _connect,
                  icon: _busy
                      ? const SizedBox.square(
                          dimension: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.bolt_rounded),
                  label: Text(s.tr('Connect Telegram', 'اتصال به تلگرام')),
                ),
              ] else if (_authState == 'wait_phone') ...[
                TextField(
                  controller: _phoneController,
                  keyboardType: TextInputType.phone,
                  onChanged: (_) => setState(() {}),
                  onSubmitted: (_) => _sendPhone(),
                  decoration: InputDecoration(
                    labelText: s.tr('Phone (+98...)', 'شماره موبایل (مثلاً 0913... یا +98913...)'),
                    hintText: '+989131148295',
                    prefixIcon: const Icon(Icons.phone_android_rounded),
                  ),
                ),
                if (phonePreview.isNotEmpty) ...[
                  const SizedBox(height: 5),
                  Text(
                    s.tr(
                      'Formatted: $phonePreview',
                      'شماره نهایی: $phonePreview',
                    ),
                    textDirection: TextDirection.ltr,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: DarkGlassPalette.cyan,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
                const SizedBox(height: 10),
                FilledButton.icon(
                  onPressed: _busy ? null : _sendPhone,
                  icon: _busy
                      ? const SizedBox.square(
                          dimension: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.send_rounded, size: 18),
                  label: Text(
                    _busy
                        ? s.tr('Sending code…', 'در حال ارسال کد…')
                        : s.tr('Send Login Code', 'ارسال کد ورود'),
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  s.tr(
                    'In restricted regions, enable VPN or tap the lock icon above to set a SOCKS5/MTProto proxy.',
                    'در صورت فیلتر بودن تلگرام، VPN روشن کنید یا روی آیکون قفل بالا بزنید و پروکسی وارد کنید.',
                  ),
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ] else if (_authState == 'wait_code') ...[
                TextField(
                  controller: _codeController,
                  keyboardType: TextInputType.number,
                  onSubmitted: (_) => _sendCode(),
                  decoration: InputDecoration(
                    labelText: s.tr('Telegram Verification Code', 'کد تأیید ۵ رقمی تلگرام'),
                    prefixIcon: const Icon(Icons.password_rounded),
                  ),
                ),
                const SizedBox(height: 10),
                FilledButton.icon(
                  onPressed: _busy ? null : _sendCode,
                  icon: _busy
                      ? const SizedBox.square(
                          dimension: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.check_circle_rounded, size: 18),
                  label: Text(s.tr('Verify Code', 'تأیید کد')),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    TextButton.icon(
                      onPressed: _busy ? null : _resendCode,
                      icon: const Icon(Icons.refresh_rounded, size: 16),
                      label: Text(s.tr('Resend code', 'ارسال مجدد کد')),
                    ),
                    const Spacer(),
                    TextButton.icon(
                      onPressed: _busy ? null : _resetAuth,
                      icon: const Icon(Icons.edit_rounded, size: 16),
                      label: Text(s.tr('Change number', 'تغییر شماره')),
                    ),
                  ],
                ),
              ] else if (_authState == 'wait_password') ...[
                TextField(
                  controller: _passwordController,
                  obscureText: true,
                  onSubmitted: (_) => _sendPassword(),
                  decoration: InputDecoration(
                    labelText: s.tr('2FA Password', 'رمز دو مرحله‌ای'),
                    prefixIcon: const Icon(Icons.lock_outline_rounded),
                  ),
                ),
                const SizedBox(height: 10),
                FilledButton.icon(
                  onPressed: _busy ? null : _sendPassword,
                  icon: _busy
                      ? const SizedBox.square(
                          dimension: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.lock_open_rounded, size: 18),
                  label: Text(s.tr('Unlock Account', 'تأیید رمز')),
                ),
              ] else if (_authState == 'connecting' ||
                  _authState == 'logging_out') ...[
                const Center(
                  child: Padding(
                    padding: EdgeInsets.symmetric(vertical: 12),
                    child: CircularProgressIndicator(),
                  ),
                ),
              ] else if (isReady) ...[
                // TDownloader source & filter bar
                SegmentedButton<String>(
                  showSelectedIcon: false,
                  segments: [
                    ButtonSegment(
                      value: 'bot',
                      icon: const Icon(Icons.smart_toy_outlined, size: 16),
                      label: Text(s.tr('@Omnixapp_bot', 'ربات @Omnixapp_bot')),
                    ),
                    ButtonSegment(
                      value: 'saved',
                      icon: const Icon(Icons.bookmark_outline_rounded, size: 16),
                      label: Text(s.tr('Saved Messages', 'پیام‌های ذخیره')),
                    ),
                  ],
                  selected: {_chatMode},
                  onSelectionChanged: (sel) {
                    setState(() => _chatMode = sel.first);
                    unawaited(_refreshState(refreshFiles: true));
                  },
                ),
                const SizedBox(height: 8),
                SizedBox(
                  height: 36,
                  child: ListView(
                    scrollDirection: Axis.horizontal,
                    children: [
                      for (final (key, label) in [
                        ('all', s.all),
                        ('video', s.categoryVideos),
                        ('document', s.categoryDocuments),
                        ('audio', s.categoryAudio),
                        ('photo', s.categoryPhotos),
                      ])
                        Padding(
                          padding: const EdgeInsetsDirectional.only(end: 6),
                          child: ChoiceChip(
                            label: Text(label),
                            selected: _kindFilter == key,
                            onSelected: (_) =>
                                setState(() => _kindFilter = key),
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
        if (isReady) ...[
          const SizedBox(height: 10),
          if (filteredFiles.isEmpty)
            GlassCard(
              dark: widget.dark,
              padding: const EdgeInsets.all(20),
              child: Column(
                children: [
                  const Icon(
                    Icons.folder_copy_outlined,
                    size: 38,
                    color: DarkGlassPalette.cyan,
                  ),
                  const SizedBox(height: 8),
                  Text(
                    _chatMode == 'bot'
                        ? s.tr(
                            'No files found in @Omnixapp_bot yet.',
                            'هنوز فایلی در چت @Omnixapp_bot پیدا نشد.',
                          )
                        : s.tr(
                            'No media files found in Saved Messages.',
                            'فایلی در Saved Messages یافت نشد.',
                          ),
                    textAlign: TextAlign.center,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            )
          else
            for (final item in filteredFiles) ...[
              _buildFileCard(context, item, s),
              const SizedBox(height: 8),
            ],
        ],
      ],
    );
  }

  Widget _buildProxyEditor(HubStrings s, ThemeData theme) => Container(
    padding: const EdgeInsets.all(12),
    decoration: BoxDecoration(
      color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.35),
      borderRadius: BorderRadius.circular(14),
      border: Border.all(
        color: DarkGlassPalette.cyan.withValues(alpha: 0.28),
      ),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          s.tr('Internal Telegram Proxy', 'پروکسی داخلی تلگرام (برای دور زدن فیلتر)'),
          style: theme.textTheme.labelLarge?.copyWith(fontWeight: FontWeight.w800),
        ),
        const SizedBox(height: 8),
        SegmentedButton<String>(
          showSelectedIcon: false,
          segments: const [
            ButtonSegment(value: 'socks5', label: Text('SOCKS5')),
            ButtonSegment(value: 'http', label: Text('HTTP')),
            ButtonSegment(value: 'mtproto', label: Text('MTProto')),
          ],
          selected: {_proxyType == 'none' ? 'socks5' : _proxyType},
          onSelectionChanged: (v) => setState(() => _proxyType = v.first),
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              flex: 2,
              child: TextField(
                controller: _proxyServerController,
                decoration: InputDecoration(
                  isDense: true,
                  labelText: s.tr('Host / IP', 'سرور (مثلاً 127.0.0.1)'),
                ),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: TextField(
                controller: _proxyPortController,
                keyboardType: TextInputType.number,
                decoration: InputDecoration(
                  isDense: true,
                  labelText: s.tr('Port', 'پورت'),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        if (_proxyType == 'mtproto')
          TextField(
            controller: _proxySecretController,
            decoration: InputDecoration(
              isDense: true,
              labelText: s.tr('Hex Secret', 'سکرت MTProto'),
            ),
          )
        else
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _proxyUserController,
                  decoration: InputDecoration(
                    isDense: true,
                    labelText: s.tr('User (opt)', 'نام کاربری'),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: TextField(
                  controller: _proxyPassController,
                  obscureText: true,
                  decoration: InputDecoration(
                    isDense: true,
                    labelText: s.tr('Pass (opt)', 'رمز'),
                  ),
                ),
              ),
            ],
          ),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: FilledButton.tonal(
                onPressed: _busy ? null : () => _saveProxy(),
                child: Text(s.tr('Apply Proxy', 'اعمال پروکسی')),
              ),
            ),
            if (_hasProxy) ...[
              const SizedBox(width: 8),
              OutlinedButton(
                onPressed: _busy ? null : () => _saveProxy(disable: true),
                child: Text(s.tr('Disable', 'حذف')),
              ),
            ],
          ],
        ),
      ],
    ),
  );

  Widget _buildFileCard(
    BuildContext context,
    Map<Object?, Object?> item,
    HubStrings s,
  ) {
    final theme = Theme.of(context);
    final fileId = (item['fileId'] as num?)?.toInt() ?? 0;
    final name = '${item['fileName'] ?? 'file'}';
    final kind = '${item['kind'] ?? 'document'}';
    final size = (item['size'] as num?)?.toInt() ?? 0;
    final downloaded = (item['downloadedSize'] as num?)?.toInt() ?? 0;
    final isDownloading = item['isDownloading'] == true;
    final isCompleted = item['isCompleted'] == true;
    final localUri = '${item['localUri'] ?? ''}';
    final speed = _speeds[fileId] ?? 0;
    final progress = size > 0 ? (downloaded / size).clamp(0.0, 1.0) : null;

    final (kindIcon, kindColor) = switch (kind) {
      'video' || 'animation' => (Icons.play_circle_fill_rounded, const Color(0xFFF43F5E)),
      'audio' => (Icons.music_note_rounded, const Color(0xFFF59E0B)),
      'photo' => (Icons.image_rounded, const Color(0xFF38BDF8)),
      _ => (Icons.insert_drive_file_rounded, DarkGlassPalette.purple),
    };

    return GlassCard(
      dark: widget.dark,
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: kindColor.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(13),
                  border: Border.all(color: kindColor.withValues(alpha: 0.32)),
                ),
                child: Icon(kindIcon, color: kindColor),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      [
                        '${widget.formatBytes(downloaded)} / ${widget.formatBytes(size)}',
                        if (speed > 0 && isDownloading)
                          '${widget.formatBytes(speed)}/s',
                        if (progress != null && isDownloading)
                          '${(progress * 100).round()}%',
                      ].join(' · '),
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              if (isCompleted && localUri.isNotEmpty)
                FilledButton.tonalIcon(
                  onPressed: () =>
                      AppHubPlatformChannel.tgOpenFile(localUri, name),
                  icon: const Icon(Icons.open_in_new_rounded, size: 17),
                  label: Text(s.open),
                )
              else if (isDownloading)
                IconButton.filledTonal(
                  tooltip: s.downloadCancel,
                  onPressed: () =>
                      AppHubPlatformChannel.tgCancelDownload(fileId),
                  icon: const Icon(Icons.close_rounded, size: 20),
                )
              else
                IconButton.filled(
                  tooltip: s.downloadStart,
                  onPressed: () async {
                    await AppHubPlatformChannel.tgDownloadFile(fileId, name);
                    await _refreshState(refreshFiles: true);
                  },
                  icon: const Icon(Icons.download_rounded, size: 21),
                ),
            ],
          ),
          if (isDownloading) ...[
            const SizedBox(height: 8),
            ClipRRect(
              borderRadius: BorderRadius.circular(6),
              child: LinearProgressIndicator(value: progress, minHeight: 6),
            ),
          ],
        ],
      ),
    );
  }
}
