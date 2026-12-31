import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// Blurs [child] until nothing in it can be read.
///
/// The blur stays within the bounds of the child and fades out towards them,
/// so it looks the same on its own as inside a `SecureRegion`, which cannot
/// show anything outside its bounds.
class ObscuringBlur extends SingleChildRenderObjectWidget {
  const ObscuringBlur({super.key, this.sigma, required Widget super.child})
    : assert(sigma == null || sigma > 0);

  /// The standard deviation of the blur, in logical pixels.
  ///
  /// When null, the blur follows the size of the child; see
  /// [RenderObscuringBlur.sigmaFor].
  final double? sigma;

  @override
  RenderObscuringBlur createRenderObject(BuildContext context) =>
      RenderObscuringBlur(sigma);

  @override
  void updateRenderObject(
    BuildContext context,
    RenderObscuringBlur renderObject,
  ) {
    renderObject.sigma = sigma;
  }
}

class RenderObscuringBlur extends RenderProxyBox {
  RenderObscuringBlur(this._sigma);

  double? get sigma => _sigma;
  double? _sigma;
  set sigma(double? value) {
    if (value == _sigma) return;
    _sigma = value;
    markNeedsPaint();
  }

  /// The blur used for a child of [size] when none is asked for.
  ///
  /// A line of text is about 1.4 times as tall as its font size, so this
  /// spreads every glyph over its neighbors whatever the size of the text:
  /// a blur has to grow with what it hides, or a large enough figure can
  /// still be made out through it. The upper bound is there for the engine,
  /// and is only reached by a child over 400 pixels along its shorter side.
  static double sigmaFor(Size size) =>
      (size.shortestSide * 0.3).clamp(4.0, 120.0);

  final LayerHandle<ClipRectLayer> _clipLayer = LayerHandle<ClipRectLayer>();
  final LayerHandle<ShaderMaskLayer> _fadeAcrossLayer =
      LayerHandle<ShaderMaskLayer>();
  final LayerHandle<ShaderMaskLayer> _fadeDownLayer =
      LayerHandle<ShaderMaskLayer>();
  final LayerHandle<ImageFilterLayer> _blurLayer =
      LayerHandle<ImageFilterLayer>();

  @override
  bool get alwaysNeedsCompositing => child != null;

  /// Opaque in the middle of [extent] and see-through at both ends.
  static ui.Shader _fade(Offset end, double extent, double margin) {
    const Color clear = Color(0x00000000);
    const Color opaque = Color(0xFF000000);
    final double stop = (margin / extent).clamp(0.0, 0.5);
    return ui.Gradient.linear(
      Offset.zero,
      end,
      const <Color>[clear, opaque, opaque, clear],
      <double>[0, stop, 1 - stop, 1],
    );
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (child == null || size.isEmpty) return;
    final double sigma = _sigma ?? sigmaFor(size);
    // As wide as the blur is soft, but never more than the middle half of the
    // child is left untouched.
    final double margin = math.min(sigma, size.shortestSide / 4);

    void paintBlurred(PaintingContext context, Offset offset) {
      final ImageFilterLayer blurLayer = _blurLayer.layer ??=
          ImageFilterLayer();
      blurLayer.imageFilter = ui.ImageFilter.blur(
        sigmaX: sigma,
        sigmaY: sigma,
        tileMode: TileMode.decal,
      );
      context.pushLayer(blurLayer, super.paint, offset);
    }

    void paintFadedAcross(PaintingContext context, Offset offset) {
      final ShaderMaskLayer layer = _fadeAcrossLayer.layer ??=
          ShaderMaskLayer();
      layer
        ..shader = _fade(Offset(size.width, 0), size.width, margin)
        ..maskRect = offset & size
        ..blendMode = BlendMode.dstIn;
      context.pushLayer(layer, paintBlurred, offset);
    }

    void paintFaded(PaintingContext context, Offset offset) {
      final ShaderMaskLayer layer = _fadeDownLayer.layer ??= ShaderMaskLayer();
      layer
        ..shader = _fade(Offset(0, size.height), size.height, margin)
        ..maskRect = offset & size
        ..blendMode = BlendMode.dstIn;
      context.pushLayer(layer, paintFadedAcross, offset);
    }

    _clipLayer.layer = context.pushClipRect(
      needsCompositing,
      offset,
      Offset.zero & size,
      paintFaded,
      oldLayer: _clipLayer.layer,
    );
  }

  @override
  void dispose() {
    _clipLayer.layer = null;
    _fadeAcrossLayer.layer = null;
    _fadeDownLayer.layer = null;
    _blurLayer.layer = null;
    super.dispose();
  }
}
