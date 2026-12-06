import 'package:material_ui/material_ui.dart';
import 'package:google_fonts/google_fonts.dart';

/// Colour tokens from the "LaserLink Colors" collection in Figma.
abstract final class AppColors {
  static const bg = Color(0xFFF4F6FB);
  static const surface = Color(0xFFFFFFFF);
  static const tint = Color(0xFFEEF1FF);
  static const primary = Color(0xFF3355FF);
  static const primaryDark = Color(0xFF1E36C8);
  static const onPrimary = Color(0xFFFFFFFF);
  static const ink = Color(0xFF0E1525);
  static const ink2 = Color(0xFF5B6478);
  static const ink3 = Color(0xFF98A0B3);
  static const border = Color(0xFFE3E7F0);
  static const success = Color(0xFF12B076);
  static const successBg = Color(0xFFE2F7EE);
  static const warning = Color(0xFFF59E0B);
  static const warningBg = Color(0xFFFEF3DC);
  static const danger = Color(0xFFE5484D);
  static const dangerBg = Color(0xFFFDE8E8);
  static const violet = Color(0xFF7B5CFF);

  static const heroGradient = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [Color(0xFF2140F5), Color(0xFF7A5CFF)],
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

ThemeData buildTheme({bool googleFonts = true}) {
  if (googleFonts) {
    AppText.family = GoogleFonts.plusJakartaSans().fontFamily;
  }
  final base = ThemeData(
    useMaterial3: true,
    colorScheme: ColorScheme.fromSeed(
      seedColor: AppColors.primary,
      primary: AppColors.primary,
      surface: AppColors.surface,
      error: AppColors.danger,
    ),
    scaffoldBackgroundColor: AppColors.bg,
    fontFamily: AppText.family,
    splashFactory: InkSparkle.splashFactory,
  );
  return base.copyWith(
    textTheme: base.textTheme.apply(bodyColor: AppColors.ink, displayColor: AppColors.ink),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: AppColors.ink,
      contentTextStyle: AppText.bodyStrong.copyWith(color: Colors.white),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
    ),
    switchTheme: SwitchThemeData(
      thumbColor: WidgetStateProperty.all(Colors.white),
      trackColor: WidgetStateProperty.resolveWith(
          (s) => s.contains(WidgetState.selected) ? AppColors.primary : AppColors.border),
      trackOutlineColor: WidgetStateProperty.all(Colors.transparent),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: AppColors.surface,
      border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14), borderSide: const BorderSide(color: AppColors.border)),
      enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14), borderSide: const BorderSide(color: AppColors.border)),
      focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14), borderSide: const BorderSide(color: AppColors.primary, width: 1.5)),
    ),
    pageTransitionsTheme: const PageTransitionsTheme(builders: {
      TargetPlatform.android: FadeForwardsPageTransitionsBuilder(),
    }),
  );
}
