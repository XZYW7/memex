import 'dart:ui' show DisplayFeature, DisplayFeatureState, DisplayFeatureType;

import 'package:flutter/material.dart';

/// Keeps Memex in a centered phone-width column on a large flat canvas.
///
/// A normal phone, including one turned sideways, is left as it is: the short
/// side stays small. A half-open fold is also left full width, because that
/// posture splits the screen instead of making a bigger phone.
class PhoneWidthFrame extends StatelessWidget {
  const PhoneWidthFrame({
    super.key,
    required this.child,
    this.maxContentWidth = maxWidth,
  });

  final Widget child;
  final double maxContentWidth;

  /// Slightly wider than the largest phones, so the column still reads as
  /// the current layout rather than a stretched tablet page.
  static const double maxWidth = 480;

  /// Below this, the window is a phone. Unfolded foldables and tablets are
  /// larger on both sides.
  static const double largeCanvasShortestSide = 600;

  static bool frames(MediaQueryData media, {double width = maxWidth}) {
    if (media.size.shortestSide < largeCanvasShortestSide) return false;
    if (media.size.width <= width) return false;
    for (final feature in media.displayFeatures) {
      final splitsTheScreen = feature.type == DisplayFeatureType.fold ||
          feature.type == DisplayFeatureType.hinge;
      if (splitsTheScreen &&
          feature.state == DisplayFeatureState.postureHalfOpened) {
        return false;
      }
    }
    return true;
  }

  /// Hinge bounds arrive in screen coordinates. The column is inset, so shift
  /// them by the same left gutter and drop any feature that misses the column.
  static List<DisplayFeature> _featuresInFrame(
      MediaQueryData media, double left, double width) {
    final frame = Rect.fromLTWH(0, 0, width, media.size.height);
    final shifted = <DisplayFeature>[];
    for (final feature in media.displayFeatures) {
      final clipped = feature.bounds.shift(Offset(-left, 0)).intersect(frame);
      if (clipped.isEmpty) continue;
      shifted.add(
        DisplayFeature(
          bounds: clipped,
          type: feature.type,
          state: feature.state,
        ),
      );
    }
    return shifted;
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    if (!frames(media, width: maxContentWidth)) return child;

    final left = (media.size.width - maxContentWidth) / 2;
    return ColoredBox(
      color: Theme.of(context).scaffoldBackgroundColor,
      child: Center(
        child: SizedBox(
          width: maxContentWidth,
          child: MediaQuery(
            data: media.copyWith(
              size: Size(maxContentWidth, media.size.height),
              displayFeatures: _featuresInFrame(media, left, maxContentWidth),
            ),
            child: child,
          ),
        ),
      ),
    );
  }
}
