// 逐条"看过"标记：和会话级 DrawerSeen 完全脱钩。
//
// 每条落定消息(seq)进入屏幕可见区即算看过,只增不减;不区分发送方。
// 未读不单独存,由"消息 − 看过"实时算出(见 unread_anchor.dart)。
// 看过集合跨重启保留:单 key JSON 落盘(shared_preferences),异步防抖写,
// 读失败按没看过、写失败不动内存态;每会话集合有上限,超出淘汰最小 seq。

import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

class ChatReadState {
  const ChatReadState({this.seen = const {}, this.loaded = false});

  /// sessionId -> 看过的消息 seq 集合。
  final Map<String, Set<int>> seen;

  /// The saved marks are in (they arrive a moment after launch).
  final bool loaded;

  Set<int> seenOf(String sessionId) => seen[sessionId] ?? const <int>{};

  bool isSeen(String sessionId, int seq) => seenOf(sessionId).contains(seq);

  bool has(String sessionId) => seen.containsKey(sessionId);
}

class ChatReadController extends Notifier<ChatReadState> {
  static const preferenceKey = 'chat_seen_v1';

  /// 上限淘汰最旧(最小)的 seq:长时间会话不无限增长;被淘汰的旧消息重新
  /// 拉进视口会被当成未读,这是有意的边界(最近消息才是未读判定的活跃区)。
  static const perSessionLimit = 2000;

  Timer? _write;
  final _forgotten = <String>{};
  Future<void>? _restored;

  @override
  ChatReadState build() {
    ref.onDispose(() => _write?.cancel());
    _restored = _restore();
    return const ChatReadState();
  }

  Future<void> _restore() async {
    final restored = <String, Set<int>>{};
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(preferenceKey);
      if (raw != null) {
        for (final MapEntry(:key, :value) in (jsonDecode(raw) as Map).entries) {
          final seqs = <int>{for (final s in (value as List)) if (s is int) s};
          if (seqs.isEmpty) continue;
          restored[key as String] = seqs.length > perSessionLimit
              ? _capped(seqs)
              : seqs;
        }
      }
    } catch (_) {
      // No preferences backend (tests) or an unreadable value: start empty.
      restored.clear();
    }
    if (!ref.mounted) return;
    // Marks made before the load finished are kept: the merge is a union.
    state = ChatReadState(
      seen: Map.unmodifiable({
        for (final entry in state.seen.entries) entry.key: entry.value,
        for (final entry in restored.entries)
          if (!_forgotten.contains(entry.key))
            entry.key: {...state.seenOf(entry.key), ...entry.value},
      }),
      loaded: true,
    );
  }

  /// 把一组 seq 标记为看过。只增不减;新 seq 追加到该会话原集合。
  void markSeen(String sessionId, Iterable<int> seqs) {
    if (_forgotten.contains(sessionId)) return;
    final incoming = seqs.where((s) => !state.seenOf(sessionId).contains(s)).toSet();
    if (incoming.isEmpty) return;
    final merged = {...state.seenOf(sessionId), ...incoming};
    state = ChatReadState(
      seen: Map.unmodifiable({...state.seen, sessionId: _capped(merged)}),
      loaded: state.loaded,
    );
    _write?.cancel();
    _write = Timer(const Duration(milliseconds: 500), () => unawaited(flush()));
  }

  /// 单条消息标记(自己发的消息直接用这个)。
  void markOne(String sessionId, int seq) => markSeen(sessionId, [seq]);

  /// 会话删除后同步清理:内存集合与落盘数据一起去掉,不留陈旧数据。
  void forget(String sessionId) {
    _forgotten.add(sessionId);
    state = ChatReadState(seen: Map.unmodifiable({...state.seen}..remove(sessionId)), loaded: state.loaded);
    _write?.cancel();
    _write = Timer(const Duration(milliseconds: 500), () => unawaited(flush()));
  }

  Set<int> _capped(Set<int> seqs) {
    if (seqs.length <= perSessionLimit) return seqs;
    // 淘汰最小 seq(最旧先丢):排序成本只在超限时发生。
    final sorted = seqs.toList()..sort();
    return Set.unmodifiable(sorted.sublist(sorted.length - perSessionLimit));
  }

  /// Writes the marks now (also done 500 ms after the last change).
  Future<void> flush() async {
    _write?.cancel();
    _write = null;
    // Writing before the saved marks are in would drop them.
    await _restored;
    if (!ref.mounted) return;
    final json = jsonEncode({
      for (final MapEntry(:key, :value) in state.seen.entries)
        if (value.isNotEmpty && !_forgotten.contains(key)) key: value.toList()..sort(),
    });
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(preferenceKey, json);
    } catch (_) {}
  }
}

final chatReadProvider = NotifierProvider<ChatReadController, ChatReadState>(ChatReadController.new);
