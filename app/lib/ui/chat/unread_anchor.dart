// 未读锚定的纯逻辑：从消息列表和已读游标算出"上方 N 条未读"和最早未读点。
// 这里没有 Flutter / widget 依赖，独立可测，损坏探针能直接钉住不变量。

import 'package:dsh_client/dsh_client.dart';

/// 一条未读快照。
///
/// [count] 当前窗口里 seq 大于已读游标的对话消息数。
/// [earliestSeq] 其中最小的 seq，即"最早未读点"，跳回时锚到它。
/// [latestSeq] 所有落定消息里最大的 seq，用于标记已读推进到最新。
/// [exact] false 表示上面还有更早的历史没拉取，count 只是下限（"至少 N 条"）。
class UnreadSnapshot {
  const UnreadSnapshot({
    required this.count,
    required this.earliestSeq,
    required this.latestSeq,
    required this.exact,
  });

  final int count;
  final int? earliestSeq;
  final int? latestSeq;
  final bool exact;

  bool get hasUnread => count > 0;
}

/// 落定消息的 seq。流式 / 草稿项的 seq 为 null，跳过。
/// 草稿未定稿、key 会变，不能当未读锚点。
int? _seqOf(ChatItem item) => switch (item) {
      UserChatItem(:final seq) => seq,
      AssistantChatItem(:final seq) => seq,
      NoticeChatItem(:final seq) => seq,
      _ => null, // 工具调用是助手执行过程行，不是用户要读的消息；且常被折叠，锚点不稳。
    };

/// 所有落定消息的 max seq（含工具调用，seq 是全局单调的），供已读游标推进到最新。
int? latestSeqOf(Iterable<ChatItem> items) {
  int? latest;
  for (final item in items) {
    final seq = switch (item) {
      UserChatItem(:final seq) => seq,
      AssistantChatItem(:final seq) => seq,
      ToolChatItem(:final seq) => seq,
      NoticeChatItem(:final seq) => seq,
    };
    if (seq == null) continue;
    if (latest == null || seq > latest) latest = seq;
  }
  return latest;
}

UnreadSnapshot computeUnread(
  List<ChatItem> items,
  int readSeq, {
  bool hasMoreHistory = false,
}) {
  var count = 0;
  int? earliest;
  for (final item in items) {
    final seq = _seqOf(item);
    if (seq == null || seq <= readSeq) continue;
    count++;
    if (earliest == null || seq < earliest) earliest = seq;
  }
  return UnreadSnapshot(
    count: count,
    earliestSeq: earliest,
    latestSeq: latestSeqOf(items),
    exact: !hasMoreHistory,
  );
}
