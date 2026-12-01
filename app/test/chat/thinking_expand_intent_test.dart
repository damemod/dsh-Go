// 思考块展开交互:点开前意图快照。
//
// 验收范围:
// - 流式且点开前贴底的展开,跟着新内容走:外层追到新底,块内跳到末尾继续跟;
// - 流式但点开前已离底(手动翻上去看历史)的展开,锚定正在看的行,不拽回底;
//   块内没有上滚过时照样跳末尾跟新思考(两层独立,互不妨碍);
// - 非流式(思考已完成)的展开:外层锚定,块内从顶部看;
// - 流式但块内上滚过的展开:外层跟随,块内保持用户位置;
// - 展开增高时离底阅读,视口顶那行不被顶走(高度补偿)。
//
// 断言只查相对 maxScrollExtent 的不变量,不写死像素。
import 'package:dsh_app/state/chat_state.dart';
import 'package:dsh_app/ui/chat/chat_list.dart';
import 'package:dsh_app/ui/chat/widgets/thinking_pill.dart';
import 'package:dsh_client/dsh_client.dart' show ChatItem;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/harness.dart';
import 'support/sample_chat.dart';

String _reasoning(int paragraphs) =>
    List.generate(paragraphs, (i) => '第 $i 段:这一段思考用来撑起足够的高度,让块内滚动与外层滚动都有空间。').join('\n\n');

const _grownTail = '\n\n流式追加的一段,展开后应当跟着它走到块内末尾。';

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

ScrollPosition _outer(WidgetTester tester) =>
    tester.state<ScrollableState>(find.byType(Scrollable).first).position;

ScrollPosition _block(WidgetTester tester) {
  final pill = find.byType(ThinkingPill).first;
  return tester.state<ScrollableState>(
    find.descendant(of: pill, matching: find.byType(Scrollable)).first,
  ).position;
}

Future<void> _expand(WidgetTester tester) async {
  final pill = find.byType(ThinkingPill).first;
  // 流式时标签是「思考中」,一轮结束(非流式)后是「思考」:两者都能点开。
  final active = find.descendant(of: pill, matching: find.text('思考中'));
  final idle = find.descendant(of: pill, matching: find.text('思考'));
  await tester.tap((active.evaluate().isNotEmpty ? active : idle).first);
  await pumpFrames(tester, 8);
}

void main() {
  setUpAll(() async {
    await loadTestFonts();
  });

  testWidgets('流式 + 点开前贴底:外层追到新底,块内跳末尾继续跟', (tester) async {
    final harness = await _mount(tester, _state([
          assistant(1, '', reasoning: _reasoning(40), rowKey: 'm1.0', streaming: true),
        ], running: true));

    // 外层此刻贴底。
    final outer = _outer(tester);
    expect(outer.maxScrollExtent - outer.pixels, lessThanOrEqualTo(24));

    await _expand(tester);

    // 外层仍在底部跟随。
    final outerAfter = _outer(tester);
    expect(outerAfter.maxScrollExtent - outerAfter.pixels, lessThanOrEqualTo(24));

    // 块内跳到了末尾,并且跟着新思考继续走。
    final block = _block(tester);
    expect(block.maxScrollExtent, greaterThan(0));
    expect(block.maxScrollExtent - block.pixels, lessThanOrEqualTo(24));
    harness.controllers['s1']!.emit(_state([
      assistant(1, '', reasoning: _reasoning(40) + _grownTail, rowKey: 'm1.0', streaming: true),
    ], running: true));
    await pumpFrames(tester, 8);
    final blockFollowed = _block(tester);
    expect(blockFollowed.maxScrollExtent - blockFollowed.pixels, lessThanOrEqualTo(24));
  });

  testWidgets('流式 + 点开前已离底:外层锚定不拽底,块内照样跳末尾', (tester) async {
    // 上面垫几条用户消息,让外层有可滚的空间。
    await _mount(tester, _state([
          for (var i = 0; i < 12; i++) user(i, '早前的消息 $i'),
          assistant(20, '', reasoning: _reasoning(40), rowKey: 'm20.0', streaming: true),
        ], running: true));

    // 手动翻离底部去看上文;jumpTo 触发 ScrollUpdate,贴底状态按几何重算。
    final outer = _outer(tester);
    expect(outer.maxScrollExtent, greaterThan(0));
    outer.jumpTo(outer.maxScrollExtent - 200);
    await pumpFrames(tester, 4);
    final parked = outer.pixels;

    await _expand(tester);

    // 外层停在原地:正在看的行没有被拽走。
    expect(_outer(tester).pixels, closeTo(parked, 2));
    // 块内两层独立:照样跳到末尾跟新思考。
    final block = _block(tester);
    expect(block.maxScrollExtent, greaterThan(0));
    expect(block.maxScrollExtent - block.pixels, lessThanOrEqualTo(24));
  });

  testWidgets('非流式点开:外层锚定,块内从顶部看', (tester) async {
    await _mount(tester, _state([
          for (var i = 0; i < 12; i++) user(i, '早前的消息 $i'),
          assistant(20, '', reasoning: _reasoning(40), rowKey: 'm20.0'),
        ]));

    // 贴着底点开:没有流式就没有内容可跟,外层不该往下追。
    final outer = _outer(tester);
    debugPrint('DBG196 BEFORE jump type=${find.byType(Scrollable).evaluate().length} '
        'px=${outer.pixels.toStringAsFixed(1)} max=${outer.maxScrollExtent.toStringAsFixed(1)} '
        'min=${outer.minScrollExtent.toStringAsFixed(1)}');
    outer.jumpTo(outer.maxScrollExtent);
    await pumpFrames(tester, 4);
    final parked = outer.pixels;
    debugPrint('DBG196 PARKED px=${outer.pixels.toStringAsFixed(1)} max=${outer.maxScrollExtent.toStringAsFixed(1)} '
        'min=${outer.minScrollExtent.toStringAsFixed(1)}');

    // 视觉锚点:裸 offset 从 196→0 可能只是抬升坐标系撤销,要用屏幕坐标确认
    // 用户正在看的行有没有真的被顶走。
    double pillY() => tester.renderObject<RenderBox>(find.byType(ThinkingPill).first)
        .localToGlobal(Offset.zero).dy;
    double user0Y() => tester.renderObject<RenderBox>(find.text('早前的消息 0'))
        .localToGlobal(Offset.zero).dy;
    debugPrint('DBGVIS BEFORE pillY=${pillY().toStringAsFixed(1)} user0Y=${user0Y().toStringAsFixed(1)}');

    // 展开:逐帧看外层几何,定位 max 从 196 塌到 0 在哪一帧发生。
    final pill = find.byType(ThinkingPill).first;
    final active = find.descendant(of: pill, matching: find.text('思考中'));
    final idle = find.descendant(of: pill, matching: find.text('思考'));
    await tester.tap((active.evaluate().isNotEmpty ? active : idle).first);
    for (var f = 0; f < 12; f++) {
      await tester.pump();
      final o = _outer(tester);
      final sc = find.byType(Scrollable).evaluate().length;
      debugPrint('DBG196 FRAME f=$f sc=$sc px=${o.pixels.toStringAsFixed(1)} '
          'max=${o.maxScrollExtent.toStringAsFixed(1)} min=${o.minScrollExtent.toStringAsFixed(1)} '
          'pillY=${pillY().toStringAsFixed(1)} user0Y=${user0Y().toStringAsFixed(1)}');
    }

    final count = find.byType(Scrollable).evaluate().length;
    debugPrint('DBG196 count=$count parked=${parked.toStringAsFixed(1)}');
    for (var i = 0; i < count; i++) {
      final st = tester.state<ScrollableState>(find.byType(Scrollable).at(i));
      debugPrint(
        'DBG196 i=$i px=${st.position.pixels.toStringAsFixed(1)} '
        'max=${st.position.maxScrollExtent.toStringAsFixed(1)} min=${st.position.minScrollExtent.toStringAsFixed(1)}',
      );
    }
    expect(_outer(tester).pixels, closeTo(parked, 2));
    final block = _block(tester);
    expect(block.pixels, lessThan(24));
    expect(block.maxScrollExtent, greaterThan(0));
  });

  testWidgets('流式但块内上滚过:外层跟随,块内保持用户位置', (tester) async {
    final harness = await _mount(tester, _state([
          assistant(1, '', reasoning: _reasoning(40), rowKey: 'm1.0', streaming: true),
        ], running: true));
    await _expand(tester);

    // 在块内翻到半程,然后让思考继续长。
    final block = _block(tester);
    expect(block.maxScrollExtent, greaterThan(0));
    final parked = block.maxScrollExtent / 2;
    block.jumpTo(parked);
    await pumpFrames(tester, 4);

    harness.controllers['s1']!.emit(_state([
      assistant(1, '', reasoning: _reasoning(40) + _grownTail, rowKey: 'm1.0', streaming: true),
    ], running: true));
    await pumpFrames(tester, 8);

    // 块内停在用户看的地方,不被拽到底。
    expect(_block(tester).pixels, closeTo(parked, 24));
    // 外层不受块内状态影响,仍在底部跟随。
    final outer = _outer(tester);
    expect(outer.maxScrollExtent - outer.pixels, lessThanOrEqualTo(24));
  });

  testWidgets('离底展开增高:视口顶那行不被顶走(高度补偿)', (tester) async {
    await _mount(tester, _state([
          for (var i = 0; i < 12; i++) user(i, '早前的消息 $i'),
          assistant(20, '', reasoning: _reasoning(40), rowKey: 'm20.0', streaming: true),
        ], running: true));

    // 离底后点开;展开把本行撑高,离底位置应原地不动。
    final outer = _outer(tester);
    outer.jumpTo(outer.maxScrollExtent - 200);
    await pumpFrames(tester, 4);
    final parked = outer.pixels;

    await _expand(tester);

    expect(_outer(tester).pixels, closeTo(parked, 2));
  });

  testWidgets('损坏探针:展开后块内停在顶部会被抓住', (tester) async {
    await _mount(tester, _state([
          assistant(1, '', reasoning: _reasoning(40), rowKey: 'm1.0', streaming: true),
        ], running: true));
    await _expand(tester);

    // 模拟坏实现:该跳末尾的那一帧把块内拽回顶部。
    final block = _block(tester);
    expect(block.maxScrollExtent, greaterThan(0));
    var caught = false;
    try {
      block.jumpTo(0);
      expect(block.maxScrollExtent - block.pixels, lessThanOrEqualTo(24));
    } on TestFailure {
      caught = true;
    }
    expect(caught, isTrue, reason: '块内停在顶部时,「贴底跟随」断言必须失败');
  });
}
