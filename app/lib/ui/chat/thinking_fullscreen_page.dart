// SPDX-FileCopyrightText: 2026 CikeSeven
// SPDX-License-Identifier: MIT
// See THIRD_PARTY_NOTICES.md.

import 'dart:math' as math;

import 'package:dsh_client/dsh_client.dart' show AssistantChatItem;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/l10n.dart';
import '../../state/chat_state.dart' show chatProvider;
import '../../state/sessions_state.dart' show currentSessionProvider;
import '../../state/thinking_fullscreen_state.dart';
import '../common/side_insets.dart';
import '../shell/page_frame.dart';
import '../theme/app_icons.dart';
import '../theme/theme.dart';
import 'render/markdown_body.dart';

/// 展开思考块的全文查看页:块内只给半屏,这里给整屏。
///
/// 原文态直接读会话里这一块的最新思考文字,流式期间源文本继续增长时这一页
/// 跟着更新(不受块内 pill 离屏不重建的影响);译文态读 [thinkingFullscreenProvider]
/// 的显示文本。滚动位置由本页自己的 [ScrollController] 持有,文本更新不改变它。
/// 退出时把滚动位置返回给调用方,由调用方恢复到块内。
class ThinkingFullscreenPage extends ConsumerStatefulWidget {
  const ThinkingFullscreenPage({
    super.key,
    required this.blockId,
    required this.title,
    required this.initialText,
    required this.initialOffset,
  });

  final String blockId;
  final String title;
  final String initialText;
  final double initialOffset;

  static Route<void> route({
    required String blockId,
    required String title,
    required String initialText,
    required double initialOffset,
  }) => MaterialPageRoute<void>(
    builder: (_) => ThinkingFullscreenPage(
      blockId: blockId,
      title: title,
      initialText: initialText,
      initialOffset: initialOffset,
    ),
  );

  @override
  ConsumerState<ThinkingFullscreenPage> createState() => _ThinkingFullscreenPageState();
}

class _ThinkingFullscreenPageState extends ConsumerState<ThinkingFullscreenPage> {
  // 首帧就定位到块内离开时的位置;内容不够长时 ScrollController 自己会夹到末尾。
  late final ScrollController _controller = ScrollController(
    initialScrollOffset: widget.initialOffset,
    keepScrollOffset: false,
  );
  late final ThinkingFullscreenController _notifier;

  @override
  void initState() {
    super.initState();
    _notifier = ref.read(thinkingFullscreenProvider.notifier);
    // 滚动时把位置写回 provider:返回键(system pop,路由无返回值)和顶部返回键
    // 走同一条恢复路径,都由调用方退出后从 provider 读回。
    _controller.addListener(() {
      if (_controller.hasClients) _notifier.remember(widget.blockId, _controller.offset);
    });
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _close() => Navigator.of(context).pop();

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final padding = MediaQuery.paddingOf(context);
    // 原文态直接读会话里这块的最新思考文字:全屏页在前台,能感知流式增长;
    // 打开全屏后 ChatList 转 offstage,离屏 sliver 不 layout、不 publish,
    // 靠 pill 转发会让全屏正文停在打开那一刻。译文态仍用 provider 的显示文本。
    final sessionId = ref.watch(currentSessionProvider) ?? '';
    final liveReasoning = ref.watch(chatProvider(sessionId).select((s) {
      for (final item in s.items) {
        if (item is AssistantChatItem && item.key == widget.blockId) return item.reasoning.trim();
      }
      return null;
    }));
    final translated = ref.watch(thinkingFullscreenProvider.select((s) => s.isTranslated(widget.blockId)));
    final published = ref.watch(thinkingFullscreenProvider.select((s) => s.textOf(widget.blockId)));
    final text = (!translated && liveReasoning != null && liveReasoning.isNotEmpty)
        ? liveReasoning
        : published ?? widget.initialText;

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: dshSystemOverlay(theme.brightness),
      child: AppBackdrop(
        child: Scaffold(
          backgroundColor: Colors.transparent,
          body: SideSafeArea(
            child: Column(
              children: [
                SizedBox(height: padding.top),
                SizedBox(
                  height: 56,
                  child: BackdropGroup(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      child: Row(
                        children: [
                          GlassIconButton(icon: AppIcons.back, tooltip: l10n.commonBack, onPressed: _close),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Text(
                              widget.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.titleMedium?.copyWith(height: 1.25),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 4),
                Expanded(
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(16, 0, 16, math.max(padding.bottom, 16)),
                    child: Scrollbar(
                      controller: _controller,
                      child: SingleChildScrollView(
                        controller: _controller,
                        padding: const EdgeInsets.fromLTRB(14, 12, 14, 16),
                        child: MarkdownBody(text: text, secondary: true, selectable: true),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
