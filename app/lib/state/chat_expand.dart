import 'package:flutter_riverpod/flutter_riverpod.dart';

/// One request to expand collapsed blocks around a set of message seqs.
///
/// Emitted when jumping back to the earliest unread: the target message can
/// live inside a folded turn, a collapsed tool row, or a collapsed thinking
/// pill. Each of those widgets reads this request and opens itself when its
/// seq matches. [serial] increases on every request so a widget created after
/// the broadcast (inside a just-expanded fold) can still honour the latest
/// request once, without re-expanding after it was manually collapsed.
class ChatExpandRequest {
  const ChatExpandRequest(this.sessionId, this.seqs, this.serial);

  final String sessionId;
  final Set<int> seqs;
  final int serial;

  bool matches(String sessionId, int seq) => this.sessionId == sessionId && seqs.contains(seq);
}

class ChatExpandController extends Notifier<ChatExpandRequest?> {
  @override
  ChatExpandRequest? build() => null;

  void expand(String sessionId, Iterable<int> seqs) {
    state = ChatExpandRequest(sessionId, seqs.toSet(), (state?.serial ?? 0) + 1);
  }
}

final chatExpandProvider = NotifierProvider<ChatExpandController, ChatExpandRequest?>(ChatExpandController.new);
