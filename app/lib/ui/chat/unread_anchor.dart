// 未读判定的纯逻辑：从未读 = 消息 − 看过 算出上/下方未读与跳转落点。
// 这里没有 Flutter / widget 依赖，独立可测，损坏探针能直接钉住不变量。
//
// "看过"集合只增不减,存在 chatReadProvider;本文件只读它,不写。

import 'package:dsh_client/dsh_client.dart';

/// 当前视线位置上下两侧的未读快照。
///
/// [aboveCount] 视线之上、从未进过可见区的对话消息数。
/// [earliestAboveSeq] 其中最小的 seq，即点右上跳转的落点。
/// [belowCount] 视线之下、从未进过可见区的对话消息数。
/// [exact] false 表示更上方还有没拉取的历史，aboveCount 只是下限。
class UnreadSnapshot {
  const UnreadSnapshot({
    required this.aboveCount,
    required this.earliestAboveSeq,
    required this.belowCount,
    required this.exact,
  });

  final int aboveCount;
  final int? earliestAboveSeq;
  final int belowCount;
  final bool exact;

  bool get hasAbove => aboveCount > 0;
  bool get hasBelow => belowCount > 0;
}

/// 落定消息的 seq。流式 / 草稿项的 seq 为 null，跳过。
/// 草稿未定稿、key 会变，不能当未读锚点；工具调用是执行过程行，不是用户要读的消息。
int? _seqOf(ChatItem item) => switch (item) {
      UserChatItem(:final seq) => seq,
      AssistantChatItem(:final seq) => seq,
      NoticeChatItem(:final seq) => seq,
      _ => null,
    };

/// 所有落定消息的 max seq（含工具调用，seq 全局单调）。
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

/// [anchorSeq] 当前视线位置对应的 seq（widget 层取可见区落定消息的代表 seq）。
/// 未见且 seq < anchor 归上方，seq > anchor 归下方；等于 anchor 的那条正在看，忽略。
UnreadSnapshot computeUnread(
  List<ChatItem> items,
  Set<int> seen, {
  required int anchorSeq,
  bool hasMoreHistory = false,
}) {
  var above = 0;
  var below = 0;
  int? earliestAbove;
  for (final item in items) {
    final seq = _seqOf(item);
    if (seq == null || seen.contains(seq) || seq == anchorSeq) continue;
    if (seq < anchorSeq) {
      above++;
      if (earliestAbove == null || seq < earliestAbove) earliestAbove = seq;
    } else {
      below++;
    }
  }
  return UnreadSnapshot(
    aboveCount: above,
    earliestAboveSeq: earliestAbove,
    belowCount: below,
    exact: !hasMoreHistory,
  );
}

/// 点右上跳转后要一次性标记看过的那批：视线之上所有未读（seq <= boundary）。
List<int> unreadSeqsAtOrBefore(
  List<ChatItem> items,
  Set<int> seen,
  int boundary,
) {
  final result = <int>[];
  for (final item in items) {
    final seq = _seqOf(item);
    if (seq == null || seq > boundary || seen.contains(seq)) continue;
    result.add(seq);
  }
  return result;
}

/// 点回底后要一次性标记看过的那批：当前所有未读。
List<int> allUnreadSeqs(List<ChatItem> items, Set<int> seen) {
  final result = <int>[];
  for (final item in items) {
    final seq = _seqOf(item);
    if (seq == null || seen.contains(seq)) continue;
    result.add(seq);
  }
  return result;
}
