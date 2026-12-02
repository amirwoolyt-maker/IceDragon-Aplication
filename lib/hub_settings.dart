import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';

/// Visual themes including Midnight, Light, System, Christmas, and Halloween.
enum AppVisualTheme {
  midnight('dark'),
  light('light'),
  system('system'),
  christmas('christmas'),
  halloween('halloween');

  const AppVisualTheme(this.key);
  final String key;

  static AppVisualTheme fromKey(String key) {
    for (final v in values) {
      if (v.key == key) return v;
    }
    return AppVisualTheme.midnight;
  }
}

/// Standalone application UI preferences (language and theme mode).
class HubAppSettings extends ChangeNotifier {
  HubAppSettings({this.file});

  final File? file;

  /// `'en'`, `'fa'`, or `''` (system locale).
  String language = '';
  ThemeMode themeMode = ThemeMode.dark;
  AppVisualTheme visualTheme = AppVisualTheme.midnight;
  Future<void> _saveTail = Future.value();

  static Future<HubAppSettings> load(String dataDir) async {
    final trimmed = dataDir.trim();
    final f = trimmed.isEmpty
        ? null
        : File('$trimmed/hub_data/app-hub-prefs.json');
    final s = HubAppSettings(file: f);
    if (f == null) return s;
    try {
      if (!await f.exists()) return s;
      final raw = jsonDecode(await f.readAsString());
      if (raw is! Map<String, Object?>) return s;
      if (raw['language'] case final String lang) s.language = lang;
      if (raw['theme'] case final String theme) {
        s.visualTheme = AppVisualTheme.fromKey(theme);
        s.themeMode = switch (s.visualTheme) {
          AppVisualTheme.light => ThemeMode.light,
          AppVisualTheme.system => ThemeMode.system,
          _ => ThemeMode.dark,
        };
      }
    } on FileSystemException {
      // Recover cleanly with defaults.
    } on FormatException {
      // Recover cleanly with defaults.
    }
    return s;
  }

  Future<void> update({
    String? language,
    ThemeMode? themeMode,
    AppVisualTheme? visualTheme,
  }) async {
    var changed = false;
    if (language != null && language != this.language) {
      this.language = language;
      changed = true;
    }
    if (visualTheme != null && visualTheme != this.visualTheme) {
      this.visualTheme = visualTheme;
      this.themeMode = switch (visualTheme) {
        AppVisualTheme.light => ThemeMode.light,
        AppVisualTheme.system => ThemeMode.system,
        _ => ThemeMode.dark,
      };
      changed = true;
    } else if (themeMode != null && themeMode != this.themeMode) {
      this.themeMode = themeMode;
      this.visualTheme = switch (themeMode) {
        ThemeMode.light => AppVisualTheme.light,
        ThemeMode.system => AppVisualTheme.system,
        ThemeMode.dark => AppVisualTheme.midnight,
      };
      changed = true;
    }
    if (!changed) return;
    notifyListeners();
    await _save();
  }

  Future<void> _save() {
    _saveTail = _saveTail.then((_) => _write());
    return _saveTail;
  }

  Future<void> _write() async {
    final f = file;
    if (f == null) return;
    try {
      await f.parent.create(recursive: true);
      await f.writeAsString(
        const JsonEncoder.withIndent('  ').convert({
          'language': language,
          'theme': visualTheme.key,
        }),
      );
    } on FileSystemException {
      // Keep running in-memory if storage write is unavailable.
    }
  }
}
