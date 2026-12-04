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
/// 传 [onSizeDelta] 时,每帧布局后回调内容高度相对上一帧的增量(展开为
/// 正、收起为负):列表里用它在「往上长」的段里补回滚动位置,视口顶那行
/// 不被顶走。回调量的是真实渲染高度,关闭动画(单帧到位)与逐帧动画一致。
///
/// 传 [animate] 为 false 时,展开/收起都一步到位、不逐帧播放:给「用户
/// 看不见的地方」的收起用(比如滚出视口后自动收起)。观众不在场,动画
/// 只会在块短暂滚回视口时露出中间态 —— 收起动画在屏外跑的那两百毫秒里
/// 一次跟随滚动把块带回屏幕,看到的就是半高的过渡帧;一步到位则任何时候
/// 滚回来看到的都是终态。
class ExpandReveal extends StatefulWidget {
  const ExpandReveal({
    super.key,
    required this.open,
    required this.child,
    this.duration = AppMotion.collapse,
    this.curve = AppMotion.collapseCurve,
    this.onSizeDelta,
    this.animate = true,
  });

  final bool open;
  final Widget child;
  final Duration duration;

  /// 高度的缓动;要和别处同时动的东西(比如输入条上的胶囊)同步时换掉。
  final Curve curve;

  /// 每帧布局后回调高度增量;不传则完全不参与补偿。
  final ValueChanged<double>? onSizeDelta;

  /// 展开/收起是否逐帧播放;false 一步到位。给屏外触发的收起用。
  final bool animate;

  @override
  State<ExpandReveal> createState() => _ExpandRevealState();
}

class _ExpandRevealState extends State<ExpandReveal> with SingleTickerProviderStateMixin {
  late final AnimationController _controller =
      AnimationController(vsync: this, duration: widget.duration, value: widget.open ? 1 : 0)
        ..addStatusListener((status) {
          if (status == AnimationStatus.dismissed && mounted) setState(() {});
        });

  // 展开/收起的高度缓动(收起是展开缓动的倒放)。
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

  /// 上一帧量到的内容高度。补偿按相邻两帧的真实高度差给出:展开为正、
  /// 收起为负。不用「进度×预量高度」——那种算法在动画首帧量不到完整
  /// 高度,关闭动画时整段补偿都不发,视口顶那行会被展开的内容顶走。
  double _lastMeasuredHeight = 0;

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
      if (!widget.animate) {
        // 观众不在场:直接摆到终态。高度差由下一帧的量高一次性交给补偿
        // 回调,几何与逐帧动画一致。
        _controller.value = widget.open ? 1 : 0;
        if (mounted) setState(() {});
      } else if (widget.open) {
        _controller.forward();
      } else {
        _controller.reverse();
      }
    }
  }

  /// 每帧布局后量一次内容真实高度,把本帧增量交给补偿回调。量的是渲染
  /// 结果,所以关闭动画(单帧到位)、动画中、完成后三条路径走同一套逻辑。
  void _measureAndCompensate() {
    if (!mounted || widget.onSizeDelta == null) return;
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.hasSize) return;
    final height = box.size.height;
    final delta = height - _lastMeasuredHeight;
    _lastMeasuredHeight = height;
    if (delta.abs() > 0.01) widget.onSizeDelta!(delta);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.onSizeDelta != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _measureAndCompensate());
    }
    if (!widget.open && _controller.isDismissed) {
      return const SizedBox.shrink();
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
