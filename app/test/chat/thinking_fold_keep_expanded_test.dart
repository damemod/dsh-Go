// 思考块展开态跨整轮 fold 保留的意图:轮末 fold 时思考行的 key 被加 `#r`,
// ThinkingPill 子树销毁重建,用户手动展开的全文不该因此被收起;手动收起后
// 写回公共状态,再重建仍保持收起(不做成"永远不收");多块按稳定标识各存各的。
// 用真实 KeyedSubtree key 变化模拟 fold 的 State 销毁重建,不断言私有字段。

import 'package:dsh_app/state/thinking_fullscreen_state.dart';
import 'package:dsh_app/ui/chat/render/markdown_body.dart';
import 'package:dsh_app/ui/chat/widgets/thinking_pill.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/harness.dart';

const _reasoning = '第一段:确认登录按钮在请求期间禁用。\n\n第二段:补一条连点测试。';

Finder get _body => find.byType(MarkdownBody);

/// blockId 变化会换掉 KeyedSubtree 的 key,让 ThinkingPill 子树真正销毁重建
/// (模拟 fold 时 thinking 行 key 从 `m1.1` 变 `m1.1#r`)。ProviderScope 在上层
/// 且 key 不变,容器跨 rebuild 保持,公共状态层的展开态得以读回。
Widget _app(String blockId, {bool streaming = true}) => testApp(
  Scaffold(
    body: Center(
      child: KeyedSubtree(
        key: ValueKey(blockId),
        child: ThinkingPill(reasoning: _reasoning, blockId: blockId, streaming: streaming),
      ),
    ),
  ),
);

Future<void> _expand(WidgetTester tester) async {
  await tester.tap(find.text('思考'));
  await pumpFrames(tester, 6);
}

void main() {
  setUpAll(loadTestFonts);

  testWidgets('fold rebuild with #r keeps the user-expanded full text', (tester) async {
    await tester.pumpWidget(_app('m1.1', streaming: true));
    await pumpFrames(tester, 4);
    await _expand(tester);
    expect(_body, findsOneWidget, reason: '展开成功');

    // fold:blockId 加 #r,ThinkingPill 子树销毁重建,streaming 轮末翻转。
    await tester.pumpWidget(_app('m1.1#r', streaming: false));
    await pumpFrames(tester, 8);
    expect(_body, findsOneWidget, reason: 'fold 重建后按稳定标识读回展开态,不被整轮收起');
  });

  testWidgets('manual collapse after fold is written back and survives later rebuild', (tester) async {
    await tester.pumpWidget(_app('m2.1', streaming: true));
    await pumpFrames(tester, 4);
    await _expand(tester);
    await tester.pumpWidget(_app('m2.1#r', streaming: false));
    await pumpFrames(tester, 8);
    expect(_body, findsOneWidget, reason: '先读回展开态');

    // 用户在展开态下手动收起:写回公共状态 false。
    await tester.tap(find.text('思考'));
    await pumpFrames(tester, 8);
    expect(_body, findsNothing, reason: '手动收起生效');

    // 再次重建(回到无后缀标识):仍读回收起,不是"永远不收"。
    await tester.pumpWidget(_app('m2.1', streaming: false));
    await pumpFrames(tester, 6);
    expect(_body, findsNothing, reason: '手动收起写回外部状态,重建后仍收起');
  });

  testWidgets('different blocks keep expanded state independently', (tester) async {
    Widget two(String a, bool sa, String b, bool sb) => testApp(
      Scaffold(
        body: Column(
          children: [
            KeyedSubtree(key: ValueKey(a), child: ThinkingPill(reasoning: _reasoning, blockId: a, streaming: sa)),
            KeyedSubtree(key: ValueKey(b), child: ThinkingPill(reasoning: _reasoning, blockId: b, streaming: sb)),
          ],
        ),
      ),
    );
    await tester.pumpWidget(two('m3.1', true, 'm3.2', true));
    await pumpFrames(tester, 4);
    // 展开第一块。
    await tester.tap(find.text('思考').first);
    await pumpFrames(tester, 6);
    expect(find.byType(MarkdownBody), findsOneWidget, reason: '只有第一块展开');

    // 两块都 fold 重建:第一块展开态读回,第二块仍收起。
    await tester.pumpWidget(two('m3.1#r', false, 'm3.2#r', false));
    await pumpFrames(tester, 8);
    expect(find.byType(MarkdownBody), findsOneWidget, reason: '按稳定标识各存各的:第一块展开、第二块收起');
  });

  // 损坏实现探针：模拟"外部展开态没写进去/读回失败"这一真实回归的物理表现，
  // 确认跨 fold 读回断言依赖公共状态、不是恒绿。实现代码零改动。
  testWidgets('损坏探针：跨 fold 读回断言拦得住外部展开态丢失', (tester) async {
    await tester.pumpWidget(_app('m4.1', streaming: true));
    await pumpFrames(tester, 4);
    await _expand(tester);
    expect(_body, findsOneWidget, reason: '基线：展开成功');

    // 模拟坏实现：外部状态没存上(等于 setExpanded 失效)。
    final context = tester.element(find.byType(ThinkingPill));
    final container = ProviderScope.containerOf(context, listen: false);
    container.read(thinkingFullscreenProvider.notifier).setExpanded('m4.1', false);

    // fold 重建：坏状态下读不到展开态,块应收起。
    await tester.pumpWidget(_app('m4.1#r', streaming: false));
    await pumpFrames(tester, 8);
    var caught = false;
    try {
      expect(_body, findsOneWidget);
    } on TestFailure {
      caught = true;
    }
    expect(caught, isTrue, reason: '跨 fold 读回断言必须能拦住外部展开态丢失的回归');
  });

}
