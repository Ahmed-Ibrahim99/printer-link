import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:material_ui/material_ui.dart';

/// One set of colour tokens (the "Light" or "Dark" mode of the
/// "PrintLink Colors" variable collection in Figma).
class Palette {
  const Palette({
    required this.brightness,
    required this.bg,
    required this.surface,
    required this.tint,
    required this.primary,
    required this.primaryDark,
    required this.onPrimary,
    required this.ink,
    required this.ink2,
    required this.ink3,
    required this.border,
    required this.success,
    required this.successBg,
    required this.warning,
    required this.warningBg,
    required this.danger,
    required this.dangerBg,
    required this.violet,
    required this.heroStart,
    required this.heroEnd,
    required this.shadow,
  });

  final Brightness brightness;
  final Color bg, surface, tint, primary, primaryDark, onPrimary, ink, ink2, ink3, border;
  final Color success, successBg, warning, warningBg, danger, dangerBg, violet;
  final Color heroStart, heroEnd, shadow;

  static const light = Palette(
    brightness: Brightness.light,
    bg: Color(0xFFF4F6FB),
    surface: Color(0xFFFFFFFF),
    tint: Color(0xFFEEF1FF),
    primary: Color(0xFF3355FF),
    primaryDark: Color(0xFF1E36C8),
    onPrimary: Color(0xFFFFFFFF),
    ink: Color(0xFF0E1525),
    ink2: Color(0xFF5B6478),
    ink3: Color(0xFF98A0B3),
    border: Color(0xFFE3E7F0),
    success: Color(0xFF12B076),
    successBg: Color(0xFFE2F7EE),
    warning: Color(0xFFF59E0B),
    warningBg: Color(0xFFFEF3DC),
    danger: Color(0xFFE5484D),
    dangerBg: Color(0xFFFDE8E8),
    violet: Color(0xFF7B5CFF),
    heroStart: Color(0xFF2140F5),
    heroEnd: Color(0xFF7A5CFF),
    shadow: Color(0x240D1433),
  );

  static const dark = Palette(
    brightness: Brightness.dark,
    bg: Color(0xFF0B1020),
    surface: Color(0xFF161C2F),
    tint: Color(0xFF1F2847),
    primary: Color(0xFF5B78FF),
    primaryDark: Color(0xFF3355FF),
    onPrimary: Color(0xFFFFFFFF),
    ink: Color(0xFFEEF1F8),
    ink2: Color(0xFFA4ACC2),
    ink3: Color(0xFF6C7491),
    border: Color(0xFF283250),
    success: Color(0xFF2BD196),
    successBg: Color(0xFF12352A),
    warning: Color(0xFFFBBF24),
    warningBg: Color(0xFF3A2E12),
    danger: Color(0xFFFF6B70),
    dangerBg: Color(0xFF3D1D23),
    violet: Color(0xFF9A86FF),
    heroStart: Color(0xFF2A41D8),
    heroEnd: Color(0xFF6B50E6),
    shadow: Color(0x66000000),
  );
}

/// Colour tokens of the active palette. Read them in build methods only;
/// [AppearanceController] rebuilds the whole tree when the palette changes.
abstract final class AppColors {
  static Palette current = Palette.light;

  static bool get isDark => current.brightness == Brightness.dark;
  static Color get bg => current.bg;
  static Color get surface => current.surface;
  static Color get tint => current.tint;
  static Color get primary => current.primary;
  static Color get primaryDark => current.primaryDark;
  static Color get onPrimary => current.onPrimary;
  static Color get ink => current.ink;
  static Color get ink2 => current.ink2;
  static Color get ink3 => current.ink3;
  static Color get border => current.border;
  static Color get success => current.success;
  static Color get successBg => current.successBg;
  static Color get warning => current.warning;
  static Color get warningBg => current.warningBg;
  static Color get danger => current.danger;
  static Color get dangerBg => current.dangerBg;
  static Color get violet => current.violet;
  static Color get shadow => current.shadow;

  static LinearGradient get heroGradient => LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [current.heroStart, current.heroEnd],
  );
}

/// Text styles from the Figma type scale (Plus Jakarta Sans).
abstract final class AppText {
  static String? family;

  static TextStyle _s(double size, double height, FontWeight w, {double spacing = 0}) => TextStyle(
    fontFamily: family,
    fontSize: size,
    height: height / size,
    fontWeight: w,
    letterSpacing: spacing,
    color: AppColors.ink,
  );

  static TextStyle get display => _s(28, 34, FontWeight.w800, spacing: -0.4);
  static TextStyle get title => _s(20, 26, FontWeight.w700, spacing: -0.2);
  static TextStyle get headline => _s(16, 22, FontWeight.w700);
  static TextStyle get body => _s(14, 20, FontWeight.w400);
  static TextStyle get bodyStrong => _s(14, 20, FontWeight.w600);
  static TextStyle get label => _s(13, 18, FontWeight.w600);
  static TextStyle get caption => _s(12, 16, FontWeight.w500);
  static TextStyle get overline => _s(11, 14, FontWeight.w700, spacing: 0.9);
}

/// What the user picked in Settings › Appearance.
enum AppearanceMode { system, light, dark }

void loadAppFonts({bool googleFonts = true}) {
  if (googleFonts) AppText.family = GoogleFonts.plusJakartaSans().fontFamily;
}

/// Builds the Material theme for [p]; also makes [p] the active palette.
ThemeData buildTheme(Palette p) {
  AppColors.current = p;
  final dark = p.brightness == Brightness.dark;
  final base = ThemeData(
    useMaterial3: true,
    brightness: p.brightness,
    colorScheme: ColorScheme.fromSeed(
      seedColor: p.primary,
      brightness: p.brightness,
      primary: p.primary,
      surface: p.surface,
      error: p.danger,
    ),
    scaffoldBackgroundColor: p.bg,
    canvasColor: p.bg,
    fontFamily: AppText.family,
    splashFactory: InkSparkle.splashFactory,
    dividerColor: p.border,
  );
  return base.copyWith(
    textTheme: base.textTheme.apply(bodyColor: p.ink, displayColor: p.ink),
    iconTheme: IconThemeData(color: p.ink),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: dark ? p.tint : p.ink,
      contentTextStyle: AppText.bodyStrong.copyWith(color: Colors.white),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: p.surface,
      titleTextStyle: AppText.title,
      contentTextStyle: AppText.body.copyWith(color: p.ink2),
    ),
    switchTheme: SwitchThemeData(
      thumbColor: WidgetStateProperty.all(Colors.white),
      trackColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? p.primary : p.border),
      trackOutlineColor: WidgetStateProperty.all(Colors.transparent),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: p.surface,
      hintStyle: TextStyle(color: p.ink3),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: BorderSide(color: p.border),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: BorderSide(color: p.border),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: BorderSide(color: p.primary, width: 1.5),
      ),
    ),
    progressIndicatorTheme: ProgressIndicatorThemeData(color: p.primary),
    pageTransitionsTheme: const PageTransitionsTheme(
      builders: {TargetPlatform.android: FadeForwardsPageTransitionsBuilder()},
    ),
  );
}

SystemUiOverlayStyle overlayStyleFor(Palette p) => SystemUiOverlayStyle(
  statusBarColor: Colors.transparent,
  statusBarIconBrightness: p.brightness == Brightness.dark ? Brightness.light : Brightness.dark,
  systemNavigationBarColor: p.brightness == Brightness.dark ? p.bg : Colors.white,
  systemNavigationBarIconBrightness: p.brightness == Brightness.dark ? Brightness.light : Brightness.dark,
);
