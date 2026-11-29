// SPDX-FileCopyrightText: 2026 CikeSeven
// SPDX-License-Identifier: MIT
// See THIRD_PARTY_NOTICES.md.

import 'package:flutter/widgets.dart';

/// 聊天视口是否贴在底部。思考块在轮末收起前读它:离底(用户正在上翻阅读)或
/// 块本身处于展开态时推迟收起,回底后再补。
///
/// 用 [ValueNotifier] 而不是重建整棵列表:滚动时贴底状态频繁翻转,只有依赖
/// 它的思考块需要在翻转时重新判定。默认贴底 —— 没有这层 scope 的场景
/// (酒馆等)保持原来的轮末行为。
class ChatViewportPinned extends InheritedNotifier<ValueNotifier<bool>> {
  const ChatViewportPinned({super.key, required ValueNotifier<bool> notifier, required super.child})
    : super(notifier: notifier);
}
