import 'dart:io';

import 'package:flutter/material.dart';

import 'services/launch_file.dart';
import 'services/settings_store.dart';
import 'ui/home_page.dart';

Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  // Desktop file managers pass the opened file as `%f`.
  final initialFile = launchFileFromArguments(args);
  if (initialFile != null) {
    stderr.writeln('Universal Printer: opening ${initialFile.path}');
  }
  final themeMode = await SettingsStore.loadThemeMode();
  runApp(
    MyPrinterApp(initialThemeMode: themeMode, initialFile: initialFile),
  );
}

class MyPrinterApp extends StatefulWidget {
  const MyPrinterApp({
    super.key,
    this.initialThemeMode = ThemeMode.light,
    this.initialFile,
  });

  final ThemeMode initialThemeMode;
  final File? initialFile;

  @override
  State<MyPrinterApp> createState() => _MyPrinterAppState();
}

class _MyPrinterAppState extends State<MyPrinterApp> {
  late ThemeMode _themeMode = widget.initialThemeMode;

  void _toggleTheme() {
    final next =
        _themeMode == ThemeMode.dark ? ThemeMode.light : ThemeMode.dark;
    setState(() => _themeMode = next);
    // Remember the choice for next launch.
    SettingsStore.saveThemeMode(next);
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Universal Printer Application',
      debugShowCheckedModeBanner: false,
      theme: _buildTheme(Brightness.light),
      darkTheme: _buildTheme(Brightness.dark),
      themeMode: _themeMode,
      home: HomePage(
        onToggleTheme: _toggleTheme,
        initialFile: widget.initialFile,
      ),
    );
  }

  ThemeData _buildTheme(Brightness brightness) {
    const seed = Color(0xFF2F6F6B);
    final isDark = brightness == Brightness.dark;
    final scheme = ColorScheme.fromSeed(
      seedColor: seed,
      brightness: brightness,
    );

    return ThemeData(
      useMaterial3: true,
      colorScheme: scheme,
      scaffoldBackgroundColor:
          isDark ? const Color(0xFF101315) : const Color(0xFFF4F6F8),
      cardTheme: CardThemeData(
        elevation: 0,
        color: isDark ? const Color(0xFF1A1E21) : Colors.white,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.5)),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: isDark ? const Color(0xFF22272B) : const Color(0xFFF8FAFB),
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: scheme.outlineVariant),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: scheme.outlineVariant),
        ),
      ),
    );
  }
}
