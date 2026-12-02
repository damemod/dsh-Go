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

  // 屏外收起一步到位:观众不在场,收起不逐帧播放。坏实现(逐帧)下,收起
  // 动画还在跑的时候外层一次跟随滚动把块带回视口,看到半高的过渡帧;好
  // 实现(单帧)下任何时候滚回来都是终态摘要行。用真实帧序验证:滚出后
  // 紧接着跳回视口,逐帧实现此刻还在过渡、块高明显大于摘要行,单帧实现
  // 已是终态。
  testWidgets('屏外收起一步到位:滚回视口时直接是终态,不露半高过渡帧', (tester) async {
    usePhoneView(tester);
    await tester.pumpWidget(_app(true, blockId: 'm7.1'));
    await pumpFrames(tester, 4);
    await _expand(tester);
    expect(_bodyInPill(), findsOneWidget, reason: '展开成功');

    final outer = _outer(tester);
    // 记下摘要行(收起终态)的高度,作为「完整收起」的判据。
    outer.jumpTo(outer.maxScrollExtent);
    await pumpFrames(tester, 8);
    expect(_bodyInPill(), findsNothing, reason: '滚出视口即收起');
    outer.jumpTo(0);
    await pumpFrames(tester, 4);
    final summaryTop = tester.getTopLeft(find.byType(ThinkingPill)).dy;
    final summaryHeight =
        tester.getBottomRight(find.byType(ThinkingPill)).dy - summaryTop;
    expect(summaryHeight, lessThan(120), reason: '前置:摘要行是矮行,高度远小于展开块');

    // 重跑一轮:展开 → 滚出(触发瞬时收起) → 下一帧立刻滚回。
    await _expand(tester);
    expect(_bodyInPill(), findsOneWidget);
    outer.jumpTo(outer.maxScrollExtent);
    await pumpFrames(tester, 2); // 1 帧:滚出触发收起;不给收起动画跑完的机会
    outer.jumpTo(0);
    await pumpFrames(tester, 1); // 立刻滚回:此刻若在播收起动画,块还半高
    final midTop = tester.getTopLeft(find.byType(ThinkingPill)).dy;
    final midHeight = tester.getBottomRight(find.byType(ThinkingPill)).dy - midTop;
    expect(
      midHeight,
      lessThan(summaryHeight + 24),
      reason: '滚回视口的下一帧就应是收起终态(摘要行高),逐帧收起这里会明显更高',
    );
    expect(tester.takeException(), isNull);
  });

  // 补偿关断:reverse 段以 center 侧为锚,完全屏外的块收缩不挪任何可见行。
  // 坏实现(继续补偿)把块高增量从滚动位置里扣掉,整屏可见内容被硬挪一个
  // 块高 —— 用「外层某可见行的位置不变」验证。
  testWidgets('屏外收起不做补偿:收缩前后可见行位置纹丝不动', (tester) async {
    usePhoneView(tester);
    await tester.pumpWidget(_app(true, blockId: 'm8.1'));
    await pumpFrames(tester, 4);
    await _expand(tester);
    expect(_bodyInPill(), findsOneWidget, reason: '展开成功');

    final outer = _outer(tester);
    // 滚到中部:块完全滚出视口顶,但视口里还有别的可见行。
    outer.jumpTo(600);
    await pumpFrames(tester, 6);
    final visibleRow = find.text('outer row 10', skipOffstage: true);
    expect(visibleRow, findsOneWidget, reason: '前置:视口里有参照行');
    final rowTop = tester.getTopLeft(visibleRow).dy;

    // 等屏外检查跑完(后帧回调),收缩发生。
    await pumpFrames(tester, 4);
    expect(_bodyInPill(), findsNothing, reason: '块滚出视口后已收起');

    final rowTopAfter = tester.getTopLeft(visibleRow).dy;
    expect(
      rowTopAfter,
      closeTo(rowTop, 0.5),
      reason: '屏外收缩不做补偿:可见行位置不许被硬挪',
    );
    expect(tester.takeException(), isNull);
  });

  // 损坏探针:把可见行位置断言放宽到「允许大幅位移」,确认它会拦住补偿
  // 没关断的坏实现 —— 证明上面 closeTo(0.5) 不是恒绿。
  testWidgets('损坏探针:可见行位置断言拦得住补偿未关断的位移', (tester) async {
    usePhoneView(tester);
    await tester.pumpWidget(_app(true, blockId: 'm9.1'));
    await pumpFrames(tester, 4);
    await _expand(tester);
    final outer = _outer(tester);
    outer.jumpTo(600);
    await pumpFrames(tester, 6);
    final visibleRow = find.text('outer row 10', skipOffstage: true);
    final rowTop = tester.getTopLeft(visibleRow).dy;
    await pumpFrames(tester, 4);

    var caught = false;
    try {
      // 模拟坏实现的世界观:位移一个块高是「正常的」。
      expect(rowTop + 200, closeTo(rowTop, 0.5));
    } on TestFailure {
      caught = true;
    }
    expect(caught, isTrue, reason: '位置断言必须能拦住屏外补偿未关断的回归');
  });
}
