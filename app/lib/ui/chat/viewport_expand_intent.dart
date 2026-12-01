// SPDX-FileCopyrightText: 2026 CikeSeven
// SPDX-License-Identifier: MIT
// See THIRD_PARTY_NOTICES.md.

import 'package:flutter/widgets.dart';

/// 思考块展开那一刻的意图快照:点开前外层是否贴底、这条回复是否还在流式。
///
/// 判定「展开后跟随还是锚定」不能看展开后的几何——点开让行变高,变高本身
/// 就会把贴底状态破坏掉。要的只是点开瞬间读到的 [ChatViewportPinned] 状态:
/// 那一刻手势还没动过滚动位置,读到的是用户真实的贴底/离底意图。
///
/// 思考块在展开时写一个事件,列表收到后按它决定跟随(流式且点开前贴底)
/// 还是锚定(离底、或非流式——没有新内容可跟)。没有这层 scope 的场景
/// (golden、酒馆)写不进事件,列表维持原来的行为。
class ExpandIntentEvent {
  const ExpandIntentEvent(this.pinnedBefore, this.streaming);

  /// 点开前外层是否贴底。无广播源时按贴底算(默认跟随,与原行为一致)。
  final bool pinnedBefore;

  /// 这条回复还在流式输出:只有它才有新内容值得跟。
  final bool streaming;
}

class ChatExpandIntent extends InheritedNotifier<ValueNotifier<ExpandIntentEvent?>> {
  const ChatExpandIntent({super.key, required ValueNotifier<ExpandIntentEvent?> notifier, required super.child})
    : super(notifier: notifier);
}
