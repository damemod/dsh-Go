// SPDX-FileCopyrightText: 2026 CikeSeven
// SPDX-License-Identifier: MIT
// See THIRD_PARTY_NOTICES.md.

// 思考块滚出可见视口自动收缩的意图验收。开关默认关时不改变现有行为；开启后
// 仅当展开块完全滚出外层列表可见区域才写回展开态 false。覆盖：默认关、开启后
// 滚出收缩并写回、全屏冻结期间不收缩、跨 fold 重建不误伤展开态、已收缩后反复
// 滚动不横跳，以及损坏探针——确认 fold 断言拦得住「在 dispose 收缩」这类回归。
// 全部用真实滚动控制器位置与真实 Navigator 路由，不直接调私有回调。

import 'package:dsh_app/state/settings_state.dart';
import 'package:dsh_app/state/thinking_fullscreen_state.dart';
import 'package:dsh_app/ui/chat/render/markdown_body.dart';
import 'package:dsh_app/ui/chat/thinking_fullscreen_page.dart';
import 'package:dsh_app/ui/chat/widgets/thinking_pill.dart';
import 'package:dsh_app/ui/theme/app_icons.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';

import 'support/harness.dart';

final _longReasoning = List.generate(
  120,
  (i) => '第 $i 段思考:这是一行会折行的较正文内容,用来把展开块撑到超过半屏高度。',
).join('\n\n');

Finder _pill({bool offstage = false}) => find.byType(ThinkingPill, skipOffstage: offstage);
Finder _bodyInPill({bool offstage = false}) =>
    find.descendant(of: _pill(offstage: offstage), matching: find.byType(MarkdownBody));

Future<void> _expand(WidgetTester tester) async {
  await tester.tap(find.text('思考'));
  await pumpFrames(tester, 6);
}

Widget _scaffold(Widget pill) => Scaffold(
  body: SingleChildScrollView(
    key: const Key('outer'),
    child: Column(
      children: [
        Padding(padding: const EdgeInsets.all(8), child: pill),
        for (var i = 0; i < 40; i++) SizedBox(height: 120, child: Text('outer row $i')),
      ],
    ),
  ),
);

List<Override> _settings(bool enabled) => [
  settingsProvider.overrideWith(
    () => TestSettings(AppSettings(loaded: true, apiKey: testKey, collapseThinkingOffscreen: enabled)),
  ),
];

Widget _app(bool enabled, {required String blockId}) =>
    testApp(_scaffold(ThinkingPill(reasoning: _longReasoning, blockId: blockId)), overrides: _settings(enabled));

/// fold 用 KeyedSubtree 的 key 变化模拟思考行 key 加 `#r` 后的 State 销毁重建。
Widget _foldApp(bool enabled, String blockId) => testApp(
  _scaffold(KeyedSubtree(key: ValueKey(blockId), child: ThinkingPill(reasoning: _longReasoning, blockId: blockId))),
  overrides: _settings(enabled),
);

ScrollPosition _outer(WidgetTester tester) => tester.state<ScrollableState>(
  find.descendant(of: find.byKey(const Key('outer')), matching: find.byType(Scrollable)).first,
).position;

void main() {
  setUpAll(loadTestFonts);

  testWidgets('默认关：展开块滚出视口也不收缩', (tester) async {
    usePhoneView(tester);
    await tester.pumpWidget(_app(false, blockId: 'm1.1'));
    await pumpFrames(tester, 4);
    await _expand(tester);
    expect(_bodyInPill(), findsOneWidget, reason: '展开成功');

    final outer = _outer(tester);
    outer.jumpTo(outer.maxScrollExtent);
    await pumpFrames(tester, 8);
    expect(_bodyInPill(), findsOneWidget, reason: '默认关时滚出视口不收缩');
    expect(tester.takeException(), isNull);
  });

  testWidgets('开启后块仍可见时不收缩，完全滚出才收缩并写回公共状态', (tester) async {
    usePhoneView(tester);
    await tester.pumpWidget(_app(true, blockId: 'm2.1'));
    await pumpFrames(tester, 4);
    await _expand(tester);
    expect(_bodyInPill(), findsOneWidget, reason: '展开成功');

    final outer = _outer(tester);
    outer.jumpTo(120);
    await pumpFrames(tester, 6);
    expect(_bodyInPill(), findsOneWidget, reason: '块仍部分可见时不收缩');

    outer.jumpTo(outer.maxScrollExtent);
    await pumpFrames(tester, 8);
    expect(_bodyInPill(), findsNothing, reason: '块完全滚出视口后收缩');
    final container = ProviderScope.containerOf(tester.element(_pill()), listen: false);
    expect(container.read(thinkingFullscreenProvider).isExpanded('m2.1'), isFalse, reason: '收缩写回公共展开态');
    expect(tester.takeException(), isNull);
  });

  testWidgets('全屏查看期间冻结收缩，滚出视口不写回', (tester) async {
    usePhoneView(tester);
    await tester.pumpWidget(_app(true, blockId: 'm3.1'));
    await pumpFrames(tester, 4);
    await _expand(tester);
    // 全屏 push 后底层页面变 offstage，先取好容器与外层滚动位置的引用。
    final container = ProviderScope.containerOf(tester.element(_pill()), listen: false);
    final outer = _outer(tester);
    final icon = find.descendant(of: _pill(), matching: find.byIcon(AppIcons.openExternal));
    await tester.tap(icon);
    await pumpFrames(tester, 8);
    expect(find.byType(ThinkingFullscreenPage), findsOneWidget, reason: '全屏页已打开');

    outer.jumpTo(outer.maxScrollExtent);
    await pumpFrames(tester, 8);
    expect(container.read(thinkingFullscreenProvider).isExpanded('m3.1'), isTrue, reason: '全屏期间冻结，滚出不写回');
    expect(tester.takeException(), isNull);
  });

  testWidgets('开启后跨 fold 重建仍保留展开态（块在视口内，不误伤既有行为）', (tester) async {
    usePhoneView(tester);
    await tester.pumpWidget(_foldApp(true, 'm4.1'));
    await pumpFrames(tester, 4);
    await _expand(tester);
    expect(_bodyInPill(), findsOneWidget, reason: '展开成功');

    // fold:块仍在视口内(外层未滚动),blockId 加 #r 令 State 销毁重建。
    await tester.pumpWidget(_foldApp(true, 'm4.1#r'));
    await pumpFrames(tester, 8);
    expect(_bodyInPill(), findsOneWidget, reason: '跨 fold 按稳定标识读回展开态,不被收缩逻辑误伤');
    expect(tester.takeException(), isNull);
  });

  testWidgets('已收缩后反复滚动外层不反复横跳', (tester) async {
    usePhoneView(tester);
    await tester.pumpWidget(_app(true, blockId: 'm5.1'));
    await pumpFrames(tester, 4);
    await _expand(tester);
    final outer = _outer(tester);
    outer.jumpTo(outer.maxScrollExtent);
    await pumpFrames(tester, 8);
    expect(_bodyInPill(), findsNothing, reason: '先滚出收缩');

    outer.jumpTo(0);
    await pumpFrames(tester, 6);
    expect(_bodyInPill(), findsNothing, reason: '已收缩状态不因滚回可见而改变');
    outer.jumpTo(outer.maxScrollExtent);
    await pumpFrames(tester, 6);
    expect(_bodyInPill(), findsNothing, reason: '再次滚出不横跳回展开');
    expect(tester.takeException(), isNull);
  });

  // 损坏实现探针：模拟「fold 时把展开态写回 false」（等于在 dispose 收缩这一
  // 真实回归的物理表现），确认上面的 fold 断言依赖公共状态、不是恒绿。
  testWidgets('损坏探针：fold 断言拦得住展开态被写回 false', (tester) async {
    usePhoneView(tester);
    await tester.pumpWidget(_foldApp(true, 'm6.1'));
    await pumpFrames(tester, 4);
    await _expand(tester);
    expect(_bodyInPill(), findsOneWidget, reason: '基线：展开成功');

    final context = tester.element(_pill());
    final container = ProviderScope.containerOf(context, listen: false);
    container.read(thinkingFullscreenProvider.notifier).setExpanded('m6.1', false);

    await tester.pumpWidget(_foldApp(true, 'm6.1#r'));
    await pumpFrames(tester, 8);
    var caught = false;
    try {
      expect(_bodyInPill(), findsOneWidget);
    } on TestFailure {
      caught = true;
    }
    expect(caught, isTrue, reason: 'fold 断言必须拦得住展开态被写回 false 的回归');
  });
}
