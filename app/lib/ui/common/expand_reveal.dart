import 'package:flutter/rendering.dart' show RenderBox;
import 'package:flutter/widgets.dart';

import '../theme/motion.dart';

/// 展开 / 收起:**高度从上往下长 + 内容淡入**,收起时内容先淡出、高度再收。
///
/// 和 `AnimatedSize` + 条件子树的区别:收起的整个过程里内容一直在,高度
/// 平滑地收回去,而不是内容"啪"地消失后留一块空白再缩。完全收起后子树
/// 才从树上拿掉(不占布局、不跑里面的动画)。
///
/// 时长走 [AppMotion.of]:系统关闭动画时直接到位。
///
/// 传 [onSizeDelta] 时,动画的每一帧在布局之前回调本帧的高度增量(展开为
/// 正、收起为负):列表里用它在「往上长」的段里补回滚动位置,视口顶那行
/// 不被顶走。回调里量不到完整高度(第一帧还没布局)时跳过,由后续帧接上。
class ExpandReveal extends StatefulWidget {
  const ExpandReveal({
    super.key,
    required this.open,
    required this.child,
    this.duration = AppMotion.collapse,
    this.curve = AppMotion.collapseCurve,
    this.onSizeDelta,
  });

  final bool open;
  final Widget child;
  final Duration duration;

  /// 高度的缓动;要和别处同时动的东西(比如输入条上的胶囊)同步时换掉。
  final Curve curve;

  /// 每帧布局前回调高度增量;不传则完全不参与补偿。
  final ValueChanged<double>? onSizeDelta;

  @override
  State<ExpandReveal> createState() => _ExpandRevealState();
}

class _ExpandRevealState extends State<ExpandReveal> with SingleTickerProviderStateMixin {
  late final AnimationController _controller =
      AnimationController(vsync: this, duration: widget.duration, value: widget.open ? 1 : 0)
        ..addStatusListener((status) {
          if (status == AnimationStatus.dismissed && mounted) setState(() {});
        })
        ..addListener(_emitDelta);

  // 收起也是先快后慢(不是展开倒放),和同时在动的东西同一节奏。
  late final Animation<double> _size = CurvedAnimation(
    parent: _controller,
    curve: widget.curve,
    reverseCurve: widget.curve.flipped,
  );

  // 展开时后 70% 才淡入(先让出空间);收起时前 70% 就淡完(先藏内容)。
  late final Animation<double> _fade = CurvedAnimation(
    parent: _controller,
    curve: const Interval(0.3, 1, curve: Curves.easeOut),
  );

  /// 上一帧的进度,与完整高度一起折算本帧增量。
  double _lastFactor = 0;

  /// 内容完全展开时的高度;首次布局后由帧后回调量出并缓存。
  double _fullHeight = 0;

  @override
  void initState() {
    super.initState();
    _lastFactor = widget.open ? 1 : 0;
    if (widget.open) _fullHeight = -1;
  }

  /// 动画每帧(布局之前):按进度差 × 完整高度算增量。完整高度还没量出来
  /// 时跳过 —— 第一次布局后由 [_measure] 接上,损失只在第一帧。
  void _emitDelta() {
    final callback = widget.onSizeDelta;
    if (callback == null || !mounted) return;
    final factor = _size.value;
    final height = _fullHeight;
    if (height > 0) {
      final delta = (factor - _lastFactor) * height;
      if (delta.abs() > 0.01) callback(delta);
    }
    _lastFactor = factor;
  }

  /// 量内容完全展开时的高度:动画到位(completed)后 SizeTransition 的
  /// 高度就是完整高度;取本 State 的 RenderBox(它的孩子就是内容)。
  void _measure() {
    if (!mounted) return;
    final box = context.findRenderObject();
    if (box is RenderBox && box.hasSize) _fullHeight = box.size.height;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _controller.duration = AppMotion.of(context, widget.duration);
  }

  @override
  void didUpdateWidget(ExpandReveal oldWidget) {
    super.didUpdateWidget(oldWidget);
    _controller.duration = AppMotion.of(context, widget.duration);
    if (widget.open != oldWidget.open) {
      if (widget.open) {
        if (_controller.isDismissed) _lastFactor = 0;
        _controller.forward();
      } else {
        _controller.reverse();
      }
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.open && _controller.isDismissed) {
      return const SizedBox.shrink();
    }
    // 动画到顶后量一次完整高度,之后的补偿按它折算。
    if (_controller.isCompleted) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _measure());
    }
    // SizeTransition 内部用 Align 摆放子组件,横向约束会被放松;这里把
    // 宽度钉回父级的宽度,内容不会缩成一团居中。
    return LayoutBuilder(
      builder: (context, constraints) {
        Widget child = FadeTransition(opacity: _fade, child: widget.child);
        if (constraints.hasBoundedWidth) {
          child = SizedBox(width: constraints.maxWidth, child: child);
        }
        return SizeTransition(sizeFactor: _size, alignment: AlignmentDirectional.topStart, child: child);
      },
    );
  }
}
