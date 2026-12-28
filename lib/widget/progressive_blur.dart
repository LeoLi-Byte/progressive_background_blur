/// 渐进式背景模糊组件。
library;

import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

/// 对应 Figma：Effects -> Background blur -> Progressive（Start / End）。
///
/// 用法与 [BackdropFilter] 一致：直接包裹子组件，真正被模糊的是组件**背后**的场景内容
/// （例如导航栏背后滚动的列表），[child] 本身不被模糊，绘制在模糊层之上。
///
/// 模糊量沿 [begin] 到 [end] 的连线，由 [sigmaStart] 线性过渡到 [sigmaEnd]：
/// - 起点/终点是组件自身区域内的对齐位置，默认自上而下
///   （[Alignment.topCenter] -> [Alignment.bottomCenter]），支持任意方向及对角线；
/// - 传入 [AlignmentDirectional] 时按当前 [Directionality] 解析；
/// - 例如 sigmaStart: 0、sigmaEnd: 20 即起点清晰、终点最模糊。
///
/// sigma 原样写入着色器，单位与背景快照纹理一致（物理像素）；取值范围与 Figma 一致为
/// 0～[maxSigma]（100，含端点），超出会被钳制到区间内。每个方向 pass 的卷积核半径为
/// 3σ、最多 255 个采样点（含中心采样），因此 sigma 超过约 42 后实际模糊量不再继续增大。
///
/// 仅支持 Impeller：通过 `ui.ImageFilter.shader` 以两遍（水平 / 垂直）可分离高斯卷积
/// 实现，由内部的 [BackdropFilterLayer] 合成。以下情况不做模糊、原样呈现 [child]
/// （[child] 为空时退化为零尺寸占位，与无孩子的 [RenderProxyBox] 行为一致）：
/// - 运行在 Skia 后端（`ui.ImageFilter.isShaderFilterSupported` 为 false）；
/// - 着色器尚未加载完成的首帧（建议在 `runApp()` 前调用 [precache] 预编译）；
/// - [sigmaStart] 与 [sigmaEnd] 均为 0。
///
/// [child] 可为空：为空时组件仍会对自身区域（尺寸由父级约束决定）内的背景应用模糊，
/// 只是不绘制前景内容。
///
/// 使用限制：
/// - 组件的全局位置仅在 paint 阶段读取一次。若祖先通过纯合成层位移移动本组件
///   （[AnimatedSlide]、[FractionalTranslation]，或命中图层缓存的 `Transform.translate`），
///   本节点不会重新 paint，移动过程中渐变带会与组件错位，需由调用方主动触发重绘。
/// - 不支持祖先存在旋转/缩放等非平移变换：begin/end 按轴对齐矩形换算，变换后位置不成立。
/// - 渐变定位所用的视口尺寸取自 `MediaQuery.sizeOf`；若祖先覆写了 `MediaQuery.size`，
///   归一化坐标会与真实视口不一致，渐变位置可能偏移。
/// - 组件部分移出屏幕时，渐变会被重新映射到可见区域（边缘被裁断），与 Figma 中
///   “沿组件完整尺寸渐变”的语义略有差异。
class ProgressiveBlur extends StatefulWidget {
  const ProgressiveBlur({
    super.key,
    this.begin = .topCenter,
    this.end = .bottomCenter,
    this.sigmaStart = 0,
    required this.sigmaEnd,
    this.child,
  });

  /// 渐变起点在本组件区域内的对齐位置，默认为 [Alignment.topCenter]。
  final AlignmentGeometry begin;

  /// 渐变终点在本组件区域内的对齐位置，默认为 [Alignment.bottomCenter]。
  final AlignmentGeometry end;

  /// 渐变起点的高斯模糊 sigma，对应 Figma 的 Start。
  ///
  /// 原样写入着色器，单位与背景快照纹理一致（物理像素）；取值范围为 0～100（含端点），
  /// 与 Figma 限制一致，超出会被钳制。
  final double sigmaStart;

  /// 渐变终点的高斯模糊 sigma，对应 Figma 的 End。
  ///
  /// 原样写入着色器，单位与背景快照纹理一致（物理像素）；取值范围为 0～100（含端点），
  /// 与 Figma 限制一致，超出会被钳制。
  final double sigmaEnd;

  /// 模糊层之上的子组件（通常是半透明渐变填充等），可为空。
  ///
  /// 为空时仍会对组件自身区域内的背景应用模糊（区域大小由父级约束决定），
  /// 仅不绘制前景内容。
  final Widget? child;

  /// sigma 的取值上限（含），与 Figma Background blur 的 0～100 限制一致。
  static const double maxSigma = 100;

  /// 着色器资源 Key（需在 pubspec.yaml 的 shaders 中注册）。
  static const String shaderAssetKey = 'packages/progressive_background_blur/lib/shaders/progressive_blur.frag';

  /// 已加载的着色器程序。
  static ui.FragmentProgram? _program;

  /// 进行中的加载任务，避免多个实例同时重复加载。
  static Future<ui.FragmentProgram>? _programFuture;

  /// 预编译着色器，避免使用首帧卡顿。建议在 `main()` 中 `runApp` 之前调用。
  static Future<void> precache() async {
    if (!ui.ImageFilter.isShaderFilterSupported || _program != null) return;

    final Future<ui.FragmentProgram> loading = _programFuture ??= ui.FragmentProgram.fromAsset(shaderAssetKey);
    try {
      _program = await loading;
    } catch (_) {
      /// 不缓存失败结果，允许后续调用重新尝试加载。
      if (identical(_programFuture, loading)) _programFuture = null;
      rethrow;
    }
  }

  @override
  State<ProgressiveBlur> createState() => _ProgressiveBlurState();
}

class _ProgressiveBlurState extends State<ProgressiveBlur> {
  @override
  void initState() {
    super.initState();

    if (ProgressiveBlur._program == null && ui.ImageFilter.isShaderFilterSupported) {
      /// 加载失败时静默降级为不模糊，避免未捕获的异步错误。
      unawaited(
        ProgressiveBlur.precache()
            .then<void>((_) {
              if (mounted) setState(() {});
            })
            .catchError((_) {}),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final ui.FragmentProgram? program = ProgressiveBlur._program;

    /// 无 child 时使用 SizedBox.shrink 占位；它在松约束下尺寸为 0、紧约束下填满父级，
    /// 与无 child 的 RenderProxyBox 尺寸行为一致。
    final Widget child = widget.child ?? const SizedBox.shrink();

    /// Skia、Web 或着色器尚未加载时直接呈现 child；两端 sigma 都为 0 时避免不必要的
    /// saveLayer 开销。
    if (!ui.ImageFilter.isShaderFilterSupported || program == null) return child;

    /// 与 Figma 一致，sigma 取值钳制在 0～100（含端点）。
    final double sigmaStart = widget.sigmaStart.clamp(0.0, ProgressiveBlur.maxSigma);
    final double sigmaEnd = widget.sigmaEnd.clamp(0.0, ProgressiveBlur.maxSigma);
    if (sigmaStart == 0 && sigmaEnd == 0) return child;

    final TextDirection textDirection = Directionality.maybeOf(context) ?? .ltr;

    return _ShaderBackdropBlur(
      program: program,
      begin: widget.begin.resolve(textDirection),
      end: widget.end.resolve(textDirection),
      sigmaStart: sigmaStart,
      sigmaEnd: sigmaEnd,
      viewSize: MediaQuery.sizeOf(context),
      child: child,
    );
  }
}

/// 通过自定义 RenderObject 推送 BackdropFilterLayer，在 paint 阶段写入渐变的全局坐标。
class _ShaderBackdropBlur extends SingleChildRenderObjectWidget {
  const _ShaderBackdropBlur({
    required this.program,
    required this.begin,
    required this.end,
    required this.sigmaStart,
    required this.sigmaEnd,
    required this.viewSize,
    required super.child,
  });

  final ui.FragmentProgram program;

  /// 渐变起/止点在本组件区域内的对齐位置（已解析 Directionality）。
  final Alignment begin;
  final Alignment end;

  /// 高斯 sigma，原样透传（与背景快照纹理同单位，即物理像素）。
  final double sigmaStart;
  final double sigmaEnd;

  /// 视口逻辑尺寸（MediaQuery.sizeOf），用于换算背景纹理的归一化坐标。
  final Size viewSize;

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderShaderBackdropBlur(
    program: program,
    begin: begin,
    end: end,
    sigmaStart: sigmaStart,
    sigmaEnd: sigmaEnd,
    viewSize: viewSize,
  );

  @override
  void updateRenderObject(BuildContext context, _RenderShaderBackdropBlur renderObject) {
    renderObject.update(begin: begin, end: end, sigmaStart: sigmaStart, sigmaEnd: sigmaEnd, viewSize: viewSize);
  }
}

class _RenderShaderBackdropBlur extends RenderProxyBox {
  _RenderShaderBackdropBlur({
    required ui.FragmentProgram program,
    required Alignment begin,
    required Alignment end,
    required double sigmaStart,
    required double sigmaEnd,
    required Size viewSize,
  }) : _begin = begin,
       _end = end,
       _sigmaStart = sigmaStart,
       _sigmaEnd = sigmaEnd,
       _viewSize = viewSize,
       _horizontalShader = program.fragmentShader(),
       _verticalShader = program.fragmentShader();

  /// 水平、垂直两个 pass 各持一个着色器实例（可分离高斯），可长期复用。
  final ui.FragmentShader _horizontalShader;
  final ui.FragmentShader _verticalShader;

  Alignment _begin;
  Alignment _end;
  double _sigmaStart;
  double _sigmaEnd;
  Size _viewSize;

  /// 一次性更新全部绘制参数，避免多个 setter 重复标记绘制。
  void update({
    required Alignment begin,
    required Alignment end,
    required double sigmaStart,
    required double sigmaEnd,
    required Size viewSize,
  }) {
    if (begin == _begin && end == _end && sigmaStart == _sigmaStart && sigmaEnd == _sigmaEnd && viewSize == _viewSize) {
      return;
    }

    _begin = begin;
    _end = end;
    _sigmaStart = sigmaStart;
    _sigmaEnd = sigmaEnd;
    _viewSize = viewSize;
    markNeedsPaint();
  }

  @override
  bool get alwaysNeedsCompositing => true;

  @override
  BackdropFilterLayer? get layer => super.layer as BackdropFilterLayer?;

  /// 写入片元着色器所需的全部自定义 uniform。
  ///
  /// 引擎自动占用索引 0/1（`u_size` 与 `u_texture`）；以下索引必须与
  /// `lib/shaders/progressive_blur.frag` 中的声明严格一一对应：
  /// 2 = `u_sigma_start`，3 = `u_sigma_end`，4 = `u_direction`（0 水平 / 1 垂直），
  /// 5、6 = `u_begin` 的 x/y，7、8 = `u_end` 的 x/y；坐标均为整屏背景纹理的归一化值。
  void _configureShader(ui.FragmentShader shader, double direction, Offset beginPoint, Offset endPoint) => shader
    ..setFloat(2, _sigmaStart)
    ..setFloat(3, _sigmaEnd)
    ..setFloat(4, direction)
    ..setFloat(5, beginPoint.dx)
    ..setFloat(6, beginPoint.dy)
    ..setFloat(7, endPoint.dx)
    ..setFloat(8, endPoint.dy);

  /// 计算组件全局矩形在整屏背景纹理中的归一化起止点，写入水平、垂直两个 pass 的
  /// uniform，再推送 [BackdropFilterLayer] 完成合成。
  ///
  /// 包含最新 uniform 的滤镜必须在每次 paint 时、写完 uniform 之后重新创建：引擎会在
  /// 首次转换 `ui.ImageFilter` 时快照其 uniform，复用旧滤镜会让 sigma 与渐变方向的
  /// 后续变化无法上屏。
  @override
  void paint(PaintingContext context, Offset offset) {
    final Offset globalTopLeft = localToGlobal(Offset.zero);
    final double left = _normalizedPosition(globalTopLeft.dx, _viewSize.width);
    final double top = _normalizedPosition(globalTopLeft.dy, _viewSize.height);
    final double right = _normalizedPosition(globalTopLeft.dx + size.width, _viewSize.width);
    final double bottom = _normalizedPosition(globalTopLeft.dy + size.height, _viewSize.height);

    final Offset beginPoint = _alignmentToPoint(_begin, left, top, right, bottom);
    final Offset endPoint = _alignmentToPoint(_end, left, top, right, bottom);

    _configureShader(_horizontalShader, 0, beginPoint, endPoint);
    _configureShader(_verticalShader, 1, beginPoint, endPoint);

    final ui.ImageFilter filter = ui.ImageFilter.compose(
      inner: ui.ImageFilter.shader(_horizontalShader),
      outer: ui.ImageFilter.shader(_verticalShader),
    );

    assert(needsCompositing);
    layer ??= BackdropFilterLayer();
    layer!
      ..filter = filter
      ..blendMode = .srcOver;
    context.pushLayer(layer!, super.paint, offset);
  }

  @override
  void dispose() {
    _horizontalShader.dispose();
    _verticalShader.dispose();
    super.dispose();
  }
}

/// 将组件内的对齐位置映射为整屏背景纹理的归一化坐标（y 自上而下）。
Offset _alignmentToPoint(Alignment alignment, double left, double top, double right, double bottom) {
  return Offset(left + (alignment.x + 1) * (right - left) / 2, top + (alignment.y + 1) * (bottom - top) / 2);
}

/// 将视口坐标转换为 0～1 的纹理坐标；视口尺寸异常时回退到 0，避免除零。
double _normalizedPosition(double position, double viewportExtent) {
  if (viewportExtent <= 0) return 0;
  return (position / viewportExtent).clamp(0.0, 1.0);
}
