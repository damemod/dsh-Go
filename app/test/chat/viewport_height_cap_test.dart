// 限高内滚验收:展开的思考正文超过约半屏时块内滚动,外层列表不跟着走。
//
// 只夹展开态,实时窗口(active)不经过限高——那一段本来就越短越清楚。
// 块内未到头的滚动不驱动外层;到头后的纵向越界增量由 OverscrollForwarder
// 转发给外层,本文件只覆盖未到头的情形。

import 'package:dsh_app/ui/chat/render/markdown_body.dart';
import 'package:dsh_app/ui/chat/widgets/thinking_pill.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/harness.dart';

// 远超过半屏:按测试字号一定溢出。
final _longReasoning = List.generate(
  120,
  (i) => '第 $i 段思考:这是一行会折行的较正文内容,用来把展开块撑到超过半屏高度。',
).join('\n\n');

Finder get _body => find.byType(MarkdownBody);
Finder get _ticker => find.byType(ThinkingTicker);

Future<void> _expand(WidgetTester tester) async {
  await tester.tap(find.text('思考'));
  await pumpFrames(tester, 6);
}

Widget _app(Widget pill) => testApp(
  Scaffold(
    body: SafeArea(
      child: SingleChildScrollView(
        child: Column(
          children: [
            // 外层内容足够长,确保外层可滚,断言才有意义。
            Padding(padding: const EdgeInsets.all(8), child: pill),
            for (var i = 0; i < 30; i++) SizedBox(height: 120, child: Text('outer row $i')),
          ],
        ),
      ),
    ),
  ),
);

/// SingleChildScrollView 的 State 不是 ScrollableState;要拿 position 必须
/// 找它内部的 Scrollable。
ScrollPosition _positionOf(WidgetTester tester, Finder ancestor) =>
    tester.state<ScrollableState>(find.descendant(of: ancestor, matching: find.byType(Scrollable)).first).position;

void main() {
  setUpAll(loadTestFonts);

  testWidgets('expanded reasoning is capped to about half the viewport and scrolls internally', (tester) async {
    usePhoneView(tester);
    await tester.pumpWidget(_app(ThinkingPill(reasoning: _longReasoning)));
    await pumpFrames(tester, 4);
    await _expand(tester);
    expect(_body, findsOneWidget);
    expect(_ticker, findsNothing);

    final viewportHeight = tester.view.physicalSize.height / tester.view.devicePixelRatio;
    final cap = viewportHeight * 0.5;
    final inner = find.descendant(of: find.byType(ThinkingPill), matching: find.byType(SingleChildScrollView));
    expect(inner, findsOneWidget, reason: '展开态应有内部滚动容器');
    final innerHeight = tester.getRect(inner).height;
    expect(innerHeight, lessThanOrEqualTo(cap + 1), reason: '限高约半屏: cap=$cap, got=$innerHeight');
    expect(_positionOf(tester, inner).maxScrollExtent, greaterThan(0), reason: '超长正文应在块内可滚');
  });

  testWidgets('internal scroll does not move the outer list', (tester) async {
    usePhoneView(tester);
    await tester.pumpWidget(_app(ThinkingPill(reasoning: _longReasoning)));
    await pumpFrames(tester, 4);
    await _expand(tester);

    final outerAncestor = find.byType(SingleChildScrollView).first;
    final outer = _positionOf(tester, outerAncestor);
    expect(outer.maxScrollExtent, greaterThan(0), reason: '外层可滚,断言才有意义');
    final inner = find.descendant(of: find.byType(ThinkingPill), matching: find.byType(SingleChildScrollView));
    final before = outer.pixels;
    // 在正文内向上拖:只应滚动块内,外层不动。
    await tester.dragFrom(tester.getCenter(inner) - const Offset(0, 60), const Offset(0, -120));
    await pumpFrames(tester, 8);
    expect(outer.pixels, closeTo(before, 1), reason: '块内滚动不改外层 offset');
    expect(_body, findsOneWidget);
  });

  testWidgets('live window stays uncapped (no internal scroll while active)', (tester) async {
    usePhoneView(tester);
    await tester.pumpWidget(_app(ThinkingPill(reasoning: _longReasoning, active: true)));
    await pumpFrames(tester, 4);
    expect(_ticker, findsOneWidget);
    expect(
      find.descendant(of: find.byType(ThinkingPill), matching: find.byType(SingleChildScrollView)),
      findsNothing,
      reason: '实时窗口不限高、不内滚',
    );
  });
}
