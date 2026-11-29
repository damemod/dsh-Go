// 思考块全屏查看的意图:进全屏看全文,退出回到块内离开时的那一行;多块各存
// 各的位置;全屏期间思考完成不打断阅读;流式原文增长时全屏正文跟着更新。
// 用真实的 Navigator push/pop 与真实滚动控制器验证,不直接调私有回调。

import 'package:dsh_app/state/chat_state.dart';
import 'package:dsh_app/state/thinking_fullscreen_state.dart';
import 'package:dsh_app/ui/chat/chat_list.dart';
import 'package:dsh_app/ui/chat/render/markdown_body.dart';
import 'package:dsh_app/ui/chat/thinking_fullscreen_page.dart';
import 'package:dsh_app/ui/chat/widgets/thinking_pill.dart';
import 'package:dsh_app/ui/theme/app_icons.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/harness.dart';
import 'support/sample_chat.dart';

/// 足够长的思考正文:限高半屏后块内必然可滚。
String _reasoning(int from, int count) => [
  for (var i = from; i < from + count; i++) '第 $i 段:这是一条用于验证全屏查看位置恢复的思考正文。',
].join('\n\n');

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

Finder get _fullscreen => find.byType(ThinkingFullscreenPage);

ScrollPosition _position(WidgetTester tester, Finder ancestor) => tester.state<ScrollableState>(
  find.descendant(of: ancestor, matching: find.byType(Scrollable)).first,
).position;

/// 展开第 [index] 个思考块(点它的标签,走外层 StreamRowFrame 的展开手势)。
Future<void> _expand(WidgetTester tester, {required String label, required int index}) async {
  final pill = find.byType(ThinkingPill).at(index);
  await tester.ensureVisible(pill);
  await pumpFrames(tester, 2);
  await tester.tap(find.descendant(of: pill, matching: find.text(label)).first);
  await pumpFrames(tester, 8);
}

/// 点第 [index] 个思考块的全屏入口。入口只在展开态出现,限定在块内避免
/// 命中界面上其它同名图标。
Future<void> _open(WidgetTester tester, {required int index}) async {
  final pill = find.byType(ThinkingPill).at(index);
  final icon = find.descendant(of: pill, matching: find.byIcon(AppIcons.openExternal));
  await tester.ensureVisible(icon);
  await pumpFrames(tester, 2);
  await tester.tap(icon);
  await pumpFrames(tester, 8);
}

/// 全屏页滚到 [offset] 再退出,走路由 pop 的恢复路径。
Future<void> _scrollAndPop(WidgetTester tester, double offset) async {
  _position(tester, _fullscreen).jumpTo(offset);
  await pumpFrames(tester, 4);
  Navigator.of(tester.element(_fullscreen)).pop();
  await pumpFrames(tester, 10);
}

void main() {
  setUpAll(loadTestFonts);

  testWidgets('退出全屏恢复到块内离开时的位置,不是从头开始', (tester) async {
    await _mount(tester, _state([assistant(1, '回答', reasoning: _reasoning(1, 40), rowKey: 'm1.0')]));
    await _expand(tester, label: '思考', index: 0);

    final block = find.byType(ThinkingPill).first;
    final blockPosition = _position(tester, block);
    expect(blockPosition.maxScrollExtent, greaterThan(100), reason: '展开全文应超过限高,块内可滚');
    blockPosition.jumpTo(180);
    await pumpFrames(tester, 4);
    final leftAt = blockPosition.pixels;

    await _open(tester, index: 0);
    expect(_fullscreen, findsOneWidget);
    expect(_position(tester, _fullscreen).pixels, closeTo(leftAt, 1));

    await _scrollAndPop(tester, leftAt + 260);
    expect(_fullscreen, findsNothing);
    expect(_position(tester, block).pixels, closeTo(leftAt + 260, 2), reason: '退出后应回到全屏页离开时那一行');
    expect(tester.takeException(), isNull);
  });

  testWidgets('多块各存各的位置,互不串位', (tester) async {
    await _mount(tester, _state([
      assistant(1, '第一答', reasoning: _reasoning(1, 40), rowKey: 'm1.0'),
      assistant(2, '第二答', reasoning: _reasoning(2, 40), rowKey: 'm2.0'),
    ]));
    expect(find.byType(ThinkingPill), findsNWidgets(2));
    await _expand(tester, label: '思考', index: 0);
    await _expand(tester, label: '思考', index: 1);

    final first = find.byType(ThinkingPill).at(0);
    final second = find.byType(ThinkingPill).at(1);
    _position(tester, first).jumpTo(120);
    _position(tester, second).jumpTo(60);
    await pumpFrames(tester, 4);

    // 两块都展开:入口图标按块顺序是 index 0 = 第一块, index 1 = 第二块。
    await _open(tester, index: 0);
    await _scrollAndPop(tester, 320);
    expect(_position(tester, first).pixels, closeTo(320, 2));

    await _open(tester, index: 1);
    await _scrollAndPop(tester, 200);
    expect(_position(tester, second).pixels, closeTo(200, 2));
    expect(_position(tester, first).pixels, closeTo(320, 2), reason: '第二块进出不应覆盖第一块的位置');
    expect(tester.takeException(), isNull);
  });

  testWidgets('全屏期间思考完成不打断阅读,退出后块保持展开与位置', (tester) async {
    final harness = await _mount(tester, _state([
      assistant(1, '', reasoning: _reasoning(1, 40), rowKey: 'm1.0', streaming: true),
    ], running: true));
    await _expand(tester, label: '思考中', index: 0);
    expect(find.byType(ThinkingTicker), findsNothing, reason: '展开后是全文而非实时窗口');

    final block = find.byType(ThinkingPill).first;
    _position(tester, block).jumpTo(140);
    await pumpFrames(tester, 4);
    final leftAt = _position(tester, block).pixels;

    await _open(tester, index: 0);
    // 思考完成:streaming 翻成 false。退出后块应仍是展开全文,位置不丢。
    harness.controllers['s1']!.emit(_state([
      assistant(1, '回答', reasoning: _reasoning(1, 40), rowKey: 'm1.0'),
    ]));
    await pumpFrames(tester, 8);
    expect(_fullscreen, findsOneWidget);
    Navigator.of(tester.element(_fullscreen)).pop();
    await pumpFrames(tester, 10);

    expect(_fullscreen, findsNothing);
    expect(find.descendant(of: block, matching: find.byType(MarkdownBody)), findsOneWidget,
        reason: '退出后块仍是展开的全文');
    expect(_position(tester, block).pixels, closeTo(leftAt, 2));
    expect(tester.takeException(), isNull);
  });

  testWidgets('全屏期间原文继续增长,全屏正文跟着更新', (tester) async {
    final reasoning = _reasoning(1, 30);
    final harness = await _mount(tester, _state([
      assistant(1, '', reasoning: reasoning, rowKey: 'm1.0', streaming: true),
    ], running: true));
    await _expand(tester, label: '思考中', index: 0);
    await _open(tester, index: 0);

    final body = find.descendant(of: _fullscreen, matching: find.byType(MarkdownBody));
    expect(tester.widget<MarkdownBody>(body).text, reasoning.trim());

    final grown = '$reasoning\n\n第 999 段:全屏期间新写出来的内容。';
    harness.controllers['s1']!.emit(_state([
      assistant(1, '', reasoning: grown, rowKey: 'm1.0', streaming: true),
    ], running: true));
    await pumpFrames(tester, 8);

    // 临时诊断:一次打出三层长度,区分 ①新原文没到达块内 pill ②didUpdateWidget 未 publish ③全屏页未订阅。
    // ChatList 在全屏页打开后是 offstage,必须从全屏页自身取 container、finder 要 skipOffstage:false。
    final diagContainer = ProviderScope.containerOf(tester.element(_fullscreen));
    final diagState = diagContainer.read(thinkingFullscreenProvider);
    final diagPill = tester.widget<ThinkingPill>(find.byType(ThinkingPill, skipOffstage: false).first);
    final diagBodyText = tester.widget<MarkdownBody>(body).text;
    final providerText = diagState.textOf('m1.0');
    expect(
      diagPill.reasoning == grown.trim() && providerText == grown.trim() && diagBodyText == grown.trim(),
      isTrue,
      reason: 'DIAG pillLen=${diagPill.reasoning.length} providerLen=${providerText?.length} '
          'bodyLen=${diagBodyText.length} grownLen=${grown.trim().length}',
    );
    expect(tester.takeException(), isNull);
  });

  // 损坏实现探针：不改实现代码，在测试内模拟"退出后位置没恢复、回到块顶"
  // 这一真实回归的物理表现，确认上面的位置恢复断言会红，不是恒绿。
  testWidgets('损坏探针：位置恢复断言拦得住退出回块顶', (tester) async {
    await _mount(tester, _state([assistant(1, '回答', reasoning: _reasoning(1, 40), rowKey: 'm1.0')]));
    await _expand(tester, label: '思考', index: 0);
    final block = find.byType(ThinkingPill).first;
    final blockPosition = _position(tester, block);
    blockPosition.jumpTo(180);
    await pumpFrames(tester, 4);
    final leftAt = blockPosition.pixels;
    await _open(tester, index: 0);
    await _scrollAndPop(tester, leftAt + 260);
    // 模拟坏实现：恢复失效，块内停在进全屏前的位置。
    _position(tester, block).jumpTo(leftAt);
    await pumpFrames(tester, 4);
    var caught = false;
    try {
      expect(_position(tester, block).pixels, closeTo(leftAt + 260, 2));
    } on TestFailure {
      caught = true;
    }
    expect(caught, isTrue, reason: '位置恢复断言必须能拦住退出回块顶的回归');
  });

  // 损坏实现探针：写坏 provider 的显示文本模拟"发布失效→全屏停在旧值"这一
  // 真实回归表现，确认文本更新断言会红。只在测试内制造不一致，实现代码零改动。
  testWidgets('损坏探针：文本更新断言拦得住全屏停在旧值', (tester) async {
    final reasoning = _reasoning(1, 30);
    final harness = await _mount(tester, _state([
      assistant(1, '', reasoning: reasoning, rowKey: 'm1.0', streaming: true),
    ], running: true));
    await _expand(tester, label: '思考中', index: 0);
    await _open(tester, index: 0);
    final body = find.descendant(of: _fullscreen, matching: find.byType(MarkdownBody));

    final grown = '$reasoning\n\n第 999 段:全屏期间新写出来的内容。';
    harness.controllers['s1']!.emit(_state([
      assistant(1, '', reasoning: grown, rowKey: 'm1.0', streaming: true),
    ], running: true));
    await pumpFrames(tester, 8);
    // 基线：正常流程下正文已更新到 grown。
    expect(tester.widget<MarkdownBody>(body).text, grown.trim());

    // 模拟坏实现：发布失效，provider 里仍是旧文本，全屏页停回旧值。
    ProviderScope.containerOf(tester.element(_fullscreen))
        .read(thinkingFullscreenProvider.notifier)
        .publish('m1.0', reasoning.trim(), false);
    await pumpFrames(tester, 8);

    var caught = false;
    try {
      expect(tester.widget<MarkdownBody>(body).text, grown.trim());
    } on TestFailure {
      caught = true;
    }
    expect(caught, isTrue, reason: '文本更新断言必须能拦住全屏停在旧值的回归');
  });
}
