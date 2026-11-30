// 消息级已读游标：和会话级 DrawerSeen 完全脱钩。
//
// DrawerSeen 记的是"会话最后活动时间"，进会话即 markSeen（抽屉未读圆点用），
// 它表达不了"这个会话我读到第几条"。这里另起一套按会话存的消息 seq 游标：
//   - 进会话不清零：切走期间来的新消息仍是未读；
//   - 只有主动滚到底 / 点回底按钮才推进到当时最新；
//   - 进会话的默认落底（自动跟随）不算读完，游标不动。
//
// 内存态：app 运行期间有效。重启后首次进入会话以当时最新消息建基线，
// 不会一进老会话就满屏"未读"。

import 'package:flutter_riverpod/flutter_riverpod.dart';

class ChatReadState {
  const ChatReadState({this.readSeq = const {}});

  /// sessionId -> 已读到的最大消息 seq。
  final Map<String, int> readSeq;

  int readOf(String sessionId) => readSeq[sessionId] ?? 0;

  bool has(String sessionId) => readSeq.containsKey(sessionId);
}

class ChatReadController extends Notifier<ChatReadState> {
  @override
  ChatReadState build() => const ChatReadState();

  /// 首次进入会话：以当时最新消息建基线，避免第一次打开老会话就全是未读。
  /// 已有记录则不动——进会话不清零。
  void ensureBaseline(String sessionId, int latestSeq) {
    if (state.has(sessionId)) return;
    state = ChatReadState(readSeq: {...state.readSeq, sessionId: latestSeq});
  }

  /// 主动读到底：把游标推进到 [seq]，只增不减。
  void markReadThrough(String sessionId, int seq) {
    if (seq <= state.readOf(sessionId)) return;
    state = ChatReadState(readSeq: {...state.readSeq, sessionId: seq});
  }
}

final chatReadProvider = NotifierProvider<ChatReadController, ChatReadState>(ChatReadController.new);
