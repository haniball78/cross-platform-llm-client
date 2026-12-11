import 'package:flutter/material.dart';

class AppColors {
  AppColors._();

  // ── Soft Calm palette (bone + deep green) ──
  static const Color primary = Color(0xFF1D5C43);
  static const Color primaryDim = Color(0xFF3FA37A);
  static const Color secondary = Color(0xFF6B7F71);

  // Semantic
  static const Color success = Color(0xFF2F8F5B);
  static const Color warning = Color(0xFFC77400);
  static const Color error = Color(0xFFC93A2E);
  static const Color info = Color(0xFF4E7E6B);

  // Text (dark mode defaults — theme overrides for light)
  static const Color textPrimary = Color(0xFFEDEBE4);
  static const Color textSecondary = Color(0xFFA9B0A4);
  static const Color textMuted = Color(0xFF7C8579);

  // Backgrounds (dark mode)
  static const Color bg = Color(0xFF121613);
  static const Color surface = Color(0xFF1B211D);
  static const Color surfaceLight = Color(0xFF242C26);
  static const Color card = Color(0xFF1B211D);

  // Chat Bubbles
  static const Color userBubble = Color(0xFF1D5C43);
  static const Color aiBubble = Color(0xFF1B211D);
  static const Color cmdBubble = Color(0xFF1E2E24);

  // Border
  static const Color border = Color(0xFF39423B);
  static const Color borderLight = Color(0xFF4A554D);
}
