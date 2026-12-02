// SPDX-FileCopyrightText: 2026 CikeSeven
// SPDX-License-Identifier: MIT
// See THIRD_PARTY_NOTICES.md.

import 'dart:async';
import 'dart:math' as math;

import 'package:dsh_client/dsh_client.dart' show CotTranslationLimits;
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../l10n/l10n.dart';
import '../../../state/chat_expand.dart';
import '../../../state/cot_translation_state.dart';
import '../../../state/sessions_state.dart';
import '../../../state/settings_state.dart';
import '../../../state/thinking_fullscreen_state.dart';
import '../../common/expand_reveal.dart';
import '../../common/overscroll_forwarder.dart';
import '../../common/pressable.dart';
import '../../common/scroll_hold.dart';
import '../../common/smooth_size.dart';
import '../../common/think_glyph.dart';
import '../../engine_settings/engine_settings_page.dart' show openSettingsPage;
import '../../fx/orbs/thinking_orb.dart';
import '../../theme/app_icons.dart';
import '../../theme/theme.dart';
import '../render/markdown_body.dart';
import '../thinking_fullscreen_page.dart';
import '../viewport_expand_intent.dart';
import '../viewport_pinned_scope.dart';
import 'stream_pacer.dart';
import 'stream_row.dart';

/// 思考过程:**和工具行同一套解剖的一行**。
///
/// ```
/// ⚛ 思考中                                  ⌄   ← 轨道在转,下面是实时窗口
/// │ 正在写的一段话,自然折行,一行接一行往上走     ← 最多三行,只跟最新的字
/// ⚛ 思考 · 用户想把工具调用折叠起来…          ⌄   ← 结束后收起:预览全文首行
/// │ 全文(次级排版)
/// ```
///
/// 流式思考时下面是一段**最多三行的连续文字**:跟着最新写出来的字走,写满
/// 一行就轻轻往上滑一行,高度固定,列表不会因为思考长了几行而跳。点这一行
/// 展开全文,再点收回三行;一轮结束后手动展开的全文也自动收回去。
///
/// 实时窗口和全文**共用同一个槽**:同一时刻只有一块内容,切换时不会一段
/// 淡出、一段淡入地叠在一起。
///
/// 图形块是品牌蓝(思考是 DeepSeek 的品牌时刻),其余都是过程行的次级色。
///
/// 收起时的行内预览照官方 Web:完成后取全文第一行,都去掉 `**`。展开是
/// 次级排版的 Markdown。
///
/// 引擎开着「思考过程机器翻译」插件时,展开的全文上方多一颗「翻译」:
/// 译文就地替换原文,随时「查看原文」切回去(官方 cot-translation 的行为)。
/// DeepSeek 品牌蓝(与鲸尾同色)。
const _brandBlue = Color(0xFF4D6BFE);

class ThinkingPill extends StatefulWidget {
  const ThinkingPill({
    super.key,
    required this.reasoning,
    this.active = false,
    this.streaming = false,
    this.growIn = false,
    this.meta,
    this.blockId,
    this.sessionId,
    this.messageSeq,
  });

  final String reasoning;

  /// 逐块标识:全屏查看用它存取块内滚动位置与当前显示文本。未传(酒馆等场景)
  /// 时全屏入口不出现,行为与从前一致。
  final String? blockId;

  /// 会话与消息 seq:跳回未读时按它判断展开请求是否指向本思考块。
  final String? sessionId;
  final int? messageSeq;

  /// Shown after the label, as a role-play shows how long it has thought.
  final Widget? meta;

  /// 模型此刻还在思考(流式中且正文还没开始)。
  final bool active;

  /// 这条回复还在流式输出:一轮(streaming 结束)时把展开的全文收回去。
  final bool streaming;

  /// 接在等待的三个点后面出现:三行实时窗口从 0 长出来,而不是一帧多出来 ——
  /// 这一行的高度三个点已经占好了,窗口没法提前占。
  final bool growIn;

  @override
  State<ThinkingPill> createState() => _ThinkingPillState();
}

/// 收起时的一行预览(官方 ReasoningRow 的规则):全文第一行,去掉 `**`。
String thinkingPreview(String text) => _firstLine(text).replaceAll('**', '').trim();

String _firstLine(String text) {
  final trimmed = text.trimLeft();
  final newline = trimmed.indexOf('\n');
  return newline == -1 ? trimmed : trimmed.substring(0, newline);
}

class _ThinkingPillState extends State<ThinkingPill> {
  bool _expanded = false;

  /// fold 时思考行的 key 会被加上 `#r` 后缀,块因此销毁重建。展开态存在公共
  /// 状态层,用去掉后缀的稳定标识读写,重建后按它读回。
  String? get _stableBlockId {
    final id = widget.blockId;
    if (id == null) return null;
    const suffix = '#r';
    return id.endsWith(suffix) ? id.substring(0, id.length - suffix.length) : id;
  }

  /// 每个 State 实例只从公共状态层读回一次展开态(第一次依赖解析时)。
  bool _expandedRestored = false;

  /// 轮末用户正展开阅读而推迟的收起;回到底部后补收,清楚标记为幂等。
  bool _deferredClose = false;

  /// 广播的贴底状态源:回底(false→true)触发[补全推迟的收起]。没有这层
  /// scope 时为 null,轮末行为照旧。
  ValueNotifier<bool>? _pinnedNotifier;

  /// 点开意图的写入口:展开那一刻把「点开前外层是否贴底 + 是否流式」交给
  /// 列表,由它决定跟随还是锚定。没有这层 scope 时为 null,列表维持原行为。
  ValueNotifier<ExpandIntentEvent?>? _intentNotifier;

  /// 点开那一刻外层是否贴底的快照。展开增高期间,行变高会触发几何重算,
  /// 把实时的贴底状态从 true 翻成 false;补偿判断要用的不是这个翻转后的
  /// 值,而是点开瞬间用户真实的意图:点开前贴底(流式跟新内容、或非流式
  /// 保持贴底)不做高度补偿,否则会把视口从底部拽走;点开前离底才补,让
  /// 视口顶那行不动。
  bool _outerPinnedBefore = true;

  /// 点开时锁定的「本次展开是否跟随列表追底」判据。展开期间 widget.streaming
  /// 可能因一轮结束从 true 翻成 false,而列表侧 _applyMetrics 消费的是点开
  /// 那一刻的 intent(streaming && pinnedBefore),补偿的跳过条件必须用同一份
  /// 快照,否则一轮结束的收起会把判据突变、把视口拽走。
  bool _followOnExpand = false;

  /// 展开全文的块内滚动位置。全屏查看进出时在这里存取 offset,块重建也不丢;
  /// 展开态贴底跟随与回顶箭头也共用它。
  final _scrollController = ScrollController(keepScrollOffset: false);

  /// 块内滚动超过一屏时回顶箭头是否显示。滚动监听里点状态,不足一屏时
  /// maxScrollExtent 为 0、恒为 false。
  final _showJump = ValueNotifier<bool>(false);

  /// 贴底判定的容差:离底不超过这个距离就算贴着底。和主对话流的 _atBottom
  /// 同量级,容忍滚动位置的亚像素误差。
  static const _followSlop = 24.0;

  /// 全屏查看页正开着:期间冻结思考完成时的收起,退出后恢复展开态与块内位置。
  bool _frozen = false;

  /// 读写全屏临时状态的容器。golden 测试没有 ProviderScope 时为 null,
  /// 全屏入口不出现,行为不变。
  ProviderContainer? _container;

  /// 跳回未读的展开请求订阅。无 ProviderScope 时为 null,行为不变。
  ProviderSubscription<ChatExpandRequest?>? _expandSub;
  ProviderContainer? _expandContainer;

  /// 已经处理过的展开请求序号；避免手动收起后因重建被同一请求再次展开。
  int _lastHandledExpandSerial = 0;

  /// 若请求指向本思考块且未处理过,展开露出内容。
  void _maybeExpandForRequest(ChatExpandRequest? request) {
    final seq = widget.messageSeq;
    final sessionId = widget.sessionId;
    if (request == null || seq == null || sessionId == null) return;
    if (request.serial <= _lastHandledExpandSerial) return;
    if (!request.matches(sessionId, seq)) return;
    _lastHandledExpandSerial = request.serial;
    if (!_expanded) _toggleExpanded();
  }

  /// 设置项:展开的思考块滚出可见视口后是否把展开态写回 false。关时不挂
  /// 外层滚动监听,行为与引入本项前一致。
  bool _offscreenCollapseEnabled = false;

  /// 外层对话列表的滚动位置。开启时从这里监听滚动并判定本块可见性;取法与
  /// OverscrollForwarder 相同(pill 的 context 在内层滚动之上,拿到的是外层)。
  ScrollPosition? _outerPosition;

  /// 一帧内至多排一次可见性复查:滚动每帧触发监听,复查在 frame 后统一做。
  bool _offscreenCheckScheduled = false;

  /// Reasoning can grow while all four inputs to the header stay the same.
  (bool, bool, String, Widget?)? _headerInputs;
  late Widget _header;

  /// 收起动画期间还要画的那块内容:收起时它已经不该在树上了,但高度收回
  /// 去的过程里得先留着,不能啪地消失留下一块空白。
  Widget? _body;

  /// 译文与"看译文还是原文":收起再展开也还在。
  final _translation = _TranslationHolder();

  /// 第一帧窗口先关着,下一帧打开,[ExpandReveal] 才有得展开。
  late bool _windowHeld = widget.growIn;

  /// 点开时块内是否贴着底:切到限高内滚容器**之前**取(容器的 controller
  /// 重新挂载、位置归零,切完再取就是顶部了)。流式时展开后按它决定要不要
  /// 跳到块内末尾接着跟。
  bool _blockPinnedBefore = false;

  /// 用户已在块内手动上滑离开贴底:此后流式增量不再把块内视口拽回末尾,
  /// 直到用户自己回到底部。对应外层列表的 _pinned/_held 语义 —— 手动
  /// 脱底的意图优先于自动跟随。点开(重新展开)与回到底部时清除。
  bool _blockDetached = false;

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onBlockScroll);
    if (!_windowHeld) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) setState(() => _windowHeld = false);
    });
  }

  /// 块内滚动位置变了:滚过一整屏(块内可视高度)才亮回顶箭头。内容不足一屏
  /// 时 maxScrollExtent 为 0、pixels 恒 0,这里自然为 false,箭头不出现。
  void _onBlockScroll() {
    if (!_scrollController.hasClients) return;
    final position = _scrollController.position;
    final show = position.viewportDimension > 0 && position.pixels >= position.viewportDimension;
    if (_showJump.value != show) _showJump.value = show;
    // 用户滚回贴底:解除手动脱底,流式增量恢复把视口带向末尾。这里只读
    // 位置,不追底 —— 追底仍由增量到达时的一处判定统一负责。
    if (_blockDetached && position.maxScrollExtent - position.pixels <= _followSlop) {
      _blockDetached = false;
    }
  }

  /// 块内的滚动通知:手势证据在这里。块内是正常布局(非 center 反向段):朝偏移零点滚 = 看上文,对应
  /// ScrollDirection.reverse,与外层 center 布局下 forward 表达「往回看」
  /// 相反 —— 外层历史段 growthDirection 是 reverse,像素正方向就是朝历史,
  /// 块内像素正方向是朝新内容,同一次「回看」手势在两层的方向枚举相反。
  /// 只有真实手势(UserScrollNotification)登记,惯性(ballistic)与程序自己
  /// 的追底 jumpTo 都不算。登记本身不改滚动位置,只让后续流式增量的追底
  /// 判定尊重这次手势(见 didUpdateWidget 里的统一判定)。
  bool _onBlockScrollNotification(ScrollNotification n) {
    if (n is UserScrollNotification && n.direction == ScrollDirection.reverse) {
      _blockDetached = true;
    }
    return false;
  }

  /// 外层对话列表滚动了:帧后统一复查本块是否滚出可见视口。滚动回调每帧多次,
  /// 复查合并到 postFrame 一次;不展开或全屏冻结时直接跳过,零额外开销。
  void _onOuterScroll() {
    if (!_offscreenCollapseEnabled || !_expanded || _frozen || _offscreenCheckScheduled) return;
    _offscreenCheckScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _offscreenCheckScheduled = false;
      if (!mounted || !_offscreenCollapseEnabled || !_expanded || _frozen) return;
      _collapseIfOffscreen();
    });
  }

  /// 本块当前是否**完全**在外层滚动视口之外(与 [_collapseIfOffscreen] 同一
  /// 判定,抽出来给补偿门复用)。
  bool _blockFullyOffscreen() {
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.hasSize || !box.attached) return false;
    RenderBox? viewport;
    RenderObject? node = box.parent;
    while (node != null) {
      final RenderBox? boxNode = node is RenderBox ? node : null;
      if (boxNode != null && node is RenderAbstractViewport) viewport = boxNode;
      node = node.parent;
    }
    if (viewport == null) return false;
    final top = box.localToGlobal(Offset.zero, ancestor: viewport).dy;
    return top + box.size.height <= 0 || top >= viewport.size.height;
  }

  /// 用 RenderBox 在外层视口里的位置判断本块是否**完全**滚出可见区域:下沿越过
  /// 视口顶、或上沿越过视口底。fold 后块仍在视口内时不成立,不误伤跨 fold 展开态。
  /// 取本块往上最顶层的滚动视口作参照:块内 SingleChildScrollView 也是
  /// RenderAbstractViewport,RenderAbstractViewport.of 会先撞上它,故沿 parent
  /// 链记录最后一个;外层无论是 CustomScrollView 还是 SingleChildScrollView 都成立。
  ///
  /// 触发的收起**一步到位**、不播逐帧动画:观众不在场,收起动画跑的那段
  /// 时间里一次外层跟随/补偿滚动把块带回视口,看到的就是半高的过渡帧
  /// (「收缩那一刻在屏外会跳出动画,然后再恢复正常」)。瞬时收起后无论
  /// 何时滚回来,看到的都是终态的摘要行。
  void _collapseIfOffscreen() {
    if (_blockFullyOffscreen()) _collapseByOffscreen();
  }

  /// 屏外自动收起:直接进收起终态,跳过逐帧动画(见 [_collapseIfOffscreen])。
  void _collapseByOffscreen() {
    setState(() => _expanded = false);
    _collapseInstantly = true;
    _rememberExpanded(false);
    _deferredClose = false;
  }

  /// 本次收起是否为屏外触发的瞬时收起:build 时交给 [ExpandReveal.animate],
  /// 消费一次即清。
  bool _collapseInstantly = false;

  @override
  void didUpdateWidget(ThinkingPill oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 一轮结束:过程收进摘要。用户亲手展开的全文不在这一刻硬收 —— 他可能
    // 正在读。记为推迟,回到底部后再看该不该补收(见 [_onPinnedChanged])。
    // 收起态本来就没东西可收,幂等跳过。贴底/离底不在这里判定:离底时视口
    // 零位移由外层 _FollowPhysics 的闸负责,与块类型无关。
    if (oldWidget.streaming && !widget.streaming && _expanded && !_frozen) {
      _deferredClose = true;
    }
    // 全屏页开着且原文继续增长:把当前显示文本推给全屏页,让它跟着更新;
    // 文本没变就不通知,滚动位置不受影响。
    if (_frozen && widget.reasoning != oldWidget.reasoning) {
      final id = widget.blockId;
      final container = _container;
      if (id != null && container != null) {
        container.read(thinkingFullscreenProvider.notifier).publish(id, _displayText(), _displayTranslated());
      }
    }
    // 展开态 + 流式原文增长:内容变高**之前**记下是否贴底,变高后 postFrame 追到新末尾。
    // 判定必须在这里做——layout 后 maxScrollExtent 变大,事后比会把"用户上翻看历史"
    // 误判成贴底而把视口拽回底部。用与外层主对话流 _atBottom 同量级的容差。
    // 两个例外都不追:用户已手动上滑脱底(手动意图优先,回到底部才恢复跟随);
    // 手势/惯性还在进行(此刻 jumpTo 会打断拖动,把用户拽走 —— 脱底判据
    // 由手势自己的落点决定,增量到达只负责"贴着时"带上新末尾)。
    if (_expanded && widget.reasoning != oldWidget.reasoning) {
      final position = _scrollController.hasClients ? _scrollController.position : null;
      final pinned = position == null ||
          (!_blockDetached &&
              !position.isScrollingNotifier.value &&
              position.maxScrollExtent - position.pixels <= _followSlop);
      if (pinned) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || !_scrollController.hasClients) return;
          _scrollController.jumpTo(_scrollController.position.maxScrollExtent);
        });
      }
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // 全屏临时状态的容器:没有 ProviderScope 时为 null。这里只取一次,
    // 供正文发布显示文本与打开全屏页用。
    try {
      _container = ProviderScope.containerOf(context, listen: false);
    } on StateError {
      _container = null;
    }
    // 跳回未读时若目标消息是本思考块,展开露出内容。这里手动订阅已有的
    // container,不改成 ConsumerWidget —— 没有 ProviderScope 的场景照旧工作。
    final expandContainer = _container;
    if (!identical(expandContainer, _expandContainer)) {
      _expandSub?.close();
      _expandContainer = expandContainer;
      _expandSub = expandContainer?.listen<ChatExpandRequest?>(chatExpandProvider, (previous, request) {
        _maybeExpandForRequest(request);
      });
      // 折叠块刚展开时才进入树的思考块：主动读一次当前请求，不漏掉广播。
      if (expandContainer != null) _maybeExpandForRequest(expandContainer.read(chatExpandProvider));
    }
    // 首次依赖解析时读回公共状态层的展开态。fold 销毁重建后的新 State 会
    // 重新走到这里,按稳定标识读回之前存的展开态,不被整轮收起打断。
    if (!_expandedRestored) {
      _expandedRestored = true;
      final id = _stableBlockId;
      final container = _container;
      if (id != null && container != null && container.read(thinkingFullscreenProvider).isExpanded(id)) {
        _expanded = true;
      }
    }
    // 滚出视口自动收缩:默认关时完全不挂外层滚动监听,行为与引入本项前一致。
    // 开时监听外层列表滚动,帧后复查本块可见性。这里不建立对开关的重建依赖,
    // 只读一次;设置项改动时用户已离开聊天页,回来重建后生效。
    final container = _container;
    final enabled =
        container != null && container.read(settingsProvider.select((s) => s.collapseThinkingOffscreen));
    final outer = enabled ? Scrollable.maybeOf(context)?.position : null;
    if (!identical(outer, _outerPosition) || enabled != _offscreenCollapseEnabled) {
      _outerPosition?.removeListener(_onOuterScroll);
      _outerPosition = outer;
      _offscreenCollapseEnabled = enabled;
      outer?.addListener(_onOuterScroll);
    }
    // 只取广播源、不建立重建依赖:贴底翻转很频繁,靠监听器定点通知即可,
    // 静止的展开块不因此重建。
    final scope =
        context.getElementForInheritedWidgetOfExactType<ChatViewportPinned>()?.widget as ChatViewportPinned?;
    final notifier = scope?.notifier;
    if (!identical(notifier, _pinnedNotifier)) {
      _pinnedNotifier?.removeListener(_onPinnedChanged);
      _pinnedNotifier = notifier;
      _pinnedNotifier?.addListener(_onPinnedChanged);
    }
    // 点开意图的写入口,同上只取源、不建重建依赖:只在点开那一刻写一次。
    // InheritedNotifier 的 notifier 在泛型子类上声明,须取到具体类型再读。
    final intentScope =
        context.getElementForInheritedWidgetOfExactType<ChatExpandIntent>()?.widget;
    _intentNotifier = intentScope is ChatExpandIntent ? intentScope.notifier : null;
  }

  /// 回到底部(false→true)复查点:把推迟的收起归一。仍在展开说明用户在读,
  /// 继续推迟,等展开态消失;已收起则标记清掉(幂等,块已是收起态无需重建)。
  void _onPinnedChanged() {
    if (!(_pinnedNotifier?.value ?? true)) return;
    if (!_deferredClose || _expanded) return;
    _deferredClose = false;
  }

  /// 把展开态写回公共状态层:fold 销毁重建后按稳定标识读回。
  void _rememberExpanded(bool value) {
    final id = _stableBlockId;
    final container = _container;
    if (id == null || container == null) return;
    container.read(thinkingFullscreenProvider.notifier).setExpanded(id, value);
  }

  /// 用户点头部或正文手动切换展开态。手动收起也算完成了推迟的收起。
  void _toggleExpanded() {
    final next = !_expanded;
    if (next) {
      // 点开那一刻取两份快照,都在任何高度变化之前:
      // - 外层贴底状态:手势只动了点按,还没碰滚动,此刻读到的就是用户的
      //   真实意图(贴底想跟新内容 / 离底正在读历史)。无广播源(golden、
      //   酒馆)按贴底算,列表维持原行为。
      // - 块内贴底状态:此刻限高容器还没切进去,controller 还带着旧位置;
      //   切完 keepScrollOffset:false 会把位置归零,再取就是顶部了。
      _outerPinnedBefore = _pinnedNotifier?.value ?? true;
      // 锁定本次展开的追底判据:和写进 intent 的 streaming 一致,整个展开—
      // 收起周期不再随 widget.streaming 变化而突变。
      _followOnExpand = widget.streaming && _outerPinnedBefore;
      _intentNotifier?.value = ExpandIntentEvent(_outerPinnedBefore, widget.streaming);
      final position = _scrollController.hasClients ? _scrollController.position : null;
      _blockPinnedBefore = position == null || position.maxScrollExtent - position.pixels <= _followSlop;
    }
    // 重新点开是一次新的跟随会话:之前的手动脱底不再延续(块内位置归零、
    // 从头看),流式时按点开那一刻的块内贴底状态决定是否追到末尾。
    if (next) _blockDetached = false;
    setState(() => _expanded = next);
    _rememberExpanded(next);
    if (!next) _deferredClose = false;
    if (next && widget.streaming && _blockPinnedBefore) {
      // 流式且块内原来贴着底:限高容器挂载、首帧布局后跳到末尾接着跟。
      // 不是流式就没有新内容可跟,从顶部看;块内上滚过则保持用户的位置。
      // 点开那一刻手势没在拖动,这里不设 _blockDetached;展开后的跟随
      // 由增量到达时的统一判定接管,手动上滑立即生效。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_scrollController.hasClients) return;
        _scrollController.jumpTo(_scrollController.position.maxScrollExtent);
      });
    }
  }

  /// 点正文收起:同手动收起,顺带归一推迟标记。
  void _collapseExpanded() {
    setState(() => _expanded = false);
    _rememberExpanded(false);
    _deferredClose = false;
  }

  @override
  void dispose() {
    _pinnedNotifier?.removeListener(_onPinnedChanged);
    _expandSub?.close();
    _outerPosition?.removeListener(_onOuterScroll);
    _outerPosition = null;
    _scrollController.removeListener(_onBlockScroll);
    _scrollController.dispose();
    _showJump.dispose();
    _translation.dispose();
    super.dispose();
  }

  /// 展开区当前显示的正文:译文开着且没失败时是译文,否则原文。
  String _displayText() {
    final controller = _translation.controller;
    return _translation.showTranslation && controller != null && !controller.failed
        ? controller.text.trim()
        : widget.reasoning.trim();
  }

  bool _displayTranslated() {
    final controller = _translation.controller;
    return _translation.showTranslation && controller != null && !controller.failed;
  }

  /// 打开全屏查看:记下块内位置和当前显示文本,期间冻结思考完成时的收起;
  /// 退出后按返回的位置恢复块内滚动,并解冻。
  Future<void> _openFullscreen() async {
    final container = _container;
    final id = widget.blockId;
    if (container == null || id == null || !mounted) return;
    final notifier = container.read(thinkingFullscreenProvider.notifier);
    final text = _displayText();
    final translated = _displayTranslated();
    final offset = _scrollController.hasClients ? _scrollController.offset : 0.0;
    notifier
      ..publish(id, text, translated)
      ..remember(id, offset);
    setState(() => _frozen = true);
    await Navigator.of(context).push<void>(
      ThinkingFullscreenPage.route(
        blockId: id,
        title: context.l10n.chatThinking,
        initialText: text,
        initialOffset: offset,
      ),
    );
    if (!mounted) return;
    setState(() => _frozen = false);
    // 全屏页滚动时把位置写回 provider,这里统一读回:顶部返回键和系统返回键
    // 走同一条路径,块若在此期间被重建也能按标识恢复。
    final returned = container.read(thinkingFullscreenProvider).offsetOf(id);
    if (returned == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollController.hasClients) return;
      _scrollController.jumpTo(returned.clamp(0.0, _scrollController.position.maxScrollExtent));
    });
  }

  Widget _buildHeader(BuildContext context, String preview) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    // 深色底上品牌蓝提一档亮度,图形才不发闷。
    final brand = dark ? Color.lerp(_brandBlue, Colors.white, 0.3)! : _brandBlue;
    final active = widget.active;
    final detail = StreamRow.detail(context);

    final header = Row(
      children: [
        SizedBox.square(
          dimension: StreamRow.lead,
          child: DecoratedBox(
            decoration: ShapeDecoration(
              color: brand.withValues(alpha: dark ? 0.18 : 0.10),
              shape: Squircle.border(StreamRow.lead * 0.32),
            ),
            child: Center(
              // 思考中是一颗慢慢变形的点阵小光球(Libraries.dev 思考光球),想完换回静止的图形
              // (和标签一样直接换,不叠着淡入淡出)。
              child: active
                  ? ThinkingOrb(state: OrbState.breathing, size: OrbSize.px20, displaySize: 18, ink: OrbInk.tint(brand))
                  : ThinkGlyph(size: 15, color: brand),
            ),
          ),
        ),
        const SizedBox(width: StreamRow.gap),
        // 标签直接换字,不做淡入淡出:两个词叠在同一个位置上闪一下更乱。
        ThinkingLabel(active ? l10n.chatThinkingActive : l10n.chatThinking, active: active),
        ?widget.meta,
        if (preview.isNotEmpty) ...[
          const StreamDot(),
          Expanded(
            child: ShaderMask(
              blendMode: BlendMode.dstIn,
              shaderCallback: (rect) => LinearGradient(
                colors: const [Colors.black, Colors.transparent],
                stops: [((rect.width - 40) / rect.width).clamp(0.0, 1.0), 1],
              ).createShader(rect),
              child: Text(preview, maxLines: 1, softWrap: false, overflow: TextOverflow.clip, style: detail),
            ),
          ),
        ] else
          const Spacer(),
        const SizedBox(width: 4),
        if (_expanded && widget.blockId != null && _container != null)
          Semantics(
            button: true,
            label: l10n.activityStepFullScreen,
            child: GestureDetector(
              onTap: _openFullscreen,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6),
                child: Icon(AppIcons.openExternal, size: 16, color: DshColors.of(context).textTertiary),
              ),
            ),
          ),
        StreamChevron(open: _expanded),
      ],
    );

    return Semantics(
      button: true,
      expanded: _expanded,
      child: StreamRowFrame(onTap: _toggleExpanded, child: header),
    );
  }

  @override
  Widget build(BuildContext context) {
    final active = widget.active;
    final open = active || _expanded;
    final preview = open ? '' : thinkingPreview(widget.reasoning);
    final heading = (active, _expanded, preview, widget.meta);
    if (heading != _headerInputs) {
      _headerInputs = heading;
      _header = Builder(builder: (context) => _buildHeader(context, preview));
    }

    Widget reasoningBody() {
      if (!_expanded) return ThinkingTicker(text: widget.reasoning);
      // 展开后,点正文本身和点头部一样收起。只在展开态挂这层手势:实时窗口
      // 还要能长按选字/随列表滚动,不该多一个点击目标。
      return _hasProviderScope(context)
          ? _TranslatableReasoning(
              text: widget.reasoning.trim(),
              active: active,
              holder: _translation,
              onBodyTap: _collapseExpanded,
            )
          : _CollapsibleReasoningBody(
              onCollapse: _collapseExpanded,
              child: MarkdownBody(text: widget.reasoning.trim(), streaming: active, secondary: true, selectable: false),
            );
    }

    // 实时窗口和展开的全文共用同一个槽:同一时刻只画一块内容。两块各自
    // 做动画会一段淡出、一段淡入,两段文字叠在一起闪。
    if (open) {
      _body = SmoothSize(
        // 流式思考的块高按行瞬长。高度再做一次动画会和文字上滑、列表追底叠在
        // 一起 —— 文字越快，看起来越像在上下抖。展开全文、收起时才要动画。
        duration: active && !_expanded ? Duration.zero : AppMotion.of(context, AppMotion.quick),
        alignment: AlignmentDirectional.topCenter,
        child: StreamThread(
          child: Padding(
            padding: const EdgeInsets.only(top: 4, bottom: 8),
            // 展开全文限高、内部可滚:再长的思考也不把视口撑爆。只夹展开态,
            // 实时窗口照旧按行瞬长、不做限高(那一段本来就越短越清楚)。
            // NotificationListener 提供手势证据:只有真实手指拖动(direction
            // forward = 往回看)才登记手动脱底,程序自己的追底 jumpTo 不算。
            child: _expanded
                ? NotificationListener<ScrollNotification>(
                    onNotification: _onBlockScrollNotification,
                    child: _ScrollCapped(
                      controller: _scrollController,
                      showJump: _showJump,
                      onJumpToTop: () {
                        final duration = AppMotion.of(context, AppMotion.quick);
                        if (duration == Duration.zero) {
                          _scrollController.jumpTo(0);
                        } else {
                          _scrollController.animateTo(0, duration: duration, curve: AppMotion.std);
                        }
                      },
                      child: reasoningBody(),
                    ),
                  )
                : reasoningBody(),
          ),
        ),
      );
    }

    // 屏外收起判据消费点见下方 ExpandReveal 调用:animate 与补偿由
    // _collapseInstantly 一次决定。
    final instant = _collapseInstantly;
    _collapseInstantly = false;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        _header,
        // 一个槽:思考中是实时窗口,点开换成全文,一轮结束收起。展开/收起
        // 的每一帧把高度增量报给外层,视口顶那行不被顶走/挤走(reverse 段)。
        // 唯一的例外是「流式且点开前贴底」:那条展开想跟着新内容走,列表会
        // 追到新底,把增量从滚动位置里扣掉反而把视口拽离底。非流式贴底点开
        // 没有新内容可跟,展开把 reverse 段撑高(抬升坐标系随之撤销),必须
        // 补偿,否则用户正在看的行被顶走。跳过条件用点开时锁定的
        // _followOnExpand,和列表 _applyMetrics 消费的同一次 intent 判据
        // (streaming && pinnedBefore)严格一致;用实时 widget.streaming 会在
        // 展开期间一轮结束时从 true 翻成 false,判据突变把视口拽离底。
        // 屏外触发的收起不播动画(animate:false,见 _collapseByOffscreen),
        // 一步到位,消除滚回视口时露出的半高过渡帧;同时关掉补偿(reverse
        // 段以 center 侧为锚,块完全屏外时它的收缩不挪任何可见行,把增量
        // 从滚动位置里扣掉反而把整屏可见内容硬挪一个块高)。标志按次消费:
        // 这次 build 交出去就清掉,后续手动收起仍走逐帧动画和补偿。
        ExpandReveal(
          open: open && !_windowHeld,
          animate: !instant,
          onSizeDelta: (delta) {
            if (_followOnExpand) return;
            if (instant) return;
            holdReversedSliver(context, delta);
          },
          child: _body ?? const SizedBox.shrink(),
        ),
      ],
    );
  }
}

/// 展开全文的限高内滚:超过约半屏就在块内滚;块内滚到头后继续拖,未消费的
/// 纵向越界增量交给外层列表(OverscrollForwarder)。只夹展开态,实时窗口不经过这里。
class _ScrollCapped extends StatelessWidget {
  const _ScrollCapped({
    required this.controller,
    required this.showJump,
    required this.onJumpToTop,
    required this.child,
  });

  final ScrollController controller;
  final ValueListenable<bool> showJump;
  final VoidCallback onJumpToTop;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final maxHeight = MediaQuery.sizeOf(context).height * 0.5;
    final l10n = context.l10n;
    final theme = Theme.of(context);
    return Stack(
      // 把父级宽度约束原样传给滚动视图,避免 Stack 默认的 loose 约束让它
      // shrink-wrap、把正文推离文本列。
      fit: StackFit.passthrough,
      alignment: AlignmentDirectional.topStart,
      children: [
        // 滚动视图作为唯一的 sizing child 决定限高块尺寸,默认 topLeft 对齐,
        // 正文仍从文本列起始;回顶箭头用 Positioned 叠放,不参与 sizing。
        ConstrainedBox(
          constraints: BoxConstraints(maxHeight: maxHeight),
          child: OverscrollForwarder(
            child: SingleChildScrollView(
              controller: controller,
              padding: const EdgeInsets.only(right: 2),
              child: child,
            ),
          ),
        ),
        Positioned(
          right: 4,
          bottom: 4,
          child: ValueListenableBuilder<bool>(
            valueListenable: showJump,
            builder: (context, show, _) {
              if (!show) return const SizedBox.shrink();
              return Semantics(
                button: true,
                label: l10n.chatOutputToStart,
                excludeSemantics: true,
                onTap: onJumpToTop,
                child: GlassSurface(
                  tier: GlassTier.chrome,
                  blur: false,
                  circle: true,
                  onTap: onJumpToTop,
                  child: Padding(
                    padding: const EdgeInsets.all(10),
                    child: Icon(AppIcons.scrollToTop, size: 18, color: theme.colorScheme.onSurface),
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}

/// 思考行的标签。思考中一道亮度慢慢扫过文字:只在标签的灰和正文的深之间走,
/// 不换颜色、不位移。
///
/// 节奏照 OpenAI 公开的 Codex 说明(和它的桌面端一致):开始思考 [lead] 后第一次,
/// 每次扫 [sweep],每 [period] 一次。其余时间控制器是停的,标签不重绘,也不挂
/// [ShaderMask]。屏幕上同一时刻只扫一条:后开始思考的那条接过去。系统关了动画
/// 就是静止的字。
///
/// 一起动的还有转圈的图形和滚动的实时窗口。三样同时抢眼就廉价了:窗口是信息,
/// 不能动它;这道扫光是这一行的主角;图形退一步,转得很慢(见 [ThinkGlyph])。
class ThinkingLabel extends StatefulWidget {
  const ThinkingLabel(this.text, {super.key, this.active = false});

  final String text;
  final bool active;

  static const lead = Duration(milliseconds: 600);
  static const sweep = Duration(seconds: 1);
  static const period = Duration(seconds: 4);

  @override
  State<ThinkingLabel> createState() => _ThinkingLabelState();
}

class _ThinkingLabelState extends State<ThinkingLabel> with SingleTickerProviderStateMixin {
  /// 现在归谁扫。
  static _ThinkingLabelState? _owner;

  AnimationController? _sweep;
  Timer? _timer;

  void _sync() {
    final run = widget.active && !AppMotion.reduced(context);
    if (run == (_timer != null)) return;
    if (run) {
      _sweep ??= AnimationController(vsync: this, duration: ThinkingLabel.sweep);
      _timer = Timer(ThinkingLabel.lead, () {
        _timer = Timer.periodic(ThinkingLabel.period, (_) => _play());
        // 在计时器里接手,不在 build 里:停别人的控制器会标脏别人的子树。
        _owner?._sweep?.reset();
        _owner = this;
        _play();
      });
    } else {
      _timer?.cancel();
      _timer = null;
      _sweep?.reset();
      _release();
    }
  }

  void _play() {
    // 接手的那条结束了,轮到还在思考的这条。
    _owner ??= this;
    if (identical(_owner, this)) _sweep!.forward(from: 0);
  }

  void _release() {
    if (identical(_owner, this)) _owner = null;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sync();
  }

  @override
  void didUpdateWidget(ThinkingLabel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.active != widget.active) _sync();
  }

  @override
  void dispose() {
    _timer?.cancel();
    _sweep?.dispose();
    _release();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final style = StreamRow.label(context);
    final label = Text(widget.text, style: style);
    final sweep = _sweep;
    if (sweep == null || _timer == null) return label;
    final muted = style?.color ?? Theme.of(context).colorScheme.onSurfaceVariant;
    final bright = Theme.of(context).colorScheme.onSurface;
    return RepaintBoundary(
      child: AnimatedBuilder(
        animation: sweep,
        child: label,
        builder: (context, child) {
          if (!sweep.isAnimating) return child!;
          return ShaderMask(
            blendMode: BlendMode.srcIn,
            // 亮带和标签一样宽,从标签左外走到右外:两头都是静止时的颜色,起止不跳。
            shaderCallback: (rect) =>
                LinearGradient(colors: [muted, bright, muted])
                    .createShader(Rect.fromLTWH((2 * sweep.value - 1) * rect.width, 0, rect.width, rect.height)),
            child: child,
          );
        },
      ),
    );
  }
}

/// 展开的全文:整块正文都是收起的落点,等价于再点一次头部。
///
/// 包法有讲究:正文自带文本选择([MarkdownBody] 的 `selectable`),而选择区
/// 自己装了一个 tap 手势,并且比外层包装更先摸到指针 —— 直接把手势包在选择
/// 区外面,单击会被选择区吃掉。所以这里让正文**不带**选择区,由本层把
/// [SelectionArea] 套在收起手势的外面:收起的单击更靠里,先赢;正文里的
/// 链接、代码复制按钮在更里层,仍然各自优先;长按选词、横向滑动交给选择区
/// 和滚动自己判定。
class _CollapsibleReasoningBody extends StatelessWidget {
  const _CollapsibleReasoningBody({required this.onCollapse, required this.child});

  final VoidCallback onCollapse;
  final Widget child;

  @override
  Widget build(BuildContext context) => SelectionArea(
    selectionControls: glassSelectionControls,
    child: Semantics(
      button: true,
      hint: context.l10n.commonCollapse,
      onTap: onCollapse,
      child: GestureDetector(
        // 正文不满一行时右侧留白也算正文:点那儿也该收起。
        behavior: HitTestBehavior.opaque,
        excludeFromSemantics: true,
        onTap: onCollapse,
        child: child,
      ),
    ),
  );
}

/// 流式思考的实时窗口:一段**连续的文字**,窗口恒高三行,写出来的字从底部
/// 进来,写满一行整段匀速往上滑一行。不拆行、不做逐行动效 —— 相邻两帧不会
/// 各画一份文字叠在一起,读的时候也不用横着找。
///
/// 块高从头到尾不变:流式期间列表不会一行一行地追底,写得再快也不会抖。
/// 不足三行时文字贴在窗口顶上,后面空着,写满就自然开始往上走。
class ThinkingTicker extends StatelessWidget {
  const ThinkingTicker({super.key, required this.text});

  final String text;

  /// 窗口行数(TUI 的 PREVIEW_ROWS)。
  static const rows = 3;

  @override
  Widget build(BuildContext context) {
    if (AppMotion.fluid(context)) return _FluidTicker(text: text);
    final style = StreamRow.detail(context);
    final scaler = MediaQuery.textScalerOf(context);
    final lineHeight = scaler.scale(style?.fontSize ?? 13) * (style?.height ?? 1.3);
    final shown = thinkingTickerText(text);
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        // 量一遍:窗口高度取「内容高度」和「三行」的较小值。
        final painter = TextPainter(
          text: TextSpan(text: shown, style: style),
          textDirection: Directionality.of(context),
          textScaler: scaler,
        )..layout(maxWidth: width);
        final textHeight = painter.height;
        // 每次发布都量一遍:排版对象持有原生资源,不能等 GC。
        painter.dispose();
        final window = lineHeight * ThinkingTicker.rows;
        // 恒高三行:流式期间块高不变,列表就不会一行一行地追底,快写时也不抖。
        final height = window;
        // 多出来的部分往上推,露出来的永远是最后三行。写满一行时目标只
        // 挪一行,由 AnimatedContainer 平滑推上去 —— 不换内容、不叠字。
        final shift = (textHeight - window).clamp(0.0, double.infinity);
        return SizedBox(
          width: width,
          height: height,
          child: ClipRect(
            child: AnimatedContainer(
              duration: AppMotion.of(context, AppMotion.quick),
              // 匀速上移:每次换行都重新给目标，缓动会在每一行开头重新缓起、结尾
              // 重新缓停，连起来就是一顿一顿的。
              curve: Curves.linear,
              transform: Matrix4.translationValues(0, -shift, 0),
              child: OverflowBox(
                alignment: AlignmentDirectional.topStart,
                minHeight: 0,
                maxHeight: double.infinity,
                child: SizedBox(
                  width: width,
                  child: Text(shown, style: style),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// 实时窗口里显示的文字:去掉加粗标记、压掉空行、掐掉首尾空白。
///
/// 只留最后一段:更早的字在窗口外,不必参与排版(思考再长也不会拖慢每帧)。
String thinkingTickerText(String text) {
  var tail = text.trimRight();
  if (tail.length > _tickerChars) tail = tail.substring(tail.length - _tickerChars);
  return tail.replaceAll('**', '').replaceAll(_blankRun, '\n').trimLeft();
}

/// 尾部最多排这么多字。
const _tickerChars = 2000;

/// The fluid window's text. [thinkingTickerText] drops a character off the front for
/// every new one, and past [_tickerChars] that rewraps everything on every update. Here
/// the cut stands still for [_fluidCutStep] characters, and lands on a line break when
/// there is one, so the last lines keep their wrapping.
@visibleForTesting
String fluidTickerText(String text) {
  var tail = text.trimRight();
  if (tail.length > _tickerChars) {
    var cut = ((tail.length - _tickerChars) ~/ _fluidCutStep + 1) * _fluidCutStep;
    cut = math.min(cut, tail.length);
    final breakAt = tail.indexOf('\n', cut);
    if (breakAt >= 0 && breakAt - cut < _fluidCutStep) cut = breakAt + 1;
    tail = tail.substring(cut);
  }
  return tail.replaceAll('**', '').replaceAll(_blankRun, '\n').trimLeft();
}

const _fluidCutStep = 600;

/// [ThinkingTicker] on the fluid tier: the same three-line window, in continuous
/// motion. What made the plain one stutter: text arrives in lumps, each new line starts
/// its own 160ms move and then stops dead, and a long thought rewraps on every update.
///
/// Here the text is paced ([StreamPacer]), and the window holds the text by its bottom
/// edge: a new line only adds to how far the text still has to rise, and that distance
/// is worked off at a speed matched to how fast lines are coming. Between updates only
/// a transform changes; the text isn't laid out again. Lines leave through a soft edge.
class _FluidTicker extends StatefulWidget {
  const _FluidTicker({required this.text});

  final String text;

  @override
  State<_FluidTicker> createState() => _FluidTickerState();
}

class _FluidTickerState extends State<_FluidTicker> with SingleTickerProviderStateMixin {
  /// Text to show at most this often; the motion in between runs every frame.
  static const _publishEvery = 1 / 30;
  static const _minSettle = 0.09;
  static const _maxSettle = 0.45;

  late final Ticker _ticker = createTicker(_tick);
  // Not lazily: made at the first growth, it would take that growth as already shown.
  late final StreamPacer _pacer;

  /// How far the text still has to rise. Only ever a transform.
  final _behind = ValueNotifier(0.0);
  final _painter = TextPainter();
  late String _shown = fluidTickerText(widget.text);

  Duration _last = Duration.zero;
  double _sincePublish = 0;
  double _height = -1;
  double _width = -1;
  double _lineHeight = -1;
  double _sinceLine = 1;

  /// How long the last lines took to come: what the rise is paced by.
  double _settle = 0.2;

  @override
  void initState() {
    super.initState();
    _pacer = StreamPacer(shown: widget.text.length);
    PaintingBinding.instance.systemFonts.addListener(_painter.markNeedsLayout);
  }

  @override
  void didUpdateWidget(_FluidTicker old) {
    super.didUpdateWidget(old);
    if (!widget.text.startsWith(old.text)) {
      _pacer.reset(widget.text.length);
      _shown = fluidTickerText(widget.text);
      // Different text, not more of it: nothing to rise.
      _height = -1;
    }
    if (!_ticker.isActive) {
      _last = Duration.zero;
      unawaited(_ticker.start());
    }
  }

  @override
  void dispose() {
    PaintingBinding.instance.systemFonts.removeListener(_painter.markNeedsLayout);
    _painter.dispose();
    _ticker.dispose();
    _behind.dispose();
    super.dispose();
  }

  void _tick(Duration elapsed) {
    final seconds = (elapsed - _last).inMicroseconds / Duration.microsecondsPerSecond;
    _last = elapsed;
    _sinceLine += seconds;
    final wasCaughtUp = _pacer.caughtUp(widget.text.length);
    _pacer.advance(seconds, widget.text.length);
    _sincePublish += seconds;
    final behind = _behind.value;
    if (behind > 0.1) {
      _behind.value = behind * math.exp(-seconds / _settle);
    } else if (behind != 0) {
      _behind.value = 0;
    }
    // The last of it goes out at once: the ticker is about to stop.
    if (_sincePublish >= _publishEvery || _pacer.caughtUp(widget.text.length)) {
      _sincePublish = 0;
      if (!wasCaughtUp) {
        final next = fluidTickerText(widget.text.substring(0, _pacer.shown));
        if (next != _shown) setState(() => _shown = next);
      }
    }
    if (_pacer.caughtUp(widget.text.length) && _behind.value == 0) _ticker.stop();
  }

  /// Text height at [width], with what growing by a line means for the motion.
  double _measure(TextStyle? style, TextScaler scaler, double width, double lineHeight, double window, String text) {
    // Kept across builds: an arrival rebuilds before the shown text changes, and then
    // the painter hands back its last layout.
    _painter
      ..text = TextSpan(text: text, style: style)
      ..textDirection = Directionality.of(context)
      ..textScaler = scaler
      ..layout(maxWidth: width);
    final height = _painter.height;
    // Only what goes past the window has to rise: below that the text grows into the
    // space it has, and any distance saved up would jump when the window fills.
    final past = math.max(_height, window);
    // A wider line or larger type grows the text too, but that isn't a new line.
    if (_width == width && _lineHeight == lineHeight && _height >= 0 && height > past) {
      final added = height - past;
      if (added < lineHeight * 3) {
        _settle = (0.5 * _settle + 0.5 * _sinceLine * 0.5).clamp(_minSettle, _maxSettle);
        _sinceLine = 0;
      }
      // Set during build for the transform below it: nothing has painted yet. A big lump
      // rises too, from no further down than the window is tall.
      _behind.value = math.min(_behind.value + added, window);
    }
    _height = height;
    _width = width;
    _lineHeight = lineHeight;
    return height;
  }

  @override
  Widget build(BuildContext context) {
    final style = StreamRow.detail(context);
    final scaler = MediaQuery.textScalerOf(context);
    final lineHeight = scaler.scale(style?.fontSize ?? 13) * (style?.height ?? 1.3);
    final window = lineHeight * ThinkingTicker.rows;
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final height = _measure(style, scaler, width, lineHeight, window, _shown);
        final overflows = height > window;
        final text = OverflowBox(
          // Short of a full window it starts at the top; past that, by the bottom edge.
          alignment: overflows ? AlignmentDirectional.bottomStart : AlignmentDirectional.topStart,
          minHeight: 0,
          maxHeight: double.infinity,
          child: SizedBox(
            width: width,
            child: Text(_shown, style: style),
          ),
        );
        return SizedBox(
          width: width,
          height: window,
          child: ShaderMask(
            blendMode: BlendMode.dstIn,
            shaderCallback: (rect) {
              final soft = overflows ? (lineHeight * 0.7 / rect.height).clamp(0.0, 0.5) : 0.0;
              return LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: const [Color(0x00000000), Color(0xFF000000)],
                stops: [0, soft == 0 ? 0.001 : soft],
              ).createShader(rect);
            },
            child: ClipRect(
              child: ValueListenableBuilder<double>(
                valueListenable: _behind,
                child: text,
                // Under a full window the text is just growing downward: nothing to rise.
                builder: (context, behind, child) =>
                    Transform.translate(offset: Offset(0, overflows ? behind : 0), child: child),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// 连着几个空行压成一个。
final _blankRun = RegExp(r'\n[ \t]*(\n[ \t]*)+');

/// Golden and geometry tests pump the pill without a ProviderScope; there is
/// no engine to ask then, so the plain text shows.
bool _hasProviderScope(BuildContext context) {
  try {
    ProviderScope.containerOf(context, listen: false);
    return true;
  } on StateError {
    return false;
  }
}

/// 一段思考的翻译状态,挂在 [_ThinkingPillState] 上(展开区收起时子树会被
/// 拿掉,译文不能跟着丢)。
class _TranslationHolder {
  ReasoningTranslation? controller;

  /// [controller] 开始翻译时的界面语言;界面语言一变,旧译文就不再沿用。
  String? language;

  /// 正在看译文(false = 用户切回了原文)。
  bool showTranslation = false;

  void reset() {
    controller?.dispose();
    controller = null;
    showTranslation = false;
  }

  void dispose() => controller?.dispose();
}

/// 展开后的全文 + 翻译工具条。插件没开、当前模型的思考本来就是中文、或者
/// 没连上引擎时,只有全文。
class _TranslatableReasoning extends ConsumerStatefulWidget {
  const _TranslatableReasoning({
    required this.text,
    required this.active,
    required this.holder,
    required this.onBodyTap,
  });

  final String text;
  final bool active;
  final _TranslationHolder holder;

  /// 点正文收起(等价于点头部);工具栏上的按钮不受这层手势影响。
  final VoidCallback onBodyTap;

  @override
  ConsumerState<_TranslatableReasoning> createState() => _TranslatableReasoningState();
}

class _TranslatableReasoningState extends ConsumerState<_TranslatableReasoning> {
  ReasoningTranslation? _listening;

  @override
  void initState() {
    super.initState();
    _listen(widget.holder.controller);
  }

  @override
  void didUpdateWidget(_TranslatableReasoning old) {
    super.didUpdateWidget(old);
    _listen(widget.holder.controller);
    if (old.text != widget.text || old.active != widget.active) {
      widget.holder.controller?.update(widget.text, running: widget.active);
    }
  }

  @override
  void dispose() {
    _listening?.removeListener(_changed);
    super.dispose();
  }

  void _listen(ReasoningTranslation? controller) {
    if (identical(controller, _listening)) return;
    _listening?.removeListener(_changed);
    _listening = controller?..addListener(_changed);
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  void _start(CotTranslationLimits limits, ReasoningTranslator translator) {
    final holder = widget.holder;
    final sessionId = ref.read(currentSessionProvider);
    holder.language = reasoningUiLanguage;
    final controller = holder.controller ??= ReasoningTranslation(
      maxTextChars: limits.maxTextChars,
      translate: (text) => translator(text, limits: limits, sessionId: sessionId),
    );
    _listen(controller);
    setState(() => holder.showTranslation = true);
    controller.update(widget.text, running: widget.active);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final holder = widget.holder;
    if (holder.controller != null && holder.language != reasoningUiLanguage) holder.reset();
    final controller = holder.controller;
    final limits = ref.watch(cotTranslationProvider).value;
    final translator = ref.watch(reasoningTranslatorProvider);
    final offered =
        limits != null &&
        translator != null &&
        reasoningNeedsTranslation(widget.text, limits.targetFor(reasoningUiLanguage));
    final failed = controller?.failed ?? false;
    final showing = holder.showTranslation && controller != null && !failed;
    final body = _CollapsibleReasoningBody(
      onCollapse: widget.onBodyTap,
      child: MarkdownBody(
        text: showing ? controller.text.trim() : widget.text,
        streaming: widget.active,
        secondary: true,
        // 选择区由 _CollapsibleReasoningBody 套在收起手势的外面,单击才收得起来。
        selectable: false,
      ),
    );
    if (controller == null && !offered) return body;

    final tools = <Widget>[
      if (controller == null)
        _TranslateChip(icon: AppIcons.translate, label: l10n.chatTranslate, onTap: () => _start(limits!, translator!))
      else if (failed) ...[
        Text(
          l10n.chatTranslationUnavailable,
          style: Theme.of(context).textTheme.labelMedium?.copyWith(color: DshColors.of(context).textTertiary),
        ),
        const SizedBox(width: 8),
        _TranslateChip(icon: AppIcons.retry, label: l10n.commonRetry, onTap: controller.retry),
      ] else
        _TranslateChip(
          icon: AppIcons.translate,
          label: showing ? l10n.chatViewOriginal : l10n.chatViewTranslation,
          onTap: () => setState(() => holder.showTranslation = !holder.showTranslation),
        ),
      if (controller != null && controller.pending && !failed) ...[
        const SizedBox(width: 10),
        Semantics(
          label: l10n.chatTranslating,
          child: SizedBox.square(
            dimension: 12,
            child: CircularProgressIndicator(strokeWidth: 1.6, color: DshColors.of(context).textTertiary),
          ),
        ),
      ],
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: Row(mainAxisSize: MainAxisSize.min, children: tools),
        ),
        body,
      ],
    );
  }
}

/// 工具条上的小胶囊:左右等距 10,图标 14、字 12.5。
class _TranslateChip extends StatelessWidget {
  const _TranslateChip({required this.icon, required this.label, required this.onTap});

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  /// Held down: 翻译设置 (target language, translation service).
  void _settings(BuildContext context) => unawaited(openSettingsPage(context, 'cot-translation'));

  static const height = 26.0;
  static const padding = 10.0;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    final fg = theme.colorScheme.onSurfaceVariant;
    return Pressable(
      onTap: onTap,
      onLongPress: () => _settings(context),
      semanticLabel: label,
      child: Container(
        constraints: const BoxConstraints(minHeight: height),
        padding: const EdgeInsets.symmetric(horizontal: padding),
        decoration: ShapeDecoration(
          color: dark ? Colors.white.withValues(alpha: 0.08) : theme.colorScheme.onSurface.withValues(alpha: 0.06),
          shape: const StadiumBorder(),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 14, color: fg),
            const SizedBox(width: 4),
            Text(label, style: theme.textTheme.labelMedium?.copyWith(fontSize: 12.5, height: 1.2, color: fg)),
          ],
        ),
      ),
    );
  }
}
