// 折叠策略验收:轮末自动收起 vs 用户正在展开阅读。
//
// 定稿语义(多次修订后):
// - 推迟入口:轮末(streaming true→false)若该块处于用户展开态,本轮不收,
//   记为推迟;离底本身不是推迟条件(离底的视口零位移由外层 _FollowPhysics 管,
//   与块类型无关)。
// - 补收触发:回到底部(_pinned false→true)复查;块仍展开就继续推迟,
//   块的收起态由用户手动切换完成。
// - 幂等:已收起后再遇到轮末事件,不重复收起、不残留推迟标记。
//
// 这里不碰私有 state,用真实点击 + 真实 streaming 翻转 + 真实 notifier 翻转
// 走完整条路径,断言可见的展开/收起终态。

import 'package:dsh_app/ui/chat/render/markdown_body.dart';
import 'package:dsh_app/ui/chat/viewport_pinned_scope.dart';
import 'package:dsh_app/ui/chat/widgets/thinking_pill.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/harness.dart';

const _reasoning = '第一段:确认登录按钮在请求期间禁用。\n\n第二段:补一条连点测试。';

Finder get _body => find.byType(MarkdownBody);
Finder get _ticker => find.byType(ThinkingTicker);

/// 挂一个受测试控制的贴底状态源。默认贴底。
ValueNotifier<bool> _pinnedNotifier({bool initial = true}) => ValueNotifier<bool>(initial);

Widget _app(Widget pill, ValueNotifier<bool> notifier) => testApp(
  Scaffold(
    body: SafeArea(
      child: ChatViewportPinned(
        notifier: notifier,
        child: Padding(padding: const EdgeInsets.all(16), child: Align(alignment: Alignment.topLeft, child: pill)),
      ),
    ),
  ),
);

Future<void> _expand(WidgetTester tester, {bool active = false}) async {
  await tester.tap(find.text(active ? '思考中' : '思考'));
  await pumpFrames(tester, 6);
}

void main() {
  setUpAll(loadTestFonts);

  testWidgets('turn end while expanded defers collapse; manual collapse then stays folded', (tester) async {
    final pinned = _pinnedNotifier();
    addTearDown(pinned.dispose);
    // 初始流式:思考块处于实时窗口态,传 streaming=true 给轮末翻转用。
    await tester.pumpWidget(_app(const ThinkingPill(reasoning: _reasoning, streaming: true), pinned));
    await pumpFrames(tester, 4);
    await _expand(tester);
    expect(_body, findsOneWidget, reason: '展开成功');

    // 轮末:streaming true→false,展开态被推迟,不该硬收。
    await tester.pumpWidget(_app(const ThinkingPill(reasoning: _reasoning, streaming: false), pinned));
    await pumpFrames(tester, 8);
    expect(_body, findsOneWidget, reason: '轮末用户正展开阅读 → 推迟收起');

    // 用户手动收起:完成推迟的收起。
    await tester.tap(find.text('思考'));
    await pumpFrames(tester, 8);
    expect(_body, findsNothing, reason: '手动收起生效');
    expect(find.text('第一段:确认登录按钮在请求期间禁用。'), findsOneWidget, reason: '回到行内预览');
  });

  testWidgets('turn end while off-bottom and expanded still defers; returning to bottom keeps deferred until manual collapse', (tester) async {
    final pinned = _pinnedNotifier(initial: false);
    addTearDown(pinned.dispose);
    await tester.pumpWidget(_app(const ThinkingPill(reasoning: _reasoning, streaming: true), pinned));
    await pumpFrames(tester, 4);
    await _expand(tester);
    expect(_body, findsOneWidget);

    // 轮末 + 离底 + 展开:推迟(离底不触发收起,视口零位移由外层管)。
    await tester.pumpWidget(_app(const ThinkingPill(reasoning: _reasoning, streaming: false), pinned));
    await pumpFrames(tester, 8);
    expect(_body, findsOneWidget, reason: '离底展开 → 推迟');

    // 回到底部(notifier false→true):块仍展开 → 继续推迟,不硬收。
    pinned.value = true;
    await pumpFrames(tester, 8);
    expect(_body, findsOneWidget, reason: '回底但块仍展开 → 继续推迟');

    // 用户手动收起后才归一。
    await tester.tap(find.text('思考'));
    await pumpFrames(tester, 8);
    expect(_body, findsNothing);
  });

  testWidgets('turn end while off-bottom and collapsed is a no-op; later turn end is idempotent', (tester) async {
    final pinned = _pinnedNotifier(initial: false);
    addTearDown(pinned.dispose);
    // 收起态 + 离底:轮末事件不该有任何可见变化。
    await tester.pumpWidget(_app(const ThinkingPill(reasoning: _reasoning, streaming: true), pinned));
    await pumpFrames(tester, 4);
    expect(_body, findsNothing, reason: '初始收起态');
    await tester.pumpWidget(_app(const ThinkingPill(reasoning: _reasoning, streaming: false), pinned));
    await pumpFrames(tester, 8);
    expect(_body, findsNothing, reason: '收起态 + 离底 → 正常收起(no-op)');

    // 幂等:再触发一次轮末事件,不产生异常、不残留可见变化。
    await tester.pumpWidget(_app(const ThinkingPill(reasoning: _reasoning, streaming: true), pinned));
    await pumpFrames(tester, 2);
    await tester.pumpWidget(_app(const ThinkingPill(reasoning: _reasoning, streaming: false), pinned));
    await pumpFrames(tester, 8);
    expect(_body, findsNothing, reason: '已收起后再触发 → 幂等');
    expect(tester.takeException(), isNull);
  });

  testWidgets('collapsed body tap is a no-op on defer bookkeeping; repeated expansion still collapses', (tester) async {
    final pinned = _pinnedNotifier();
    addTearDown(pinned.dispose);
    await tester.pumpWidget(_app(const ThinkingPill(reasoning: _reasoning, streaming: true), pinned));
    await pumpFrames(tester, 4);
    await _expand(tester);
    await tester.pumpWidget(_app(const ThinkingPill(reasoning: _reasoning, streaming: false), pinned));
    await pumpFrames(tester, 6);

    // 点正文收起:走 _collapseExpanded,归一推迟标记。
    await tester.tapAt(tester.getCenter(_body));
    await pumpFrames(tester, 8);
    expect(_body, findsNothing);

    // 再次展开并再收起:路径可重复,不因推迟标记残留而卡住。
    await _expand(tester);
    expect(_body, findsOneWidget);
    await tester.tap(find.text('思考'));
    await pumpFrames(tester, 8);
    expect(_body, findsNothing, reason: '重复展开收起仍正常');
  });
}
