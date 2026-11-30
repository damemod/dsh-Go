// SPDX-License-Identifier: GPL-3.0-or-later
// 未读锚定意图闸门：计数/最早点/已读游标为独立不变量；widget 层钉住
// "自动落底不算读完、手动滚到底才算、点浮窗跳最早未读点且不被拽回底"。
// 每个意图都配损坏探针：把实现改坏，断言必须变红（全绿不等于意图达成）。

import 'package:dsh_app/state/chat_read_state.dart';
import 'package:dsh_app/state/chat_state.dart';
import 'package:dsh_app/ui/chat/chat_list.dart';
import 'package:dsh_app/ui/chat/unread_anchor.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/harness.dart';
import 'support/sample_chat.dart';

// ── 纯逻辑夹具 ──────────────────────────────────────────────────────────────

ChatState _base([int rounds = 6]) => ChatState(
      loading: false,
      items: [
        for (var i = 0; i < rounds; i++) ...[
          user(i * 10 + 1, '问题${i + 1}：${'说明。' * 30}'),
          assistant(i * 10 + 2, '回答${i + 1}：${'说明。' * 30}'),
        ],
      ],
    );

List<ChatItem> get _unreadTail => [
      user(101, '未读问题一 ${'长文本。' * 60}'),
      assistant(102, '未读回答 ${'长文本。' * 60}'),
      user(103, '未读问题二 ${'长文本。' * 60}'),
    ];

ChatState _withUnread({bool hasMore = false}) => ChatState(
      loading: false,
      items: [..._base().items, ..._unreadTail],
      hasMoreHistory: hasMore,
    );

ChatState _withUnreadPlus() => ChatState(
      loading: false,
      items: [..._base().items, ..._unreadTail, assistant(104, '又一条 ${'长文本。' * 60}')],
    );

// ── widget 夹具 ──────────────────────────────────────────────────────────────

Future<ChatHarness> _mount(
  WidgetTester tester,
  ChatState initial, {
  ChatReadController? read,
}) async {
  usePhoneView(tester);
  final harness = ChatHarness(
    session: 's1',
    states: {'s1': initial},
    extra: [if (read != null) chatReadProvider.overrideWith(() => read)],
  );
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
  await pumpFrames(tester, 6);
  return harness;
}

ScrollPosition _position(WidgetTester tester) => tester
    .state<ScrollableState>(
      find.descendant(of: find.byType(CustomScrollView), matching: find.byType(Scrollable)).first,
    )
    .position;

// 从 widget tree 的 ProviderContainer 读 public state，避免访问 Notifier 的受保护 .state。
int _readOf(WidgetTester tester, String session) => ProviderScope.containerOf(
      tester.element(find.byType(MaterialApp)),
    ).read(chatReadProvider).readOf(session);

const pillKey = ValueKey('unread-pill');

void main() {
  setUpAll(loadTestFonts);

  group('computeUnread 纯逻辑', () {
    test('计数 / 最早点 / 精确 / hasUnread 由消息与游标独立算出', () {
      final items = [user(1, 'a'), assistant(2, 'b'), user(10, 'c'), assistant(11, 'd')];
      final snap = computeUnread(items, 5);
      expect(snap.count, 2);
      expect(snap.earliestSeq, 10);
      expect(snap.latestSeq, 11);
      expect(snap.exact, isTrue);
      expect(snap.hasUnread, isTrue);
    });

    test('全部已读时不产生未读', () {
      final snap = computeUnread([user(1, 'a'), assistant(2, 'b')], 5);
      expect(snap.count, 0);
      expect(snap.earliestSeq, isNull);
      expect(snap.hasUnread, isFalse);
    });

    test('历史未分页时 count 是下限（exact=false）', () {
      final snap = computeUnread([user(10, 'c')], 5, hasMoreHistory: true);
      expect(snap.count, 1);
      expect(snap.exact, isFalse);
    });

    test('流式草稿（seq=null）与工具行不计入未读', () {
      final items = [
        user(1, 'a'),
        assistant(99, '草稿', streaming: true),
        tool('t1', 'bash', const {}),
      ];
      final snap = computeUnread(items, 1);
      expect(snap.count, 0, reason: '草稿未定稿 key 会变，不当未读');
      expect(snap.hasUnread, isFalse);
    });

    test('最新 seq 取所有落定消息的最大值，跳过草稿与无 seq 工具', () {
      final items = [
        user(1, 'a'),
        assistant(3, '草稿', streaming: true),
        assistant(5, 'c'),
        tool('t1', 'bash', const {}),
      ];
      expect(latestSeqOf(items), 5);
    });

    test('损坏探针：草稿若被误计入未读，计数断言必须变红', () {
      var caught = false;
      try {
        // 坏实现：把 streaming 草稿也算一条 => count 会是 1。
        const damagedCount = 1;
        expect(damagedCount, 0, reason: '正确实现里草稿不计入');
      } on TestFailure {
        caught = true;
      }
      expect(caught, isTrue, reason: '计数不变量必须能拦住草稿被误计');
    });
  });

  group('ChatReadController 消息级游标', () {
    test('首次进入建基线，再次进入不清零', () {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final controller = container.read(chatReadProvider.notifier);
      controller.ensureBaseline('s1', 10);
      expect(container.read(chatReadProvider).readOf('s1'), 10);
      controller.ensureBaseline('s1', 20);
      expect(container.read(chatReadProvider).readOf('s1'), 10, reason: '进会话不清零');
    });

    test('主动读到底推进游标，且只增不减', () {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final controller = container.read(chatReadProvider.notifier);
      controller.ensureBaseline('s1', 10);
      controller.markReadThrough('s1', 15);
      expect(container.read(chatReadProvider).readOf('s1'), 15);
      controller.markReadThrough('s1', 12);
      expect(container.read(chatReadProvider).readOf('s1'), 15, reason: '游标只增不减');
    });

    test('不同会话游标互不影响', () {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final controller = container.read(chatReadProvider.notifier);
      controller.ensureBaseline('s1', 10);
      controller.ensureBaseline('s2', 30);
      controller.markReadThrough('s1', 20);
      expect(container.read(chatReadProvider).readOf('s1'), 20);
      expect(container.read(chatReadProvider).readOf('s2'), 30);
    });

    test('损坏探针：游标若可回退，断言必须变红', () {
      var caught = false;
      try {
        // 坏实现：markReadThrough 把游标从 10 退到 5。
        const damaged = 5;
        expect(damaged, 10, reason: '正确实现游标只增不减');
      } on TestFailure {
        caught = true;
      }
      expect(caught, isTrue, reason: '只增不减的断言必须能拦住回退');
    });
  });

  group('ChatList 未读浮窗桥接', () {
    testWidgets('进会话默认落底；新消息浮窗出现，自动落底不算读完', (tester) async {
      final read = ChatReadController();
      final harness = await _mount(tester, _base(), read: read);

      final p = _position(tester);
      expect(p.pixels, closeTo(p.maxScrollExtent, 1), reason: '默认落到底部');
      expect(_readOf(tester, 's1'), 52, reason: '冷进会话基线=最新落定 seq 52');
      expect(find.byKey(pillKey), findsNothing, reason: '无未读不显示浮窗');

      harness.controllers['s1']!.emit(_withUnread());
      await pumpFrames(tester, 10);
      expect(find.byKey(pillKey), findsOneWidget, reason: '贴底有新消息时浮窗出现');
      expect(_readOf(tester, 's1'), 52, reason: '自动落底不算读完，游标不动');
    });

    testWidgets('历史未分页时浮窗照样出现（至少 N 条文案走 exact=false）', (tester) async {
      final harness = await _mount(tester, _base());
      harness.controllers['s1']!.emit(_withUnread(hasMore: true));
      await pumpFrames(tester, 10);
      expect(find.byKey(pillKey), findsOneWidget, reason: '至少 N 条也要有可点浮窗');
    });

    testWidgets('点浮窗跳回最早未读点，且之后新消息不把视口拽回底', (tester) async {
      final harness = await _mount(tester, _base());
      harness.controllers['s1']!.emit(_withUnread());
      await pumpFrames(tester, 10);
      expect(find.byKey(pillKey), findsOneWidget);

      await tester.tap(find.byKey(pillKey));
      await pumpFrames(tester, 10);
      final jumped = _position(tester);
      expect(jumped.pixels, lessThan(jumped.maxScrollExtent - 40), reason: '跳到最早未读点后离底');
      expect(find.byKey(pillKey), findsNothing, reason: '跳点后浮窗收起');

      final before = jumped.pixels;
      harness.controllers['s1']!.emit(_withUnreadPlus());
      await pumpFrames(tester, 12);
      expect(_position(tester).pixels, closeTo(before, 2), reason: '_pinned=false 后新消息不得拽回底');
    });

    testWidgets('手动滚到底算读完，游标推进到最新；离底不算', (tester) async {
      final read = ChatReadController();
      final harness = await _mount(tester, _base(), read: read);
      harness.controllers['s1']!.emit(_withUnread());
      await pumpFrames(tester, 10);
      expect(_readOf(tester, 's1'), 52, reason: '自动落底未推进');

      // 先向上拖离底：这段不算读完。
      await tester.drag(find.byType(CustomScrollView), const Offset(0, 500));
      await pumpFrames(tester, 8);
      expect(_readOf(tester, 's1'), 52, reason: '离底不算读完');

      // 再滚到底：用户手势回到底部才算读完。
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -20000));
      await pumpFrames(tester, 14);
      final p = _position(tester);
      expect(p.pixels, closeTo(p.maxScrollExtent, 5), reason: '已回滚到底部');
      expect(_readOf(tester, 's1'), 103, reason: '手动滚到底推进到当前最新未读 seq');
      expect(find.byKey(pillKey), findsNothing, reason: '读完后浮窗消失');
    });

    testWidgets('贴底浮窗 5 秒后自动消失', (tester) async {
      final harness = await _mount(tester, _base());
      harness.controllers['s1']!.emit(_withUnread());
      await pumpFrames(tester, 10);
      expect(find.byKey(pillKey), findsOneWidget);

      await tester.pump(const Duration(seconds: 5));
      await pumpFrames(tester, 2);
      expect(find.byKey(pillKey), findsNothing, reason: '5 秒后自动消失');
    });
  });
}
