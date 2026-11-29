// SPDX-FileCopyrightText: 2026 CikeSeven
// SPDX-License-Identifier: MIT
// See THIRD_PARTY_NOTICES.md.

import 'package:flutter_riverpod/flutter_riverpod.dart';

/// 思考块全屏查看的临时状态,按块标识逐块存放。
///
/// - [offsets]:进全屏前块内的滚动位置,退出后按它恢复 —— 块在期间若被重建,
///   块内滚动位置也不会丢。
/// - [texts] / [translated]:当前显示的正文(原文或译文),供全屏页在流式期间
///   跟着最新文字更新。
///
/// 全部是内存态,按块标识覆写,不持久化。
class ThinkingFullscreenState {
  const ThinkingFullscreenState({
    this.offsets = const {},
    this.texts = const {},
    this.translated = const {},
  });

  final Map<String, double> offsets;
  final Map<String, String> texts;
  final Map<String, bool> translated;

  double? offsetOf(String id) => offsets[id];
  String? textOf(String id) => texts[id];
  bool isTranslated(String id) => translated[id] ?? false;
}

class ThinkingFullscreenController extends Notifier<ThinkingFullscreenState> {
  @override
  ThinkingFullscreenState build() => const ThinkingFullscreenState();

  /// 记下进全屏前的块内滚动位置。
  void remember(String id, double offset) {
    if (state.offsetOf(id) == offset) return;
    state = ThinkingFullscreenState(
      offsets: {...state.offsets, id: offset},
      texts: state.texts,
      translated: state.translated,
    );
  }

  /// 发布块内当前显示的正文;内容没变就不通知,避免流式每帧重建全屏页。
  void publish(String id, String text, bool translated) {
    if (state.textOf(id) == text && state.isTranslated(id) == translated) return;
    state = ThinkingFullscreenState(
      offsets: state.offsets,
      texts: {...state.texts, id: text},
      translated: {...state.translated, id: translated},
    );
  }
}

final thinkingFullscreenProvider =
    NotifierProvider<ThinkingFullscreenController, ThinkingFullscreenState>(ThinkingFullscreenController.new);
