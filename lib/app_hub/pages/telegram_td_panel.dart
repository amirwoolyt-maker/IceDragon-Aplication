import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../platform/app_hub_platform.dart';
import '../../theme/hub_theme.dart';
import '../hub_strings.dart';
import 'hub_widgets.dart';
import 'jalali_timer_sheet.dart';

String _categoryLabel(HubStrings s, String cat) => switch (cat) {
  'apk' => 'APK',
  'video' => s.tr('Video', 'ویدیو'),
  'audio' => s.tr('Music', 'موزیک'),
  'archive' => s.tr('Archive', 'فشرده'),
  'document' => s.tr('Docs', 'اسناد'),
  'photo' => s.tr('Photo', 'تصویر'),
  'other' => s.tr('Other', 'سایر'),
  _ => cat,
};

/// Shows the shared Multi-Proxy Manager bottom sheet (paste direct t.me/proxy,
/// tg://proxy, socks5://, http:// links, test all pings & auto-pick fastest).
Future<void> showMultiProxySheet(
  BuildContext context, {
  VoidCallback? onChanged,
}) => showModalBottomSheet<void>(
  context: context,
  isScrollControlled: true,
  showDragHandle: true,
  builder: (_) => Padding(
    padding: EdgeInsets.only(
      left: 16,
      right: 16,
      bottom: MediaQuery.viewInsetsOf(context).bottom + 20,
    ),
    child: SingleChildScrollView(child: MultiProxyPanel(onChanged: onChanged)),
  ),
);

/// Shared Multi-Proxy Manager with link parser & PingProxy latency tester.
class MultiProxyPanel extends StatefulWidget {
  const MultiProxyPanel({super.key, this.onChanged});

  final VoidCallback? onChanged;

  @override
  State<MultiProxyPanel> createState() => _MultiProxyPanelState();
}

class _MultiProxyPanelState extends State<MultiProxyPanel> {
  final _channelCtrl = TextEditingController();
  final _linksCtrl = TextEditingController();
  final _serverCtrl = TextEditingController();
  final _portCtrl = TextEditingController();
  final _userCtrl = TextEditingController();
  final _passCtrl = TextEditingController();
  final _secretCtrl = TextEditingController();

  String _proxyType = 'socks5';
  bool _manualMode = false;
  bool _busy = false;
  String _statusBanner = '';
  List<Map<Object?, Object?>> _proxies = const [];

  @override
  void initState() {
    super.initState();
    unawaited(_loadProxies());
  }

  @override
  void dispose() {
    _channelCtrl.dispose();
    _linksCtrl.dispose();
    _serverCtrl.dispose();
    _portCtrl.dispose();
    _userCtrl.dispose();
    _passCtrl.dispose();
    _secretCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadProxies() async {
    final results = await Future.wait([
      AppHubPlatformChannel.tgListProxies(),
      AppHubPlatformChannel.tgGetProxyChannel(),
    ]);
    if (!mounted) return;
    final list = results[0] as List<Map<Object?, Object?>>;
    final savedChannel = results[1] as String;
    setState(() {
      _proxies = list;
      if (savedChannel.isNotEmpty && _channelCtrl.text.isEmpty) {
        _channelCtrl.text = '@$savedChannel';
      }
    });
  }

  Future<void> _fetchChannelProxies() async {
    final s = HubStrings.of(context);
    final raw = _channelCtrl.text.trim();
    if (raw.isEmpty) {
      setState(() {
        _statusBanner = s.tr(
          'Enter a proxy channel username or t.me link (e.g. @ProxyMTProto)',
          'آیدی یا لینک کانال پروکسی را وارد کنید (مثلاً @ProxyMTProto)',
        );
      });
      return;
    }
    setState(() {
      _busy = true;
      _statusBanner = s.tr(
        'Fetching & testing channel proxies…',
        'در حال دریافت پروکسی‌ها از کانال و تست سرعت روی نت شما…',
      );
    });
    final res = await AppHubPlatformChannel.tgFetchChannelProxies(raw);
    if (!mounted) return;
    final err = res['error']?.toString();
    final rawList = (res['proxies'] as List<Object?>?) ?? const [];
    final mapped = rawList.whereType<Map<Object?, Object?>>().toList();
    final bestPing = (res['bestPingMs'] as num?)?.toInt() ?? -1;
    final fetchedCount = (res['fetchedCount'] as num?)?.toInt() ?? 0;
    final ch = res['channel']?.toString() ?? raw;
    setState(() {
      _busy = false;
      if (mapped.isNotEmpty) _proxies = mapped;
      if (err != null && err.isNotEmpty) {
        _statusBanner = err;
      } else if (bestPing > 0) {
        _statusBanner = s.tr(
          'Found $fetchedCount proxies in @$ch — fastest active (${bestPing}ms)',
          '$fetchedCount پروکسی از @$ch بررسی شد — بهترین پروکسی با پینگ $bestPing میلی‌ثانیه فعال شد',
        );
      } else {
        _statusBanner = s.tr(
          'Checked $fetchedCount proxies from @$ch, none reached Telegram DCs on current network.',
          '$fetchedCount پروکسی از @$ch بررسی شد اما هیچ‌کدام به سرور تلگرام وصل نشدند.',
        );
      }
    });
    widget.onChanged?.call();
  }

  Future<void> _addLinks({bool autoTest = true}) async {
    final raw = _linksCtrl.text.trim();
    if (raw.isEmpty) return;
    setState(() {
      _busy = true;
      _statusBanner = '';
    });
    final list = await AppHubPlatformChannel.tgAddProxyLinks(raw);
    if (!mounted) return;
    _linksCtrl.clear();
    setState(() => _proxies = list);
    if (autoTest && list.isNotEmpty) {
      await _testAndPickBest();
    } else {
      setState(() => _busy = false);
      widget.onChanged?.call();
    }
  }

  Future<void> _saveManual() async {
    final s = HubStrings.of(context);
    final server = _serverCtrl.text.trim();
    final port = int.tryParse(_portCtrl.text.trim()) ?? 0;
    if (server.isEmpty || port <= 0) {
      setState(() {
        _statusBanner = s.tr(
          'Enter valid proxy server and port',
          'سرور و پورت معتبر پروکسی را وارد کنید',
        );
      });
      return;
    }
    setState(() => _busy = true);
    final err = await AppHubPlatformChannel.tgSetProxy(
      type: _proxyType,
      server: server,
      port: port,
      username: _userCtrl.text.trim(),
      password: _passCtrl.text.trim(),
      secret: _secretCtrl.text.trim(),
    );
    await _loadProxies();
    if (!mounted) return;
    setState(() {
      _busy = false;
      _statusBanner = err ?? s.tr('Proxy saved', 'پروکسی ذخیره و فعال شد');
    });
    widget.onChanged?.call();
  }

  Future<void> _testAndPickBest() async {
    final s = HubStrings.of(context);
    setState(() {
      _busy = true;
      _statusBanner = s.tr(
        'Testing proxies latency…',
        'در حال تست پینگ و انتخاب بهترین پروکسی…',
      );
    });
    final res = await AppHubPlatformChannel.tgTestProxies();
    if (!mounted) return;
    final rawList = (res['proxies'] as List<Object?>?) ?? const [];
    final mapped = rawList.whereType<Map<Object?, Object?>>().toList();
    final bestPing = (res['bestPingMs'] as num?)?.toInt() ?? -1;
    setState(() {
      _busy = false;
      if (mapped.isNotEmpty) _proxies = mapped;
      _statusBanner = bestPing > 0
          ? s.tr(
              'Verified proxy active (${bestPing}ms)',
              'پروکسی متصل به تلگرام با پینگ $bestPing میلی‌ثانیه فعال شد',
            )
          : s.tr(
              'No proxy connected to Telegram DCs. Try another proxy or use VPN direct mode.',
              'هیچ پروکسی نتوانست به سرور تلگرام وصل شود. پروکسی دیگری تست کنید یا از حالت VPN مستقیم استفاده کنید.',
            );
    });
    widget.onChanged?.call();
  }

  Future<void> _activate(String id) async {
    setState(() => _busy = true);
    await AppHubPlatformChannel.tgActivateProxy(id);
    await _loadProxies();
    if (mounted) setState(() => _busy = false);
    widget.onChanged?.call();
  }

  Future<void> _remove(String id) async {
    setState(() => _busy = true);
    await AppHubPlatformChannel.tgRemoveProxy(id);
    await _loadProxies();
    if (mounted) setState(() => _busy = false);
    widget.onChanged?.call();
  }

  @override
  Widget build(BuildContext context) {
    final s = HubStrings.of(context);
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            Icon(Icons.shield_outlined, color: DarkGlassPalette.cyan, size: 20),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                s.tr(
                  'Multi-Proxy Manager & Ping Test',
                  'مدیریت چندپروکسی و تست بهترین پینگ',
                ),
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
            TextButton(
              onPressed: () => setState(() => _manualMode = !_manualMode),
              child: Text(
                _manualMode
                    ? s.tr('Paste links', 'ورود با لینک')
                    : s.tr('Manual', 'دستی'),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        if (!_manualMode) ...[
          Directionality(
            textDirection: TextDirection.ltr,
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _channelCtrl,
                    decoration: InputDecoration(
                      isDense: true,
                      labelText: s.tr(
                        'Proxy Channel (@channel or t.me/...)',
                        'کانال پروکسی (@channel یا t.me/...)',
                      ),
                      hintText: '@ProxyMTProto',
                      prefixIcon: const Icon(Icons.campaign_rounded, size: 18),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton.tonalIcon(
                  onPressed: _busy ? null : _fetchChannelProxies,
                  icon: const Icon(Icons.auto_awesome_rounded, size: 17),
                  label: Text(
                    s.tr('Auto-Best', 'بهترین ⚡'),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _linksCtrl,
            minLines: 2,
            maxLines: 4,
            decoration: InputDecoration(
              isDense: true,
              labelText: s.tr(
                'Paste proxy links (one or more)',
                'لینک‌های پروکسی را وارد کنید (تکی یا چندتایی)',
              ),
              hintText:
                  'https://t.me/proxy?server=...\nsocks5://user:pass@host:port',
              suffixIcon: IconButton(
                tooltip: s.paste,
                icon: const Icon(Icons.content_paste_rounded, size: 18),
                onPressed: () async {
                  final clip = await Clipboard.getData(Clipboard.kTextPlain);
                  final txt = clip?.text?.trim() ?? '';
                  if (txt.isEmpty) return;
                  setState(() {
                    _linksCtrl.text = _linksCtrl.text.trim().isEmpty
                        ? txt
                        : '${_linksCtrl.text.trim()}\n$txt';
                  });
                },
              ),
            ),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              FilledButton.icon(
                onPressed: _busy ? null : () => _addLinks(),
                icon: const Icon(Icons.add_link_rounded, size: 17),
                label: Text(
                  s.tr('Add & Auto-Test', 'افزودن و تست خودکار'),
                ),
              ),
              if (_proxies.isNotEmpty)
                OutlinedButton.icon(
                  onPressed: _busy ? null : _testAndPickBest,
                  icon: const Icon(Icons.bolt_rounded, size: 17),
                  label: Text(
                    s.tr('Test & Pick Fastest', 'تست و انتخاب بهترین ⚡'),
                  ),
                ),
            ],
          ),
        ] else ...[
          SegmentedButton<String>(
            segments: const [
              ButtonSegment(value: 'socks5', label: Text('SOCKS5')),
              ButtonSegment(value: 'http', label: Text('HTTP')),
              ButtonSegment(value: 'mtproto', label: Text('MTProto')),
            ],
            selected: {_proxyType},
            onSelectionChanged: (v) => setState(() => _proxyType = v.first),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                flex: 3,
                child: TextField(
                  controller: _serverCtrl,
                  decoration: InputDecoration(
                    isDense: true,
                    labelText: s.tr('Host / IP', 'سرور'),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                flex: 2,
                child: TextField(
                  controller: _portCtrl,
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
              controller: _secretCtrl,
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
                    controller: _userCtrl,
                    decoration: InputDecoration(
                      isDense: true,
                      labelText: s.tr('User (opt)', 'نام کاربری'),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: TextField(
                    controller: _passCtrl,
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
          FilledButton(
            onPressed: _busy ? null : _saveManual,
            child: Text(s.save),
          ),
        ],
        if (_statusBanner.isNotEmpty) ...[
          const SizedBox(height: 8),
          Text(
            _statusBanner,
            style: theme.textTheme.bodySmall?.copyWith(
              color: DarkGlassPalette.cyan,
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
        if (_proxies.isNotEmpty) ...[
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: Text(
                  s.tr(
                    'Saved Proxies (${_proxies.length})',
                    'لیست پروکسی‌ها (${_proxies.length})',
                  ),
                  style: theme.textTheme.labelMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
                OutlinedButton.icon(
                  onPressed: _busy
                      ? null
                      : () async {
                          setState(() => _busy = true);
                          await AppHubPlatformChannel.tgSetProxy(
                            type: 'none',
                            server: '',
                            port: 0,
                          );
                          await _loadProxies();
                          if (mounted) {
                            setState(() {
                              _busy = false;
                              _statusBanner = s.tr(
                                'Direct / VPN mode enabled (all proxies disabled)',
                                'حالت مستقیم / VPN فعال شد (همه پروکسی‌ها خاموش شدند)',
                              );
                            });
                          }
                          widget.onChanged?.call();
                        },
                  icon: const Icon(Icons.vpn_key_off_rounded, size: 16),
                  label: Text(
                    s.tr('Direct / VPN Mode', 'خاموش (حالت VPN)'),
                  ),
                ),
            ],
          ),
          for (final p in _proxies)
            _ProxyRowTile(
              entry: p,
              s: s,
              busy: _busy,
              onActivate: () => _activate('${p['id'] ?? ''}'),
              onRemove: () => _remove('${p['id'] ?? ''}'),
            ),
        ],
      ],
    );
  }
}

class _ProxyRowTile extends StatelessWidget {
  const _ProxyRowTile({
    required this.entry,
    required this.s,
    required this.busy,
    required this.onActivate,
    required this.onRemove,
  });

  final Map<Object?, Object?> entry;
  final HubStrings s;
  final bool busy;
  final VoidCallback onActivate;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final server = '${entry['server'] ?? ''}';
    final port = (entry['port'] as num?)?.toInt() ?? 0;
    final type = '${entry['type'] ?? 'socks5'}'.toUpperCase();
    final pingMs = (entry['pingMs'] as num?)?.toInt() ?? 0;
    final enabled = entry['enabled'] == true;
    final verified = entry['verified'] == true;
    final pingColor = pingMs > 0
        ? (verified
              ? (pingMs < 350 ? DarkGlassPalette.mint : DarkGlassPalette.amber)
              : DarkGlassPalette.amber)
        : (pingMs < 0 ? DarkGlassPalette.coral : DarkGlassPalette.purple);

    return Container(
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
      decoration: BoxDecoration(
        color: enabled
            ? DarkGlassPalette.mint.withValues(alpha: 0.12)
            : Colors.white.withValues(alpha: 0.04),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: enabled
              ? DarkGlassPalette.mint.withValues(alpha: 0.45)
              : Colors.white12,
        ),
      ),
      child: Row(
        children: [
          Icon(
            enabled ? Icons.check_circle_rounded : Icons.public_rounded,
            size: 18,
            color: enabled ? DarkGlassPalette.mint : DarkGlassPalette.cyan,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Directionality(
                  textDirection: TextDirection.ltr,
                  child: Text(
                    '$server:$port',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontWeight: FontWeight.w700,
                      fontSize: 12,
                    ),
                  ),
                ),
                Text(type, style: const TextStyle(fontSize: 10)),
              ],
            ),
          ),
          if (pingMs != 0)
            Padding(
              padding: const EdgeInsetsDirectional.only(end: 6),
              child: IcePillBadge(
                text: pingMs > 0
                    ? (verified ? '${pingMs}ms ✓' : '${pingMs}ms (TCP)')
                    : 'Timeout',
                color: pingColor,
              ),
            ),
          if (!enabled)
            IconButton(
              tooltip: s.tr('Activate', 'فعال‌سازی'),
              onPressed: busy ? null : onActivate,
              icon: const Icon(Icons.play_arrow_rounded, size: 19),
            ),
          IconButton(
            tooltip: s.delete,
            onPressed: busy ? null : onRemove,
            icon: Icon(
              Icons.delete_outline_rounded,
              size: 18,
              color: DarkGlassPalette.coral,
            ),
          ),
        ],
      ),
    );
  }
}

/// Direct Telegram MTProto (TDLib) downloader UI inspired by TDownloader,
/// supporting @Omnixapp_bot and Saved Messages up to 4 GB without Bot API caps,
/// 2FA Password Hint, Multi-Proxy speed test, custom rename, batch actions &
/// storage-level cleanup.
class TelegramTdPanel extends StatefulWidget {
  const TelegramTdPanel({
    super.key,
    required this.dark,
    required this.formatBytes,
  });

  final bool dark;
  final String Function(int bytes) formatBytes;

  @override
  State<TelegramTdPanel> createState() => _TelegramTdPanelState();
}

class _TelegramTdPanelState extends State<TelegramTdPanel> {
  static const List<({String code, String flag, String fa, String en})>
  _countryCodes = [
    (code: '+98', flag: '🇮🇷', fa: 'ایران', en: 'Iran'),
    (code: '+971', flag: '🇦🇪', fa: 'امارات', en: 'UAE'),
    (code: '+90', flag: '🇹🇷', fa: 'ترکیه', en: 'Turkey'),
    (code: '+49', flag: '🇩🇪', fa: 'آلمان', en: 'Germany'),
    (code: '+1', flag: '🇺🇸', fa: 'آمریکا', en: 'USA'),
    (code: '+44', flag: '🇬🇧', fa: 'انگلیس', en: 'UK'),
    (code: '+33', flag: '🇫🇷', fa: 'فرانسه', en: 'France'),
    (code: '+7', flag: '🇷🇺', fa: 'روسیه', en: 'Russia'),
    (code: '+31', flag: '🇳🇱', fa: 'هلند', en: 'Netherlands'),
    (code: '+964', flag: '🇮🇶', fa: 'عراق', en: 'Iraq'),
    (code: '+93', flag: '🇦🇫', fa: 'افغانستان', en: 'Afghanistan'),
    (code: '+1', flag: '🇨🇦', fa: 'کانادا', en: 'Canada'),
    (code: '+61', flag: '🇦🇺', fa: 'استرالیا', en: 'Australia'),
    (code: '+966', flag: '🇸🇦', fa: 'عربستان', en: 'Saudi Arabia'),
    (code: '+46', flag: '🇸🇪', fa: 'سوئد', en: 'Sweden'),
    (code: '+41', flag: '🇨🇭', fa: 'سوئیس', en: 'Switzerland'),
    (code: '+39', flag: '🇮🇹', fa: 'ایتالیا', en: 'Italy'),
    (code: '+34', flag: '🇪🇸', fa: 'اسپانیا', en: 'Spain'),
    (code: '+81', flag: '🇯🇵', fa: 'ژاپن', en: 'Japan'),
    (code: '+82', flag: '🇰🇷', fa: 'کره جنوبی', en: 'South Korea'),
    (code: '+91', flag: '🇮🇳', fa: 'هند', en: 'India'),
    (code: 'custom', flag: '🌐', fa: 'کد دلخواه', en: 'Custom Code'),
  ];

  final _apiIdController = TextEditingController();
  final _apiHashController = TextEditingController();
  final _phoneController = TextEditingController();
  final _codeController = TextEditingController();
  final _passwordController = TextEditingController();
  String _selectedCountryCode = '+98';
  String _selectedCountryFlag = '🇮🇷';
  String _tgSearchQuery = '';
  String _tgSortMode = 'priority'; // priority | newest | size | name
  int _tgGlobalStartMs = 0;
  int _tgGlobalStopMs = 0;
  bool _canExactAlarms = true;

  final Map<int, (int, DateTime)> _speedSamples = {};
  final Map<int, int> _speeds = {};
  final Set<int> _selectedIds = {};

  Timer? _poller;
  DateTime? _pollBoostUntil;
  String _authState = 'unconfigured';
  String _connState = 'connecting';
  String _error = '';
  String _passwordHint = '';
  bool _hasRecoveryEmail = false;
  String _meName = '';
  String _chatMode = 'bot'; // 'bot' | 'saved'
  String _kindFilter = 'all'; // all | apk | video | audio | archive | document
  bool _multiSelect = false;
  bool _hasProxy = false;
  int _proxyCount = 0;
  bool _showProxyForm = false;
  bool _busy = false;
  bool _obscurePassword = true;
  List<Map<Object?, Object?>> _files = const [];

  @override
  void initState() {
    super.initState();
    unawaited(_initLoad());
    unawaited(_loadTgScheduleSnapshot());
    _poller = Timer.periodic(
      const Duration(milliseconds: 1400),
      (_) => unawaited(_pollTick()),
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

  Future<void> _initLoad() async {
    await _refreshState();
    if (!mounted) return;
    if (_authState == 'uninitialized' ||
        _authState == 'closed' ||
        _authState == 'wait_params') {
      final state = await AppHubPlatformChannel.tgState();
      if (!mounted) return;
      if (state['hasCredentials'] == true) {
        final apiId = (state['apiId'] as num?)?.toInt() ?? 0;
        await AppHubPlatformChannel.tgStart(apiId, '');
      }
    }
    if (!mounted) return;
    await _refreshState(refreshFiles: _authState == 'ready');
  }

  Future<void> _refreshState({bool refreshFiles = false}) async {
    final state = await AppHubPlatformChannel.tgState();
    if (!mounted || state.isEmpty) return;

    final nextAuth = '${state['authState'] ?? 'unconfigured'}';
    final nextConn = '${state['connectionState'] ?? 'connecting'}';
    final nextErr = '${state['error'] ?? ''}';
    final nextHint = '${state['passwordHint'] ?? ''}';
    final nextRecovery = state['hasRecoveryEmail'] == true;
    final nextMe = '${state['meName'] ?? ''}';
    final nextHasProxy = state['hasProxy'] == true;
    final nextProxyCount = (state['proxyCount'] as num?)?.toInt() ?? 0;

    if (nextAuth == 'uninitialized' && state['hasCredentials'] == true) {
      final apiId = (state['apiId'] as num?)?.toInt() ?? 0;
      unawaited(AppHubPlatformChannel.tgStart(apiId, ''));
    }

    var files = _files;
    if (nextAuth == 'ready' && (refreshFiles || _files.isEmpty)) {
      files = await AppHubPlatformChannel.tgListFiles(chatMode: _chatMode);
      final afterState = await AppHubPlatformChannel.tgState();
      if (mounted && afterState['error'] != null) {
        _error = '${afterState['error']}';
      }
      if (!mounted) return;
      _updateSpeeds(files);
    }

    setState(() {
      _authState = nextAuth;
      _connState = nextConn;
      if (nextErr.isNotEmpty) _error = nextErr;
      _passwordHint = nextHint;
      _hasRecoveryEmail = nextRecovery;
      _meName = nextMe;
      _hasProxy = nextHasProxy;
      _proxyCount = nextProxyCount;
      _files = files;
      if (nextAuth == 'unconfigured' && state['hasCredentials'] == true) {
        _authState = 'connecting';
      }
    });
  }

  Future<void> _pollTick() async {
    if (!mounted || _busy) return;
    final hasActive = _files.any((f) => f['isDownloading'] == true);
    final hasPendingTimer =
        _tgGlobalStartMs > 0 ||
        _tgGlobalStopMs > 0 ||
        _files.any(
          (f) =>
              ((f['scheduledStartMs'] as num?)?.toInt() ?? 0) > 0 ||
              ((f['scheduledStopMs'] as num?)?.toInt() ?? 0) > 0,
        );
    final boostActive =
        _pollBoostUntil != null && DateTime.now().isBefore(_pollBoostUntil!);
    if (_authState == 'ready' && !hasActive && !boostActive && !hasPendingTimer) {
      return;
    }
    await _refreshState(refreshFiles: hasActive || boostActive || hasPendingTimer);
    if (hasPendingTimer) {
      await _loadTgScheduleSnapshot();
    }
  }

  void _updateSpeeds(List<Map<Object?, Object?>> list) {
    final now = DateTime.now();
    for (final item in list) {
      final id = (item['fileId'] as num?)?.toInt() ?? 0;
      final done = (item['downloadedBytes'] as num?)?.toInt() ?? 0;
      final nativeSpeed = (item['speedBps'] as num?)?.toInt() ?? 0;
      if (nativeSpeed > 0) {
        _speeds[id] = nativeSpeed;
        _speedSamples[id] = (done, now);
        continue;
      }
      final old = _speedSamples[id];
      if (old != null && done > old.$1) {
        final secs = now.difference(old.$2).inMilliseconds / 1000.0;
        if (secs > 0.25) {
          _speeds[id] = ((done - old.$1) / secs).round();
        }
      } else if (item['isDownloading'] != true) {
        _speeds[id] = 0;
      }
      _speedSamples[id] = (done, now);
    }
  }

  String _tgEtaText(int speedBps, int remainingBytes) {
    if (speedBps <= 0 || remainingBytes <= 0) return '';
    final secs = (remainingBytes / speedBps).round();
    if (secs < 60) return '${secs}s';
    final mins = secs ~/ 60;
    final remSecs = secs % 60;
    if (mins < 60) return '${mins}m ${remSecs}s';
    final hrs = mins ~/ 60;
    final remMins = mins % 60;
    return '${hrs}h ${remMins}m';
  }

  Future<void> _pickCountryCode(HubStrings s) async {
    String query = '';
    final picked = await showModalBottomSheet<({String code, String flag})>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) {
        final theme = Theme.of(ctx);
        return StatefulBuilder(
          builder: (ctx, setSheetState) {
            final q = query.trim().toLowerCase();
            final filtered = _countryCodes.where((c) {
              if (q.isEmpty) return true;
              return c.fa.toLowerCase().contains(q) ||
                  c.en.toLowerCase().contains(q) ||
                  c.code.toLowerCase().contains(q);
            }).toList();
            return Container(
              height: MediaQuery.of(ctx).size.height * 0.65,
              decoration: BoxDecoration(
                color: theme.colorScheme.surface,
                borderRadius: const BorderRadius.vertical(
                  top: Radius.circular(24),
                ),
              ),
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
              child: Column(
                children: [
                  Container(
                    width: 40,
                    height: 4,
                    margin: const EdgeInsets.only(bottom: 12),
                    decoration: BoxDecoration(
                      color: Colors.white24,
                      borderRadius: BorderRadius.circular(999),
                    ),
                  ),
                  Text(
                    s.tr('Select Country Code', 'انتخاب کد کشور'),
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    autofocus: false,
                    onChanged: (v) => setSheetState(() => query = v),
                    decoration: InputDecoration(
                      isDense: true,
                      prefixIcon: const Icon(Icons.search_rounded, size: 20),
                      hintText: s.tr(
                        'Search country or +code…',
                        'جستجوی نام کشور یا کد (مثلاً ایران یا 98)…',
                      ),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(14),
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  Expanded(
                    child: ListView.separated(
                      itemCount: filtered.length,
                      separatorBuilder: (_, _) =>
                          const Divider(height: 1, thickness: 0.4),
                      itemBuilder: (ctx, i) {
                        final item = filtered[i];
                        final isSelected =
                            item.code == _selectedCountryCode &&
                            item.flag == _selectedCountryFlag;
                        return ListTile(
                          dense: true,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                          selected: isSelected,
                          leading: Text(
                            item.flag,
                            style: const TextStyle(fontSize: 22),
                          ),
                          title: Text(
                            s.isFa ? item.fa : item.en,
                            style: const TextStyle(fontWeight: FontWeight.w700),
                          ),
                          subtitle: Text(
                            s.isFa ? item.en : item.fa,
                            style: theme.textTheme.bodySmall,
                          ),
                          trailing: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 4,
                            ),
                            decoration: BoxDecoration(
                              color: DarkGlassPalette.cyan.withValues(
                                alpha: isSelected ? 0.25 : 0.12,
                              ),
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Text(
                              item.code == 'custom' ? '+…' : item.code,
                              style: const TextStyle(
                                fontWeight: FontWeight.w800,
                                color: DarkGlassPalette.cyan,
                              ),
                            ),
                          ),
                          onTap: () => Navigator.of(ctx).pop((
                            code: item.code,
                            flag: item.flag,
                          )),
                        );
                      },
                    ),
                  ),
                ],
              ),
            );
          },
        );
      },
    );
    if (picked != null && mounted) {
      setState(() {
        _selectedCountryCode = picked.code;
        _selectedCountryFlag = picked.flag;
      });
    }
  }

  Future<void> _startSession() async {
    final s = HubStrings.of(context);
    final id = int.tryParse(_apiIdController.text.trim()) ?? 0;
    final hash = _apiHashController.text.trim();
    if (id <= 0 || hash.isEmpty) {
      setState(() {
        _error = s.tr(
          'Enter valid Telegram API ID & API Hash',
          'لطفاً API ID و API Hash معتبر وارد کنید',
        );
      });
      return;
    }
    setState(() {
      _busy = true;
      _error = '';
    });
    await AppHubPlatformChannel.tgStart(id, hash);
    await _refreshState();
    if (mounted) setState(() => _busy = false);
  }

  String _composePhoneNumber(String raw) {
    final ascii = raw
        .replaceAllMapped(
          RegExp(r'[۰-۹]'),
          (m) => String.fromCharCode(
            '0'.codeUnitAt(0) + (m.group(0)!.codeUnitAt(0) - '۰'.codeUnitAt(0)),
          ),
        )
        .replaceAllMapped(
          RegExp(r'[٠-٩]'),
          (m) => String.fromCharCode(
            '0'.codeUnitAt(0) + (m.group(0)!.codeUnitAt(0) - '٠'.codeUnitAt(0)),
          ),
        );
    final cleaned = ascii.trim().replaceAll(RegExp(r'[\s\-()._]'), '');
    if (_selectedCountryCode == 'custom' ||
        cleaned.startsWith('+') ||
        cleaned.startsWith('00')) {
      return cleaned;
    }
    final local = cleaned.startsWith('0') ? cleaned.substring(1) : cleaned;
    return '$_selectedCountryCode$local';
  }

  Future<void> _sendPhone() async {
    setState(() {
      _busy = true;
      _error = '';
    });
    final fullPhone = _composePhoneNumber(_phoneController.text);
    final err = await AppHubPlatformChannel.tgSendPhone(fullPhone);
    await _refreshState();
    if (mounted) {
      setState(() {
        _busy = false;
        _error = err ?? '';
      });
    }
  }

  Future<void> _sendCode() async {
    setState(() {
      _busy = true;
      _error = '';
    });
    final err = await AppHubPlatformChannel.tgSendCode(_codeController.text);
    await _refreshState(refreshFiles: err == null);
    if (mounted) {
      setState(() {
        _busy = false;
        _error = err ?? '';
      });
    }
  }

  Future<void> _resendCode() async {
    setState(() {
      _busy = true;
      _error = '';
    });
    final err = await AppHubPlatformChannel.tgResendCode();
    await _refreshState();
    if (mounted) {
      setState(() {
        _busy = false;
        _error = err ?? '';
      });
    }
  }

  Future<void> _sendPassword() async {
    setState(() {
      _busy = true;
      _error = '';
    });
    final err = await AppHubPlatformChannel.tgSendPassword(
      _passwordController.text,
    );
    await _refreshState(refreshFiles: err == null);
    if (mounted) {
      setState(() {
        _busy = false;
        _error = err ?? '';
      });
    }
  }

  Future<void> _resetAuth() async {
    setState(() {
      _busy = true;
      _error = '';
    });
    await AppHubPlatformChannel.tgResetAuth();
    _phoneController.clear();
    _codeController.clear();
    _passwordController.clear();
    _selectedIds.clear();
    setState(() {
      _files = const [];
      _multiSelect = false;
      _busy = false;
    });
    await _refreshState();
  }

  Future<void> _downloadWithRenameDialog(int fileId, String currentName) async {
    final s = HubStrings.of(context);
    final ctrl = TextEditingController(text: currentName);
    final chosen = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(s.tr('Download with Name', 'نام فایل برای دانلود')),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: InputDecoration(
            labelText: s.downloadNameLabel,
            hintText: currentName,
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: Text(s.cancel),
          ),
          FilledButton.icon(
            onPressed: () => Navigator.of(ctx).pop(ctrl.text.trim()),
            icon: const Icon(Icons.download_rounded, size: 18),
            label: Text(s.tr('Download', 'دانلود')),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (chosen == null || chosen.isEmpty) return;
    _pollBoostUntil = DateTime.now().add(const Duration(seconds: 12));
    await AppHubPlatformChannel.tgDownloadFile(fileId, chosen);
    await _refreshState(refreshFiles: true);
  }

  Future<void> _deleteItemCompletely(int fileId, String localUri) async {
    final s = HubStrings.of(context);
    final ok = await AppHubPlatformChannel.tgDeleteFile(fileId, localUri);
    await _refreshState(refreshFiles: true);
    if (!mounted) return;
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(
        content: Text(
          ok
              ? s.tr(
                  'File cleared from device storage',
                  'فایل به‌طور کامل از حافظه پاک شد',
                )
              : s.tr('Cleared from Telegram cache', 'از حافظه موقت پاک شد'),
        ),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = HubStrings.of(context);
    final theme = Theme.of(context);

    final statusColor = switch (_authState) {
      'ready' => DarkGlassPalette.mint,
      'error' => DarkGlassPalette.coral,
      _ when _connState == 'connecting_proxy' => DarkGlassPalette.amber,
      _ => DarkGlassPalette.cyan,
    };

    final statusLabel = switch (_authState) {
      'ready' => s.tr('Connected', 'متصل'),
      'wait_phone' => s.tr('Phone required', 'منتظر شماره'),
      'wait_code' => s.tr('Code sent', 'منتظر کد تایید'),
      'wait_password' => s.tr('2FA Password', 'رمز دو مرحله‌ای'),
      'unconfigured' => s.tr('API Setup', 'تنظیم API'),
      'error' => s.tr('Error', 'خطا'),
      _ when _connState == 'connecting_proxy' => s.tr(
        'Proxy connecting',
        'اتصال با پروکسی',
      ),
      _ => s.tr('Connecting…', 'در حال اتصال…'),
    };

    final activeCount = _files.where((f) => f['isDownloading'] == true).length;
    final totalSpeed = _files
        .where((f) => f['isDownloading'] == true)
        .fold<int>(
          0,
          (sum, f) =>
              sum + (_speeds[(f['fileId'] as num?)?.toInt() ?? 0] ?? 0),
        );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        GlassCard(
          dark: widget.dark,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Container(
                    width: 44,
                    height: 44,
                    decoration: BoxDecoration(
                      gradient: const LinearGradient(
                        colors: [Color(0xFF2AABEE), Color(0xFF7B61FF)],
                      ),
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: const Icon(
                      Icons.telegram,
                      color: Colors.white,
                      size: 26,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          s.tr('Telegram Downloader', 'دانلودر تلگرام'),
                          style: theme.textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Row(
                          children: [
                            Container(
                              width: 8,
                              height: 8,
                              decoration: BoxDecoration(
                                color: statusColor,
                                shape: BoxShape.circle,
                              ),
                            ),
                            const SizedBox(width: 6),
                            Flexible(
                              child: Text(
                                _meName.isNotEmpty && _authState == 'ready'
                                    ? '$statusLabel · $_meName'
                                    : statusLabel,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.labelSmall?.copyWith(
                                  color: statusColor,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: s.tr('Proxy Manager', 'مدیریت پروکسی'),
                    onPressed: () =>
                        setState(() => _showProxyForm = !_showProxyForm),
                    icon: Badge(
                      isLabelVisible: _hasProxy || _proxyCount > 0,
                      label: Text(_proxyCount > 0 ? '$_proxyCount' : '✓'),
                      child: Icon(
                        Icons.vpn_lock_rounded,
                        color: _hasProxy ? DarkGlassPalette.mint : null,
                      ),
                    ),
                  ),
                  if (_authState == 'ready')
                    IconButton(
                      tooltip: s.tr('Logout', 'خروج از حساب'),
                      onPressed: _busy ? null : _resetAuth,
                      icon: const Icon(Icons.logout_rounded),
                    ),
                ],
              ),
              const SizedBox(height: 10),
              if (activeCount > 0) ...[
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    color: DarkGlassPalette.cyan.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        Icons.downloading_rounded,
                        size: 16,
                        color: DarkGlassPalette.cyan,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          s.tr(
                            '$activeCount active background download(s)',
                            '$activeCount فایل در حال دانلود پس‌زمینه',
                          ),
                          style: theme.textTheme.labelSmall?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      if (totalSpeed > 0)
                        IcePillBadge(
                          text: '${widget.formatBytes(totalSpeed)}/s',
                          color: DarkGlassPalette.mint,
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: 8),
              ] else
                Wrap(
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 4,
                  runSpacing: 4,
                  children: [
                    Text(
                      s.tr(
                        'Log in once to download files up to 4 GB from',
                        'یک‌بار وارد شوید تا فایل‌های تا ۴ گیگابایت از',
                      ),
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                    const Directionality(
                      textDirection: TextDirection.ltr,
                      child: IcePillBadge(
                        text: '@Omnixapp_bot',
                        color: DarkGlassPalette.cyan,
                      ),
                    ),
                    Text(
                      s.tr(
                        '& Saved Messages without limits.',
                        'و Saved Messages بدون محدودیت دانلود شوند.',
                      ),
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              if (_error.isNotEmpty && _error != 'BOT_CHAT_NOT_STARTED') ...[
                const SizedBox(height: 10),
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: DarkGlassPalette.coral.withValues(alpha: 0.15),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: DarkGlassPalette.coral.withValues(alpha: 0.4),
                    ),
                  ),
                  child: Text(
                    _error,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: DarkGlassPalette.coral,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
              if (_showProxyForm) ...[
                const Divider(height: 22),
                MultiProxyPanel(
                  onChanged: () => unawaited(_refreshState()),
                ),
              ],
              const SizedBox(height: 12),
              _buildAuthBody(s, theme),
            ],
          ),
        ),
        if (_authState == 'ready') ...[
          const SizedBox(height: 12),
          _buildFilesSection(s, theme),
        ],
      ],
    );
  }

  Widget _buildAuthBody(HubStrings s, ThemeData theme) {
    switch (_authState) {
      case 'unconfigured':
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              controller: _apiIdController,
              keyboardType: TextInputType.number,
              decoration: InputDecoration(
                labelText: 'API ID',
                prefixIcon: const Icon(Icons.key_rounded),
                filled: true,
                fillColor: theme.colorScheme.surface.withValues(alpha: 0.35),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(14),
                ),
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _apiHashController,
              decoration: InputDecoration(
                labelText: 'API Hash',
                prefixIcon: const Icon(Icons.fingerprint_rounded),
                filled: true,
                fillColor: theme.colorScheme.surface.withValues(alpha: 0.35),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(14),
                ),
              ),
            ),
            const SizedBox(height: 10),
            FilledButton.icon(
              onPressed: _busy ? null : _startSession,
              icon: const Icon(Icons.bolt_rounded),
              label: Text(s.tr('Connect Telegram', 'اتصال به تلگرام')),
            ),
          ],
        );

      case 'wait_phone':
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Directionality(
              textDirection: TextDirection.ltr,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  InkWell(
                    borderRadius: BorderRadius.circular(14),
                    onTap: _busy ? null : () => _pickCountryCode(s),
                    child: Container(
                      height: 54,
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      decoration: BoxDecoration(
                        color: theme.colorScheme.surface.withValues(alpha: 0.45),
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(
                          color: DarkGlassPalette.cyan.withValues(alpha: 0.35),
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            _selectedCountryFlag,
                            style: const TextStyle(fontSize: 18),
                          ),
                          const SizedBox(width: 6),
                          Text(
                            _selectedCountryCode == 'custom'
                                ? '+…'
                                : _selectedCountryCode,
                            style: const TextStyle(
                              fontWeight: FontWeight.w800,
                              fontSize: 14,
                            ),
                          ),
                          const SizedBox(width: 2),
                          const Icon(Icons.keyboard_arrow_down_rounded, size: 18),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: TextField(
                      controller: _phoneController,
                      keyboardType: TextInputType.phone,
                      decoration: InputDecoration(
                        labelText: s.tr('Phone Number', 'شماره موبایل تلگرام'),
                        hintText: _selectedCountryCode == 'custom'
                            ? '+1234567890'
                            : (_selectedCountryCode == '+98'
                                ? '9123456789'
                                : '1234567890'),
                        prefixIcon: const Icon(Icons.phone_android_rounded),
                        filled: true,
                        fillColor:
                            theme.colorScheme.surface.withValues(alpha: 0.35),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 10),
            FilledButton.icon(
              onPressed: _busy ? null : _sendPhone,
              icon: _busy
                  ? const SizedBox.square(
                      dimension: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.send_rounded),
              label: Text(s.tr('Send Verification Code', 'ارسال کد ورود')),
            ),
          ],
        );

      case 'wait_code':
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Directionality(
              textDirection: TextDirection.ltr,
              child: TextField(
                controller: _codeController,
                keyboardType: TextInputType.number,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  letterSpacing: 6,
                  fontSize: 20,
                  fontWeight: FontWeight.w800,
                ),
                decoration: InputDecoration(
                  labelText: s.tr('5-digit Telegram Code', 'کد تأیید ۵ رقمی'),
                  hintText: '12345',
                  filled: true,
                  fillColor: theme.colorScheme.surface.withValues(alpha: 0.35),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: FilledButton.icon(
                    onPressed: _busy ? null : _sendCode,
                    icon: _busy
                        ? const SizedBox.square(
                            dimension: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.verified_user_rounded),
                    label: Text(s.tr('Verify Code', 'تأیید کد')),
                  ),
                ),
                const SizedBox(width: 8),
                OutlinedButton(
                  onPressed: _busy ? null : _resendCode,
                  child: Text(s.tr('Resend', 'ارسال مجدد')),
                ),
              ],
            ),
            const SizedBox(height: 6),
            TextButton.icon(
              onPressed: _busy ? null : _resetAuth,
              icon: const Icon(Icons.edit_rounded, size: 16),
              label: Text(s.tr('Change Phone Number', 'تغییر شماره موبایل')),
            ),
          ],
        );

      case 'wait_password':
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (_passwordHint.isNotEmpty) ...[
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 9,
                ),
                decoration: BoxDecoration(
                  color: DarkGlassPalette.amber.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: DarkGlassPalette.amber.withValues(alpha: 0.4),
                  ),
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.lightbulb_outline_rounded,
                      size: 18,
                      color: DarkGlassPalette.amber,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        s.tr(
                          'Password Hint: $_passwordHint',
                          'راهنمای رمز (Hint): $_passwordHint',
                        ),
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: DarkGlassPalette.amber,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 10),
            ] else if (_hasRecoveryEmail) ...[
              Text(
                s.tr(
                  '2FA Cloud Password enabled (recovery email linked).',
                  'رمز دو مرحله‌ای حساب فعال است (ایمیل بازیابی ثبت شده).',
                ),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 8),
            ],
            TextField(
              controller: _passwordController,
              obscureText: _obscurePassword,
              decoration: InputDecoration(
                labelText: s.tr('2FA Cloud Password', 'رمز دو مرحله‌ای'),
                prefixIcon: const Icon(Icons.lock_outline_rounded),
                suffixIcon: IconButton(
                  onPressed: () =>
                      setState(() => _obscurePassword = !_obscurePassword),
                  icon: Icon(
                    _obscurePassword
                        ? Icons.visibility_outlined
                        : Icons.visibility_off_outlined,
                  ),
                ),
                filled: true,
                fillColor: theme.colorScheme.surface.withValues(alpha: 0.35),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(14),
                ),
              ),
            ),
            const SizedBox(height: 10),
            FilledButton.icon(
              onPressed: _busy ? null : _sendPassword,
              icon: const Icon(Icons.lock_open_rounded),
              label: Text(s.tr('Unlock Account', 'تأیید رمز')),
            ),
          ],
        );

      case 'ready':
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: SegmentedButton<String>(
                    segments: [
                      ButtonSegment(
                        value: 'bot',
                        icon: const Icon(Icons.smart_toy_outlined, size: 16),
                        label: const Directionality(
                          textDirection: TextDirection.ltr,
                          child: Text('@Omnixapp_bot'),
                        ),
                      ),
                      ButtonSegment(
                        value: 'saved',
                        icon: const Icon(
                          Icons.bookmark_outline_rounded,
                          size: 16,
                        ),
                        label: Text(s.tr('Saved Messages', 'پیام‌های ذخیره')),
                      ),
                    ],
                    selected: {_chatMode},
                    onSelectionChanged: (v) async {
                      setState(() {
                        _chatMode = v.first;
                        _error = '';
                        _selectedIds.clear();
                        _files = const [];
                      });
                      await _refreshState(refreshFiles: true);
                    },
                  ),
                ),
                const SizedBox(width: 8),
                IconButton.filledTonal(
                  tooltip: s.refresh,
                  onPressed: () => _refreshState(refreshFiles: true),
                  icon: const Icon(Icons.refresh_rounded),
                ),
              ],
            ),
            if (_error == 'BOT_CHAT_NOT_STARTED' && _chatMode == 'bot') ...[
              const SizedBox(height: 10),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: DarkGlassPalette.cyan.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(
                    color: DarkGlassPalette.cyan.withValues(alpha: 0.35),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      s.tr(
                        'Start @Omnixapp_bot in Telegram once and send/forward a file there, or browse your Saved Messages:',
                        'برای مشاهده فایل‌ها، یک‌بار ربات @Omnixapp_bot را در تلگرام استارت بزنید و فایل بفرستید، یا مستقیم از Saved Messages دانلود کنید:',
                      ),
                      style: theme.textTheme.bodySmall,
                    ),
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        FilledButton.icon(
                          onPressed: () => AppHubPlatformChannel.openExternalUrl(
                            'https://t.me/Omnixapp_bot',
                          ),
                          icon: const Icon(Icons.open_in_new_rounded, size: 16),
                          label: Text(
                            s.tr(
                              'Open @Omnixapp_bot',
                              'شروع ربات @Omnixapp_bot',
                            ),
                          ),
                        ),
                        OutlinedButton.icon(
                          onPressed: () async {
                            setState(() {
                              _chatMode = 'saved';
                              _error = '';
                              _files = const [];
                            });
                            await _refreshState(refreshFiles: true);
                          },
                          icon: const Icon(
                            Icons.bookmark_outline_rounded,
                            size: 16,
                          ),
                          label: Text(s.tr('Saved Messages', 'پیام‌های ذخیره')),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ],
        );

      default:
        return Column(
          children: [
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 14),
              child: CircularProgressIndicator(),
            ),
            Text(
              s.tr(
                'Connecting to Telegram MTProto… If it takes long, tap VPN icon to add/test a proxy.',
                'در حال اتصال به تلگرام… اگر طول کشید، آیکون پروکسی بالا را بزنید و بهترین پروکسی را تست کنید.',
              ),
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall,
            ),
            const SizedBox(height: 8),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                TextButton.icon(
                  onPressed: () => setState(() => _showProxyForm = true),
                  icon: const Icon(Icons.bolt_rounded, size: 16),
                  label: Text(
                    s.tr('Open Proxy Manager', 'باز کردن مدیریت پروکسی'),
                  ),
                ),
                TextButton(
                  onPressed: _resetAuth,
                  child: Text(s.tr('Reset session', 'شروع مجدد')),
                ),
              ],
            ),
          ],
        );
    }
  }

  Future<void> _loadTgScheduleSnapshot() async {
    final snap = await AppHubPlatformChannel.getSchedulesSnapshot();
    if (!mounted) return;
    setState(() {
      _tgGlobalStartMs = (snap['tgGlobalStartMs'] as num?)?.toInt() ?? 0;
      _tgGlobalStopMs = (snap['tgGlobalStopMs'] as num?)?.toInt() ?? 0;
      _canExactAlarms = snap['canExactAlarms'] != false;
    });
  }

  Future<void> _showTgGlobalTimerSheet(
    HubStrings s,
    List<Map<Object?, Object?>> visible,
  ) async {
    final res = await showJalaliDownloadTimerSheet(
      context,
      title: s.tr('Telegram Queue Timer', 'تایمر صف دانلود تلگرام'),
      subtitle: s.tr(
        'Downloads Telegram files 3-by-3 in priority order (runs even if app closes)',
        'فایل‌های تلگرام را به ترتیب اولویت (۳ تا ۳ تا) دانلود می‌کند؛ حتی در حالت بسته بودن اپ',
      ),
      initialStartMs: _tgGlobalStartMs,
      initialStopMs: _tgGlobalStopMs,
      canExactAlarms: _canExactAlarms,
    );
    if (res == null || !mounted) return;
    final ordered = [
      for (final f in visible)
        if (f['isCompleted'] != true && ((f['fileId'] as num?)?.toInt() ?? 0) > 0)
          <String, Object>{
            'fileId': (f['fileId'] as num).toInt(),
            'name': '${f['name'] ?? ''}',
          },
    ];
    await AppHubPlatformChannel.tgSetGlobalSchedule(
      startMs: res.cleared ? 0 : res.startEpochMs,
      stopMs: res.cleared ? 0 : res.stopEpochMs,
      files: ordered,
    );
    await _loadTgScheduleSnapshot();
    if (!mounted) return;
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(
        content: Text(
          res.cleared
              ? s.tr('Telegram timer cleared', 'تایمر تلگرام حذف شد')
              : s.tr(
                  'Telegram timer active: ${JalaliDate.formatEpochMs(res.startEpochMs, fa: s.isFa)}',
                  'تایمر تلگرام فعال شد: ${JalaliDate.formatEpochMs(res.startEpochMs, fa: true)}',
                ),
        ),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  Future<void> _showTgFileTimerSheet(
    HubStrings s,
    Map<Object?, Object?> item,
  ) async {
    final fileId = (item['fileId'] as num?)?.toInt() ?? 0;
    final name = '${item['name'] ?? 'file'}';
    final sMs = (item['scheduledStartMs'] as num?)?.toInt() ?? 0;
    final eMs = (item['scheduledStopMs'] as num?)?.toInt() ?? 0;
    final res = await showJalaliDownloadTimerSheet(
      context,
      title: s.tr('Telegram File Timer', 'تایمر اختصاصی فایل تلگرام'),
      subtitle: name,
      initialStartMs: sMs,
      initialStopMs: eMs,
      canExactAlarms: _canExactAlarms,
    );
    if (res == null || !mounted) return;
    await AppHubPlatformChannel.tgSetItemSchedule(
      fileId: fileId,
      fileName: name,
      startMs: res.cleared ? 0 : res.startEpochMs,
      stopMs: res.cleared ? 0 : res.stopEpochMs,
    );
    await _refreshState(refreshFiles: true);
  }

  Widget _buildFilesSection(HubStrings s, ThemeData theme) {
    final visible = _files.where((item) {
      if (_tgSearchQuery.trim().isNotEmpty) {
        final q = _tgSearchQuery.trim().toLowerCase();
        final name = '${item['name'] ?? ''}'.toLowerCase();
        if (!name.contains(q)) return false;
      }
      if (_kindFilter == 'all') return true;
      final cat = '${item['category'] ?? ''}';
      final kind = '${item['kind'] ?? ''}';
      return cat == _kindFilter || kind == _kindFilter;
    }).toList();
    if (_tgSortMode == 'size') {
      visible.sort(
        (a, b) => ((b['sizeBytes'] as num?)?.toInt() ?? 0).compareTo(
          (a['sizeBytes'] as num?)?.toInt() ?? 0,
        ),
      );
    } else if (_tgSortMode == 'name') {
      visible.sort(
        (a, b) => '${a['name'] ?? ''}'.toLowerCase().compareTo(
          '${b['name'] ?? ''}'.toLowerCase(),
        ),
      );
    } else if (_tgSortMode == 'newest') {
      visible.sort(
        (a, b) => ((b['dateSec'] as num?)?.toInt() ?? 0).compareTo(
          (a['dateSec'] as num?)?.toInt() ?? 0,
        ),
      );
    }

    final canDragReorder =
        _tgSortMode == 'priority' &&
        _kindFilter == 'all' &&
        _tgSearchQuery.trim().isEmpty &&
        !_multiSelect;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_files.isNotEmpty) ...[
          Row(
            children: [
              Expanded(
                child: TextField(
                  onChanged: (v) => setState(() => _tgSearchQuery = v),
                  decoration: InputDecoration(
                    isDense: true,
                    prefixIcon: const Icon(Icons.search_rounded, size: 18),
                    hintText: s.tr('Search Telegram files…', 'جستجو در فایل‌های تلگرام…'),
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
                initialValue: _tgSortMode,
                onSelected: (v) => setState(() => _tgSortMode = v),
                itemBuilder: (ctx) => [
                  PopupMenuItem(
                    value: 'priority',
                    child: Text(s.tr('Priority (Drag)', 'اولویت (دستی)')),
                  ),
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
                    _tgSortMode == 'priority'
                        ? s.tr('Priority', 'اولویت')
                        : _tgSortMode == 'size'
                        ? s.tr('Size', 'حجم')
                        : _tgSortMode == 'name'
                        ? s.tr('Name', 'نام')
                        : s.tr('Newest', 'جدیدترین'),
                    style: const TextStyle(fontSize: 12),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
        ],
        Row(
          children: [
            Expanded(
              child: SizedBox(
                height: 36,
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  children: [
                    for (final (key, label) in [
                      ('all', s.all),
                      ('apk', 'APK'),
                      ('video', s.tr('Video', 'ویدیو')),
                      ('audio', s.tr('Music', 'موزیک')),
                      ('archive', s.tr('Archive', 'فشرده')),
                      ('document', s.tr('Docs', 'اسناد')),
                    ])
                      Padding(
                        padding: const EdgeInsetsDirectional.only(end: 6),
                        child: ChoiceChip(
                          label: Text(label),
                          selected: _kindFilter == key,
                          onSelected: (_) => setState(() => _kindFilter = key),
                        ),
                      ),
                  ],
                ),
              ),
            ),
            if (_files.isNotEmpty) ...[
              IconButton(
                tooltip: s.tr('Telegram Queue Timer', 'تایمر صف تلگرام'),
                onPressed: () => _showTgGlobalTimerSheet(s, visible),
                icon: Icon(
                  Icons.schedule_rounded,
                  color: (_tgGlobalStartMs > 0 || _tgGlobalStopMs > 0)
                      ? DarkGlassPalette.cyan
                      : null,
                ),
              ),
              IconButton(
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
        if (_multiSelect && visible.isNotEmpty) ...[
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: BoxDecoration(
              color: DarkGlassPalette.purple.withValues(alpha: 0.16),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Wrap(
              spacing: 6,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                TextButton(
                  onPressed: () {
                    setState(() {
                      if (_selectedIds.length == visible.length) {
                        _selectedIds.clear();
                      } else {
                        for (final f in visible) {
                          final id = (f['fileId'] as num?)?.toInt() ?? 0;
                          if (id > 0) _selectedIds.add(id);
                        }
                      }
                    });
                  },
                  child: Text(
                    _selectedIds.length == visible.length
                        ? s.clearSelection
                        : s.selectAll,
                  ),
                ),
                FilledButton.tonalIcon(
                  onPressed: _selectedIds.isEmpty
                      ? null
                      : () async {
                          _pollBoostUntil = DateTime.now().add(
                            const Duration(seconds: 12),
                          );
                          for (final f in visible) {
                            final id = (f['fileId'] as num?)?.toInt() ?? 0;
                            if (_selectedIds.contains(id)) {
                              await AppHubPlatformChannel.tgDownloadFile(
                                id,
                                '${f['name'] ?? ''}',
                              );
                            }
                          }
                          await _refreshState(refreshFiles: true);
                        },
                  icon: const Icon(Icons.download_rounded, size: 16),
                  label: Text(s.tr('Download', 'دانلود گروهی')),
                ),
                FilledButton.tonalIcon(
                  onPressed: _selectedIds.isEmpty
                      ? null
                      : () async {
                          for (final id in _selectedIds) {
                            await AppHubPlatformChannel.tgCancelDownload(id);
                          }
                          await _refreshState(refreshFiles: true);
                        },
                  icon: const Icon(Icons.pause_rounded, size: 16),
                  label: Text(s.tr('Stop', 'توقف')),
                ),
                FilledButton.tonalIcon(
                  onPressed: _selectedIds.isEmpty
                      ? null
                      : () async {
                          for (final f in visible) {
                            final id = (f['fileId'] as num?)?.toInt() ?? 0;
                            if (_selectedIds.contains(id)) {
                              await AppHubPlatformChannel.tgDeleteFile(
                                id,
                                '${f['localUri'] ?? ''}',
                              );
                            }
                          }
                          setState(() => _selectedIds.clear());
                          await _refreshState(refreshFiles: true);
                        },
                  icon: Icon(
                    Icons.delete_forever_rounded,
                    size: 16,
                    color: DarkGlassPalette.coral,
                  ),
                  label: Text(s.tr('Delete Files', 'پاک از حافظه')),
                ),
              ],
            ),
          ),
        ],
        const SizedBox(height: 10),
        if (visible.isEmpty)
          GlassCard(
            dark: widget.dark,
            child: Column(
              children: [
                Icon(
                  Icons.cloud_download_outlined,
                  size: 42,
                  color: theme.colorScheme.onSurfaceVariant,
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
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ),
          )
        else if (canDragReorder)
          ReorderableListView.builder(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            buildDefaultDragHandles: false,
            itemCount: visible.length,
            proxyDecorator: (child, index, animation) => AnimatedBuilder(
              animation: animation,
              builder: (ctx, c) => Transform.scale(
                scale: 1.0 + (animation.value * 0.03),
                child: Material(
                  color: Colors.transparent,
                  elevation: 10 * animation.value,
                  borderRadius: BorderRadius.circular(18),
                  child: c,
                ),
              ),
              child: child,
            ),
            onReorder: (oldIndex, newIndex) async {
              if (newIndex > oldIndex) newIndex--;
              final reordered = List<Map<Object?, Object?>>.from(visible);
              final moved = reordered.removeAt(oldIndex);
              reordered.insert(newIndex, moved);
              setState(() => _files = reordered);
              final ids = [
                for (final f in reordered)
                  if (((f['fileId'] as num?)?.toInt() ?? 0) > 0)
                    (f['fileId'] as num).toInt(),
              ];
              await AppHubPlatformChannel.tgReorderFiles(ids);
            },
            itemBuilder: (ctx, index) {
              final item = visible[index];
              final fid = (item['fileId'] as num?)?.toInt() ?? index;
              return KeyedSubtree(
                key: ValueKey<int>(fid),
                child: _buildFileCard(item, s, theme, dragIndex: index),
              );
            },
          )
        else
          for (final item in visible) _buildFileCard(item, s, theme),
      ],
    );
  }

  Future<void> _showFilePreviewSheet(
    HubStrings s, {
    required String name,
    required String category,
    required int size,
    required bool completed,
    required String localUri,
    required String localPath,
  }) async {
    await showModalBottomSheet<void>(
      context: context,
      builder: (ctx) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              name,
              style: Theme.of(ctx).textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w800,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              '${_categoryLabel(s, category)} · ${widget.formatBytes(size)}',
              style: Theme.of(ctx).textTheme.bodyMedium,
            ),
            if (localPath.isNotEmpty) ...[
              const SizedBox(height: 6),
              Text(
                localPath,
                style: Theme.of(ctx).textTheme.bodySmall,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            ],
            const SizedBox(height: 16),
            if (completed)
              FilledButton.icon(
                onPressed: () {
                  Navigator.of(ctx).pop();
                  AppHubPlatformChannel.tgOpenFile(
                    localUri.isNotEmpty ? localUri : localPath,
                    name,
                  );
                },
                icon: const Icon(Icons.open_in_new_rounded),
                label: Text(s.downloadOpen),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildFileCard(
    Map<Object?, Object?> item,
    HubStrings s,
    ThemeData theme, {
    int? dragIndex,
  }) {
    final fileId = (item['fileId'] as num?)?.toInt() ?? 0;
    final name = '${item['name'] ?? 'file'}';
    final kind = '${item['kind'] ?? 'document'}';
    final category = '${item['category'] ?? kind}';
    final size = (item['sizeBytes'] as num?)?.toInt() ?? 0;
    final done = (item['downloadedBytes'] as num?)?.toInt() ?? 0;
    final downloading = item['isDownloading'] == true;
    final queued = item['isQueued'] == true;
    final completed = item['isCompleted'] == true;
    final schedStartMs = (item['scheduledStartMs'] as num?)?.toInt() ?? 0;
    final schedStopMs = (item['scheduledStopMs'] as num?)?.toInt() ?? 0;
    final hasTimer = schedStartMs > 0 || schedStopMs > 0;
    final localUri = '${item['localUri'] ?? ''}';
    final localPath = '${item['localPath'] ?? ''}';
    final speed = _speeds[fileId] ?? 0;
    final eta = downloading ? _tgEtaText(speed, size - done) : '';
    final pct = size > 0 ? ((done * 100) / size).clamp(0, 100).round() : 0;
    final progress = size > 0 ? (done / size).clamp(0.0, 1.0) : null;
    final selected = _selectedIds.contains(fileId);

    final icon = switch (category) {
      'apk' => Icons.android_rounded,
      'video' => Icons.videocam_rounded,
      'audio' => Icons.music_note_rounded,
      'archive' => Icons.folder_zip_rounded,
      'photo' => Icons.image_rounded,
      _ => Icons.insert_drive_file_rounded,
    };

    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: GlassCard(
        dark: widget.dark,
        child: InkWell(
          onTap: _multiSelect
              ? () => setState(() {
                  if (selected) {
                    _selectedIds.remove(fileId);
                  } else {
                    _selectedIds.add(fileId);
                  }
                })
              : () => _showFilePreviewSheet(
                  s,
                  name: name,
                  category: category,
                  size: size,
                  completed: completed,
                  localUri: localUri,
                  localPath: localPath,
                ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  if (dragIndex != null)
                    ReorderableDragStartListener(
                      index: dragIndex,
                      child: Padding(
                        padding: const EdgeInsetsDirectional.only(end: 6),
                        child: Icon(
                          Icons.drag_indicator_rounded,
                          size: 20,
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  if (_multiSelect)
                    Checkbox(
                      value: selected,
                      onChanged: (_) => setState(() {
                        if (selected) {
                          _selectedIds.remove(fileId);
                        } else {
                          _selectedIds.add(fileId);
                        }
                      }),
                    ),
                  Container(
                    width: 40,
                    height: 40,
                    decoration: BoxDecoration(
                      color: DarkGlassPalette.cyan.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Icon(icon, color: DarkGlassPalette.cyan),
                  ),
                  const SizedBox(width: 10),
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
                        Wrap(
                          spacing: 6,
                          runSpacing: 4,
                          children: [
                            IcePillBadge(
                              text: _categoryLabel(s, category),
                              color: DarkGlassPalette.purple,
                            ),
                            if (queued)
                              IcePillBadge(
                                text: s.tr('Queued', 'در صف'),
                                color: DarkGlassPalette.amber,
                              ),
                            if (hasTimer)
                              IcePillBadge(
                                text: schedStartMs > 0
                                    ? '⏱ ${JalaliDate.formatEpochMs(schedStartMs, fa: s.isFa)}'
                                    : '⏹ ${JalaliDate.formatEpochMs(schedStopMs, fa: s.isFa)}',
                                color: DarkGlassPalette.cyan,
                              ),
                            Text(
                              '${widget.formatBytes(done)} / ${widget.formatBytes(size)}'
                              '${downloading ? ' ($pct%)' : ''}'
                              '${downloading && speed > 0 ? ' · ⚡ ${widget.formatBytes(speed)}/s' : ''}'
                              '${eta.isNotEmpty ? ' · ⏱ $eta' : ''}',
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  if (!completed)
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      tooltip: s.tr('File Timer', 'تایمر فایل'),
                      onPressed: () => _showTgFileTimerSheet(s, item),
                      icon: Icon(
                        Icons.schedule_rounded,
                        size: 19,
                        color: hasTimer ? DarkGlassPalette.cyan : null,
                      ),
                    ),
                  if (completed) ...[
                    IconButton(
                      tooltip: s.downloadOpen,
                      onPressed: () => AppHubPlatformChannel.tgOpenFile(
                        localUri.isNotEmpty ? localUri : localPath,
                        name,
                      ),
                      icon: const Icon(Icons.open_in_new_rounded),
                      color: DarkGlassPalette.mint,
                    ),
                    IconButton(
                      tooltip: s.tr('Delete from Storage', 'حذف از حافظه'),
                      onPressed: () => _deleteItemCompletely(
                        fileId,
                        localUri.isNotEmpty ? localUri : localPath,
                      ),
                      icon: Icon(
                        Icons.delete_forever_rounded,
                        color: DarkGlassPalette.coral,
                      ),
                    ),
                  ] else if (downloading) ...[
                    IconButton(
                      tooltip: s.tr('Pause', 'توقف'),
                      onPressed: () async {
                        await AppHubPlatformChannel.tgCancelDownload(fileId);
                        await _refreshState(refreshFiles: true);
                      },
                      icon: const Icon(Icons.pause_circle_rounded),
                      color: DarkGlassPalette.amber,
                    ),
                    IconButton(
                      tooltip: s.tr(
                        'Cancel & Delete from Storage',
                        'لغو و پاکسازی از حافظه',
                      ),
                      onPressed: () => _deleteItemCompletely(fileId, localUri),
                      icon: Icon(
                        Icons.delete_sweep_rounded,
                        color: DarkGlassPalette.coral,
                      ),
                    ),
                  ] else ...[
                    IconButton(
                      tooltip: s.tr('Rename & Download', 'تغییر نام و دانلود'),
                      onPressed: () => _downloadWithRenameDialog(fileId, name),
                      icon: const Icon(Icons.drive_file_rename_outline_rounded),
                    ),
                    IconButton.filledTonal(
                      tooltip: s.tr('Download', 'دانلود'),
                      onPressed: () async {
                        _pollBoostUntil = DateTime.now().add(
                          const Duration(seconds: 12),
                        );
                        await AppHubPlatformChannel.tgDownloadFile(
                          fileId,
                          name,
                        );
                        await _refreshState(refreshFiles: true);
                      },
                      icon: const Icon(Icons.download_rounded),
                    ),
                  ],
                ],
              ),
              if (downloading || (done > 0 && !completed)) ...[
                const SizedBox(height: 8),
                ClipRRect(
                  borderRadius: BorderRadius.circular(999),
                  child: LinearProgressIndicator(
                    value: progress,
                    minHeight: 6,
                    color: DarkGlassPalette.cyan,
                    backgroundColor: Colors.white12,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
