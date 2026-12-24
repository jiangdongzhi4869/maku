import 'package:material_ui/material_ui.dart';

/// Shared 2.0 page palette, used by the home / network / settings pages to
/// match the warm off-white light theme and deep dark theme of the player UI.
class MakuColors {
  static bool isDark(BuildContext c) => Theme.of(c).brightness == Brightness.dark;

  static Color pageBg(BuildContext c) =>
      isDark(c) ? const Color(0xFF0D0F14) : const Color(0xFFF2EFE9);

  static Color card(BuildContext c) =>
      isDark(c) ? const Color(0xFF161922) : const Color(0xFFFBF9F5);

  static Color cardAlt(BuildContext c) =>
      isDark(c) ? const Color(0xFF1D212B) : const Color(0xFFEFEBE3);

  static Color cardHigh(BuildContext c) =>
      isDark(c) ? const Color(0xFF272C39) : const Color(0xFFE3DED4);

  static Color text(BuildContext c) =>
      isDark(c) ? const Color(0xFFF4F4F8) : const Color(0xFF1F1D1A);

  static Color textSecondary(BuildContext c) =>
      isDark(c) ? const Color(0xD6F4F4F8) : const Color(0xFF4E4A43);

  static Color muted(BuildContext c) =>
      isDark(c) ? const Color(0x8FF4F4F8) : const Color(0xFF847E74);

  static Color accent(BuildContext c) =>
      isDark(c) ? const Color(0xFFBCC3FA) : const Color(0xFF4B57C7);

  static Color accentStrong(BuildContext c) =>
      isDark(c) ? const Color(0xFFD7DBFF) : const Color(0xFF3F4BB5);

  static Color onAccent(BuildContext c) =>
      isDark(c) ? const Color(0xFF1A1D33) : Colors.white;

  static Color accentSoft(BuildContext c) =>
      accent(c).withValues(alpha: isDark(c) ? 0.14 : 0.12);

  static Color accentSoft2(BuildContext c) =>
      accent(c).withValues(alpha: isDark(c) ? 0.22 : 0.18);

  static Color outline(BuildContext c) =>
      isDark(c) ? Colors.white.withValues(alpha: 0.08) : const Color(0x161F1D1A);

  static Color outlineStrong(BuildContext c) =>
      isDark(c) ? Colors.white.withValues(alpha: 0.14) : const Color(0x261F1D1A);

  static Color warning(BuildContext c) =>
      isDark(c) ? const Color(0xFFF08A84) : const Color(0xFFB4443E);

  static Color star(BuildContext c) =>
      isDark(c) ? const Color(0xFFF3C45B) : const Color(0xFFD49418);

  static Color navBar(BuildContext c) =>
      isDark(c) ? const Color(0xED0F1117) : const Color(0xEDF9F6F1);

  static List<Shadow> iconShadows(BuildContext c) => [
        Shadow(
          color: Colors.black.withValues(alpha: 0.85),
          blurRadius: 4,
          offset: const Offset(0, 1),
        ),
      ];

  static BoxDecoration cardDecoration(
    BuildContext c, {
    double radius = 20,
    Color? color,
    double borderAlpha = 1,
  }) {
    return BoxDecoration(
      color: color ?? card(c),
      borderRadius: BorderRadius.circular(radius),
      border: Border.all(
        color: borderAlpha >= 1 ? outline(c) : outline(c).withValues(alpha: 0.06),
      ),
    );
  }
}

/// Small rounded icon tile used in settings rows and network cards.
class MakuIconBadge extends StatelessWidget {
  const MakuIconBadge(this.icon, {super.key, this.size = 32, this.color});

  final IconData icon;
  final double size;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final fg = color ?? MakuColors.accentStrong(context);
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: color == null
            ? MakuColors.accentSoft(context)
            : color!.withValues(alpha: MakuColors.isDark(context) ? 0.2 : 0.12),
        borderRadius: BorderRadius.circular(size * 0.32),
      ),
      child: Icon(icon, size: size * 0.54, color: fg),
    );
  }
}
