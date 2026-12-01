import 'package:flutter/material.dart';

import 'app_hub/hub_controller.dart';
import 'app_hub/hub_strings.dart';
import 'app_hub/pages/apps_manager_page.dart';
import 'app_hub/pages/assistant_hub_page.dart';
import 'app_hub/pages/download_manager_page.dart';
import 'app_hub/pages/hub_settings_page.dart';
import 'app_hub/pages/store_hub_page.dart';
import 'hub_settings.dart';
import 'platform/app_hub_platform.dart';
import 'theme/hub_theme.dart';

/// Top-level 4-tab navigation shell for standalone IceDragon App Hub.
class HubShell extends StatefulWidget {
  const HubShell({super.key, required this.hub, required this.settings});

  final HubController hub;
  final HubAppSettings settings;

  @override
  State<HubShell> createState() => _HubShellState();
}

class _HubShellState extends State<HubShell> {
  int _tab = 0;
  bool _showDownloads = false;
  String? _sharedText;

  @override
  void initState() {
    super.initState();
    AppHubPlatformChannel.setSharedTextHandler(_receiveSharedText);
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      final text = await AppHubPlatformChannel.takeSharedText();
      if (text.trim().isNotEmpty) _receiveSharedText(text);
    });
  }

  void _receiveSharedText(String text) {
    if (!mounted || text.trim().isEmpty) return;
    setState(() {
      _tab = 4;
      _showDownloads = false;
      _sharedText = text;
    });
  }

  void _clearSharedText() {
    if (mounted) setState(() => _sharedText = null);
  }

  void _openDownloads() {
    if (mounted) {
      setState(() {
        _tab = 4;
        _showDownloads = false;
      });
    }
  }

  void _closeDownloads() {
    if (mounted) {
      setState(() {
        _tab = 0;
        _showDownloads = false;
      });
    }
  }

  @override
  void dispose() {
    AppHubPlatformChannel.setSharedTextHandler(null);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = HubStrings.of(context);
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    final page = switch (_tab) {
      0 => AppsManagerPage(hub: widget.hub),
      1 => StoreHubPage(hub: widget.hub),
      2 => AssistantHubPage(hub: widget.hub),
      4 => DownloadManagerPage(
        sharedText: _sharedText,
        onSharedTextConsumed: _clearSharedText,
        onClose: _closeDownloads,
      ),
      _ => IceDragonBackdrop(
        child: Scaffold(
          backgroundColor: Colors.transparent,
          appBar: AppBar(
            title: Text(s.appHubSettingsTitle),
            actions: [
              IconButton(
                tooltip: s.navDownloads,
                onPressed: _openDownloads,
                icon: const Icon(Icons.download_rounded),
              ),
            ],
          ),
          body: HubSettingsPage(hub: widget.hub, settings: widget.settings),
        ),
      ),
    };

    return PopScope(
      canPop: _tab == 0 && !_showDownloads,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) {
          if (_showDownloads) {
            _closeDownloads();
          } else {
            setState(() => _tab = 0);
          }
        }
      },
      child: Scaffold(
        backgroundColor: dark
            ? DarkGlassPalette.bgBottom
            : DarkGlassPalette.lightBgBottom,
        body: SafeArea(top: false, child: page),
        bottomNavigationBar: DecoratedBox(
          decoration: BoxDecoration(
            color: dark ? const Color(0xEC080D1E) : const Color(0xF6FFFFFF),
            border: Border(
              top: BorderSide(
                color: dark
                    ? DarkGlassPalette.glassBorder
                    : DarkGlassPalette.lightBorder,
              ),
            ),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: dark ? 0.32 : 0.08),
                blurRadius: 18,
                offset: const Offset(0, -4),
              ),
            ],
          ),
          child: _showDownloads
              ? null
              : NavigationBar(
                  backgroundColor: Colors.transparent,
                  elevation: 0,
                  selectedIndex: _tab,
                  onDestinationSelected: (i) => setState(() {
                    _tab = i;
                    _showDownloads = false;
                  }),
                  destinations: [
                    NavigationDestination(
                      icon: const Icon(Icons.apps_outlined),
                      selectedIcon: const Icon(Icons.apps_rounded),
                      label: s.navApps,
                    ),
                    NavigationDestination(
                      icon: const Icon(Icons.travel_explore_outlined),
                      selectedIcon: const Icon(Icons.travel_explore_rounded),
                      label: s.navStores,
                    ),
                    NavigationDestination(
                      icon: const Icon(Icons.auto_awesome_outlined),
                      selectedIcon: const Icon(Icons.auto_awesome_rounded),
                      label: s.navAssistant,
                    ),
                    NavigationDestination(
                      icon: const Icon(Icons.settings_outlined),
                      selectedIcon: const Icon(Icons.settings_rounded),
                      label: s.navSettings,
                    ),
                    NavigationDestination(
                      icon: const Icon(Icons.download_outlined),
                      selectedIcon: const Icon(Icons.download_rounded),
                      label: s.navDownloads,
                    ),
                  ],
                ),
        ),
      ),
    );
  }
}
