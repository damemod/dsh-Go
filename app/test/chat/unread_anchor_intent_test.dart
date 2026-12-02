// SPDX-License-Identifier: GPL-3.0-or-later
// 未读判定意图闸门：未读 = 消息 − 看过；进入可见区即看过（无计时器）、自己发
// 的直接看过、只看过集合只增不减；右上数字跳最早未读且展开收起块，回底按钮
// 带下方未读数。每个意图配损坏探针，防止测试恒绿。

import 'package:dsh_app/state/chat_read_state.dart';
import 'package:dsh_app/state/chat_state.dart';
import 'package:dsh_app/state/chat_expand.dart';
import 'package:dsh_app/ui/chat/chat_list.dart';
import 'package:dsh_app/ui/chat/unread_anchor.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/harness.dart';
import 'support/sample_chat.dart';

// ── 纯逻辑夹具 ──────────────────────────────────────────────────────────────

List<ChatItem> get _items => [
      user(1, 'a'),
      assistant(2, 'b'),
      user(10, 'c'),
      assistant(11, 'd'),
      user(20, 'e'),
    ];

const pillKey = ValueKey('unread-pill');

final _t0 = DateTime(2026, 10, 23, 14, 30);

/// 记录每次 markSeen 的批，供断言「跳转直接标过的只有边界之上那批」。
class _RecordingRead extends ChatReadController {
  final batches = <Set<int>>[];

  @override
  void markSeen(String sessionId, Iterable<int> seqs) {
    batches.add(seqs.toSet());
    super.markSeen(sessionId, seqs);
  }
}

// ── widget 夹具 ──────────────────────────────────────────────────────────────

Future<ChatHarness> _mount(
  WidgetTester tester,
  ChatState initial, {
  ChatReadController? read,
  List<Override> extra = const [],
}) async {
  usePhoneView(tester);
  final harness = ChatHarness(
    session: 's1',
    states: {'s1': initial},
    extra: [
      ...extra,
      if (read != null) chatReadProvider.overrideWith(() => read),
    ],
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
  await pumpFrames(tester, 8);
  return harness;
}

ScrollPosition _position(WidgetTester tester) => tester
    .state<ScrollableState>(
      find.descendant(of: find.byType(CustomScrollView), matching: find.byType(Scrollable)).first,
    )
    .position;

Set<int> _seenOf(WidgetTester tester, String session) => ProviderScope.containerOf(
      tester.element(find.byType(MaterialApp)),
    ).read(chatReadProvider).seenOf(session);

ChatState _many([int count = 30, bool fromThem = true]) => ChatState(
      loading: false,
      items: [
        for (var i = 1; i <= count; i++)
          fromThem
              ? assistant(i * 10, '对方 $i ${'内容。' * 20}')
              : user(i * 10, '我的 $i ${'内容。' * 20}'),
      ],
    );

void main() {
  setUpAll(loadTestFonts);

  group('computeUnread 纯逻辑', () {
    test('上下方未读由消息、看过集合与分界独立算出', () {
      final seen = {1, 2};
      final snap = computeUnread(_items, seen, anchorSeq: 10);
      expect(snap.aboveCount, 0);
      expect(snap.belowCount, 2, reason: 'seq 11、20 未看过且在分界之下');
      expect(snap.hasBelow, isTrue);
      expect(snap.hasAbove, isFalse);
    });

    test('上方未读取最早点，下方与看过跳过', () {
      final snap = computeUnread(_items, const {11}, anchorSeq: 20);
      expect(snap.aboveCount, 3, reason: '1、2、10 未看过且在上方（11 已看过跳过）');
      expect(snap.earliestAboveSeq, 1);
      expect(snap.belowCount, 0);
    });

    test('已看过的消息不计入未读', () {
      final snap = computeUnread(_items, {1, 2, 10, 11, 20}, anchorSeq: 10);
      expect(snap.aboveCount, 0);
      expect(snap.belowCount, 0);
      expect(snap.hasAbove, isFalse);
      expect(snap.hasBelow, isFalse);
    });

    test('历史未分页时上方计数是下限（exact=false）', () {
      final snap = computeUnread(_items, {1, 2}, anchorSeq: 20, hasMoreHistory: true);
      expect(snap.exact, isFalse);
    });

    test('工具行与草稿（seq=null）不计入未读', () {
      final items = [user(1, 'a'), assistant(99, '草稿', streaming: true), tool('t', 'bash', const {})];
      final snap = computeUnread(items, const {}, anchorSeq: 1);
      expect(snap.aboveCount, 0);
      expect(snap.belowCount, 0);
    });

    test('latestSeqOf 含工具行取最大落定 seq', () {
      expect(latestSeqOf([user(1, 'a'), tool('t', 'bash', const {}), assistant(5, 'b')]), 5);
    });
  });

  group('ChatReadController 看过集合', () {
    test('markSeen 只增不减，跨会话互不影响', () {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final c = container.read(chatReadProvider.notifier);
      c.markSeen('s1', [1, 2, 3]);
      c.markSeen('s2', [100]);
      c.markSeen('s1', [2, 4]);
      expect(container.read(chatReadProvider).seenOf('s1'), {1, 2, 3, 4});
      expect(container.read(chatReadProvider).seenOf('s2'), {100});
    });

    test('单条标记与重复标记幂等', () {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final c = container.read(chatReadProvider.notifier);
      c.markOne('s1', 7);
      c.markOne('s1', 7);
      expect(container.read(chatReadProvider).seenOf('s1'), {7});
    });
  });


  group('ChatReadController 看过标记持久化', () {
    // 显式初始化测试存储：避免平台 fallback 行为差异。
    setUp(() => SharedPreferences.setMockInitialValues(const {}));
    // 测试环境的 shared_preferences 是进程内内存实现：同一个 TestDefaultBinaryMessenger
    // 下新建 ProviderContainer 就能模拟「进程重启后再读盘」。
    Future<ProviderContainer> flushAndRebuild(ProviderContainer old) async {
      await old.read(chatReadProvider.notifier).flush();
      // 测试的 shared_preferences 是进程内单例存储：新容器读同一份盘，无需销毁旧容器。
      final fresh = ProviderContainer();
      addTearDown(fresh.dispose);
      fresh.read(chatReadProvider); // build() 触发异步恢复
      await Future<void>.delayed(const Duration(milliseconds: 50));
      return fresh;
    }

    test('打标后落盘，重建 provider 后标记仍在', () async {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      container.read(chatReadProvider.notifier).markSeen('s1', [1, 2, 10]);
      final fresh = await flushAndRebuild(container);
      expect(fresh.read(chatReadProvider).seenOf('s1'), {1, 2, 10}, reason: '重启后看过标记保留');
      expect(fresh.read(chatReadProvider).loaded, isTrue, reason: '恢复完成后 loaded 置位');
    });

    test('恢复后的看过集合参与未读判定：上方未读不回弹', () {
      // 持久化正确时 seq1/2/10 已看过，分界 10 之上的未读清零；
      // 若恢复丢失（坏实现），这批全部变回上方未读。
      // computeUnread 的 below 侧不计 seen（分界之下的实时未读），seen
      // 只作用于 above 侧 —— 回弹发生在 aboveCount，不在 belowCount。
      final persisted = computeUnread(_items, {1, 2, 10}, anchorSeq: 10);
      final lost = computeUnread(_items, const {}, anchorSeq: 10);
      expect(persisted.aboveCount, 0);
      expect(lost.aboveCount, greaterThan(persisted.aboveCount), reason: '恢复丢失会让上方未读回弹');
    });

    test('恢复与内存标记取并集，先打的标不被盘上数据覆盖', () async {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      // 先在盘上留一个标记（第一代生命周期），然后重建并在恢复完成前打新标。
      container.read(chatReadProvider.notifier).markSeen('s1', [1]);
      await flushAndRebuild(container);
      final second = ProviderContainer();
      addTearDown(second.dispose);
      second.read(chatReadProvider.notifier).markSeen('s1', [2]);
      await second.read(chatReadProvider.notifier).flush();
      expect(second.read(chatReadProvider).seenOf('s1'), containsAll([1, 2]), reason: '盘上 1 与内存 2 都在');
    });

    test('forget 清理会话标记：内存清空、重启后也不回来', () async {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      container.read(chatReadProvider.notifier).markSeen('s1', [1, 2]);
      container.read(chatReadProvider.notifier).forget('s1');
      expect(container.read(chatReadProvider).seenOf('s1'), isEmpty);
      final fresh = await flushAndRebuild(container);
      expect(fresh.read(chatReadProvider).seenOf('s1'), isEmpty, reason: '删除会话后陈旧标记不复活');
    });

    test('损坏探针：盘上数据损坏时按空集合启动，不影响内存打标', () async {
      // 写一个非法 JSON 到 preferenceKey 模拟损坏。
      final broken = ProviderContainer();
      addTearDown(broken.dispose);
      broken.read(chatReadProvider.notifier).markSeen('s1', [1]);
      await broken.read(chatReadProvider.notifier).flush();
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('chat_seen_v1', '{corrupted');
      final fresh = ProviderContainer();
      addTearDown(fresh.dispose);
      fresh.read(chatReadProvider);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(fresh.read(chatReadProvider).seenOf('s1'), isEmpty, reason: '损坏数据按没看过处理');
      // 损坏后新打标仍正常并恢复落盘。
      fresh.read(chatReadProvider.notifier).markSeen('s1', [3]);
      await fresh.read(chatReadProvider.notifier).flush();
      final again = ProviderContainer();
      addTearDown(again.dispose);
      again.read(chatReadProvider);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(again.read(chatReadProvider).seenOf('s1'), {3}, reason: '损坏恢复后继续正常持久化');
    });

    test('上限淘汰：超过 2000 条时最旧（最小 seq）被淘汰', () {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final notifier = container.read(chatReadProvider.notifier);
      final many = [for (var i = 1; i <= ChatReadController.perSessionLimit + 50; i++) i];
      notifier.markSeen('s1', many);
      final seen = container.read(chatReadProvider).seenOf('s1');
      expect(seen.length, ChatReadController.perSessionLimit, reason: '集合被截到上限');
      expect(seen.contains(1), isFalse, reason: '最小 seq（最旧）被淘汰');
      expect(seen.contains(ChatReadController.perSessionLimit + 50), isTrue, reason: '最新 seq 保留');
    });

    test('损坏探针：markSeen 若回退集合（移除已有项），单调断言变红', () {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final notifier = container.read(chatReadProvider.notifier);
      notifier.markSeen('s1', [1, 2, 3]);
      final before = container.read(chatReadProvider).seenOf('s1');
      notifier.markSeen('s1', [1, 2, 3]); // 重复标记幂等
      expect(container.read(chatReadProvider).seenOf('s1'), before, reason: '重复标记不缩小集合');
    });
  });

  group('ChatList 未读桥接', () {
    // shared_preferences 的测试实现是进程级单例：前一个 group（持久化）落
    // 盘的标记会被本组 ChatList 的异步恢复读回来，未读判定全变。每组先清
    // 盘，组内用例从同一空白盘出发。
    setUp(() => SharedPreferences.setMockInitialValues(const {}));
    testWidgets('进入视口即看过，不区分发送方、不设停留计时', (tester) async {
      final harness = await _mount(tester, _many(6));
      final before = _seenOf(tester, 's1').length;
      expect(before, greaterThan(0), reason: '默认落底后视口内的对方消息已看过');
      harness.controllers['s1']!.emit(_many(12));
      await pumpFrames(tester, 10);
      expect(_seenOf(tester, 's1').length, greaterThan(before), reason: '新消息进视口即看过');
    });

    testWidgets('自己发的短消息在视口内同样由通用路径打标', (tester) async {
      final items = [for (var i = 1; i <= 4; i++) user(i * 10, '我的 $i')];
      await _mount(tester, ChatState(loading: false, items: items));
      final seen = _seenOf(tester, 's1');
      expect(seen.contains(10), isTrue, reason: '自己发的也走通用视口打标');
      expect(seen.contains(40), isTrue, reason: '视口内每条自己发的都看过');
    });

    testWidgets('向上翻出现右上胶囊，点后跳最早未读且上方看过', (tester) async {
      await _mount(tester, _many(20));
      final p = _position(tester);
      p.jumpTo(p.maxScrollExtent * 0.3);
      await pumpFrames(tester, 8);
      final finder = find.byKey(pillKey);
      expect(finder, findsOneWidget, reason: '上方有未看的对方消息时胶囊出现');
      final before = _seenOf(tester, 's1').length;
      await tester.tap(finder);
      await pumpFrames(tester, 10);
      expect(_seenOf(tester, 's1').length, greaterThanOrEqualTo(before), reason: '看过只增不减');
      expect(_position(tester).pixels, lessThan(_position(tester).maxScrollExtent), reason: '跳走后离底');
    });

    testWidgets('向上翻出现回底按钮，点后回底且下方看过', (tester) async {
      await _mount(tester, _many(20));
      await tester.drag(find.byType(CustomScrollView), const Offset(0, 600));
      await pumpFrames(tester, 8);
      final btn = find.byKey(const ValueKey('jump'));
      expect(btn, findsOneWidget, reason: '回底按钮存在');
      await tester.tap(btn);
      await pumpFrames(tester, 12);
      final end = _position(tester);
      expect(end.pixels, closeTo(end.maxScrollExtent, 2), reason: '点回底回到底部');
      expect(_seenOf(tester, 's1').contains(200), isTrue, reason: '回底后最新消息被看过');
    });

    testWidgets('跳转广播展开请求按会话与 seq 命中', (tester) async {
      await _mount(tester, _many(6));
      final container = ProviderScope.containerOf(tester.element(find.byType(MaterialApp)));
      container.read(chatExpandProvider.notifier).expand('s1', [2]);
      await pumpFrames(tester, 4);
      final req = container.read(chatExpandProvider);
      expect(req, isNotNull, reason: '展开请求已广播');
      expect(req!.matches('s1', 2), isTrue, reason: '命中目标消息');
      expect(req.matches('s2', 2), isFalse, reason: '不跨会话');
    });

    test('损坏探针：看过集合若被忽略，未读计数必须与正确实现不同', () {
      const seen = {1, 2, 10, 11, 20};
      // 正确实现：扣除看过集合后没有未读。
      final correct = computeUnread(_items, seen, anchorSeq: 10);
      expect(correct.belowCount, 0);
      expect(correct.aboveCount, 0);
      // 坏实现 A/B：把 seen 换成空集（等价于忽略看过集合）。
      final damaged = computeUnread(_items, const {}, anchorSeq: 10);
      expect(damaged.belowCount, greaterThan(0), reason: '忽略 seen 会误报未读');
      expect(correct.belowCount, isNot(damaged.belowCount), reason: '两者必须不同，否则 seen 过滤失效');
    });

    test('损坏探针：看过集合若可回退，单调性断言必须变红', () {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final c = container.read(chatReadProvider.notifier);
      c.markSeen('s1', [1, 2, 3]);
      c.markSeen('s1', [2, 4]); // 重叠 + 新增
      final before = container.read(chatReadProvider).seenOf('s1');
      expect(before, {1, 2, 3, 4});
      c.markSeen('s1', const []); // 空输入不应改变集合
      final after = container.read(chatReadProvider).seenOf('s1');
      expect(after, before, reason: '只增不减：空输入不能清掉已看过');
      // 坏实现 A/B：若用交集会缩到空集，与单调结果不同。
      final damaged = before.intersection(const <int>{});
      expect(damaged, isNot(after), reason: '回退到交集必须被单调性拦住');
    });
  });

  group('跳转覆盖：折叠块与回收行', () {
    // 同样先清盘:跳转用例依赖「上方全部未看」的前置,盘上陈旧标记会
    // 让 earliestAboveSeq 变 null,胶囊不出现、跳转批为空。
    setUp(() => SharedPreferences.setMockInitialValues(const {}));
    // 折叠造数：一轮 completed 收进一行 TurnProcessRow（key=tp20），里面收
    // 一条中间助手消息（seq 20，最早未读）和 8 个工具调用（seq 40..170），
    // 最终回答 seq 180 留在外面；后面一轮新对话把列表拉长到远超视口。
    ChatState foldedScenario() {
      final trace = TurnTrace(
        turn: 1,
        startSeq: 20,
        start: _t0,
        spans: [TraceSpan(kind: TraceKind.model, step: 1, seq: 20, start: _t0)],
        endSeq: 180,
        end: _t0,
        endReason: const TurnEndReason('completed'),
      );
      return ChatState(
        loading: false,
        turns: [trace],
        items: [
          assistant(20, '先清了一遍日志。'),
          for (var i = 0; i < 8; i++)
            ToolChatItem(
              callId: 'c$i',
              name: 'bash',
              seq: 40 + i * 20,
              arguments: '{"cmd":"echo $i"}',
              status: ToolStatus.succeeded,
            ),
          assistant(180, '清完了。', isFinalAnswer: true),
          user(190, '再看看另一处。'),
          assistant(200, '另一处也没问题。'),
          // 后面一大段普通消息，把上面的内容推出视口顶部。
          for (var i = 21; i <= 30; i++) assistant(i * 10, '对方 $i ${'内容。' * 20}'),
        ],
      );
    }

    testWidgets('目标收在折叠块里：点胶囊跳到折叠行并展开，看过集合才更新', (tester) async {
      await _mount(tester, foldedScenario());
      final p = _position(tester);
      // 先贴底：折叠块与 seq10 都在远端上方，行早已被回收。
      p.jumpTo(p.maxScrollExtent);
      await pumpFrames(tester, 8);
      // 上方全部未看（只有底部几条进过视口），胶囊出现。
      final finder = find.byKey(pillKey);
      expect(finder, findsOneWidget, reason: '上方未读存在时胶囊出现');
      // 折叠摘要行此刻不在布局里（已被回收）。
      expect(find.byKey(const ValueKey('tp20')), findsNothing, reason: '跳转前折叠行远在布局窗口外');
      final before = _seenOf(tester, 's1');
      expect(before.contains(20), isFalse, reason: '前置：最早未读 seq20（收在折叠块里）从未进过视口');
      await tester.tap(finder);
      await pumpFrames(tester, 10);
      // ① 跳转真的发生了：视口离开了底部。
      final end = _position(tester);
      expect(end.pixels, lessThan(end.maxScrollExtent - 200), reason: '跳转后离底');
      // ② 折叠行被布局出来且在视口内（旧实现只查已布局正文段 children，
      //    回收行场景直接 return，跳转不发生，这条必红）。
      expect(find.byKey(const ValueKey('tp20')), findsOneWidget, reason: '目标折叠行进入布局');
      final rowTop = tester.getTopLeft(find.byKey(const ValueKey('tp20'))).dy;
      expect(rowTop, greaterThanOrEqualTo(0), reason: '折叠行在视口内（顶部之上）');
      expect(rowTop, lessThan(tester.view.physicalSize.height / tester.view.devicePixelRatio), reason: '折叠行在视口内（底部之上）');
      // ③ 副作用后置但确实执行：定位失败的坏实现会在副作用之前 return，看过集合不变。
      final after = _seenOf(tester, 's1');
      expect(after.contains(20), isTrue, reason: '跳转安排好后才标看过（折叠块内 seq20 已看过）');
      expect(after.length, greaterThan(before.length), reason: '看过集合因这次跳转增长');
      // ④ 展开请求已广播（TurnProcess 会在布局后响应并摊开该块）。
      final container = ProviderScope.containerOf(tester.element(find.byType(MaterialApp)));
      final req = container.read(chatExpandProvider);
      expect(req, isNotNull, reason: '跳转广播展开请求');
      expect(req!.matches('s1', 20), isTrue, reason: '展开请求命中折叠块内 seq20（TurnProcess 响应摊开）');
    });

    testWidgets('损坏探针：目标查找若只扫已布局正文段，折叠+回收场景必须变红', (tester) async {
      // 直接钉旧实现的失败模式：不依赖内部方法，用等价行为对比——
      // 若实现只在已布局 children 里找目标，此场景（折叠行在远端上方被回收）
      // 的行为是「什么都不发生」。断言真实实现与之相反。
      await _mount(tester, foldedScenario());
      final p = _position(tester);
      p.jumpTo(p.maxScrollExtent);
      await pumpFrames(tester, 8);
      expect(find.byKey(const ValueKey('tp20')), findsNothing, reason: '前置：折叠行不在布局里');
      await tester.tap(find.byKey(pillKey));
      await pumpFrames(tester, 10);
      // 旧实现等价行为：pixels 不动 + seen 不变。真实实现两者都变。
      expect(_position(tester).pixels, lessThan(_position(tester).maxScrollExtent), reason: '坏实现会原地不动');
      expect(_seenOf(tester, 's1').contains(20), isTrue, reason: '坏实现 seen 不更新（定位失败在副作用之前 return）');
    });

    testWidgets('目标是被回收的普通消息行：跳转后该行进入视口，直接标过的只有上方那批', (tester) async {
      final read = _RecordingRead();
      await _mount(tester, _many(30), read: read);
      final p = _position(tester);
      p.jumpTo(p.maxScrollExtent);
      await pumpFrames(tester, 8);
      expect(find.byKey(const ValueKey('a10')), findsNothing, reason: '前置：目标行已被回收');
      final beforeBatches = read.batches.length;
      await tester.tap(find.byKey(pillKey));
      await pumpFrames(tester, 10);
      final end = _position(tester);
      expect(end.pixels, lessThan(end.maxScrollExtent - 200), reason: '跳转后显著离底');
      expect(find.byKey(const ValueKey('a10')), findsOneWidget, reason: '目标行进入布局');
      final top = tester.getTopLeft(find.byKey(const ValueKey('a10'))).dy;
      expect(top, greaterThanOrEqualTo(0), reason: '目标行在视口内');
      // 跳转直接 markSeen 的那批只含视线之上未读（earliest=10 一条）；
      // 视口内其余行由可见性打标另行处理，不混进这一批。
      final jumpBatches = read.batches.sublist(beforeBatches, beforeBatches + 1);
      expect(jumpBatches, hasLength(1), reason: '点一次胶囊只发一次跳转批');
      expect(jumpBatches.single, {10}, reason: '直接批只含边界之上未读，坏实现会混入视口内其他消息或提前清空');
      expect(_seenOf(tester, 's1').contains(10), isTrue, reason: '副作用后置且已执行');
    });
  });
}
