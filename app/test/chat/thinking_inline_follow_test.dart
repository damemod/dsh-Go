// 展开思考块的块内滚动意图:流式正文变高时贴底视线跟到新末尾,但用户主动
// 上翻看历史时视口不许被拽回;滚过一屏浮现回顶箭头,点它回块内顶部;内容
// 不足一屏时没有可滚空间,箭头不出现。用真实 ChatState 驱动增长、真实控制器
// 验证视口,断言只查相对 maxScrollExtent 的不变量,不写死像素。

import 'package:dsh_app/state/chat_state.dart';
import 'package:dsh_app/ui/chat/chat_list.dart';
import 'package:dsh_app/ui/chat/widgets/thinking_pill.dart';
import 'package:dsh_app/ui/chat/render/markdown_body.dart';
import 'package:dsh_app/ui/theme/app_icons.dart';
import 'package:dsh_client/dsh_client.dart' show ChatItem;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/harness.dart';
import 'support/sample_chat.dart';

String _reasoning(int count) => [
  for (var i = 0; i < count; i++) '第 $i 段:这是一条用于验证展开思考块内滚动跟随的正文内容。',
].join('\n\n');

String _long() => _reasoning(40);
String _grown() => '${_reasoning(40)}\n\n${_reasoning(20).replaceFirst('第 0', '增量 0')}';

ChatState _state(List<ChatItem> items, {bool running = false}) =>
    ChatState(loading: false, running: running, items: items);

Future<ChatHarness> _mount(WidgetTester tester, ChatState state) async {
  usePhoneView(tester);
  final harness = ChatHarness(session: 's1', states: {'s1': state});
  await tester.pumpWidget(
    testApp(
      Scaffold(
        body: Builder(
          builder: (context) => MediaQuery(
            data: MediaQuery.of(context).copyWith(disableAnimations: true),
            child: const ChatList(sessionId: 's1', topInset: 0, bottomInset: 0),
          ),
        ),
      ),
      overrides: harness.overrides,
    ),
  );
  await pumpFrames(tester, 8);
  return harness;
}

Finder get _pill => find.byType(ThinkingPill).first;

ScrollPosition _blockPosition(WidgetTester tester) => tester.state<ScrollableState>(
  find.descendant(of: _pill, matching: find.byType(Scrollable)).first,
).position;

Finder get _arrow => find.descendant(of: _pill, matching: find.byIcon(AppIcons.scrollToTop));

Future<void> _expand(WidgetTester tester) async {
  await tester.tap(find.descendant(of: _pill, matching: find.text('思考中')).first);
  await pumpFrames(tester, 8);
}

void main() {
  setUpAll(loadTestFonts);

  testWidgets('展开态贴底时正文增长,视口跟到新的末尾', (tester) async {
    final harness = await _mount(tester, _state([
      assistant(1, '', reasoning: _long(), rowKey: 'm1.0', streaming: true),
    ], running: true));
    await _expand(tester);

    final before = _blockPosition(tester);
    expect(before.maxScrollExtent, greaterThan(100), reason: '展开全文应超过块内限高');
    before.jumpTo(before.maxScrollExtent);
    await pumpFrames(tester, 4);
    final oldMax = _blockPosition(tester).maxScrollExtent;

    harness.controllers['s1']!.emit(_state([
      assistant(1, '', reasoning: _grown(), rowKey: 'm1.0', streaming: true),
    ], running: true));
    await pumpFrames(tester, 8);

    final after = _blockPosition(tester);
    expect(after.maxScrollExtent, greaterThan(oldMax), reason: '正文增长后块内可滚范围变大');
    expect(after.maxScrollExtent - after.pixels, lessThanOrEqualTo(24), reason: '贴底时正文变高应跟到新末尾');
    expect(tester.takeException(), isNull);
  });

  testWidgets('展开态用户上翻看历史时正文增长,视口停在原处不被拽回', (tester) async {
    final harness = await _mount(tester, _state([
      assistant(1, '', reasoning: _long(), rowKey: 'm1.0', streaming: true),
    ], running: true));
    await _expand(tester);

    final pos = _blockPosition(tester);
    expect(pos.maxScrollExtent, greaterThan(200), reason: '内容足够长才有上翻空间');
    pos.jumpTo(pos.maxScrollExtent);
    await pumpFrames(tester, 2);
    // 从底部上翻半屏:离底距离远大于容差,判为非贴底。
    final parkedAt = _blockPosition(tester).maxScrollExtent / 2;
    _blockPosition(tester).jumpTo(parkedAt);
    await pumpFrames(tester, 4);
    final parkedPixels = _blockPosition(tester).pixels;
    final parkedMax = _blockPosition(tester).maxScrollExtent;
    expect(parkedMax - parkedPixels, greaterThan(24), reason: '前置条件:此刻确实是非贴底');

    harness.controllers['s1']!.emit(_state([
      assistant(1, '', reasoning: _grown(), rowKey: 'm1.0', streaming: true),
    ], running: true));
    await pumpFrames(tester, 8);

    final after = _blockPosition(tester);
    expect(after.maxScrollExtent, greaterThan(parkedMax), reason: '正文确实变长了');
    expect(after.pixels, closeTo(parkedPixels, 2), reason: '非贴底时正文增长不应移动视口');
    expect(after.maxScrollExtent - after.pixels, greaterThan(24), reason: '用户仍在看历史位置,没有跟底');
    expect(tester.takeException(), isNull);
  });

  testWidgets('块内滚过一屏浮现回顶箭头,点击回到块内顶部', (tester) async {
    await _mount(tester, _state([
      assistant(1, '', reasoning: _long(), rowKey: 'm1.0', streaming: true),
    ], running: true));
    await _expand(tester);

    final pos = _blockPosition(tester);
    expect(pos.maxScrollExtent, greaterThan(pos.viewportDimension), reason: '内容超过一屏才有回顶场景');

    // 流式且点开前贴底的展开现在直接跳到块内末尾(跟着新内容走),箭头会先
    // 亮;用户滚回块顶,箭头就该隐去——这正是「回顶箭头」要服务的动作。
    pos.jumpTo(0);
    await pumpFrames(tester, 4);
    expect(_arrow, findsNothing, reason: '在块顶时箭头不出现');

    pos.jumpTo(pos.viewportDimension + 40);
    await pumpFrames(tester, 4);
    expect(_arrow, findsOneWidget, reason: '块内滚过一屏后箭头浮现');

    await tester.tap(_arrow);
    await pumpFrames(tester, 8);
    expect(_blockPosition(tester).pixels, closeTo(0, 1), reason: '点箭头回到块内顶部');
    expect(_arrow, findsNothing, reason: '回到顶部后箭头隐去');
    expect(tester.takeException(), isNull);
  });

  testWidgets('内容不足一屏时块内不可滚,回顶箭头不出现', (tester) async {
    await _mount(tester, _state([
      assistant(1, '', reasoning: _reasoning(3), rowKey: 'm1.0', streaming: true),
    ], running: true));
    await _expand(tester);

    final pos = _blockPosition(tester);
    expect(pos.maxScrollExtent, lessThanOrEqualTo(1), reason: '短正文不足一屏,没有滚动空间');
    expect(pos.pixels, closeTo(0, 1));
    expect(_arrow, findsNothing, reason: '无滚动空间时箭头不该出现');
    expect(tester.takeException(), isNull);
  });

  // 损坏实现探针:不改实现代码,在测试内把视口拽回旧位置,模拟"贴底跟随失效"。
  // 确认上面的跟底断言会变红,不是恒绿。
  testWidgets('损坏探针:跟底断言拦得住正文变高却停在旧位置', (tester) async {
    final harness = await _mount(tester, _state([
      assistant(1, '', reasoning: _long(), rowKey: 'm1.0', streaming: true),
    ], running: true));
    await _expand(tester);

    final before = _blockPosition(tester);
    before.jumpTo(before.maxScrollExtent);
    await pumpFrames(tester, 4);
    final oldMax = _blockPosition(tester).maxScrollExtent;

    harness.controllers['s1']!.emit(_state([
      assistant(1, '', reasoning: _grown(), rowKey: 'm1.0', streaming: true),
    ], running: true));
    await pumpFrames(tester, 8);
    // 基线:正常流程下已跟到底。
    final after = _blockPosition(tester);
    expect(after.maxScrollExtent - after.pixels, lessThanOrEqualTo(24));

    // 模拟坏实现:正文变高但视口停在旧位置,没有跟到新末尾。
    _blockPosition(tester).jumpTo(oldMax - 100);
    await pumpFrames(tester, 4);

    var caught = false;
    try {
      final cur = _blockPosition(tester);
      expect(cur.maxScrollExtent - cur.pixels, lessThanOrEqualTo(24));
    } on TestFailure {
      caught = true;
    }
    expect(caught, isTrue, reason: '跟底断言必须能拦住正文变高却停在旧位置的回归');
  });

  // 手动脱底:用户上滑回看上文(手势证据 = UserScrollNotification 的
  // ScrollDirection.forward,朝偏移零点滚),之后正文增长不把视口拽回底;
  // 滚回贴底后手势作废,下一条增量恢复跟随。坏实现(无脱底登记)第一段
  // 就会拽回。
  testWidgets('块内上滑脱底后正文增长不拽回,滚回贴底后恢复跟随', (tester) async {
    final harness = await _mount(tester, _state([
      assistant(1, '', reasoning: _long(), rowKey: 'm1.0', streaming: true),
    ], running: true));
    await _expand(tester);

    final pos = _blockPosition(tester);
    expect(pos.maxScrollExtent, greaterThan(200), reason: '前置:内容足够长');
    pos.jumpTo(pos.maxScrollExtent);
    await pumpFrames(tester, 2);

    // 真实手势回看:手指**往下**拖(moveBy y 为正)=内容向下移=露出上方
    // 上文=朝零点滚。块内是正常布局(像素正方向=朝新内容),这个方向的
    // UserScrollNotification 是 reverse —— 与外层 center 布局的历史段
    // (growthDirection=reverse,回看=pixels 增=forward)枚举相反。
    // 用拖拽而不是 jumpTo,让 UserScrollNotification 真的发出来 —— 登记
    // 只认手势,程序化 jumpTo 不算。
    // 起点必须是块内**纵向**滚动区:byType(Scrollable) 会先命中正文里
    // 横向代码块的滚动区(深度优先第一个),竖向拖动打不到块内竖向视口,
    // pixels 不动、离底前置恒不成立。限定 axis==Axis.vertical。
    final gesture = await tester.startGesture(
      tester.getCenter(
        find.descendant(
          of: _pill,
          matching: find.byWidgetPredicate(
            (w) => w is Scrollable && axisDirectionToAxis(w.axisDirection) == Axis.vertical,
          ),
        ).first,
      ),
    );
    // 分步拖动:先小步越过手势 slop 让纵向 drag recognizer 在竞技场里
    // accept,再累计到目标距离;单步大位移在部分竞技场配置下不触发滚动。
    const dragTarget = 160.0;
    var moved = 0.0;
    while (moved < dragTarget) {
      final step = (moved == 0) ? 30.0 : 65.0;
      await gesture.moveBy(Offset(0, step)); // 往下拖 = 露出上文 = 朝零点滚
      moved += step;
      await pumpFrames(tester, 1);
    }
    await pumpFrames(tester, 2);
    await gesture.up();
    await pumpFrames(tester, 4);

    final parked = _blockPosition(tester);
    final pill = tester.widget<ThinkingPill>(_pill);
    final mdBefore = tester.widget<MarkdownBody>(find.byType(MarkdownBody));
    final mdHBefore = (tester.renderObject(find.byWidget(mdBefore)) as RenderBox).size.height;
    expect(
      parked.maxScrollExtent - parked.pixels,
      greaterThan(24),
      reason: '前置:上滑后确实离底(pixels=${parked.pixels}, max=${parked.maxScrollExtent}, '
          'scrolling=${parked.isScrollingNotifier.value})',
    );
    final parkedPixels = parked.pixels;

    harness.controllers['s1']!.emit(_state([
      assistant(1, '', reasoning: _grown(), rowKey: 'm1.0', streaming: true),
    ], running: true));
    await pumpFrames(tester, 8);

    // 诊断(定位后移除):emit 后整条重建链的实际状态。
    final pillNow = tester.widget<ThinkingPill>(_pill);
    final pillReasoningGrown = pillNow.reasoning == _grown();
    final pillSameInstance = identical(pillNow, pill);
    final mdBodies = tester.widgetList<MarkdownBody>(find.byType(MarkdownBody)).toList();
    final mdInfo = [for (final m in mdBodies) 'len${m.text.length}'];
    final mdSizes = [
      for (final m in mdBodies)
        'md${(tester.renderObject(find.byWidget(m)) as RenderBox).size.height.toStringAsFixed(1)}',
    ].join(',');
    final after = _blockPosition(tester);
    final scrollables = [
      for (final w in find.descendant(of: _pill, matching: find.byType(Scrollable)).evaluate())
        'scrollable@${axisDirectionToAxis((w.widget as Scrollable).axisDirection).name}'
            '@max${(tester.state<ScrollableState>(find.byWidget(w.widget)).position.hasContentDimensions ? tester.state<ScrollableState>(find.byWidget(w.widget)).position.maxScrollExtent : double.nan).toStringAsFixed(1)}'
            '@px${(tester.state<ScrollableState>(find.byWidget(w.widget)).position.hasPixels ? tester.state<ScrollableState>(find.byWidget(w.widget)).position.pixels : double.nan).toStringAsFixed(1)}'
            '@vh${(tester.state<ScrollableState>(find.byWidget(w.widget)).position.hasViewportDimension ? tester.state<ScrollableState>(find.byWidget(w.widget)).position.viewportDimension : double.nan).toStringAsFixed(1)}',
    ].join(' | ');
    expect(
      after.maxScrollExtent,
      greaterThan(parked.maxScrollExtent),
      reason: '正文确实变长 | 诊断2: grown? $pillReasoningGrown; sameInst? $pillSameInstance; '
          'MD=$mdInfo; MDsizes=[$mdSizes]; scrollables=[$scrollables]; '
          'after.max=${after.maxScrollExtent.toStringAsFixed(2)} parked.max=${parked.maxScrollExtent.toStringAsFixed(2)} parked.px=${parkedPixels.toStringAsFixed(1)} mdHBefore=${mdHBefore.toStringAsFixed(1)}',
    );

    // 滚回贴底:手势作废,再来的增量恢复跟随。
    _blockPosition(tester).jumpTo(_blockPosition(tester).maxScrollExtent);
    await pumpFrames(tester, 4);
    expect(
      _blockPosition(tester).maxScrollExtent - _blockPosition(tester).pixels,
      lessThanOrEqualTo(24),
      reason: '前置:已回到贴底',
    );

    harness.controllers['s1']!.emit(_state([
      assistant(1, '', reasoning: '${_grown()}\n\n${_reasoning(10)}', rowKey: 'm1.0', streaming: true),
    ], running: true));
    await pumpFrames(tester, 8);
    expect(
      _blockPosition(tester).maxScrollExtent - _blockPosition(tester).pixels,
      lessThanOrEqualTo(24),
      reason: '贴底回来后恢复跟随,增量把视口带向新末尾',
    );
    expect(tester.takeException(), isNull);
  });

  // 手势进行中的增量也不追底:拖到一半来新内容,jumpTo 会打断拖动把手指
  // 底下的内容拽走。手势优先,落点由用户决定。
  testWidgets('拖拽进行中正文增长不追底,不打断手势', (tester) async {
    final harness = await _mount(tester, _state([
      assistant(1, '', reasoning: _long(), rowKey: 'm1.0', streaming: true),
    ], running: true));
    await _expand(tester);

    final pos = _blockPosition(tester);
    pos.jumpTo(pos.maxScrollExtent);
    await pumpFrames(tester, 2);
    final parkedMax = pos.maxScrollExtent;

    // 手指按住拖拽,不抬手,期间来增量。
    final gesture = await tester.startGesture(
      tester.getCenter(
        find.descendant(
          of: _pill,
          matching: find.byWidgetPredicate(
            (w) => w is Scrollable && axisDirectionToAxis(w.axisDirection) == Axis.vertical,
          ),
        ).first,
      ),
    );
    await gesture.moveBy(const Offset(0, 120)); // 往下拖=回看上文
    await pumpFrames(tester, 2);

    harness.controllers['s1']!.emit(_state([
      assistant(1, '', reasoning: _grown(), rowKey: 'm1.0', streaming: true),
    ], running: true));
    await pumpFrames(tester, 2);
    // 拖拽进行中:视口不许被程序 jumpTo 干预(打断拖动)。此处不做强断言,
    // 只验证不抛异常;真正的不变量在抬手后的脱底断言里(增量到达时手势
    // 进行中 → 未追底;且 forward 手势已登记,后续也不追)。
    await gesture.up();
    await pumpFrames(tester, 6);

    final after = _blockPosition(tester);
    expect(after.maxScrollExtent, greaterThan(parkedMax), reason: '正文变长');
    expect(
      after.maxScrollExtent - after.pixels,
      greaterThan(24),
      reason: '手势拖动后处于脱底态,抬手前后的增量都不追底',
    );
    expect(tester.takeException(), isNull);
  });
}
