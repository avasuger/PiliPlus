import 'dart:math' as math;

import 'package:PiliPlus/common/widgets/flutter/refresh_indicator.dart'
    show RefreshScrollBehavior, RefreshScrollPhysics, RefreshScrollPhysicsIOS;
import 'package:PiliPlus/utils/feed_back.dart';
import 'package:PiliPlus/utils/platform_utils.dart';
import 'package:flutter/foundation.dart' show clampDouble;
import 'package:material_ui/material_ui.dart';

enum _PullStatus { idle, drag, canceling, triggered }

/// 自包含的「下拉进入全屏」手势与指示器容器，参考 PiliPalaX 的同名交互。
///
/// 精准包裹目标滚动列表（仅监听 `depth == 0` 的纵向滚动），避免劫持评论区下拉刷新
/// 或页内弹窗；支持拉满震动提示、反向推回取消、松手触发以及平滑收回动画。
class PullToFullScreen extends StatefulWidget {
  const PullToFullScreen({
    super.key,
    required this.child,
    required this.canTrigger,
    required this.getThreshold,
    required this.onTrigger,
    this.isNested = false,
  });

  final Widget child;

  /// 当前是否允许触发下拉全屏（开关状态、非全屏、播放器已就绪、外层已展开等）。
  final bool Function() canTrigger;

  /// 读取当前触发距离阈值（逻辑像素），每次手势实时读取以保证改设置立即生效。
  final double Function() getThreshold;

  /// 达到阈值并松手后的回调。
  final VoidCallback onTrigger;

  /// 是否处于 [NestedScrollView] 内部，用于 iOS/macOS 选择匹配的滚动物理。
  final bool isNested;

  @override
  State<PullToFullScreen> createState() => _PullToFullScreenState();
}

class _PullToFullScreenState extends State<PullToFullScreen>
    with TickerProviderStateMixin {
  static const double _kIndicatorDiameter = 44.0;
  static const double _kMaxOverpullFactor = 0.35;
  static const Duration _kCancelDuration = Duration(milliseconds: 180);
  static const Duration _kTriggerDismissDuration = Duration(milliseconds: 150);

  late final AnimationController _positionController;
  late final AnimationController _scaleController;
  late final Listenable _animation;

  _PullStatus _status = _PullStatus.idle;
  double _dragOffset = 0.0;
  bool _armed = false;

  @override
  void initState() {
    super.initState();
    _positionController = AnimationController(
      vsync: this,
      upperBound: 1.0 + _kMaxOverpullFactor,
    );
    _scaleController = AnimationController(
      vsync: this,
      value: 1.0,
    );
    _animation = Listenable.merge([_positionController, _scaleController]);
  }

  @override
  void dispose() {
    _positionController.dispose();
    _scaleController.dispose();
    super.dispose();
  }

  bool _shouldStart(ScrollNotification notification) {
    if (_status != _PullStatus.idle && _status != _PullStatus.canceling) {
      return false;
    }
    if (!widget.canTrigger()) return false;
    final metrics = notification.metrics;
    if (metrics.extentBefore > 0.0) return false;

    if (notification is OverscrollNotification) {
      return notification.overscroll < 0.0 &&
          notification.dragDetails != null &&
          notification.dragDetails!.delta.dy > 0.0;
    }
    if (notification is ScrollUpdateNotification) {
      return notification.dragDetails != null &&
          (notification.scrollDelta ?? 0.0) < 0.0 &&
          metrics.pixels < metrics.minScrollExtent;
    }
    return false;
  }

  void _applyDelta(double delta) {
    _dragOffset += delta;
    if (_dragOffset <= 0.0) {
      _dragOffset = 0.0;
      _armed = false;
      _positionController.value = 0.0;
      if (mounted && _status == _PullStatus.drag) {
        setState(() {
          _status = _PullStatus.idle;
        });
      }
      return;
    }

    final threshold = widget.getThreshold().clamp(20.0, 100.0);
    final progress = clampDouble(_dragOffset / threshold, 0.0, 1.0);
    final visual = _dragOffset <= threshold
        ? progress
        : 1.0 +
              _kMaxOverpullFactor *
                  (1.0 - math.exp(-(_dragOffset - threshold) / 60.0));
    final nowArmed = progress >= 1.0;
    if (nowArmed != _armed) {
      _armed = nowArmed;
      if (nowArmed) {
        feedBack();
      }
    }
    _positionController.value = visual;
  }

  Future<void> _cancel() async {
    if (_status != _PullStatus.drag) return;
    _armed = false;
    _dragOffset = 0.0;
    setState(() {
      _status = _PullStatus.canceling;
    });
    await _positionController.animateTo(
      0.0,
      duration: _kCancelDuration,
      curve: Curves.easeOutCubic,
    );
    if (mounted && _status == _PullStatus.canceling) {
      setState(() {
        _status = _PullStatus.idle;
      });
    }
  }

  Future<void> _completeTrigger() async {
    if (_status != _PullStatus.drag) return;
    _armed = false;
    _dragOffset = 0.0;
    setState(() {
      _status = _PullStatus.triggered;
    });
    widget.onTrigger();
    await _scaleController.animateTo(
      0.0,
      duration: _kTriggerDismissDuration,
      curve: Curves.easeOut,
    );
    if (mounted && _status == _PullStatus.triggered) {
      _positionController.value = 0.0;
      _scaleController.value = 1.0;
      setState(() {
        _status = _PullStatus.idle;
      });
    }
  }

  bool _onDrag(double offset) {
    if (_status == _PullStatus.drag && _dragOffset > 0.0) {
      _applyDelta(offset);
      return true;
    }
    return false;
  }

  bool _handleScrollNotification(ScrollNotification notification) {
    if (notification.depth != 0 || notification.metrics.axis != Axis.vertical) {
      return false;
    }

    if (_shouldStart(notification)) {
      _positionController.stop();
      _scaleController.value = 1.0;
      _dragOffset = 0.0;
      _armed = false;
      setState(() {
        _status = _PullStatus.drag;
      });
      if (notification is OverscrollNotification &&
          notification.overscroll < 0.0) {
        _applyDelta(-notification.overscroll);
      } else if (notification is ScrollUpdateNotification &&
          (notification.scrollDelta ?? 0.0) < 0.0) {
        _applyDelta(-(notification.scrollDelta!));
      }
      return false;
    }

    if (_status != _PullStatus.drag) return false;

    if (notification is OverscrollNotification) {
      if (!widget.canTrigger()) {
        _cancel();
        return false;
      }
      if (notification.dragDetails != null) {
        _applyDelta(-notification.overscroll);
      }
    } else if (notification is ScrollUpdateNotification) {
      if (notification.dragDetails == null) {
        // Bouncing 物理下松手开始回弹时提前结算
        if (_armed && widget.canTrigger()) {
          _completeTrigger();
        } else {
          _cancel();
        }
      } else if (notification.scrollDelta != null &&
          notification.scrollDelta != 0.0) {
        _applyDelta(-notification.scrollDelta!);
      }
    } else if (notification is ScrollEndNotification) {
      if (_armed && widget.canTrigger()) {
        _completeTrigger();
      } else {
        _cancel();
      }
    }
    return false;
  }

  bool _handleIndicatorNotification(
    OverscrollIndicatorNotification notification,
  ) {
    if (notification.depth != 0 || !notification.leading) {
      return false;
    }
    if (_status == _PullStatus.drag || widget.canTrigger()) {
      notification.disallowIndicator();
      return true;
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    Widget content = NotificationListener<ScrollNotification>(
      onNotification: _handleScrollNotification,
      child: NotificationListener<OverscrollIndicatorNotification>(
        onNotification: _handleIndicatorNotification,
        child: widget.child,
      ),
    );

    if (PlatformUtils.isDarwin) {
      if (widget.isNested) {
        content = ScrollConfiguration(
          behavior: RefreshScrollBehavior(
            scrollPhysics: RefreshScrollPhysicsIOS(
              parent: const RangeMaintainingScrollPhysics(),
              onDrag: _onDrag,
            ),
          ),
          child: content,
        );
      }
    } else {
      content = ScrollConfiguration(
        behavior: RefreshScrollBehavior(
          scrollPhysics: RefreshScrollPhysics(
            parent: const RangeMaintainingScrollPhysics(),
            onDrag: _onDrag,
          ),
        ),
        child: content,
      );
    }

    return Stack(
      children: [
        content,
        if (_status != _PullStatus.idle)
          Positioned.fill(
            child: ClipRect(
              child: IgnorePointer(
                child: AnimatedBuilder(
                  animation: _animation,
                  builder: (context, _) {
                    final visual = _positionController.value;
                    final scale = _scaleController.value;
                    if (visual <= 0.0 || scale <= 0.0) {
                      return const SizedBox.shrink();
                    }
                    final progress = clampDouble(visual, 0.0, 1.0);
                    final reached =
                        _status == _PullStatus.triggered ||
                        (_status == _PullStatus.drag && _armed);
                    // 从列表顶边滑出：visual=0 时完全隐藏在顶边上方，visual=1 时停在 top=18px，
                    // 超过阈值后继续轻微弹性下沉。
                    final translateY = -_kIndicatorDiameter + 62.0 * visual;
                    final badgeScale = scale * (0.88 + 0.12 * progress);

                    return Align(
                      alignment: Alignment.topCenter,
                      child: Transform.translate(
                        offset: Offset(0, translateY),
                        child: Transform.scale(
                          scale: badgeScale,
                          child: AnimatedScale(
                            scale: reached ? 1.06 : 1.0,
                            duration: const Duration(milliseconds: 120),
                            curve: Curves.easeOutBack,
                            child: PullFullScreenIndicator(
                              progress: progress,
                              reached: reached,
                              diameter: _kIndicatorDiameter,
                            ),
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// 「下拉进入全屏」的圆形进度指示器。
///
/// 圆形材质底 + 居中图标 + 内缩环形进度条；避免外层 `Opacity` 与内层颜色叠加导致
/// 低进度发虚或触发离屏 `saveLayer`，并适配亮/暗色主题对比度。
class PullFullScreenIndicator extends StatelessWidget {
  const PullFullScreenIndicator({
    super.key,
    required this.progress,
    this.reached = false,
    this.diameter = 44.0,
  });

  /// 下拉进度，0.0 ~ 1.0。
  final double progress;

  /// 是否已拉满进入可松手触发状态。
  final bool reached;

  /// 指示器直径。
  final double diameter;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final value = clampDouble(progress, 0.0, 1.0);
    final activeColor = reached
        ? colorScheme.primary
        : colorScheme.primary.withValues(alpha: 0.45 + 0.55 * value);

    return SizedBox.square(
      dimension: diameter,
      child: Material(
        type: MaterialType.circle,
        color: colorScheme.surfaceContainerHigh,
        elevation: reached ? 4 : 2,
        shadowColor: Colors.black38,
        child: Padding(
          padding: const EdgeInsets.all(3),
          child: Stack(
            alignment: Alignment.center,
            children: [
              SizedBox.expand(
                child: CircularProgressIndicator(
                  strokeWidth: 2.5,
                  strokeCap: StrokeCap.round,
                  color: activeColor,
                  backgroundColor: colorScheme.primary.withValues(alpha: 0.14),
                  value: value,
                ),
              ),
              AnimatedSwitcher(
                duration: const Duration(milliseconds: 120),
                transitionBuilder: (child, anim) => ScaleTransition(
                  scale: anim,
                  child: FadeTransition(opacity: anim, child: child),
                ),
                child: Icon(
                  reached ? Icons.check_rounded : Icons.fullscreen,
                  key: ValueKey(reached),
                  size: diameter * 0.50,
                  color: activeColor,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
