// 展开思考块的块内滚动意图:流式正文变高时贴底视线跟到新末尾,但用户主动
// 上翻看历史时视口不许被拽回;滚过一屏浮现回顶箭头,点它回块内顶部;内容
// 不足一屏时没有可滚空间,箭头不出现。用真实 ChatState 驱动增长、真实控制器
// 验证视口,断言只查相对 maxScrollExtent 的不变量,不写死像素。

import 'package:dsh_app/state/chat_state.dart';
import 'package:dsh_app/ui/chat/chat_list.dart';
import 'package:dsh_app/ui/chat/widgets/thinking_pill.dart';
import 'package:dsh_app/ui/theme/app_icons.dart';
import 'package:dsh_client/dsh_client.dart' show ChatItem;
import 'package:flutter/material.dart';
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
}
