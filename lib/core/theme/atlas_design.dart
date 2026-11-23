import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

export 'atlas_icons.dart';
export '../widgets/atlas_feedback.dart';
export '../widgets/atlas_field_shell.dart';

class AtlasColors {
  static const primary = Color(0xFF060E4D);
  static const lightBlue = Color(0xFF90CEF8);
  static const background = Color(0xFFF5F7FB);
  static const surface = Colors.white;
  static const text = Color(0xFF1E293B);
  static const muted = Color(0xFF64748B);
  static const border = Color(0xFFE2E8F0);
  static const disabled = Color(0xFFE2E8F0);
  static const red = Color(0xFFDC2626);
  static const green = Color(0xFF15803D);
  static const purple = Color(0xFF7C3AED);
  static const blue = Color(0xFF2563EB);
  static const yellow = Color(0xFFEAB308);
  static const amber = Color(0xFF854D0E);
  static const redInk = Color(0xFFB91C1C);
  static const greenInk = Color(0xFF166534);
  static const purpleInk = Color(0xFF6D28D9);
  static const blueInk = Color(0xFF1D4ED8);
  static const greyInk = Color(0xFF475569);
  static const primaryFill = Color(0xFFE9EBF5);
  static const blueFill = Color(0xFFEAF0FD);
  static const lightFill = Color(0xFFEDF7FE);
  static const redFill = Color(0xFFFCEBEC);
  static const greenFill = Color(0xFFEAF4ED);
  static const purpleFill = Color(0xFFF3EDFD);
  static const yellowFill = Color(0xFFFEF9C3);
  static const greyFill = Color(0xFFF1F5F9);
  static Color fill(Color color) =>
      color == yellow ? yellowFill : color.withValues(alpha: .09);
  static Color ink(Color color) => color == red
      ? redInk
      : color == green
      ? greenInk
      : color == purple
      ? purpleInk
      : color == blue
      ? blueInk
      : color == yellow
      ? amber
      : color == muted
      ? greyInk
      : color;
}

class AtlasShadows {
  static const surface = BoxShadow(
    color: Color(0x0D060E4D),
    blurRadius: 18,
    offset: Offset(0, 6),
  );
  static const focus = BoxShadow(
    color: Color(0x4D90CEF8),
    blurRadius: 8,
    spreadRadius: 1,
  );
  static const navigation = BoxShadow(
    color: Color(0x14060E4D),
    blurRadius: 12,
    spreadRadius: -2,
    offset: Offset(0, -3),
  );
  static BoxShadow accent(Color color) => BoxShadow(
    color: color.withValues(alpha: .10),
    blurRadius: 14,
    offset: const Offset(0, 4),
  );
}

class AtlasText {
  static TextStyle outfit({
    double? fontSize,
    FontWeight? fontWeight,
    Color? color,
    double? height,
    double? letterSpacing,
  }) {
    final requested = fontSize ?? 16;
    final size = requested <= 11
        ? 11.0
        : requested <= 13
        ? 13.0
        : requested <= 17
        ? 16.0
        : requested <= 19
        ? 18.0
        : requested == 20
        ? 24.0
        : requested <= 22
        ? 22.0
        : requested <= 26
        ? 24.0
        : requested <= 30
        ? 28.0
        : 32.0;
    return GoogleFonts.outfit(
      fontSize: size,
      fontWeight: size <= 13 ? FontWeight.w600 : FontWeight.w700,
      // Inherit the surrounding button/label color when none is supplied.
      color: color == null
          ? null
          : size <= 16
          ? AtlasColors.ink(color)
          : color,
      height: height ?? 1.25,
      letterSpacing: letterSpacing?.clamp(0, .7),
    );
  }

  static TextStyle poppins({
    double? fontSize,
    FontWeight? fontWeight,
    Color? color,
    double? height,
    double? letterSpacing,
  }) => GoogleFonts.poppins(
    fontSize: (fontSize ?? 13) <= 11
        ? 11
        : (fontSize ?? 13) <= 12
        ? 12
        : (fontSize ?? 13) <= 14
        ? 13
        : 14,
    fontWeight: fontWeight == FontWeight.w700 || fontWeight == FontWeight.w800
        ? FontWeight.w600
        : fontWeight ?? FontWeight.w400,
    color: color == null ? null : AtlasColors.ink(color),
    height: height ?? 1.55,
    letterSpacing: letterSpacing,
  );
  static TextTheme poppinsTextTheme([TextTheme? textTheme]) =>
      GoogleFonts.poppinsTextTheme(textTheme);
}

class AtlasTheme {
  static ThemeData light() {
    final base = ThemeData(useMaterial3: true, brightness: Brightness.light);
    final shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(12),
    );
    final buttonText = GoogleFonts.outfit(
      fontSize: 13,
      fontWeight: FontWeight.w600,
    );
    return base.copyWith(
      colorScheme: ColorScheme.fromSeed(seedColor: AtlasColors.primary)
          .copyWith(
            primary: AtlasColors.primary,
            secondary: AtlasColors.lightBlue,
            surface: Colors.white,
            error: AtlasColors.red,
          ),
      scaffoldBackgroundColor: AtlasColors.background,
      textTheme: GoogleFonts.poppinsTextTheme(base.textTheme).copyWith(
        titleLarge: AtlasText.outfit(fontSize: 24),
        titleMedium: AtlasText.outfit(fontSize: 18),
        titleSmall: AtlasText.outfit(fontSize: 16),
        bodyMedium: AtlasText.poppins(),
        bodySmall: AtlasText.poppins(fontSize: 12),
        labelLarge: GoogleFonts.outfit(
          fontSize: 13,
          fontWeight: FontWeight.w600,
        ),
      ),
      dividerColor: AtlasColors.border,
      iconTheme: const IconThemeData(color: AtlasColors.primary, size: 22),
      appBarTheme: const AppBarTheme(
        backgroundColor: AtlasColors.primary,
        foregroundColor: Colors.white,
        elevation: 0,
        scrolledUnderElevation: 0,
        surfaceTintColor: Colors.transparent,
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: Colors.white,
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 14,
          vertical: 15,
        ),
        hintStyle: AtlasText.poppins(color: AtlasColors.muted),
        labelStyle: AtlasText.outfit(fontSize: 11),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: AtlasColors.border),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(
            color: AtlasColors.lightBlue,
            width: 1.6,
          ),
        ),
        errorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: AtlasColors.red),
        ),
        focusedErrorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: AtlasColors.red, width: 1.6),
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: AtlasColors.primary,
          foregroundColor: Colors.white,
          disabledBackgroundColor: AtlasColors.disabled,
          disabledForegroundColor: AtlasColors.muted,
          minimumSize: const Size(0, 48),
          elevation: 0,
          shape: shape,
          textStyle: buttonText,
        ),
      ),
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          backgroundColor: AtlasColors.primary,
          foregroundColor: Colors.white,
          minimumSize: const Size(0, 48),
          elevation: 0,
          shape: shape,
          textStyle: buttonText,
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          backgroundColor: Colors.white,
          foregroundColor: AtlasColors.primary,
          minimumSize: const Size(0, 48),
          shape: shape,
          textStyle: buttonText,
          side: const BorderSide(color: AtlasColors.border),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: AtlasColors.primary,
          textStyle: buttonText,
        ),
      ),
      progressIndicatorTheme: const ProgressIndicatorThemeData(
        color: AtlasColors.primary,
      ),
      bottomSheetTheme: const BottomSheetThemeData(
        backgroundColor: Colors.white,
        surfaceTintColor: Colors.transparent,
      ),
      splashColor: AtlasColors.lightBlue.withValues(alpha: .15),
      highlightColor: AtlasColors.lightBlue.withValues(alpha: .10),
    );
  }
}
