// SPDX-FileCopyrightText: 2026 CikeSeven
// SPDX-License-Identifier: MIT
// See THIRD_PARTY_NOTICES.md.

// 思考块展开全文的越界传递验收：块内滚到头后继续拖，未消费的纵向增量交给外层列表。
// 覆盖：未到头只滚块内、到头后带动外层、横向越界不误转、回顶箭头、限高内滚不破坏，
// 以及去掉 OverscrollForwarder 后到头拖动不再带动外层的损坏探针。
// 全部用真实拖动手势，不手工构造 OverscrollNotification。

import 'package:dsh_app/ui/chat/render/markdown_body.dart';
import 'package:dsh_app/ui/chat/widgets/thinking_pill.dart';
import 'package:dsh_app/ui/common/overscroll_forwarder.dart';
import 'package:dsh_app/ui/theme/app_icons.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/harness.dart';

final _longReasoning = List.generate(
  120,
  (i) => '第 $i 段思考:这是一行会折行的较正文内容,用来把展开块撑到超过半屏高度。',
).join('\n\n');

Finder get _pill => find.byType(ThinkingPill);
Finder get _inner => find.descendant(of: _pill, matching: find.byType(SingleChildScrollView));
Finder get _body => find.byType(MarkdownBody);
Finder get _arrow => find.descendant(of: _pill, matching: find.byIcon(AppIcons.scrollToTop));

Future<void> _expand(WidgetTester tester) async {
  await tester.tap(find.text('思考'));
  await pumpFrames(tester, 6);
}

Widget _app(Widget pill) => testApp(
  Scaffold(
    body: SafeArea(
      child: SingleChildScrollView(
        key: const Key('outer'),
        child: Column(
          children: [
            Padding(padding: const EdgeInsets.all(8), child: pill),
            // 外层内容足够长，确保外层可滚，断言才有意义。
            for (var i = 0; i < 30; i++) SizedBox(height: 120, child: Text('outer row $i')),
          ],
        ),
      ),
    ),
  ),
);

/// SingleChildScrollView 的 State 不是 ScrollableState；取 position 要找它内部的 Scrollable。
ScrollPosition _positionOf(WidgetTester tester, Finder ancestor) => tester.state<ScrollableState>(
  find.descendant(of: ancestor, matching: find.byType(Scrollable)).first,
).position;

ScrollPosition _outer(WidgetTester tester) => _positionOf(tester, find.byKey(const Key('outer')));

void main() {
  setUpAll(loadTestFonts);

  testWidgets('块内未滚到头时拖动只滚块内，外层列表不动', (tester) async {
    usePhoneView(tester);
    await tester.pumpWidget(_app(ThinkingPill(reasoning: _longReasoning)));
    await pumpFrames(tester, 4);
    await _expand(tester);

    final outer = _outer(tester);
    final inner = _positionOf(tester, _inner);
    expect(outer.maxScrollExtent, greaterThan(0), reason: '外层可滚，断言才有意义');
    expect(inner.maxScrollExtent, greaterThan(0), reason: '块内可滚');

    final outerBefore = outer.pixels;
    // 从块内中部向上拖一小段，远不到块内底部。
    await tester.dragFrom(tester.getCenter(_inner) - const Offset(0, 60), const Offset(0, -120));
    await pumpFrames(tester, 8);

    expect(inner.pixels, greaterThan(0), reason: '未到头时块内应滚动');
    expect(outer.pixels, closeTo(outerBefore, 1), reason: '未到头时外层不动');
    expect(tester.takeException(), isNull);
  });

  testWidgets('块滚到头后继续拖，外层对话列表跟着走', (tester) async {
    usePhoneView(tester);
    await tester.pumpWidget(_app(ThinkingPill(reasoning: _longReasoning)));
    await pumpFrames(tester, 4);
    await _expand(tester);

    final outer = _outer(tester);
    final inner = _positionOf(tester, _inner);
    inner.jumpTo(inner.maxScrollExtent);
    await pumpFrames(tester, 4);
    final outerBefore = outer.pixels;

    // 块已在底部，继续向上拖，未消费增量应转给外层。
    await tester.dragFrom(tester.getCenter(_inner), const Offset(0, -400));
    await pumpFrames(tester, 8);

    expect(outer.pixels, greaterThan(outerBefore + 1), reason: '块到头后继续拖应带动外层');
    expect(tester.takeException(), isNull);
  });

  testWidgets('横向到边的 overscroll 不被误转成纵向晃动外层', (tester) async {
    usePhoneView(tester);
    await tester.pumpWidget(testApp(
      Scaffold(
        body: SingleChildScrollView(
          key: const Key('outer'),
          child: Column(
            children: [
              SizedBox(
                height: 120,
                child: OverscrollForwarder(
                  child: SingleChildScrollView(
                    key: const Key('h-inner'),
                    scrollDirection: Axis.horizontal,
                    child: const SizedBox(width: 2000, height: 100, child: Text('wide content')),
                  ),
                ),
              ),
              for (var i = 0; i < 30; i++) SizedBox(height: 120, child: Text('outer row $i')),
            ],
          ),
        ),
      ),
    ));
    await pumpFrames(tester, 4);
    final outer = _outer(tester);
    final hInner = find.byKey(const Key('h-inner'));
    final inner = _positionOf(tester, hInner);
    inner.jumpTo(inner.maxScrollExtent);
    await pumpFrames(tester, 2);
    final outerBefore = outer.pixels;

    await tester.dragFrom(tester.getCenter(hInner), const Offset(-300, 0));
    await pumpFrames(tester, 8);

    expect(inner.pixels, greaterThan(0), reason: '内层横向可滚');
    expect(outer.pixels, closeTo(outerBefore, 1), reason: '横向越界不应带动纵向外层');
    expect(tester.takeException(), isNull);
  });

  testWidgets('回顶箭头仍可见可点、位置正确', (tester) async {
    usePhoneView(tester);
    await tester.pumpWidget(_app(ThinkingPill(reasoning: _longReasoning)));
    await pumpFrames(tester, 4);
    await _expand(tester);

    final inner = _positionOf(tester, _inner);
    expect(inner.maxScrollExtent, greaterThan(inner.viewportDimension), reason: '内容超过一屏才有回顶场景');
    expect(_arrow, findsNothing, reason: '块顶时箭头不出现');

    inner.jumpTo(inner.viewportDimension + 40);
    await pumpFrames(tester, 4);
    expect(_arrow, findsOneWidget, reason: '块内滚过一屏后箭头浮现');

    await tester.tap(_arrow);
    await pumpFrames(tester, 8);
    expect(_positionOf(tester, _inner).pixels, closeTo(0, 1), reason: '点箭头回到块内顶部');
    expect(_arrow, findsNothing, reason: '回到顶部后箭头隐去');
    expect(tester.takeException(), isNull);
  });

  testWidgets('默认展开态的限高内滚行为不被破坏', (tester) async {
    usePhoneView(tester);
    await tester.pumpWidget(_app(ThinkingPill(reasoning: _longReasoning)));
    await pumpFrames(tester, 4);
    await _expand(tester);

    expect(_body, findsOneWidget);
    final viewportHeight = tester.view.physicalSize.height / tester.view.devicePixelRatio;
    final innerHeight = tester.getRect(_inner).height;
    expect(innerHeight, lessThanOrEqualTo(viewportHeight * 0.5 + 1), reason: '限高约半屏不被破坏');
    expect(_positionOf(tester, _inner).maxScrollExtent, greaterThan(0), reason: '超长正文仍块内可滚');
  });

  // 损坏探针：真实拖动下用最小对照，证明外层位移确由 OverscrollForwarder 造成。
  // 同一内层纵向滚动，包转发器时外层被带动；不包时外层不动 —— 证明到头带动断言不是恒绿。
  Future<double> outerDelta(WidgetTester tester, {required bool wrapped}) async {
    await tester.pumpWidget(testApp(
      Scaffold(
        body: SingleChildScrollView(
          key: const Key('outer'),
          child: Column(
            children: [
              SizedBox(
                height: 120,
                child: wrapped
                    ? OverscrollForwarder(
                        child: SingleChildScrollView(
                          key: const Key('v-inner'),
                          child: const SizedBox(height: 2000, child: Text('inner content')),
                        ),
                      )
                    : SingleChildScrollView(
                        key: const Key('v-inner'),
                        child: const SizedBox(height: 2000, child: Text('inner content')),
                      ),
              ),
              for (var i = 0; i < 30; i++) SizedBox(height: 120, child: Text('outer row $i')),
            ],
          ),
        ),
      ),
    ));
    await pumpFrames(tester, 4);
    final outer = _outer(tester);
    final vInner = find.byKey(const Key('v-inner'));
    final inner = _positionOf(tester, vInner);
    inner.jumpTo(inner.maxScrollExtent);
    await pumpFrames(tester, 2);
    final before = outer.pixels;
    await tester.dragFrom(tester.getCenter(vInner), const Offset(0, -300));
    await pumpFrames(tester, 8);
    return outer.pixels - before;
  }

  testWidgets('损坏探针：去掉 OverscrollForwarder 后到头拖动不再带动外层', (tester) async {
    usePhoneView(tester);
    final wrappedDelta = await outerDelta(tester, wrapped: true);
    expect(wrappedDelta, greaterThan(1), reason: '基线：有转发器时外层被带动');
    final bareDelta = await outerDelta(tester, wrapped: false);
    expect(bareDelta, closeTo(0, 1), reason: '损坏：无转发器时外层不动，证明断言验的是转发器');
  });
}
