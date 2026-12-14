import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:myprinter/services/settings_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('defaults to light when nothing is stored', () async {
    SharedPreferences.setMockInitialValues({});
    expect(await SettingsStore.loadThemeMode(), ThemeMode.light);
  });

  test('loads a stored dark preference', () async {
    SharedPreferences.setMockInitialValues({'theme_mode': 'dark'});
    expect(await SettingsStore.loadThemeMode(), ThemeMode.dark);
  });

  test('saves the chosen mode so the next launch restores it', () async {
    SharedPreferences.setMockInitialValues({});
    await SettingsStore.saveThemeMode(ThemeMode.dark);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('theme_mode'), 'dark');
    expect(await SettingsStore.loadThemeMode(), ThemeMode.dark);
  });

  test('switching back to light overwrites the stored value', () async {
    SharedPreferences.setMockInitialValues({'theme_mode': 'dark'});
    await SettingsStore.saveThemeMode(ThemeMode.light);
    expect(await SettingsStore.loadThemeMode(), ThemeMode.light);
  });
}
