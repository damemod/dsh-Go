// SPDX-License-Identifier: GPL-3.0-or-later
// 聊天列表级视口锚定意图闸门：贴底跟读，离底时任何内容高度变化零位移。

import 'package:dsh_app/state/chat_state.dart';
import 'package:dsh_app/ui/chat/chat_list.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/harness.dart';
import 'support/sample_chat.dart';

/// 足够长的历史，保证内容变化后 maxScrollExtent 仍显著大于离底时的位置，
/// 避免收缩触发 ScrollPosition 的边界钳制干扰"零位移"断言。
List<ChatItem> get _history => [
      for (var i = 0; i < 12; i++) ...[
        user(i * 10 + 1, '问题 ${i + 1}：${'请对此说明。' * 25}'),
        assistant(i * 10 + 2, '回答 ${i + 1}：${'这里给出详细说明。' * 25}'),
      ],
    ];

ChatState _state(List<ChatItem> tail, {bool running = false}) => ChatState(
      loading: false,
      running: running,
      items: [..._history, ...tail],
    );

Future<ChatHarness> _mount(WidgetTester tester, ChatState initial) async {
  usePhoneView(tester);
  final harness = ChatHarness(session: 's1', states: {'s1': initial});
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
    .state<ScrollableState>(find.descendant(of: find.byType(CustomScrollView), matching: find.byType(Scrollable)).first)
    .position;

/// 拖离底部并返回离底时的视口位置。拖两段保证离底距离大于任何场景的
/// 收缩幅度，避免 ScrollPosition 因 extent 变小钳制 pixels 而假红。
Future<double> _leaveBottom(WidgetTester tester) async {
  await tester.drag(find.byType(CustomScrollView), const Offset(0, 600));
  await pumpFrames(tester, 6);
  await tester.drag(find.byType(CustomScrollView), const Offset(0, 600));
  await pumpFrames(tester, 12);
  final p = _position(tester);
  expect(p.pixels, lessThan(p.maxScrollExtent - 100), reason: '拖动后必须处于离底态');
  return p.pixels;
}

void main() {
  setUpAll(loadTestFonts);

  // 四种内容高度变化触发源：①流式增高 ②轮末收缩 ③新消息 ④工具块插入。
  // 每项都覆盖：离底零位移、贴底照常跟读。
  final sources = <(String name, ChatState before, ChatState after)>[
    (
      '流式增高',
      _state([assistant(100, '开始', streaming: true)], running: true),
      _state([assistant(100, '开始${'继续输出更多内容。' * 40}', streaming: true)], running: true),
    ),
    (
      // 收缩幅度刻意小于离底距离，避免 ScrollPosition 钳制 pixels 造成假红。
      '轮末收缩',
      _state([
        assistant(100, '开始${'大量输出内容。' * 30}', reasoning: '思考${'过程' * 20}', streaming: true),
      ], running: true),
      _state([assistant(100, '已完成。', reasoning: '')], running: false),
    ),
    (
      '新消息',
      _state([assistant(100, '上一条回答。')]),
      _state([
        assistant(100, '上一条回答。'),
        user(200, '新的问题？'),
        assistant(201, '新的回答。'),
      ]),
    ),
    (
      '工具块插入',
      _state([assistant(100, '回答。')], running: true),
      _state([
        assistant(100, '回答。'),
        tool('tx', 'bash', {'command': 'echo test'}, result: '输出${'行' * 60}'),
      ], running: true),
    ),
  ];

  for (final (name, before, after) in sources) {
    testWidgets('$name：离底时视口零位移', (tester) async {
      final harness = await _mount(tester, before);
      final held = await _leaveBottom(tester);
      harness.controllers['s1']!.emit(after);
      await pumpFrames(tester, 10);
      // 独立不变量：视口像素与离底快照一致，而不是某个固定像素值。
      expect(_position(tester).pixels, closeTo(held, 1), reason: '$name 离底时视口不得位移');
    });

    testWidgets('$name：贴底时照常跟读', (tester) async {
      final harness = await _mount(tester, before);
      final first = _position(tester);
      expect(first.pixels, closeTo(first.maxScrollExtent, 1), reason: '初始应贴底');
      harness.controllers['s1']!.emit(after);
      await pumpFrames(tester, 10);
      final p = _position(tester);
      // 独立不变量：贴底时视口仍贴着内容底部（收缩则随 maxScrollExtent 下移）。
      expect(p.pixels, closeTo(p.maxScrollExtent, 1), reason: '$name 贴底时应跟到底部');
    });
  }

  // 损坏实现探针：不改实现代码，在测试内模拟"physics 闸失效"的效果——
  // 内容变化后视口被拉到底部（follows() 恒真时的跟读行为），然后验证上面的
  // 零位移断言确实会红。证明这条闸门拦得住视口位移回归，不是恒绿。
  // 模拟只在测试内，用完即止，不留临时破坏到实现代码。
  testWidgets('损坏探针：模拟 physics 闸失效后零位移断言会红', (tester) async {
    final (_, before, after) = sources.first;
    final harness = await _mount(tester, before);
    final held = await _leaveBottom(tester);
    harness.controllers['s1']!.emit(after);
    await pumpFrames(tester, 4);
    final p = _position(tester);
    p.jumpTo(p.maxScrollExtent); // 闸失效：视口跟到底部
    await pumpFrames(tester, 4);
    var caught = false;
    try {
      expect(_position(tester).pixels, closeTo(held, 1));
    } on TestFailure {
      caught = true;
    }
    expect(caught, isTrue, reason: '模拟闸失效后零位移断言必须红，否则测试恒绿');
  });
}
