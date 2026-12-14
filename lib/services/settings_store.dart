import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Remembers small user preferences between launches.
class SettingsStore {
  static const String _themeKey = 'theme_mode';

  static Future<ThemeMode> loadThemeMode() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      switch (prefs.getString(_themeKey)) {
        case 'dark':
          return ThemeMode.dark;
        case 'system':
          return ThemeMode.system;
        case 'light':
          return ThemeMode.light;
      }
    } catch (_) {
      // Storage unavailable (e.g. tests) — fall back to the default.
    }
    return ThemeMode.light;
  }

  static Future<void> saveThemeMode(ThemeMode mode) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_themeKey, switch (mode) {
        ThemeMode.dark => 'dark',
        ThemeMode.light => 'light',
        ThemeMode.system => 'system',
      });
    } catch (_) {
      // Persisting is best-effort; this session still uses the new theme.
    }
  }
}
