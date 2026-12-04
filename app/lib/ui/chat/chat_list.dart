// SPDX-FileCopyrightText: 2026 CikeSeven
// SPDX-License-Identifier: MIT
// See THIRD_PARTY_NOTICES.md.
// Local changes: rewritten around a centre-anchored CustomScrollView (see
// [ChatList]); the jump-to-bottom control is a chrome-glass circle.

import 'dart:async';
import 'dart:math' as math;

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/l10n.dart';
import '../../pets/pet_signals.dart' show petHeadroomProvider;
import '../../plugins/native/native_surface.dart' show nativeTurnNoteProvider;
import '../../state/agents_state.dart' show hostSessionsProvider, selectConversation;
import '../../state/app_notes.dart';
import '../../state/artifacts.dart';
import '../../state/attachments.dart' show DraftAttachment;
import '../../state/chat_reveal.dart';
import '../../state/chat_expand.dart';
import '../../state/chat_read_state.dart';
import '../../state/chat_state.dart';
import '../../state/connection_state.dart';
import '../../companion/companion_reply.dart' show companionHasMarks, companionWithoutMarks;
import '../../companion/companion_state.dart' show companionSessionFilterProvider;
import '../../state/hosts_state.dart' show HostKind, activeHostProvider;
import '../../state/regenerate.dart';
import '../../state/sessions_state.dart';
import '../../state/settings_state.dart';
import '../common/app_dialog.dart';
import '../common/bleed.dart';
import '../common/ui_trace.dart';
import '../pets/pet_perch.dart';
import '../theme/app_icons.dart';
import '../theme/theme.dart';
import '../update/update_sheet.dart' show checkForUpdates;
import 'chat_rows.dart';
import 'unread_anchor.dart';
import 'viewport_expand_intent.dart';
import 'viewport_pinned_scope.dart';
import 'chat_rows_cache.dart';
import 'media/media_paths.dart';
import 'composer_toast.dart';
import 'dsh_ui/dsh_ui.dart';
import 'render/markdown_image.dart';
import 'trajectory_sheet.dart';
import 'turn_summary.dart' show forgetToolSummaries;
import 'widgets/approval_card.dart';
import 'widgets/artifact_card.dart';
import 'widgets/assistant_message.dart';
import 'widgets/attachments.dart';
import 'widgets/background_task_notice.dart';
import 'widgets/change_card.dart';
import 'widgets/command_row.dart';
import 'widgets/notice_row.dart';
import 'widgets/question_card.dart';
import 'widgets/stream_motion.dart';
import 'widgets/tool_row.dart';
import 'widgets/turn_failure_text.dart' show modelRefusalCodes;
import 'widgets/turn_footnote.dart';
import 'widgets/turn_process.dart';
import 'widgets/user_bubble.dart';

/// Sends [text] with [images] in conversation [sessionId] (a fork just made).
typedef ResendPrompt = Future<void> Function(String sessionId, String text, List<DraftAttachment> images);

/// 消息列表:最新在底部,流式时跟随,用户上翻后不打扰。
///
/// ## 为什么是"居中锚定"的 CustomScrollView
///
/// 视口被切成两段 sliver,中心([center])在两段之间:
///
/// ```
///   顶部留白 / 加载更早
///   ┌ before:打开会话时已有的行,倒序向上长 ┐   ← 加载更早的历史接在这一段的
///   └──────────────── center ───────────────┘      最上方,不改变任何现有偏移
///   ┌ after:之后新来的行,向下长           ┐   ← 流式增长只发生在这一段,
///   └ 底部留白(= 输入条高度)             ┘      上翻阅读时视口纹丝不动
/// ```
///
/// - 头部插入历史、尾部流式增长都不移动用户正在看的内容(普通列表两者必有
///   其一要做偏移补偿,而惰性列表的 `maxScrollExtent` 只是估算值)。
/// - [CustomScrollView.anchor] 设为"输入条上沿"在视口里的比例:零偏移
///   正好让 before 段的最后一行贴着输入条,打开会话不需要先跳一次。
/// - 跟随 = 贴底时内容一变,**同一次布局**里就把位置挪到新的末尾
///   ([_FollowPhysics]):新内容不会先藏在输入条后面一帧再跳上来,内容
///   变矮时也不会先露一道缝再弹回去。离底较远时(刚发了消息)由帧后的
///   `jumpTo(maxScrollExtent)` 追过去,追到底之后同样由它接手。
/// - 列表的下沿由页面跟着输入条在同一帧里排好(见 ChatScreen),所以
///   [bottomInset] 只是"伸到输入条下面多少",是个常量。
class ChatList extends ConsumerStatefulWidget {
  const ChatList({
    super.key,
    required this.sessionId,
    required this.topInset,
    this.scrolledUnder,
    required this.bottomInset,
    this.onWithdraw,
    this.onSendNow,
    this.onEditPrompt,
    this.onResend,
    this.onQuote,
    this.onToast,
    this.onSwitchModel,
    this.toTop,
  });

  final String sessionId;

  /// Where the status bar's tap arrives (iOS).
  final StatusBarTop? toTop;

  /// 顶栏占的高度(含状态栏)。
  final double topInset;

  /// How far the viewport extends below the composer's top edge. Overflowing
  /// content stops `bottomInset + 8` above the viewport bottom; short content
  /// stays aligned to the top instead.
  final double bottomInset;

  /// Set to how far content has scrolled under the top bar (0..1); the header
  /// fades in its backdrop by it.
  final ValueNotifier<double>? scrolledUnder;

  /// "撤回" on a queued message; the screen puts it back into the composer.
  final ValueChanged<PendingPrompt>? onWithdraw;

  /// 「立即发送」 on a waiting message (「发送」 once no turn runs); null
  /// leaves it out.
  final ValueChanged<PendingPrompt>? onSendNow;

  /// "编辑后重发" on a sent message: called with its text once the fork that
  /// ends just before it is open; the screen puts the text into the composer.
  /// Null leaves the action out.
  final ValueChanged<String>? onEditPrompt;

  /// 「重新回答」: called once the fork that ends just before the last prompt
  /// is open and selected, with that prompt's text and images; the screen
  /// sends them there (and puts them back into the composer if that fails).
  /// Null leaves the action out.
  final ResendPrompt? onResend;

  /// 「引用」 on a reply (all of it, or a passage picked in 「选择文字」); the
  /// screen puts it above the composer. Null leaves the action out.
  final ValueChanged<String>? onQuote;

  /// A toast clear of the composer (「已在新对话中打开」 with 返回原对话);
  /// null: the plain SnackBar.
  final ComposerToast? onToast;

  /// 「换模型」 on a turn the engine refused for its model; the screen opens
  /// the model sheet for this conversation. Null leaves the action out.
  final VoidCallback? onSwitchModel;

  @override
  ConsumerState<ChatList> createState() => _ChatListState();
}

class _ChatListState extends ConsumerState<ChatList> with SingleTickerProviderStateMixin {
  late final _scroll = _TopBoundedScrollController(_leadingBoundary, _prependCorrection);
  final _centerKey = GlobalKey();
  final _beforeKey = GlobalKey();
  final _historyKey = GlobalKey();
  double _anchorPixels = 0;

  // A centered viewport clamps its leading extent to <= 0. With a short
  // reverse segment that leaves empty space above the first row. Its actual
  // leading boundary can be positive. Read geometry during content-dimension
  // negotiation, after both sliver lists have been laid out; no frame callback
  // or change to the stable center coordinate is needed.
  double? _leadingBoundary() {
    final before = _beforeKey.currentContext?.findRenderObject();
    final header = _historyKey.currentContext?.findRenderObject();
    if (before is! RenderSliver || header is! RenderSliver) return null;
    final rows = before.geometry?.scrollExtent;
    final history = header.geometry?.scrollExtent;
    if (rows == null || history == null) return null;
    return _anchorPixels - rows - history - widget.topInset - AppSpace.sm;
  }

  /// EditableText's reveal request includes its caret padding. The centered
  /// viewport's getOffsetToReveal omits the anchor, so use the actual rectangle
  /// in this viewport instead. Other reveal requests keep Flutter's behavior.
  bool _revealInlineEditor(RenderObject target, Rect? rect, Duration duration, Curve curve) {
    final focus = FocusManager.instance.primaryFocus?.context;
    if (focus == null || !focus.mounted || focus.findAncestorStateOfType<_ChatListState>() != this) return false;
    final editor = focus.findAncestorStateOfType<EditableTextState>();
    if (editor == null || editor.widget.readOnly) return false;
    RenderObject? ancestor = editor.renderEditable;
    while (ancestor != null && ancestor != target) {
      ancestor = ancestor.parent;
    }
    if (ancestor == null || !_scroll.hasClients) return false;
    final viewport = _centerKey.currentContext?.findRenderObject()?.parent;
    if (viewport is! RenderViewport || !viewport.hasSize) return false;
    final position = _scroll.position;
    // Do not interrupt a finger or the fling it started. A previous implicit
    // caret animation has an idle user direction and may be superseded.
    if (_fingers > 0 || position.userScrollDirection != ScrollDirection.idle || !position.allowImplicitScrolling) {
      return true;
    }
    final revealed = MatrixUtils.transformRect(target.getTransformTo(viewport), rect ?? target.paintBounds);
    final leading = revealed.top - widget.topInset;
    final trailing = revealed.bottom - _anchorPixels;
    // When the requested area is taller than the viewport and already spans
    // it, neither edge is preferable (the same rule as showInViewport).
    if (leading < 0 && trailing > 0) return true;
    final shift = trailing > 0 ? trailing : math.min(0.0, leading);
    if (shift.abs() > precisionErrorTolerance) {
      unawaited(position.moveTo(position.pixels + shift, duration: duration, curve: curve));
    }
    return true;
  }

  /// 视口贴在底部(决定流式时是否跟随)。
  ///
  /// 赋值统一走 setter,同步到 [_pinnedNotifier] 供子树里的思考块读;
  /// 值没变就不通知,滚动里贴底状态频繁重算也不会让依赖者反复重建。
  bool _pinnedValue = true;
  final ValueNotifier<bool> _pinnedNotifier = ValueNotifier<bool>(true);

  bool get _pinned => _pinnedValue;
  set _pinned(bool value) {
    if (_pinnedValue == value) return;
    _pinnedValue = value;
    _pinnedNotifier.value = value;
  }

  /// 思考块点开那一刻交来的意图:点开前是否贴底、是否还在流式。流式且
  /// 点开前贴底的展开想跟着新内容走,展开增高不该把它踢出跟随;离底或
  /// 非流式的展开维持锚定。没有事件时(非点开场景、golden、酒馆)按原
  /// 几何判定走。
  ExpandIntentEvent? _expandIntent;
  final ValueNotifier<ExpandIntentEvent?> _expandIntentNotifier = ValueNotifier<ExpandIntentEvent?>(null);

  /// 手指刚点过列表里的东西(展开一组工具、一段思考):这之后行自己长高
  /// 不算"新内容",不去追底,点开的标题留在原处。新数据到来或开始拖动时
  /// 解除。
  bool _held = false;

  late final _physics = _FollowPhysics(() => _pinned && !_held && _fingers == 0, glides: () => _glidable);

  /// Fingers on the list. Any `jumpTo` ends the drag under them for good (it goes idle,
  /// and the rest of that gesture moves nothing), so while one rests here or the list is
  /// moving on its own, following waits: the list is the user's.
  int _fingers = 0;

  bool get _userHasList => _fingers > 0 || (_scroll.hasClients && _scroll.position.isScrollingNotifier.value);

  /// Heading up, by finger or fling: however near the bottom, that is not "at the bottom".
  bool _goingUp = false;

  /// Following waited for the user; it picks up when they let go.
  bool _followWaiting = false;

  /// The next follow overrides the user: they asked for the bottom, or just sent something.
  bool _followNow = false;

  /// The fluid tier: following glides to a new line instead of snapping to it. Real
  /// scrolling, so everything else about the list is as it was; the new line only starts
  /// a little lower, behind the composer.
  bool _fluid = false;

  /// The glide is ours: its scroll updates say nothing about what the user wants.
  bool _gliding = false;
  bool _snapNext = false;
  late final Ticker _glide = createTicker(_onGlide);
  Duration _glideLast = Duration.zero;

  /// Time constant of the glide: a line (about 28) lands in some 150ms, and lines
  /// arriving faster than that blend into one steady motion.
  static const _glideSeconds = 0.07;

  /// Further than this is not a next line: a jump, as before.
  static const _glideReach = 240.0;

  bool get _glidable => _fluid && !_snapNext;

  void _startGlide() {
    _gliding = true;
    if (_glide.isActive) return;
    _glideLast = Duration.zero;
    _glide.start();
  }

  void _goToTop() => unawaited(_runToTop());

  /// The rows above are measured as they come into view, so the top can turn out nearer or further
  /// than it first looked: stop on arriving, and go on if it's further. A finger takes over.
  Future<void> _runToTop() async {
    if (!_scroll.hasClients) return;
    _stopGlide();
    _pinned = false;
    final position = _scroll.position;
    final duration = AppMotion.of(context, const Duration(milliseconds: 600));
    void stopAtTop() {
      if (position.pixels < position.minScrollExtent) position.jumpTo(position.minScrollExtent);
    }

    _scroll.addListener(stopAtTop);
    for (
      var tries = 0;
      tries < 3 && mounted && _fingers == 0 && position.pixels > position.minScrollExtent + 1;
      tries++
    ) {
      if (duration == Duration.zero) {
        position.jumpTo(position.minScrollExtent);
      } else {
        await position.animateTo(position.minScrollExtent, duration: duration, curve: AppMotion.glide);
      }
    }
    if (mounted) _scroll.removeListener(stopAtTop);
  }

  void _stopGlide() {
    _gliding = false;
    if (_glide.isActive) _glide.stop();
  }

  void _onGlide(Duration elapsed) {
    if (!mounted || !_scroll.hasClients || !_pinned || _held) return _stopGlide();
    if (_userHasList) {
      _followWaiting = true;
      return _stopGlide();
    }
    final seconds = (elapsed - _glideLast).inMicroseconds / Duration.microsecondsPerSecond;
    _glideLast = elapsed;
    final p = _scroll.position;
    final gap = p.maxScrollExtent - p.pixels;
    if (gap <= 0.5 || gap > _glideReach) {
      if (gap != 0) p.jumpTo(p.maxScrollExtent);
      return _stopGlide();
    }
    p.jumpTo(p.pixels + gap * (1 - math.exp(-seconds / _glideSeconds)));
  }

  /// 回到底部按钮 / 新内容角标。用 notifier 而不是 setState:
  /// 显隐翻转不该重建整个列表。
  final _showJump = ValueNotifier<bool>(false);

  /// 下方未读条数（视线之下、没进过可见区的落定消息），右下角标数字。
  final _belowUnread = ValueNotifier<int>(0);

  _JumpToBottom? _jump;

  // ── 未读锚定 ──────────────────────────────────────────────────────────────
  // 未读 = 落定消息 − 看过集合（chatReadProvider）。看过集合只增不减，
  // 消息进入可见区即标记，没有计时器；右上/右下两处数字互为反向。
  final _unread = ValueNotifier<UnreadSnapshot?>(null);

  /// 当前视线分界 seq：可见区最上方的落定消息，用于分上下方未读。
  int? _unreadAnchorSeq;

  /// Streaming changes the rows but not the floating button's pending count.
  _JumpToBottom _jumpButton(ChatState state) {
    final waiting =
        state.questions.length + state.approvals.where((a) => !state.autoAnswered.contains(a.eventId)).length;
    final button = _jump;
    if (button != null && button.waiting == waiting) return button;
    return _jump = _JumpToBottom(
      visible: _showJump,
      belowCount: _belowUnread,
      waiting: waiting,
      // 点回底按钮是主动读到底，算读完；chatReveal 的自动落底不算。
      onTap: () => jumpToBottom(byUser: true),
    );
  }

  /// 视线之上有未读（落在屏外）时浮现的胶囊：整块可点，跳回最早未读点。
  /// 只显示 ↑ 与条数（99 封顶）；滚进可见区即被标记看过、随之隐藏。
  Widget _unreadPill() {
    return ValueListenableBuilder<UnreadSnapshot?>(
      valueListenable: _unread,
      builder: (context, snap, _) {
        if (snap == null || !snap.hasAbove) return const SizedBox.shrink();
        final theme = Theme.of(context);
        final colors = theme.colorScheme;
        final label = snap.exact
            ? appL10n.chatUnreadAbove(snap.aboveCount)
            : appL10n.chatUnreadAboveAtLeast(snap.aboveCount);
        final shown = snap.aboveCount >= 99 ? '99+' : '${snap.aboveCount}';
        return Semantics(
          button: true,
          label: label,
          excludeSemantics: true,
          onTap: _jumpToEarliestUnread,
          child: GlassSurface(
            key: const ValueKey('unread-pill'),
            tier: GlassTier.chrome,
            blur: false,
            stadium: true,
            onTap: _jumpToEarliestUnread,
            child: SizedBox(
              height: 36,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(AppIcons.scrollToTop, size: 16, color: colors.onSurfaceVariant),
                    const SizedBox(width: 4),
                    Text(shown, style: AppType.tabular(theme.textTheme.labelMedium!)),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  /// before 段最后一行的主键;null = before 段为空。首次加载完成时确定。
  String? _splitKey;
  bool _splitChosen = false;
  int? _oldestRowSeq;
  ({String key, double offset})? _prependAnchor;
  String? _snapPaddingKey;

  // 行派生缓存:输入不变就不重算。
  List<ChatRow> _rows = const [];
  final _rowCache = ChatRowsCache();
  Map<String, int> _index = const {};
  Object? _rowsInputs;
  Set<String> _autoAnswered = const {};

  /// Row widgets as last built, by row key. A row whose [ChatRow] object, gap
  /// and motion are unchanged gets the same widget back, so Flutter skips it:
  /// a text delta rebuilds only the reply it grows. Cleared whenever rows are
  /// derived afresh, and when anything else a row reads changes (see
  /// [_clearBuiltRows]).
  ///
  /// The rule this rests on: whatever the row-building layer ([_rowFrame] and
  /// the methods it calls) reads that does not come with the row object (the
  /// chat state, the list's context, the language, the list's own fields,
  /// other providers) must either clear this map when it changes, or be read
  /// in the row widget's own build instead. Today that is: the chat state
  /// ([_deriveRows]), the motion duration and the language ([build]), the
  /// fork / regenerate marks ([_clearBuiltRows]) and which callbacks are given
  /// ([didUpdateWidget]).
  final Map<String, ({ChatRow row, double gap, bool divided, int? slot, Widget widget})> _built = {};
  SliverList? _historySliver;
  Duration? _builtMotion;
  Locale? _builtLocale;
  ThemeShapeSpec _builtShapes = const ThemeShapeSpec();

  /// The pack's mark between turns and its colour (null without one), which
  /// [_rowFrame] paints into the gap above a turn's first message.
  ThemeTurnDivider _builtDivider = ThemeTurnDivider.none;
  Color? _builtDividerColor;
  ChatState? _builtState;

  /// A streaming draft has words, not only thinking: earlier rows read that
  /// (whether a visual block was answered by a later reply).
  bool _draftSays = false;

  double? _lastViewport;
  int _lastPendingCount = 0;
  bool _followScheduled = false;

  /// The turn is running (queued bubbles can still be moved into it).
  bool _running = false;

  /// 正在分叉的那条回复(挡连点)。
  String? _forkingId;

  /// 正在准备重新回答的那条回复(读原图、分叉;挡连点)。
  String? _regeneratingId;

  /// 要播收起动画的过程行;第一次建出来就拿掉(同 [_fresh])。
  final Set<String> _settling = {};

  /// 刚出现、还没画过的行 → 它在这一批里的序号(淡入上移的错开)。
  /// 第一次建出来就从这里拿掉:滚出去再滚回来不会重播。
  final Map<String, int> _fresh = {};

  // 方法 tear-off 对同一个 State 恒等:子行的回调不会每帧都"变"。
  Future<void> _respond(ApprovalRequest request, ApprovalDecision decision) =>
      ref.read(chatProvider(widget.sessionId).notifier).respond(request, decision);

  Future<void> _allowAll(ApprovalRequest request) =>
      ref.read(chatProvider(widget.sessionId).notifier).allowAll(request);

  Future<void> _answer(UserQuestionRequest request, List<QuestionAnswer> answers) =>
      ref.read(chatProvider(widget.sessionId).notifier).answer(request, answers);

  Future<void> _rejectQuestion(UserQuestionRequest request) =>
      ref.read(chatProvider(widget.sessionId).notifier).rejectQuestion(request);

  @override
  void initState() {
    super.initState();
    widget.toTop?.onTap = _goToTop;
    _expandIntentNotifier.addListener(_onExpandIntent);
  }

  /// 思考块点开那一刻交来的意图:先存着,等本行真的长高、几何判定要跑的
  /// 时候再消费(见 [_applyMetrics])。
  void _onExpandIntent() {
    _expandIntent = _expandIntentNotifier.value;
  }

  @override
  void dispose() {
    if (widget.toTop?.onTap == _goToTop) widget.toTop?.onTap = null;
    // This conversation's calls leave the tool summary caches with it.
    forgetToolSummaries({
      for (final item in _builtState?.items ?? const <ChatItem>[])
        if (item is ToolChatItem) item.callId,
    });
    _expandIntentNotifier.removeListener(_onExpandIntent);
    _glide.dispose();
    _scroll.dispose();
    _showJump.dispose();
    _belowUnread.dispose();
    _unread.dispose();
    _pinnedNotifier.dispose();
    _expandIntentNotifier.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(ChatList oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.sessionId != widget.sessionId) {
      // 换会话：看过集合按会话存、不清零；本会话的浮层与分界重置。
      _dismissUnread();
      _unreadAnchorSeq = null;
      _belowUnread.value = 0;
    }
    if (oldWidget.toTop != widget.toTop) {
      if (oldWidget.toTop?.onTap == _goToTop) oldWidget.toTop?.onTap = null;
      widget.toTop?.onTap = _goToTop;
    }
    if (oldWidget.bottomInset != widget.bottomInset && _pinned) _follow();
    // Rows call the callbacks through `widget` when tapped; only whether
    // each is there shapes what they show.
    bool same(Object? a, Object? b) => (a == null) == (b == null);
    if (oldWidget.sessionId != widget.sessionId ||
        !same(oldWidget.onWithdraw, widget.onWithdraw) ||
        !same(oldWidget.onSendNow, widget.onSendNow) ||
        !same(oldWidget.onEditPrompt, widget.onEditPrompt) ||
        !same(oldWidget.onResend, widget.onResend) ||
        !same(oldWidget.onQuote, widget.onQuote) ||
        !same(oldWidget.onSwitchModel, widget.onSwitchModel)) {
      _forgetBuiltRows();
    }
  }

  void _forgetBuiltRows() {
    _built.clear();
    _historySliver = null;
  }

  void _clearBuiltRows(VoidCallback change) => setState(() {
    change();
    _forgetBuiltRows();
  });

  void _quote(String passage) => widget.onQuote?.call(passage);

  void _switchModel() => widget.onSwitchModel?.call();

  // ---------------------------------------------------------------------------
  // 跟随与贴底

  bool _atBottom([double slop = 24]) {
    if (!_scroll.hasClients) return true;
    final p = _scroll.position;
    return p.maxScrollExtent - p.pixels <= slop;
  }

  /// 下一帧贴到底;max 在新内容布局后可能再变,最多追几帧。
  void _follow() {
    if (_followScheduled) return;
    _followScheduled = true;
    var attempts = 0;
    void step(Duration _) {
      if (!mounted || !_scroll.hasClients || !_pinned) {
        _followScheduled = false;
        return;
      }
      final p = _scroll.position;
      if (_followNow) {
        _followNow = false;
        // Ends a fling or a drag in progress.
        p.jumpTo(p.pixels);
      } else if (_userHasList) {
        _followScheduled = false;
        _followWaiting = true;
        return;
      }
      if (uiTraceEnabled && p.pixels != p.maxScrollExtent) {
        uiTrace('chat-list', 'follow', {'from': p.pixels, 'to': p.maxScrollExtent, 'held': _held, 'attempt': attempts});
      }
      final gap = p.maxScrollExtent - p.pixels;
      if (_glidable && gap > 0 && gap <= _glideReach) {
        _followScheduled = false;
        _startGlide();
        return;
      }
      _snapNext = false;
      if (p.pixels != p.maxScrollExtent) p.jumpTo(p.maxScrollExtent);
      attempts++;
      if (attempts < 4 && _scroll.position.pixels < p.maxScrollExtent - 0.5) {
        WidgetsBinding.instance.addPostFrameCallback(step);
      } else {
        _followScheduled = false;
      }
    }

    WidgetsBinding.instance.addPostFrameCallback(step);
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _resumeFollow() {
    // 手指刚点开一组工具或一段思考时 _held 仍置着:这之后行自己长高不算
    // "新内容",松手不该追底,否则展开的标题会被拽到屏幕底部。拖动产生的
    // UserScrollNotification 已经清过 _held,所以拖动的恢复不受影响。
    if (!_followWaiting || _userHasList || _held) return;
    _followWaiting = false;
    if (!_pinned) return;
    _follow();
  }

  void _onFingerUp() {
    if (_fingers > 0) _fingers--;
    _resumeFollow();
  }

  // ── 未读锚定：浮窗显隐 / 跳点 / 看过标记 ────────────────────────────────────

  /// 收起右上浮窗（右下角标另有来源）。
  void _dismissUnread() {
    if (_unread.value != null) _unread.value = null;
  }

  /// 点右上胶囊：跳回最早未读点，并把视线之上那批未读一次性标为看过。
  /// 目标行若收在折叠过程行里，广播展开请求把那一段摊开。
  ///
  /// 布局行要么已被惰性列表回收（没有 RenderBox），要么分在历史段 /
  /// 正文段两个 sliver 里，所以按 [_rows] 的行号直接定位，不依赖布局；
  /// 已布局时用它的精确位置跳，回收时先按行高均值估一跳，等目标行被
  /// 布局出来再校正。副作用全部挪到跳转确实安排好之后执行，定位失败
  /// 时保留未读浮层，看过集合不动。
  void _jumpToEarliestUnread() {
    final snap = _unread.value;
    final seq = snap?.earliestAboveSeq;
    if (seq == null || !_scroll.hasClients) return;
    final target = _locateSeqRow(seq);
    if (target == null) return;
    if (!_jumpToRow(target)) return;
    // 跳转已安排好，才动状态：上方那批一次性看过（只看过的集合增，不
    // 维护单独的未读状态）；只展开目标那条未读所在的折叠块（过程行 /
    // 思考块会响应）；离底并收起浮层。
    final items = _builtState?.items ?? const <ChatItem>[];
    final above = unreadSeqsAtOrBefore(items, ref.read(chatReadProvider).seenOf(widget.sessionId), seq);
    ref.read(chatReadProvider.notifier).markSeen(widget.sessionId, above);
    ref.read(chatExpandProvider.notifier).expand(widget.sessionId, [seq]);
    _pinned = false;
    _goingUp = false;
    _stopGlide();
    _dismissUnread();
  }

  /// 在 [_rows] 里找 [seq] 所在的行号：先找拥有该 seq 的消息行，找不到
  /// 再找收着它的折叠过程行。覆盖两个段落，不依赖任何 RenderBox。
  int? _locateSeqRow(int seq) {
    for (var i = 0; i < _rows.length; i++) {
      if (_rowSeq(_rows[i].key) == seq) return i;
    }
    for (var i = 0; i < _rows.length; i++) {
      final row = _rows[i];
      if (row is TurnProcessRow && rowSeqs(row.rows).contains(seq)) return i;
    }
    return null;
  }

  /// 把第 [index] 行带到视口顶（topInset + AppSpace.sm）。
  ///
  /// 行已布局：一次精确 jumpTo。行被回收：SliverList 只保留视口附近的
  /// 行，先按已布局行的行高均值估一跳把它滚进布局窗口，帧后目标行有
  /// 了精确位置再校正。两次都没安排成（行表与布局不再对应）返回 false，
  /// 调用方保留现状。
  bool _jumpToRow(int index) {
    final viewport = _centerKey.currentContext?.findRenderObject()?.parent;
    if (viewport is! RenderViewport || !viewport.hasSize) return false;
    final position = _scroll.position;
    final key = _rows[index].key;
    final laidOutTop = _laidOutRowTop(key, viewport);
    if (laidOutTop != null) {
      _alignTop(laidOutTop);
      return true;
    }
    int? minIndex;
    int? maxIndex;
    for (final row in _laidOutRows()) {
      minIndex = minIndex == null ? row.index : math.min(minIndex, row.index);
      maxIndex = maxIndex == null ? row.index : math.max(maxIndex, row.index);
    }
    if (minIndex == null || maxIndex == null) return false;
    // 行高方差大（折叠摘要行 vs 长消息行），按行号均值外推不可靠；目标在
    // 已布局范围之外时直接跳到对应端点（顶 / 底），端点必然把远端行带进
    // 布局窗口，帧后按精确位置校正。区间内未布局（两段接缝处）同样保守
    // 按方向取端点。
    final towardTop = index < minIndex || (index <= maxIndex && index * 2 < minIndex + maxIndex);
    final probe = towardTop ? position.minScrollExtent : position.maxScrollExtent;
    // 大跨度跳转跨过两个 sliver 的段边界：段大小互换后，按旧段建的
    // child 元素与行表对不上，一次性丢缓存重建（和分界重选同一做法）。
    setState(() => _historySliver = null);
    _built.remove(key);
    position.jumpTo(probe);
    // 布局跑完目标行就有了精确位置：校正到对齐视口顶。估算偏差大时目标
    // 可能还没进布局窗口，再等一帧重试（最多三帧），定位不到就停在当前处。
    void correct(int attemptsLeft) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_scroll.hasClients) return;
        final vp = _centerKey.currentContext?.findRenderObject()?.parent;
        if (vp is! RenderViewport || !vp.hasSize) return;
        final exactTop = _laidOutRowTop(key, vp);
        if (exactTop != null) {
          _alignTop(exactTop);
          return;
        }
        if (attemptsLeft > 1) correct(attemptsLeft - 1);
      });
    }
    correct(3);
    return true;
  }

  /// 平移当前滚动位置，让视口坐标 [top] 对齐到阅读列顶（topInset + AppSpace.sm）。
  void _alignTop(double top) {
    final position = _scroll.position;
    position.jumpTo((position.pixels + top - widget.topInset - AppSpace.sm).clamp(position.minScrollExtent, position.maxScrollExtent).toDouble());
  }

  double? _laidOutRowTop(String key, RenderViewport viewport) {
    for (final row in _laidOutRows()) {
      if (row.key == key) {
        return row.body.localToGlobal(Offset.zero, ancestor: viewport).dy;
      }
    }
    return null;
  }

  /// 已布局行的统一枚举：历史段与正文段两个 sliver 都走一遍，附带行号
  /// （行表里的下标）与 sliver 内 offset。默认对当前 [_rows] / [_split]；
  /// prepend 锚点要在换行表前后对位，显式传入旧表旧分界。
  Iterable<({int index, String key, RenderBox body, double offset})> _laidOutRows([List<ChatRow>? rows, int? split, bool centerOnly = false]) sync* {
    final table = rows ?? _rows;
    final at2split = split ?? _split;
    final found = <({int index, String key, RenderBox body, double offset})>[];
    void walk(GlobalKey sliverKey, int Function(int) rowAt) {
      final sliver = sliverKey.currentContext?.findRenderObject();
      if (sliver is! RenderSliverMultiBoxAdaptor) return;
      for (RenderBox? child = sliver.firstChild; child != null; child = sliver.childAfter(child)) {
        final data = child.parentData! as SliverMultiBoxAdaptorParentData;
        final sliverIndex = data.index;
        if (sliverIndex == null || data.layoutOffset == null) continue;
        final at = rowAt(sliverIndex);
        if (at < 0 || at >= table.length) continue;
        RenderBox? box = child;
        while (box != null && box is! RenderPadding) {
          box = switch (box) {
            RenderProxyBox(:final child) || RenderShiftedBox(:final child) => child,
            _ => null,
          };
        }
        if (box case RenderPadding(child: final body?) when body.hasSize) {
          // 锚在内容顶（layoutOffset + body 相对外层 Padding 的 dy）：prepend
          // 插入的 leading gap 只动行顶不动文字，与基线锚点语义一致。不读
          // body.size：本枚举器在 applyContentDimensions 布局期也会被
          // _prependCorrection 走到，彼时访问别的 RenderBox 的 size 会撞
          // sizeAccessAllowed 断言；需要高度的地方按 body.size 按需读。
          found.add((
            index: at,
            key: table[at].key,
            body: body,
            offset: data.layoutOffset! + body.localToGlobal(Offset.zero, ancestor: child).dy,
          ));
        }
      }
    }

    // prepend 锚点只认正文段：layoutOffset 是各 sliver 内的偏移，跨段不对位；
    // 分界前移把锚行吞进历史段时不校正（保持现状），与正文段锚定语义一致。
    if (!centerOnly) walk(_beforeKey, (i) => at2split - 1 - i);
    walk(_centerKey, (i) => at2split + i);
    yield* found;
  }

  /// 从行 key 反推落定消息的 seq。工具行 / 折叠组 / 草稿没有稳定 seq，返回 null。
  int? _rowSeq(String key) {
    final i = _index[key];
    if (i == null || i < 0 || i >= _rows.length) return null;
    return switch (_rows[i]) {
      UserRow(:final item) => item.seq,
      AssistantRow(:final item) => item.seq,
      NoticeRowData(:final item) => item.seq,
      _ => null,
    };
  }

  /// 视口内落定消息的 seq，覆盖历史段（before）与正文段（center）两个 sliver。
  List<int> _visibleSeqsInViewport(RenderViewport viewport, int split) {
    final result = <int>[];
    for (final row in _laidOutRows()) {
      final top = row.body.localToGlobal(Offset.zero, ancestor: viewport).dy;
      final bottom = top + row.body.size.height;
      if (bottom <= widget.topInset || top >= (_lastViewport ?? 0) - widget.bottomInset) continue;
      final seq = _rowSeq(row.key);
      if (seq != null) result.add(seq);
    }
    return result;
  }

  bool _unreadRefreshScheduled = false;

  /// 帧后合并多次触发（build / 滚动 / 布局）；build 期间写 notifier 会断言。
  void _scheduleUnreadRefresh() {
    if (_unreadRefreshScheduled) return;
    _unreadRefreshScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _unreadRefreshScheduled = false;
      if (mounted) _applyVisibleAndCompute();
    });
  }

  /// 由 [_deriveRows] 调用；实际计算放到帧后，读 provider 的最新快照。
  void _updateUnread(ChatState s) => _scheduleUnreadRefresh();

  /// 可见消息标看过 + 重算上下方未读。
  /// 自己发的（UserChatItem）直接看过；其余消息进入可见区才看过。
  void _applyVisibleAndCompute() {
    if (!mounted) return;
    final s = ref.read(chatProvider(widget.sessionId));
    if (s.loading) return;
    final items = s.items;
    final viewport = _centerKey.currentContext?.findRenderObject()?.parent;
    if (viewport is! RenderViewport || !viewport.hasSize) return;
    final read = ref.read(chatReadProvider.notifier);

    // 进入可见区的落定消息即看过，只增不减，没有计时器，也不区分发送方。
    // 发出消息会强制回底，自己发的也会在下一次可见性计算里被打标。
    // 历史段与正文段两个 sliver 都要枚举，往上翻历史时同样打标。
    final visible = _visibleSeqsInViewport(viewport, _split);
    read.markSeen(widget.sessionId, visible);
    final seen = ref.read(chatReadProvider).seenOf(widget.sessionId);

    // 分界取可见区最上方那条落定消息；没有可见落定消息时沿用水位。
    final anchor = visible.isEmpty ? _unreadAnchorSeq : visible.reduce((a, b) => a < b ? a : b);
    if (anchor == null) return;
    _unreadAnchorSeq = anchor;
    final snap = computeUnread(items, seen, anchorSeq: anchor, hasMoreHistory: s.hasMoreHistory);
    _unread.value = snap;
    _belowUnread.value = snap.belowCount;
  }

  /// 主动读到底：当前所有未读一次性标为看过，收起浮层。
  void _markAllRead() {
    final items = _builtState?.items ?? const <ChatItem>[];
    final read = ref.read(chatReadProvider.notifier);
    read.markSeen(widget.sessionId, allUnreadSeqs(items, ref.read(chatReadProvider).seenOf(widget.sessionId)));
    _dismissUnread();
    _belowUnread.value = 0;
  }

  /// [byUser] 只在点回底按钮 / 主动手势滚到底时为 true；进会话、chatReveal、
  /// 布局变化等自动落底不传（默认 false）。
  void jumpToBottom({bool byUser = false}) {
    _pinned = true;
    _goingUp = false;
    _followNow = true;
    _snapNext = true;
    _stopGlide();
    _showJump.value = false;
    if (byUser) _markAllRead();
    _follow();
  }

  void _reportScrolledUnder(ScrollMetrics m) {
    final target = widget.scrolledUnder;
    if (target == null) return;
    target.value = (m.extentBefore / 24).clamp(0.0, 1.0);
  }

  /// A dimension correction can end a ballistic activity during layout.
  /// Publish notifier/provider changes only after that frame, using the
  /// final geometry rather than a snapshot from an intermediate layout pass.
  void _consumeScrollMetrics(ScrollMetrics metrics, void Function(ScrollMetrics) consume) {
    if (SchedulerBinding.instance.schedulerPhase == SchedulerPhase.persistentCallbacks) {
      final session = widget.sessionId;
      final position = _scroll.hasClients ? _scroll.position : null;
      _afterFrame(() {
        if (_scroll.hasClients && widget.sessionId == session && identical(_scroll.position, position)) {
          consume(_scroll.position);
        }
      });
    } else {
      consume(metrics);
    }
  }

  bool _onMetrics(ScrollMetricsNotification n) {
    if (n.depth != 0) return false;
    _consumeScrollMetrics(n.metrics, _applyMetrics);
    return false;
  }

  void _applyMetrics(ScrollMetrics metrics) {
    _reportScrolledUnder(metrics);
    // The reveal grows the reply between state updates.
    if (_glidable && _pinned && !_held && _scroll.hasClients && !_atBottom(0.5) && _atBottom(_glideReach)) {
      if (_userHasList) {
        _followWaiting = true;
      } else {
        _startGlide();
      }
    } else if (_glidable && _pinned && !_held && _scroll.hasClients && !_atBottom(_glideReach)) {
      // Too far to glide, with no new state to set off a follow: the jump it would do.
      if (_userHasList) {
        _followWaiting = true;
      } else {
        _follow();
      }
    }
    // 点开的内容往下长出了视口:不再算贴底,之后的新内容不把它顶走。
    //
    // 例外是刚点开思考块那一刻交来的意图:流式且点开前贴底的展开想跟着
    // 新内容走,这里的几何(_held 拦着跟随、点开变高后不再贴底)恰恰是要
    // 绕开的——解除 _held、保持贴底,让上面的跟随分支接管。离底或非流式
    // 的展开没有新内容可跟,维持锚定。事件消费一次就清掉。
    if (_held && _pinned && !_atBottom()) {
      final intent = _expandIntent;
      _expandIntent = null;
      if (intent != null && intent.streaming && intent.pinnedBefore) {
        _held = false;
      } else {
        _pinned = false;
        if (!_showJump.value && !_atBottom(160)) _showJump.value = true;
      }
    }
  }

  bool _onScroll(ScrollNotification n) {
    if (n.depth != 0) return false;
    // Dismiss the keyboard only for this list's own drag and a focused text
    // input in its scope. SelectionArea also takes focus, but losing it clears
    // the message's selection.
    if (n is ScrollUpdateNotification && n.dragDetails != null && FocusScope.of(context).hasFocus) {
      final focus = FocusManager.instance.primaryFocus;
      final focusContext = focus?.context;
      if (focusContext != null && focusContext.mounted) {
        final editor = focusContext.findAncestorStateOfType<EditableTextState>();
        if (editor != null && !editor.widget.readOnly && identical(editor.widget.focusNode, focus)) {
          editor.widget.focusNode.unfocus();
        }
      }
    }
    _consumeScrollMetrics(n.metrics, (metrics) => _applyScroll(n, metrics));
    return false;
  }

  void _applyScroll(ScrollNotification n, ScrollMetrics metrics) {
    _reportScrolledUnder(metrics);
    if (n is UserScrollNotification) {
      _held = false;
    }
    // 滚动中视野在变：帧后重算曝光看过与上下方未读。
    _scheduleUnreadRefresh();
    if (n is UserScrollNotification && n.direction == ScrollDirection.forward) {
      // 手指往下拖 = 往回看:立刻停止跟随,别和用户抢。
      _pinned = false;
      _goingUp = true;
      // 离底翻历史时收起浮窗——它只在贴底、有新内容时短暂出现。
      _dismissUnread();
    } else if (n is UserScrollNotification && n.direction == ScrollDirection.reverse) {
      _goingUp = false;
    } else if (_gliding) {
      // Our own motion: still following, however far behind it is for now.
    } else if (n is ScrollEndNotification) {
      _goingUp = false;
      // Behind only because following waited: that isn't the user leaving.
      if (!_followWaiting || !_pinned) _pinned = _atBottom();
      // The activity that ended is still being replaced.
      scheduleMicrotask(() {
        if (mounted) _resumeFollow();
      });
    } else if (n is ScrollUpdateNotification && !_goingUp && !_followWaiting) {
      _pinned = _atBottom();
    }
    // Show only after leaving the bottom area; once shown, keep it until
    // the list is pinned again. A single threshold reverses the fade on
    // every tiny scroll/layout oscillation around 160.
    final far = !_atBottom(_showJump.value ? 24 : 160);
    if (_showJump.value != far) _showJump.value = far;
    _maybeLoadOlder(metrics);
  }

  void _maybeLoadOlder(ScrollMetrics metrics) {
    if (metrics.pixels - metrics.minScrollExtent > 800) return;
    final state = ref.read(chatProvider(widget.sessionId));
    if (state.hasMoreHistory && !state.loadingOlder && !state.loading) {
      ref.read(chatProvider(widget.sessionId).notifier).loadOlder();
    }
  }

  // ---------------------------------------------------------------------------
  // 行与分界

  void _deriveRows(
    ChatState s, {
    required bool foldTurns,
    List<TurnArtifacts> artifacts = const [],
    bool compactTools = false,
  }) {
    final previous = _builtState;
    if (s.loading || !foldTurns) {
      _settling.clear();
    } else if (_pinned && previous != null && !previous.loading && !identical(previous.turns, s.turns)) {
      // 只在眼前这一轮结束时平滑收起；冷打开、加载历史和往上翻时直接收起。
      final runningTurns = {
        for (final turn in previous.turns)
          if (turn.running) turn.startSeq,
      };
      for (final turn in s.turns) {
        if (!turn.running && runningTurns.contains(turn.startSeq) && (turn.endReason?.isCompleted ?? false)) {
          _settling.add('tp${turn.startSeq}');
        }
      }
    }
    final changed = !identical(s, previous);
    _builtState = s;
    final inputs = (
      foldTurns,
      compactTools,
      artifacts,
      s.items,
      s.approvals,
      s.questions,
      s.pending,
      s.running,
      s.autoAnswered,
      s.commands,
      s.turns,
    );
    if (_rowsInputs == inputs) {
      // Nothing the rows are made of changed, but what they read from the
      // controller (branch points, reply ids) may have.
      if (changed) _forgetBuiltRows();
      return;
    }
    _rowsInputs = inputs;
    _held = false;
    final previousRows = _rows;
    final previousKeys = _index;
    final previousSplit = _split;
    final previousOldest = _oldestRowSeq;
    _oldestRowSeq = s.items
        .map(
          (item) => switch (item) {
            UserChatItem(:final seq) => seq,
            AssistantChatItem(:final seq) => seq,
            ToolChatItem(:final seq) => seq,
            NoticeChatItem(:final seq) => seq,
          },
        )
        .whereType<int>()
        .firstOrNull;
    final oldestCommand = s.commands.map((command) => command.seq).whereType<int>().firstOrNull;
    if (oldestCommand != null) _oldestRowSeq = math.min(_oldestRowSeq ?? oldestCommand, oldestCommand);
    // A page can restore an older turn boundary and fold existing items
    // without adding a message or command of its own.
    final oldestTurn = s.turns.firstOrNull?.startSeq;
    if (oldestTurn != null) _oldestRowSeq = math.min(_oldestRowSeq ?? oldestTurn, oldestTurn);
    final prepended = previousOldest != null && _oldestRowSeq != null && _oldestRowSeq! < previousOldest;
    _rows = _rowCache.update(s, foldTurns: foldTurns, artifacts: artifacts, compactTools: compactTools);
    _index = _rowCache.index;
    _updateUnread(s);
    // Only a draft streaming on keeps the other rows' widgets: anything else
    // may change what a row shows beyond its own item (running, pending,
    // later items, controller lookups).
    final draftSays = _draftHasWords(s.items);
    final unchanged = _rowCache.unchangedPrefix;
    if (unchanged == null || draftSays != _draftSays) {
      _forgetBuiltRows();
    } else if (unchanged < previousSplit) {
      _historySliver = null;
    }
    _draftSays = draftSays;
    // 被插话切开的轮:前几片的摘要行(`tp<轮起点>@<插话>`)跟最后一片一起收。
    // 这一帧没建出来的(在屏幕外)不留到以后:翻回去时不该再播一遍。
    if (_settling.isNotEmpty) {
      for (final row in _rows) {
        if (row is TurnProcessRow &&
            row.cut != null &&
            _settling.contains('tp${row.trace.startSeq}') &&
            _settling.add(row.key)) {
          final key = row.key;
          _afterFrame(() => _settling.remove(key));
        }
      }
      _settling.removeWhere((key) => !_index.containsKey(key));
    }
    _autoAnswered = s.autoAnswered;
    if (!identical(previousKeys, _index)) {
      _markFresh(previousKeys, hadPending: previousRows.any((row) => row is PendingRow), loading: s.loading);
    }

    if (s.pending.length > _lastPendingCount) {
      // 自己刚发了消息:无论之前翻到哪,都回到底部。
      _pinned = true;
      _goingUp = false;
      _followNow = true;
      _scheduleUnreadRefresh();
    }
    _lastPendingCount = s.pending.length;

    if (!s.loading && _splitChosen && prepended) {
      // Restoring turn metadata can also change rows after a valid center.
      // Capture them using the previous split; keep that center if it survives.
      if (!_pinned) _rememberPrependAnchor(previousRows, previousSplit);
      for (final row in _rows.whereType<TurnFootnoteRow>()) {
        // This restored footnote is history, not a new row that should grow in.
        if (row.trace.startSeq < previousOldest) _fresh.remove(row.key);
      }
      final first = previousRows.skip(previousSplit).where((row) => _index.containsKey(row.key)).firstOrNull;
      if (first case AssistantRow(:final key)) {
        // Prepending can change the gap before the first surviving forward
        // row. Lay out that history change with the prepend correction.
        _snapPaddingKey = key;
        _afterFrame(() {
          if (_snapPaddingKey == key) _snapPaddingKey = null;
        });
      }
    }

    if (s.loading) {
      // (重新)加载中:等首个快照到了再定分界,别把整段历史放进 after 段。
      _splitChosen = false;
      _splitKey = null;
    } else if (!_splitChosen) {
      _splitChosen = true;
      _splitKey = _lastStableKey(beforeSeq: s.runningTurn?.startSeq);
      _snapNext = true;
    } else if (_splitKey == null && prepended) {
      // A partial window can have no stable row before its running turn.
      // Reselect only from newly loaded history, never from the old forward
      // segment when completion removes the running-turn cutoff.
      _splitKey = _lastStableKey(beforeSeq: math.min(previousOldest, s.runningTurn?.startSeq ?? previousOldest));
      for (var i = 0; i < _split; i++) {
        _fresh.remove(_rows[i].key);
      }
    } else if (_splitKey != null && !_index.containsKey(_splitKey)) {
      // 锚点行被替换(重新同步后结构变了):重新分界,贴底时跟上。
      final folded = _rows.whereType<TurnProcessRow>().where((row) => row.rows.any((child) => child.key == _splitKey));
      _splitKey = folded.isEmpty ? _lastStableKey(beforeSeq: s.runningTurn?.startSeq) : folded.first.key;
    }

    if (_split != previousSplit) _historySliver = null;

    if (uiTraceEnabled) {
      uiTrace('chat-list', 'rows', {
        'rows': _rows.length,
        'split': _split,
        'loading': s.loading,
        'pinned': _pinned,
        'held': _held,
      });
    }
    if (s.hasMoreHistory) {
      // 内容不满一屏时没有滚动事件可等:帧后看一眼是否已经在顶端。
      _afterFrame(() {
        if (_scroll.hasClients) _maybeLoadOlder(_scroll.position);
      });
    }

    if (_pinned) {
      _follow();
    }
  }

  /// Drafts trail the list (no seq yet).
  static bool _draftHasWords(List<ChatItem> items) {
    for (var i = items.length - 1; i >= 0; i--) {
      switch (items[i]) {
        case AssistantChatItem(seq: null, :final text) when text.trimLeft().isNotEmpty:
          return true;
        case AssistantChatItem(seq: null) || ToolChatItem(seq: null):
          continue;
        default:
          return false;
      }
    }
    return false;
  }

  /// 这次派生里新出现的行,哪些要淡入上移。
  ///
  /// 只认打开会话之后、在底部新长出来的"消息":气泡、回复、卡片、提示。
  /// 重新分组(三次调用并成一组、一轮结束收起过程)换了主键但不是新内容,
  /// 不播;回显的用户消息替换的是刚才的乐观气泡,也不播。
  void _markFresh(Map<String, int> previous, {required bool hadPending, required bool loading}) {
    _fresh.removeWhere((key, _) => !_index.containsKey(key));
    if (!_splitChosen || loading) return;
    final split = _split;
    var order = 0;
    for (var i = split; i < _rows.length; i++) {
      final row = _rows[i];
      if (previous.containsKey(row.key)) continue;
      final animate = switch (row) {
        PendingRow() ||
        AssistantRow() ||
        ToolCallRow() ||
        NoticeRowData() ||
        ApprovalRow() ||
        QuestionRow() ||
        ChangeCardRow() ||
        ArtifactCardRow() ||
        CommandNoticeRow() ||
        TurnFootnoteRow() => true,
        UserRow() => !hadPending,
        _ => false,
      };
      if (animate) _fresh[row.key] = order++;
    }
  }

  /// build 期间不能改 notifier(会在同一帧标脏别的元素):挪到帧后。
  void _afterFrame(VoidCallback action) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) action();
    });
  }

  String? _lastStableKey({int? beforeSeq}) {
    for (var i = _rows.length - 1; i >= 0; i--) {
      final row = _rows[i];
      if (!row.stable) continue;
      // A durable message in the running turn can still be folded away.
      // Keep the whole turn after the center, including steering pieces,
      // so its completion cannot move the history the person is reading.
      if (beforeSeq != null) {
        final seq = switch (row) {
          UserRow(:final item) => item.seq,
          AssistantRow(:final item) => item.seq,
          NoticeRowData(:final item) => item.seq,
          TurnProcessRow(:final trace) => trace.endSeq,
          TurnFootnoteRow(:final trace) => trace.endSeq,
          CommandNoticeRow(:final notice) => notice.seq,
          _ => null,
        };
        if (seq == null || seq >= beforeSeq) continue;
      }
      return row.key;
    }
    return null;
  }

  int get _split {
    final key = _splitKey;
    if (key == null) return 0;
    final i = _index[key];
    return i == null ? 0 : i + 1;
  }

  void _rememberPrependAnchor(List<ChatRow> previousRows, int previousSplit) {
    // 调用点在换行表的同一帧、重新布局之前：两个 sliver 的 children 仍按
    // 旧表旧分界建着，枚举器按旧表行号取 key 与屏幕一一对应。
    for (final row in _laidOutRows(previousRows, previousSplit, true)) {
      if (!_index.containsKey(row.key)) continue;
      final viewport = RenderAbstractViewport.of(row.body);
      final top = row.body.localToGlobal(Offset.zero, ancestor: viewport).dy;
      if (top + row.body.size.height <= widget.topInset || top >= (_lastViewport ?? 0) - widget.bottomInset) continue;
      _prependAnchor = (key: row.key, offset: row.offset);
      return;
    }
  }

  double _prependCorrection() {
    final anchor = _prependAnchor;
    _prependAnchor = null;
    if (anchor == null) return 0;
    for (final row in _laidOutRows(_rows, _split, true)) {
      if (row.key == anchor.key) return row.offset - anchor.offset;
    }
    return 0;
  }

  // ---------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(chatProvider(widget.sessionId));
    _running = s.running;
    // Her conversation reads as talk: marks out, what she used folded away.
    _hers = ref.watch(companionSessionFilterProvider)(ref.watch(activeHostProvider), widget.sessionId);
    _deriveRows(
      s,
      foldTurns: _hers || ref.watch(settingsProvider.select((s) => s.foldCompletedTurns)),
      artifacts: ref.watch(sessionArtifactsProvider(widget.sessionId)),
      compactTools: _hers,
    );
    final rows = _rows;
    final split = _split;
    _fluid = AppMotion.fluid(context);
    final motion = AppMotion.of(context, AppMotion.quick);
    // A language switch rebuilds every element (app.dart) without an
    // inherited change; rows hold [appL10n] strings in their arguments.
    final locale = AppLocale.current;
    final themeStyle = DshThemeStyle.of(context);
    final shapes = themeStyle.shapes;
    final divider = themeStyle.components.turnDivider;
    final dividerColor = divider == ThemeTurnDivider.none ? null : Theme.of(context).colorScheme.outlineVariant;
    if (motion != _builtMotion ||
        locale != _builtLocale ||
        shapes != _builtShapes ||
        divider != _builtDivider ||
        dividerColor != _builtDividerColor) {
      _builtMotion = motion;
      _builtLocale = locale;
      _builtShapes = shapes;
      _builtDivider = divider;
      _builtDividerColor = dividerColor;
      _forgetBuiltRows();
    }

    // Images in replies read this conversation's workspace.
    final headroom = ref.watch(petHeadroomProvider);
    ref.listen(petHeadroomProvider, (_, _) {
      if (_pinned) _follow();
    });
    // Back in the app to read a result (a finished phone task): the newest line.
    ref.listen(chatRevealProvider, (_, reveal) {
      if (reveal?.sessionId == widget.sessionId) jumpToBottom();
    });
    final list = MarkdownImageScope(
      sessionId: widget.sessionId,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final viewport = constraints.maxHeight;
          if (_lastViewport != null && _lastViewport != viewport && _pinned) {
            _follow();
          }
          // The chat page's pet stands over the composer: the last line
          // stops clear of it (0 without a pet).
          final bottomPad = widget.bottomInset + AppSpace.sm + headroom;
          final anchor = viewport <= 0 ? 1.0 : ((viewport - bottomPad) / viewport).clamp(0.0, 1.0);
          final anchorPixels = viewport * anchor;
          if (_lastViewport != null && !_pinned && _scroll.hasClients) {
            // The composer can shrink when a turn ends. Preserve the same
            // visible history as its bottom-anchored viewport grows, without
            // ending a drag or fling with jumpTo.
            final shift = anchorPixels - _anchorPixels;
            if (shift != 0) _scroll.position.correctBy(shift);
          }
          _lastViewport = viewport;
          _anchorPixels = anchorPixels;

          return Stack(
            children: [
              Listener(
                onPointerDown: (_) {
                  _fingers++;
                  // The list stops where it is, under the finger.
                  if (_gliding) {
                    _stopGlide();
                    _followWaiting = true;
                  }
                  _held = true;
                },
                onPointerUp: (_) => _onFingerUp(),
                onPointerCancel: (_) => _onFingerUp(),
                child: NotificationListener<ScrollMetricsNotification>(
                  onNotification: _onMetrics,
                  child: NotificationListener<ScrollNotification>(
                    onNotification: _onScroll,
                    child: CustomScrollView(
                      controller: _scroll,
                      physics: _physics,
                      // Material's stretch indicator moves the painted first
                      // row even while clamping physics holds its pixels.
                      scrollBehavior: ScrollConfiguration.of(context).copyWith(overscroll: false),
                      center: _centerKey,
                      anchor: anchor,
                      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.manual,
                      slivers: [
                        SliverToBoxAdapter(child: SizedBox(height: widget.topInset + AppSpace.sm)),
                        SliverToBoxAdapter(
                          key: _historyKey,
                          child: _HistoryHeader(
                            loading: s.loadingOlder || (s.loading && rows.isEmpty),
                            hasMore: s.hasMoreHistory,
                          ),
                        ),
                        _historySliver ??= SliverList(
                          key: _beforeKey,
                          delegate: SliverChildBuilderDelegate(
                            (context, i) => _buildRow(split - 1 - i),
                            childCount: split,
                            findChildIndexCallback: (key) {
                              final i = key is ValueKey<String> ? _index[key.value] : null;
                              return i == null || i >= split ? null : split - 1 - i;
                            },
                          ),
                        ),
                        SliverList(
                          key: _centerKey,
                          delegate: _ForwardRowDelegate(
                            (context, i) => _buildRow(split + i, forward: (context: context, slot: i)),
                            childCount: rows.length - split,
                            findChildIndexCallback: (key) {
                              final i = key is ValueKey<String> ? _index[key.value] : null;
                              return i == null || i < split ? null : i - split;
                            },
                          ),
                        ),
                        SliverToBoxAdapter(child: SizedBox(height: bottomPad)),
                      ],
                    ),
                  ),
                ),
              ),
              // 浮层与阅读列边缘、与输入条之间都是 12(和顶栏、输入条同一层);
              // 手机上阅读列就是整屏宽。
              // 上方未读胶囊贴在阅读列右上角；回底按钮在右下角，两者不抢位置。
              Positioned(
                right: math.max(0.0, (constraints.maxWidth - AppSpace.readingWidth) / 2) + AppSpace.floatInset,
                top: widget.topInset + 12,
                child: _unreadPill(),
              ),
              Positioned(
                right: math.max(0.0, (constraints.maxWidth - AppSpace.readingWidth) / 2) + AppSpace.floatInset,
                bottom: widget.bottomInset + 12,
                child: _jumpButton(s),
              ),
            ],
          );
        },
      ),
    );
    return ChatExpandIntent(
      notifier: _expandIntentNotifier,
      child: ChatViewportPinned(notifier: _pinnedNotifier, child: list),
    );
  }

  Widget _buildRow(int index, {({BuildContext context, int slot})? forward}) {
    final row = _rows[index];
    final previous = index > 0 ? _rows[index - 1] : null;
    final gap = _gapBefore(row, previous, _builtShapes);
    final divided = _builtDivider != ThemeTurnDivider.none && previous != null && _isUser(row) && !_isUser(previous);
    final fresh = _fresh.remove(row.key);
    // A row's first appearance (fade in, settle) plays once: that build is
    // not kept, or scrolling back to the row would play it again.
    final reusable = fresh == null && !_settling.contains(row.key);
    final built = _built[row.key];
    if (reusable &&
        built != null &&
        identical(built.row, row) &&
        built.gap == gap &&
        built.divided == divided &&
        built.slot == forward?.slot) {
      return built.widget;
    }
    if (!reusable) {
      if (index < _split) _historySliver = null;
      _built.remove(row.key);
    }
    Widget? body;
    Widget makeRow() => body = _rowFrame(row, gap, fresh, divided);
    // Forward rows cache the SDK's complete child. Its semantics index belongs
    // to this slot; a moved row needs a new wrapper even when its body is stable.
    final frame = forward == null
        ? makeRow()
        : SliverChildBuilderDelegate((_, _) => makeRow()).build(forward.context, forward.slot)!;
    if (reusable && body != null) {
      _built[row.key] = (row: row, gap: gap, divided: divided, slot: forward?.slot, widget: frame);
    }
    return frame;
  }

  Widget _rowFrame(ChatRow row, double gap, int? fresh, [bool divided = false]) {
    final gutter = _builtShapes.gutter;
    final padding = EdgeInsets.fromLTRB(gutter, gap, gutter, 0);
    final body = StreamFadeIn(
      enabled: fresh != null,
      index: fresh ?? 0,
      rise: row is UserRow || row is PendingRow,
      child: _rowWidget(row),
    );
    return KeyedSubtree(
      key: ValueKey<String>(row.key),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: AppSpace.readingWidth),
          // 撑满阅读宽度:否则短行(用户气泡、提示行)会被 Center 居中。
          child: row is AssistantRow
              // 等待和思考算过程行,正文不算:接上正文时间距缓缓让开,回复不跳。
              ? AnimatedPadding(
                  duration: row.key == _snapPaddingKey ? Duration.zero : AppMotion.of(context, AppMotion.quick),
                  curve: AppMotion.std,
                  padding: padding,
                  child: SizedBox(width: double.infinity, child: body),
                )
              : Container(
                  width: double.infinity,
                  padding: padding,
                  // Painted over the gap this row already has: its height stays.
                  foregroundDecoration: divided
                      ? _TurnDividerDecoration(_builtDivider, _builtDividerColor!, gap, gutter)
                      : null,
                  child: body,
                ),
        ),
      ),
    );
  }

  /// 过程行:工具、工具组、只有思考的回复(或还在等第一个字:接上来多半是思考,
  /// 间距先按它算,交接时不跳)、斜杠指令、非错误提示。
  /// 它们自带上下 4 的留白,彼此之间不再加间距(图形块之间正好 8)。
  static bool _isProcess(ChatRow? row) => switch (row) {
    ToolCallRow() || ToolGroupRow() || CommandNoticeRow() => true,
    AssistantRow(:final item) => item.text.trimLeft().isEmpty && (item.reasoning.trim().isNotEmpty || item.streaming),
    NoticeRowData(:final item) => item.kind != 'error',
    _ => false,
  };
  static bool _isUser(ChatRow? row) => switch (row) {
    UserRow() => true,
    PendingRow(:final prompt) => !prompt.isBackgroundTask,
    _ => false,
  };

  /// 换轮 24、同一轮 8、相邻过程行 0、卡片 12、脚注 4(全是 4 的倍数),
  /// 启用主题包时遵循主题声明的 [ThemeShapeSpec.turnGap] 与 [ThemeShapeSpec.inTurnGap]。
  static double _gapBefore(ChatRow row, ChatRow? previous, [ThemeShapeSpec shapes = const ThemeShapeSpec()]) {
    if (previous == null) return 0;
    if (_isUser(row)) return _isUser(previous) ? shapes.inTurnGap : shapes.turnGap;
    if (_isProcess(row) && _isProcess(previous)) return 0;
    if (row is ApprovalRow || row is QuestionRow || row is ChangeCardRow || row is ArtifactCardRow) {
      return AppSpace.md;
    }
    if (row is TurnFootnoteRow) return AppSpace.xs;
    return shapes.inTurnGap;
  }

  Widget _pendingBubble(PendingPrompt prompt) {
    if (prompt.isBackgroundTask) {
      return BackgroundTaskNotice(key: ValueKey((widget.sessionId, prompt.requestId, prompt.inboxId)), prompt: prompt);
    }
    if (dshUiReplyChip(prompt.text) case final label? when !prompt.failed) {
      return DshUiReplyChip(label: label, pending: true);
    }
    final chat = ref.read(chatProvider(widget.sessionId).notifier);
    final (label, icon) = switch ((prompt.slot, prompt.mode)) {
      // In the inbox with no turn to take it: stopped elsewhere, or before
      // this app looked.
      (_?, _) when !_running => (appL10n.chatUnsent, AppIcons.paused),
      (InboxSlot.nextStep, _) => (appL10n.chatSteerNextStep, AppIcons.steer),
      (InboxSlot.nextTurn, _) => (appL10n.chatQueuedAfterTurn, AppIcons.queued),
      (null, SendMode.steer) => (appL10n.chatSteering, AppIcons.steer),
      (null, SendMode.queue) => (appL10n.chatQueued, AppIcons.queued),
      (null, SendMode.interrupt) => (appL10n.chatStoppingTurn, AppIcons.interrupt),
      (null, SendMode.now) => (appL10n.chatSending, AppIcons.queued),
    };
    final canAct = prompt.inboxId != null;
    return UserBubble(
      text: withoutAppNotes(prompt.text),
      attachments: prompt.attachments.isEmpty ? null : SentAttachments.pending(prompt.attachments),
      pendingLabel: prompt.failed ? appL10n.chatFailedSubmission : label,
      pendingIcon: prompt.failed ? AppIcons.error : icon,
      pendingActions: [
        if (prompt.failed && prompt.resendable) (appL10n.chatEditFailedSubmission, () => _editFailedSubmission(prompt)),
        if (canAct && prompt.resendable && widget.onSendNow != null)
          (_running ? appL10n.chatSendNow : appL10n.commonSend, () => widget.onSendNow!(prompt)),
        if (canAct && _running && prompt.slot == InboxSlot.nextTurn)
          (appL10n.chatSwitchToSteer, () => chat.steerQueued(prompt)),
        if (canAct && widget.onWithdraw != null) (appL10n.chatWithdraw, () => widget.onWithdraw!(prompt)),
      ],
    );
  }

  Future<void> _editFailedSubmission(PendingPrompt prompt) async {
    final sessionId = widget.sessionId;
    final client = ref.read(activeConnectionProvider).value?.client;
    final generation = client?.mux.generation;
    final readyNumber = client?.mux.lastReadyGenerationNumber;
    var retired = false;
    final connection = ref.listenManual(activeConnectionProvider.select((c) => c.value?.client), (_, next) {
      if (!identical(next, client)) retired = true;
    });
    var text = withoutAppNotes(prompt.text);
    try {
      final edited = await showAppDialog<String>(
        context: context,
        builder: (dialog) => AlertDialog(
          title: Text(appL10n.chatEditFailedSubmission),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextFormField(
                  initialValue: text,
                  onChanged: (value) => text = value,
                  autofocus: true,
                  minLines: 2,
                  maxLines: 8,
                ),
                if (prompt.attachments.isNotEmpty) SentAttachments.pending(prompt.attachments),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dialog), child: Text(appL10n.commonCancel)),
            TextButton(onPressed: () => Navigator.pop(dialog, text), child: Text(appL10n.commonSend)),
          ],
        ),
      );
      if (edited == null ||
          !mounted ||
          retired ||
          widget.sessionId != sessionId ||
          !identical(ref.read(activeConnectionProvider).value?.client, client) ||
          !identical(client?.mux.generation, generation) ||
          client?.mux.lastReadyGenerationNumber != readyNumber) {
        return;
      }
      // Emptied: as before, nothing to send (the notes alone are not a message).
      final retry = edited.trim().isEmpty ? edited : withAppNotesOf(prompt.text, edited);
      await ref.read(chatProvider(sessionId).notifier).retryFailed(prompt, retry);
    } finally {
      connection.close();
    }
  }

  // ---------------------------------------------------------------------------
  // 消息操作:分叉打开的是一个新对话,原对话不动。

  /// This is the companion's conversation (伙伴小屋).
  bool _hers = false;

  Widget _reply(AssistantChatItem item, bool showActions, TurnTrace? footnote) {
    // Her expression and action marks move her in the room; here they are not words.
    if (_hers && companionHasMarks(item.text, streaming: item.streaming)) {
      item = replyWithText(item, companionWithoutMarks(item.text, streaming: item.streaming));
    }
    // A picture a media card shows is not drawn again in the reply.
    if (item.text.contains('![')) {
      if (withoutShownImages(item.text, ref.read(sessionMediaPathsProvider(widget.sessionId))) case final text?) {
        item = replyWithText(item, text);
      }
    }
    final chat = ref.read(chatProvider(widget.sessionId).notifier);
    final branchable = chat.branchPointAfter(item) != null;
    // 「重新回答」: the conversation's last reply, its turn over cleanly.
    final prompt = branchable && widget.onResend != null
        ? regenerablePrompt(ref.read(chatProvider(widget.sessionId)), item)
        : null;
    final message = AssistantMessage(
      item: item,
      sessionId: widget.sessionId,
      showActions: showActions,
      onBranch: branchable ? () => _branch(item) : null,
      branching: _forkingId == item.id,
      onRegenerate: prompt == null ? null : () => _regenerate(item, prompt),
      regenerating: _regeneratingId == item.id,
      onQuote: widget.onQuote == null ? null : _quote,
      footnote: footnote == null ? null : _footnote(footnote),
    );
    // Always in a scope, so a reply that grows a visual block keeps its
    // State; only replies that carry one pay for working out whether it can
    // still be answered.
    final s = ref.read(chatProvider(widget.sessionId));
    return DshUiScope(
      sessionId: widget.sessionId,
      messageId: item.id,
      state: !item.text.contains('dsh-ui') && !item.text.contains('{')
          ? DshUiState.expired
          : dshUiStateFor(
              items: s.items,
              messageId: item.id,
              running: s.running,
              pending: [for (final p in s.pending) p.text],
            ),
      onReply: chat.send,
      onAskResend: chat.send,
      child: message,
    );
  }

  Widget _footnote(TurnTrace trace) => Consumer(
    builder: (context, ref, _) => TurnFootnote(
      trace: trace,
      notes: ref.watch(nativeTurnNoteProvider((widget.sessionId, trace.turn))),
      onTap: () => showTrajectorySheet(context, sessionId: widget.sessionId, turn: trace.turn),
    ),
  );

  Future<void> _branch(AssistantChatItem item) async {
    if (_forkingId != null || _regeneratingId != null) return;
    _clearBuiltRows(() => _forkingId = item.id);
    try {
      final messenger = ScaffoldMessenger.maybeOf(context);
      final outcome = await ref.read(chatProvider(widget.sessionId).notifier).branchAfter(item);
      if (outcome == null || !mounted) return;
      _openFork(outcome, messenger, appL10n.chatContinuedInNewChat);
    } finally {
      if (mounted) _clearBuiltRows(() => _forkingId = null);
    }
  }

  /// 「重新回答」: read the prompt's images back, fork just before it, open
  /// the fork, and let the screen send the prompt there again. The source
  /// stays as it was. A failure before the fork stays here, in the banner.
  Future<void> _regenerate(AssistantChatItem item, UserChatItem prompt) async {
    final resend = widget.onResend;
    if (resend == null || _forkingId != null || _regeneratingId != null) {
      return;
    }
    // Image loading precedes the controller operation. Keep that preparation
    // attached to the connection on which the user chose to regenerate.
    final sessionId = widget.sessionId;
    final client = ref.read(activeConnectionProvider).value?.client;
    final generation = client?.mux.generation;
    final readyGeneration = client?.mux.lastReadyGenerationNumber;
    var retired = false;
    final connection = ref.listenManual(activeConnectionProvider.select((c) => c.value?.client), (_, next) {
      if (!identical(next, client)) retired = true;
    });
    bool current() =>
        mounted &&
        !retired &&
        widget.sessionId == sessionId &&
        identical(ref.read(activeConnectionProvider).value?.client, client) &&
        identical(client?.mux.generation, generation) &&
        client?.mux.lastReadyGenerationNumber == readyGeneration;
    _clearBuiltRows(() => _regeneratingId = item.id);
    try {
      final messenger = ScaffoldMessenger.maybeOf(context);
      final chat = ref.read(chatProvider(sessionId).notifier);
      final List<DraftAttachment> images;
      try {
        images = await resendImages(prompt, (image) => sessionImageBytes(ref, sessionId, image));
      } catch (_) {
        if (current()) chat.reportError(appL10n.chatReadOriginalImageFailed);
        return;
      }
      if (!current()) return;
      final outcome = await chat.forkBeforePrompt(prompt, action: appL10n.chatRegenerateFailed);
      if (outcome == null || !current()) return;
      _openFork(outcome, messenger, appL10n.chatRegeneratedInNewChat);
      // This list goes with the switch; the screen stays and sends.
      unawaited(resend(outcome.sessionId, prompt.text, images));
    } finally {
      connection.close();
      if (mounted) _clearBuiltRows(() => _regeneratingId = null);
    }
  }

  Future<void> _editPrompt(UserChatItem item) async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    final compose = widget.onEditPrompt;
    final outcome = await ref.read(chatProvider(widget.sessionId).notifier).forkBeforePrompt(item);
    if (outcome == null || !mounted) return;
    final attached = item.images.isNotEmpty || item.files.isNotEmpty;
    _openFork(outcome, messenger, attached ? appL10n.chatOpenedInNewChatReattach : appL10n.chatOpenedInNewChat);
    compose?.call(withoutAppNotes(item.text));
  }

  /// Switches to the fork; the toast offers the way back.
  void _openFork(ForkOutcome outcome, ScaffoldMessengerState? messenger, String message) {
    final source = widget.sessionId;
    final current = ref.read(currentSessionProvider.notifier);
    unawaited(ref.read(sessionsProvider.notifier).refresh());
    current.select(outcome.sessionId);
    final left = outcome.leftQueued;
    final text = left == 0 ? message : appL10n.chatForkQueuedLeft(message, left);
    void back() => current.select(source);
    if (widget.onToast case final toast?) {
      toast(text, actionLabel: appL10n.chatReturnToOriginal, onAction: back);
      return;
    }
    messenger?.showSnackBar(
      SnackBar(
        content: Text(text),
        persist: false,
        action: SnackBarAction(label: appL10n.chatReturnToOriginal, onPressed: back),
      ),
    );
  }

  /// 「子代理 · …」: that child's conversation, once the host lists it.
  bool _openSubagent(String id) {
    if (!ref.read(hostSessionsProvider).containsKey(id)) return false;
    selectConversation(ref, id);
    return true;
  }

  /// 对话停在出错、被打断或输出到上限的一轮上:提示行尾给一个「重试」
  /// (这一轮什么都还没做、问的是纯文字,原样再发)或「继续」。
  /// 引擎拒绝这个模型时给去处:本机引擎太旧就「检查更新」(引擎随 App
  /// 更新),其余「换模型」。上下文超限也先换模型,不原样重发。
  NoticeAction? _noticeAction(NoticeChatItem notice) {
    final s = ref.read(chatProvider(widget.sessionId));
    if (s.running) return null;
    final code = notice.failure?.code ?? '';
    final refused = notice.kind == 'error' && (modelRefusalCodes.contains(code) || code == 'CONTEXT_WINDOW_EXCEEDED');
    final repeatable = switch (notice.kind) {
      // 换个说法、再发一次都没用的:Key、余额、账号额度、模型本身用不了。
      'error' =>
        !refused && !const {'AUTH', 'INVALID_CREDENTIAL', 'QUOTA'}.contains(code) && !code.startsWith('ACCOUNT_'),
      'interrupted' || 'max-tokens' => true,
      _ => false,
    };
    if (!repeatable && !refused) return null;
    final at = s.items.lastIndexOf(notice);
    if (at < 0 || s.items.skip(at + 1).any((item) => item is! NoticeChatItem || item.kind != 'retry')) {
      return null;
    }
    if (refused) {
      if (code == 'CLIENT_UPGRADE_REQUIRED' && !wordsForIos && ref.read(activeHostProvider).kind == HostKind.local) {
        return (label: appL10n.updateCheck, onPressed: () => checkForUpdates(context, ref));
      }
      return widget.onSwitchModel == null ? null : (label: appL10n.chatSwitchModel, onPressed: _switchModel);
    }
    if (s.pending.isNotEmpty) return null;
    final turn = s.turns.where((turn) => turn.endSeq == notice.seq).firstOrNull;
    if (turn == null) return null;
    UserChatItem? prompt;
    var worked = false;
    for (var i = at - 1; i >= 0 && prompt == null; i--) {
      final item = s.items[i];
      if (item is NoticeChatItem && item.kind != 'retry') break;
      if (item is UserChatItem && item.seq < turn.startSeq) break;
      switch (item) {
        case final UserChatItem item:
          prompt = item;
        case ToolChatItem():
          worked = true;
        case AssistantChatItem(:final text) when text.trim().isNotEmpty:
          worked = true;
        default:
          break;
      }
    }
    if (prompt == null) return null;
    final chat = ref.read(chatProvider(widget.sessionId).notifier);
    if (notice.kind == 'error' &&
        !worked &&
        prompt.images.isEmpty &&
        prompt.files.isEmpty &&
        prompt.text.trim().isNotEmpty) {
      final text = prompt.text;
      return (label: appL10n.commonRetry, onPressed: () => chat.send(text));
    }
    return (label: appL10n.commonContinue, onPressed: () => chat.send(appL10n.commonContinue));
  }

  Widget _rowWidget(ChatRow row) {
    final (seq, messageKey) = switch (row) {
      AssistantRow(:final item) => (item.seq, item.rowKey),
      ToolCallRow(:final item) => (item.seq, null),
      ToolGroupRow(:final tools) => (tools.first.seq, null),
      _ => (null, null),
    };
    // The stable message key carries its turn even in a partial history page.
    final match = messageKey == null ? null : RegExp(r'^m([0-9]+)[.]').firstMatch(messageKey);
    int? turn = match == null ? null : int.tryParse(match.group(1)!);
    if (turn == null && seq != null) {
      for (final trace in ref.read(chatProvider(widget.sessionId)).turns.reversed) {
        if (seq > trace.startSeq && (trace.endSeq == null || seq < trace.endSeq!)) {
          turn = trace.turn;
          break;
        }
      }
    }
    final body = _rowContent(row);
    if (turn == null) return body;
    // A row must not start the global sessions watcher just to supply an image base.
    final knownSessions = ref.exists(sessionsProvider) ? ref.read(sessionsProvider).value : null;
    final cwd =
        ref.read(chatProvider(widget.sessionId).notifier).header?.cwd ??
        knownSessions?.where((session) => session.sessionId == widget.sessionId).firstOrNull?.cwd;
    return MarkdownImageScope(sessionId: widget.sessionId, baseDir: cwd, turn: turn, child: body);
  }

  Widget _rowContent(ChatRow row) {
    return switch (row) {
      UserRow(:final item) when dshUiReplyChip(item.text) != null => DshUiReplyChip(label: dshUiReplyChip(item.text)!),
      UserRow(:final item) => UserBubble(
        text: withoutAppNotes(item.text),
        attachments: item.images.isEmpty && item.files.isEmpty
            ? null
            : SentAttachments.echoed(sessionId: widget.sessionId, images: item.images, files: item.files),
        onEdit: widget.onEditPrompt == null ? null : () => _editPrompt(item),
        onQuote: widget.onQuote == null ? null : _quote,
      ),
      PendingRow(:final prompt) => _pendingBubble(prompt),
      AssistantRow(:final item, :final showActions, :final footnote) => _reply(item, showActions, footnote),
      TurnFootnoteRow(:final trace) => Bleed(
        horizontal: 8,
        child: Align(alignment: Alignment.centerLeft, child: _footnote(trace)),
      ),
      ToolCallRow(:final item, :final card) => ToolRow(
        item: item,
        card: card,
        onRespond: _respond,
        onAllowAll: _allowAll,
        autoAnswered: _autoAnswered,
        onOpenSubagent: _openSubagent,
      ),
      ToolGroupRow(:final tools, :final live) => ToolGroup(
        tools: tools,
        live: live,
        onRespond: _respond,
        onAllowAll: _allowAll,
        autoAnswered: _autoAnswered,
        onOpenSubagent: _openSubagent,
      ),
      final TurnProcessRow row => TurnProcess(
        row: row,
        sessionId: widget.sessionId,
        settle: _settling.remove(row.key),
        buildRow: _rowWidget,
        gapBefore: (r, prev) => _gapBefore(r, prev, _builtShapes),
      ),
      NoticeRowData(:final item) => NoticeRow(item: item, action: _noticeAction(item)),
      ChangeCardRow(:final files) => ChangeCard(files: files),
      ArtifactCardRow(:final group) => ArtifactCard(sessionId: widget.sessionId, group: group),
      CommandNoticeRow(:final notice) => CommandRow(notice: notice),
      ApprovalRow(:final request) => ApprovalCard(request: request, onRespond: _respond, onAllowAll: _allowAll),
      QuestionRow(:final request) => _InlineEditorReveal(
        onShow: _revealInlineEditor,
        child: QuestionCard(request: request, onAnswer: _answer, onReject: _rejectQuestion),
      ),
    };
  }
}

/// Intercept only the focused question editor's original reveal request,
/// before the centered scroll view can misclassify it as already visible.
class _InlineEditorReveal extends SingleChildRenderObjectWidget {
  const _InlineEditorReveal({required this.onShow, required super.child});

  final bool Function(RenderObject, Rect?, Duration, Curve) onShow;

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderInlineEditorReveal(onShow);

  @override
  void updateRenderObject(BuildContext context, _RenderInlineEditorReveal renderObject) {
    renderObject.onShow = onShow;
  }
}

class _RenderInlineEditorReveal extends RenderProxyBox {
  _RenderInlineEditorReveal(this.onShow);

  bool Function(RenderObject, Rect?, Duration, Curve) onShow;

  @override
  void showOnScreen({
    RenderObject? descendant,
    Rect? rect,
    Duration duration = Duration.zero,
    Curve curve = Curves.ease,
  }) {
    if (descendant != null && onShow(descendant, rect, duration, curve)) return;
    super.showOnScreen(descendant: descendant, rect: rect, duration: duration, curve: curve);
  }
}

// _buildRow returns the forward child's complete framework wrapper, including
// its salted key. The inherited findIndexByKey translates it on reorder.
class _ForwardRowDelegate extends SliverChildBuilderDelegate {
  const _ForwardRowDelegate(super.builder, {required int super.childCount, required super.findChildIndexCallback});

  @override
  Widget? build(BuildContext context, int index) => index < 0 || index >= childCount! ? null : builder(context, index);
}

/// 列表顶端:加载更早历史时的小环;没有更多时什么也不画。
class _HistoryHeader extends StatelessWidget {
  const _HistoryHeader({required this.loading, required this.hasMore});

  final bool loading;
  final bool hasMore;

  @override
  Widget build(BuildContext context) {
    if (!loading && !hasMore) return const SizedBox.shrink();
    return SizedBox(
      height: 48,
      child: Center(
        child: loading
            ? SizedBox.square(
                dimension: 16,
                child: CircularProgressIndicator(strokeWidth: 1.8, color: Theme.of(context).colorScheme.primary),
              )
            : const SizedBox.shrink(),
      ),
    );
  }
}

/// 回到底部:输入条右上方的 chrome 玻璃圆钮(44 / 图标 22,与顶栏圆钮
/// 同规格);离开期间有新内容加主色角标。有待确认的审批 / 提问时换成一枚
/// 同高的胶囊。两种形态之间交叉淡变。
class _JumpToBottom extends StatelessWidget {
  const _JumpToBottom({required this.visible, required this.belowCount, required this.waiting, required this.onTap});

  final ValueListenable<bool> visible;
  final ValueListenable<int> belowCount;
  final int waiting;
  final VoidCallback onTap;

  static const _size = 44.0;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final dsh = DshColors.of(context);
    final quick = AppMotion.of(context, AppMotion.quick);
    final fluid = AppMotion.fluid(context);

    final pill = GlassSurface(
      key: const ValueKey('waiting'),
      tier: GlassTier.chrome,
      // 悬在滚动 / 流式内容上:每帧重采样背景太贵,这两颗悬浮胶囊直接不模糊。
      blur: false,
      stadium: true,
      onTap: onTap,
      child: SizedBox(
        height: _size,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(AppIcons.approval, size: 18, color: dsh.warning),
              const SizedBox(width: 8),
              Text(l10n.chatWaitingCount(waiting), style: AppType.tabular(theme.textTheme.labelLarge!)),
              const SizedBox(width: 4),
              Icon(AppIcons.scrollToBottom, size: 18, color: colors.onSurfaceVariant),
            ],
          ),
        ),
      ),
    );

    final circle = SizedBox.square(
      key: const ValueKey('jump'),
      dimension: _size,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Positioned.fill(
            child: GlassSurface(
              tier: GlassTier.chrome,
              blur: false,
              circle: true,
              onTap: onTap,
              child: Center(child: Icon(AppIcons.scrollToBottom, size: 22, color: colors.onSurface)),
            ),
          ),
          // 下方未读条数角标（99 封顶）；滚进可见区即被看过、随之归零。
          Positioned(
            top: 0,
            right: 0,
            child: ValueListenableBuilder<int>(
              valueListenable: belowCount,
              builder: (context, count, _) => AnimatedScale(
                scale: count > 0 ? 1 : 0,
                duration: fluid && count > 0 ? AppMotion.popCurve.duration : quick,
                curve: fluid && count > 0 ? AppMotion.popCurve : AppMotion.std,
                child: Container(
                  constraints: const BoxConstraints(minWidth: 16, maxWidth: 30, minHeight: 16),
                  padding: const EdgeInsets.symmetric(horizontal: 3),
                  decoration: BoxDecoration(
                    color: colors.primary,
                    shape: BoxShape.circle,
                    border: Border.all(color: colors.surface, width: 1.5),
                  ),
                  alignment: Alignment.center,
                  child: Text(
                    count >= 99 ? '99+' : '$count',
                    style: AppType.tabular(theme.textTheme.labelSmall!.copyWith(
                      color: colors.onPrimary,
                      fontSize: 10,
                      height: 1,
                    )),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );

    return ValueListenableBuilder<bool>(
      valueListenable: visible,
      builder: (context, show, _) => PetAvoid(
        active: show,
        child: IgnorePointer(
          ignoring: !show,
          child: AnimatedScale(
            scale: show ? 1 : (fluid ? 0.6 : 0.8),
            duration: fluid && show ? AppMotion.popCurve.duration : quick,
            curve: fluid && show ? AppMotion.popCurve : AppMotion.enter,
            child: AnimatedOpacity(
              opacity: show ? 1 : 0,
              duration: quick,
              child: Semantics(
                button: true,
                label: waiting > 0 ? l10n.chatWaitingBackToBottom(waiting) : l10n.chatBackToBottom,
                excludeSemantics: true,
                onTap: onTap,
                child: AnimatedSwitcher(
                  duration: quick,
                  layoutBuilder: (current, previous) =>
                      Stack(alignment: Alignment.centerRight, children: [...previous, ?current]),
                  child: waiting > 0 ? pill : circle,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 贴底跟随:跟随中(且这一刻本来就停在末尾)内容高度一变,在同一次布局
/// 里把位置放到新的末尾。拖动、惯性滚动中不插手。
///
/// 默认的 [RangeMaintainingScrollPhysics] 只在"变矮且越界"时夹回范围,而
/// 且上一帧刚 `jumpTo` 过就不夹:那一帧末尾露出一道缝,再由回弹动画收回,
/// 看起来像被往上推了一下。
class _FollowPhysics extends ScrollPhysics {
  const _FollowPhysics(this.follows, {required this.glides, super.parent});

  final bool Function() follows;

  /// A taller list is left for the glide to catch up with. Shorter still lands at once:
  /// a gap at the bottom can't wait.
  final bool Function() glides;

  @override
  _FollowPhysics applyTo(ScrollPhysics? ancestor) =>
      _FollowPhysics(follows, glides: glides, parent: buildParent(ancestor));

  @override
  double adjustPositionForNewDimensions({
    required ScrollMetrics oldPosition,
    required ScrollMetrics newPosition,
    required bool isScrolling,
    required double velocity,
  }) {
    final adjusted = super.adjustPositionForNewDimensions(
      oldPosition: oldPosition,
      newPosition: newPosition,
      isScrolling: isScrolling,
      velocity: velocity,
    );
    if (isScrolling || velocity != 0 || !follows()) return adjusted;
    // 上一帧之后可能刚追过底(帧后 jumpTo):看当前位置,也看上次记下的。
    final at = newPosition.pixels > oldPosition.pixels ? newPosition.pixels : oldPosition.pixels;
    if (oldPosition.maxScrollExtent - at > 1 && !glides()) return adjusted;
    if (glides() && newPosition.maxScrollExtent >= at) return adjusted;
    return newPosition.maxScrollExtent;
  }
}

/// Keeps the center anchor while removing the viewport's artificial leading
/// gap using the same (possibly estimated) sliver geometry as the viewport.
/// Near the leading edge, a short reverse segment is fully laid out and its
/// extent is exact. Long reverse segments keep Flutter's original extent.
/// If all content fits, the bounds coincide and dragging cannot move it away
/// from the top.
class _TopBoundedScrollController extends ScrollController {
  _TopBoundedScrollController(this.leadingBoundary, this.prependCorrection);

  final double? Function() leadingBoundary;
  final double Function() prependCorrection;

  @override
  ScrollPosition createScrollPosition(ScrollPhysics physics, ScrollContext context, ScrollPosition? oldPosition) =>
      _TopBoundedScrollPosition(
        leadingBoundary: leadingBoundary,
        prependCorrection: prependCorrection,
        physics: physics,
        context: context,
        initialPixels: initialScrollOffset,
        keepScrollOffset: keepScrollOffset,
        oldPosition: oldPosition,
        debugLabel: debugLabel,
      );
}

class _TopBoundedScrollPosition extends ScrollPositionWithSingleContext {
  _TopBoundedScrollPosition({
    required this.leadingBoundary,
    required this.prependCorrection,
    required super.physics,
    required super.context,
    super.initialPixels,
    super.keepScrollOffset,
    super.oldPosition,
    super.debugLabel,
  });

  final double? Function() leadingBoundary;
  final double Function() prependCorrection;

  @override
  bool applyContentDimensions(double minScrollExtent, double maxScrollExtent) {
    // The slivers now have actual geometry. Retry this layout at the same
    // readable row, without estimating heights or ending a drag/fling.
    final correction = prependCorrection();
    if (correction.abs() > precisionErrorTolerance) {
      correctBy(correction);
      return false;
    }
    if (minScrollExtent == 0) {
      final leading = leadingBoundary();
      if (leading != null && leading.isFinite && leading > 0) {
        minScrollExtent = leading;
        maxScrollExtent = math.max(leading, maxScrollExtent);
      }
    }
    // ScrollPosition skips dimension correction on its first layout. Correct
    // that initial position here and ask the same viewport layout to retry;
    // otherwise a short chat would paint at the old anchor for one frame.
    // A collapsed range is also non-scrollable while a fling is active.
    // RangeMaintainingScrollPhysics otherwise retains an out-of-range offset
    // at nonzero velocity and springs a now-short chat back over later frames.
    if (!hasContentDimensions || minScrollExtent == maxScrollExtent) {
      // The initial running turn can fill the forward segment: land at its
      // end in this layout, without painting the center for one frame first.
      final initial = hasContentDimensions ? pixels.clamp(minScrollExtent, maxScrollExtent) : maxScrollExtent;
      if (initial != pixels) {
        correctPixels(initial);
        return false;
      }
    }
    return super.applyContentDimensions(minScrollExtent, maxScrollExtent);
  }
}

/// A tap on iOS's status bar: the framework's Scaffold asks the nearest primary scroll controller to
/// go to 0, and this one hands that to the conversation, whose list has its own top.
class StatusBarTop extends ScrollController {
  VoidCallback? onTap;

  @override
  bool get hasClients => true;

  @override
  Future<void> animateTo(double offset, {required Duration duration, required Curve curve}) async => onTap?.call();
}

/// A theme pack's mark between two turns, in the middle of the gap above the
/// turn's first message and as wide as the reading column's text.
class _TurnDividerDecoration extends Decoration {
  const _TurnDividerDecoration(this.style, this.color, this.gap, this.gutter);

  final ThemeTurnDivider style;
  final Color color;
  final double gap;
  final double gutter;

  @override
  BoxPainter createBoxPainter([VoidCallback? onChanged]) => _TurnDividerPainter(this);

  @override
  bool operator ==(Object other) =>
      other is _TurnDividerDecoration &&
      other.style == style &&
      other.color == color &&
      other.gap == gap &&
      other.gutter == gutter;

  @override
  int get hashCode => Object.hash(style, color, gap, gutter);
}

class _TurnDividerPainter extends BoxPainter {
  _TurnDividerPainter(this._mark);

  final _TurnDividerDecoration _mark;

  @override
  void paint(Canvas canvas, Offset offset, ImageConfiguration configuration) {
    final y = offset.dy + _mark.gap / 2;
    final left = offset.dx + _mark.gutter;
    final right = offset.dx + configuration.size!.width - _mark.gutter;
    final paint = Paint()
      ..color = _mark.color
      ..strokeWidth = 1;
    switch (_mark.style) {
      case ThemeTurnDivider.none:
        break;
      case ThemeTurnDivider.hairline:
        canvas.drawLine(Offset(left, y), Offset(right, y), paint);
      case ThemeTurnDivider.dashed:
        for (var x = left; x < right; x += 8) {
          canvas.drawLine(Offset(x, y), Offset(math.min(x + 4, right), y), paint);
        }
      case ThemeTurnDivider.dots:
        final centre = (left + right) / 2;
        for (final dx in const [-8.0, 0.0, 8.0]) {
          canvas.drawCircle(Offset(centre + dx, y), 1.5, paint);
        }
    }
  }
}
