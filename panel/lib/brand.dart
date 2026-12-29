/// هوية «طب الأسنان الرقمي» البصرية — نفس لوحة تطبيق العيادة (main.css :root)
/// حرفياً، فتبدو اللوحة والتطبيق عائلةً واحدة.
library;

import 'package:flutter/material.dart';

abstract final class Brand {
  static const brand = Color(0xFF1B5E47); // --brand
  static const brand700 = Color(0xFF114A38); // --brand-700
  static const brand900 = Color(0xFF0A3024); // --brand-900
  static const ink = Color(0xFF0F2A20); // --ink
  static const gold = Color(0xFFC9A24B); // --gold
  static const goldLight = Color(0xFFE4CA85); // --gold-l
  static const goldDark = Color(0xFF9C7A2E); // --gold-d
  static const surface = Color(0xFFF6F8F7);
  static const line = Color(0xFFE3E8E6);
  static const mut = Color(0xFF6B7E77);
  static const red = Color(0xFFDC2626);
  static const redSoft = Color(0xFFF87171);
  static const green = Color(0xFF16A34A);
  static const amber = Color(0xFFD97706);

  static const gradient = LinearGradient(
    begin: Alignment.topRight,
    end: Alignment.bottomLeft,
    colors: [brand700, brand],
  );

  /// نسق التطبيق — قاهرة على كل النصوص، Material 3، أخضر العلامة.
  static ThemeData theme() {
    final base = ThemeData(
      useMaterial3: true,
      colorScheme: ColorScheme.fromSeed(
        seedColor: brand,
        primary: brand,
        surface: surface,
      ),
      fontFamily: 'Cairo',
      scaffoldBackgroundColor: surface,
    );
    return base.copyWith(
      appBarTheme: const AppBarTheme(
        backgroundColor: brand700,
        foregroundColor: Colors.white,
        centerTitle: true,
      ),
      cardTheme: CardThemeData(
        elevation: 0,
        color: Colors.white,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: const BorderSide(color: line),
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: brand,
          foregroundColor: Colors.white,
          minimumSize: const Size.fromHeight(48),
          textStyle: const TextStyle(
            fontFamily: 'Cairo',
            fontWeight: FontWeight.w700,
            fontSize: 15,
          ),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: Colors.white,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: line),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: line),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: brand, width: 1.6),
        ),
      ),
    );
  }
}
