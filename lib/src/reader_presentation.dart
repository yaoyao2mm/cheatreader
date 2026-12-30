import 'package:flutter/material.dart';

import 'reader_settings.dart';

const readerDarkTextColor = Color(0xFF111111);
const readerLightTextColor = Color(ReaderSettings.defaultCustomTextColorValue);
const _readerTransparentShadowOffsets = <Offset>[
  Offset(-1, 0),
  Offset(1, 0),
  Offset(0, -1),
  Offset(0, 1),
];

const readerTextColorPresets = <Color>[
  Color(0xFFF4F4F0),
  Color(0xFFFFFFFF),
  Color(0xFF111111),
  Color(0xFFD97706),
  Color(0xFFB91C1C),
  Color(0xFF047857),
  Color(0xFF0F766E),
  Color(0xFF1D4ED8),
];

Color _applyTextBrightness(Color color, double factor) {
  final hsl = HSLColor.fromColor(color);
  return hsl.withLightness((hsl.lightness * factor).clamp(0.0, 1.0)).toColor();
}

({Color background, Color text, Color dragIndicator, List<Shadow> textShadows})
resolveReaderPresentation(ReaderSettings settings) {
  final customTextColor = Color(settings.customTextColorValue);

  if (settings.transparentModeEnabled) {
    final automaticTextColor = _applyTextBrightness(
      readerLightTextColor,
      settings.textBrightnessFactor,
    );
    final textColor = settings.textColorMode == ReaderTextColorMode.custom
        ? customTextColor
        : automaticTextColor;
    final haloIsDark = textColor.computeLuminance() > 0.45;
    final haloColor = haloIsDark ? Colors.black : Colors.white;
    final textShadows = settings.transparentTextShadowEnabled
        ? [
            for (final offset in _readerTransparentShadowOffsets)
              Shadow(
                color: haloColor.withValues(alpha: haloIsDark ? 0.72 : 0.62),
                offset: offset,
                blurRadius: 1.2,
              ),
            Shadow(
              color: haloColor.withValues(alpha: haloIsDark ? 0.42 : 0.34),
              offset: const Offset(0, 2),
              blurRadius: 12,
            ),
          ]
        : const <Shadow>[];

    return (
      background: Colors.transparent,
      text: textColor,
      dragIndicator: haloColor.withValues(alpha: haloIsDark ? 0.78 : 0.68),
      textShadows: textShadows,
    );
  }

  final useLightReaderBackground = settings.usesLightReaderBackground;
  final automaticTextColor = _applyTextBrightness(
    useLightReaderBackground ? readerDarkTextColor : readerLightTextColor,
    settings.textBrightnessFactor,
  );
  final readerBackgroundColor = useLightReaderBackground
      ? (settings.readerBackground == ReaderBackground.white
                ? Colors.white
                : const Color(0xFFF2F0E8))
            .withValues(alpha: settings.windowOpacity)
      : Colors.black.withValues(alpha: settings.windowOpacity);
  final dragIndicatorColor = useLightReaderBackground
      ? Colors.black.withValues(alpha: 0.55)
      : Colors.white.withValues(alpha: 0.6);

  return (
    background: readerBackgroundColor,
    text: settings.textColorMode == ReaderTextColorMode.custom
        ? customTextColor
        : automaticTextColor,
    dragIndicator: dragIndicatorColor,
    textShadows: const <Shadow>[],
  );
}
