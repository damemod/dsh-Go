// 逐条"看过"标记：和会话级 DrawerSeen 完全脱钩。
//
// 每条落定消息(seq)进入屏幕可见区即算看过,只增不减;自己发的直接标记。
// 未读不单独存,由"消息 − 看过"实时算出(见 unread_anchor.dart)。
// 内存态:app 运行期间有效,切会话 / 进程重启后丢失。

import 'package:flutter_riverpod/flutter_riverpod.dart';

class ChatReadState {
  const ChatReadState({this.seen = const {}});

  /// sessionId -> 看过的消息 seq 集合。
  final Map<String, Set<int>> seen;

  Set<int> seenOf(String sessionId) => seen[sessionId] ?? const <int>{};

  bool isSeen(String sessionId, int seq) => seenOf(sessionId).contains(seq);

  bool has(String sessionId) => seen.containsKey(sessionId);
}

class ChatReadController extends Notifier<ChatReadState> {
  @override
  ChatReadState build() => const ChatReadState();

  /// 把一组 seq 标记为看过。只增不减;新 seq 追加到该会话原集合。
  void markSeen(String sessionId, Iterable<int> seqs) {
    final current = state.seenOf(sessionId);
    final incoming = seqs.where((s) => !current.contains(s)).toSet();
    if (incoming.isEmpty) return;
    state = ChatReadState(seen: {
      ...state.seen,
      sessionId: {...current, ...incoming},
    });
  }

  /// 单条消息标记(自己发的消息直接用这个)。
  void markOne(String sessionId, int seq) => markSeen(sessionId, [seq]);
}

final chatReadProvider = NotifierProvider<ChatReadController, ChatReadState>(ChatReadController.new);
