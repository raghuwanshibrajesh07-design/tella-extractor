import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

Color withAlphaF(Color c, double opacity) {
  return c.withAlpha((opacity.clamp(0.0, 1.0) * 255).round());
}

class AccentPreset {
  final String id;
  final String label;
  final Color color;

  const AccentPreset(this.id, this.label, this.color);
}

const List<AccentPreset> kAccentPresets = [
  AccentPreset('iris', 'Soft Iris', Color(0xFFC4B5FD)),
  AccentPreset('silver', 'Pure Silver', Color(0xFFE4E4E7)),
  AccentPreset('crimson', 'Crimson Ink', Color(0xFFFDA4AF)),
  AccentPreset('glacier', 'Glacier', Color(0xFF93C5FD)),
  AccentPreset('amber', 'Warm Gold', Color(0xFFFCD34D)),
];

class AppThemeController extends ChangeNotifier {
  static const _kImagePath = 'theme_image_path';
  static const _kImageBlur = 'theme_image_blur';
  static const _kImageDim = 'theme_image_dim';
  static const _kAutoColor = 'theme_auto_color';
  static const _kAccentId = 'theme_accent_id';
  static const _kContextWindow = 'extract_context_window';
  static const _kFontScale = 'reading_font_scale';

  String? customImagePath;
  double imageBlur = 10.0;
  double imageDim = 0.68;
  bool autoExtractColors = true;
  String accentPresetId = 'iris';
  int contextRadius = 1; // 1 before + matched + 1 after = 3 paragraphs
  double fontScale = 1.0;

  ColorScheme? _extractedImageScheme;

  bool get hasCustomImage =>
      customImagePath != null &&
      customImagePath!.isNotEmpty &&
      File(customImagePath!).existsSync();

  Color get baseAccent {
    if (hasCustomImage && autoExtractColors && _extractedImageScheme != null) {
      return _extractedImageScheme!.primary;
    }
    return kAccentPresets
        .firstWhere(
          (p) => p.id == accentPresetId,
          orElse: () => kAccentPresets.first,
        )
        .color;
  }

  ColorScheme buildColorScheme() {
    if (hasCustomImage && autoExtractColors && _extractedImageScheme != null) {
      return _extractedImageScheme!.copyWith(
        surface: const Color(0xFF0A0A0D),
        surfaceContainerHighest: const Color(0xFF18181F),
      );
    }
    final seed = baseAccent;
    return ColorScheme.fromSeed(
      seedColor: seed,
      brightness: Brightness.dark,
    ).copyWith(
      primary: seed,
      onPrimary: const Color(0xFF09090B),
      surface: const Color(0xFF09090B),
      onSurface: const Color(0xFFF4F4F6),
      surfaceContainerLow: const Color(0xFF111115),
      surfaceContainer: const Color(0xFF15151B),
      surfaceContainerHigh: const Color(0xFF1B1B23),
      outlineVariant: withAlphaF(Colors.white, 0.09),
    );
  }

  ThemeData buildThemeData() {
    final scheme = buildColorScheme();
    return ThemeData(
      useMaterial3: true,
      brightness: Brightness.dark,
      colorScheme: scheme,
      scaffoldBackgroundColor: const Color(0xFF09090B),
      splashFactory: InkSparkle.splashFactory,
      appBarTheme: const AppBarTheme(
        backgroundColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: false,
      ),
      dividerColor: withAlphaF(Colors.white, 0.08),
    );
  }

  Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    customImagePath = prefs.getString(_kImagePath);
    imageBlur = prefs.getDouble(_kImageBlur) ?? 10.0;
    imageDim = prefs.getDouble(_kImageDim) ?? 0.68;
    autoExtractColors = prefs.getBool(_kAutoColor) ?? true;
    accentPresetId = prefs.getString(_kAccentId) ?? 'iris';
    contextRadius = prefs.getInt(_kContextWindow) ?? 1;
    fontScale = prefs.getDouble(_kFontScale) ?? 1.0;

    if (hasCustomImage && autoExtractColors) {
      await _extractColorsFromCurrentImage();
    }
    notifyListeners();
  }

  Future<void> setCustomImageFromSource(String pickedPath) async {
    final source = File(pickedPath);
    if (!source.existsSync()) return;

    final oldPath = customImagePath;
    final dir = await getApplicationDocumentsDirectory();
    final ts = DateTime.now().millisecondsSinceEpoch;
    final dest = File('${dir.path}/custom_theme_bg_$ts.jpg');
    await source.copy(dest.path);

    if (oldPath != null && oldPath != dest.path) {
      final oldFile = File(oldPath);
      if (oldFile.existsSync()) {
        try {
          await FileImage(oldFile).evict();
          await oldFile.delete();
        } catch (_) {}
      }
    }

    customImagePath = dest.path;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kImagePath, dest.path);

    if (autoExtractColors) {
      await _extractColorsFromCurrentImage();
    }
    notifyListeners();
  }

  Future<void> clearCustomImage() async {
    if (customImagePath != null) {
      final f = File(customImagePath!);
      if (f.existsSync()) {
        try {
          await FileImage(f).evict();
          await f.delete();
        } catch (_) {}
      }
    }
    customImagePath = null;
    _extractedImageScheme = null;
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_kImagePath);
    notifyListeners();
  }

  Future<void> _extractColorsFromCurrentImage() async {
    if (!hasCustomImage) return;
    try {
      final provider = ResizeImage(
        FileImage(File(customImagePath!)),
        width: 128,
      );
      _extractedImageScheme = await ColorScheme.fromImageProvider(
        provider: provider,
        brightness: Brightness.dark,
      );
    } catch (_) {
      _extractedImageScheme = null;
    }
  }

  Future<void> setImageBlur(double value) async {
    imageBlur = value.clamp(0.0, 24.0);
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble(_kImageBlur, imageBlur);
  }

  Future<void> setImageDim(double value) async {
    imageDim = value.clamp(0.30, 0.90);
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble(_kImageDim, imageDim);
  }

  Future<void> setAutoExtractColors(bool enabled) async {
    autoExtractColors = enabled;
    if (enabled && hasCustomImage) {
      await _extractColorsFromCurrentImage();
    }
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_kAutoColor, enabled);
  }

  Future<void> setAccentPreset(String id) async {
    accentPresetId = id;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kAccentId, id);
  }

  Future<void> setContextRadius(int radius) async {
    contextRadius = radius.clamp(0, 3);
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_kContextWindow, contextRadius);
  }

  Future<void> setFontScale(double scale) async {
    fontScale = scale.clamp(0.85, 1.30);
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble(_kFontScale, fontScale);
  }
}
