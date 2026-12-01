// 挂载台：从对话列表右缘右滑唤出的聚合面板（概览 / 团队 / 工作区）。
//
// 它复用 HomeShell 已经接好的 QuickPanel 滑出通道——黑纱、系统返回键、
// 拖拽识别器都在那时就位——只替换面板内容，并把宽度放宽到约八成屏。
// 三层分组可整组展开/收起，操作按钮留在各自组内，不堆全局工具栏。
// 团队组里的成员（含报错成员）可直接点进对应对话处理。

import 'package:dsh_client/dsh_client.dart' show SubagentAddress, SubagentMode, TeamMember;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../state/agents_state.dart';
import '../session/conversation_panes.dart';
import '../session/session_detail_page.dart' show SessionTab;
import '../theme/app_icons.dart';
import '../theme/theme.dart';
import 'drawer/drawer_destination.dart';

class MountDock extends ConsumerStatefulWidget {
  const MountDock({
    super.key,
    required this.motion,
    required this.onOpen,
    required this.onClose,
    this.sessionId,
  });

  /// 面板 0 → 1 的滑出动画，交给玻璃容器（[SlidingGlass]）。
  final Animation<double> motion;

  /// 工作区的插件入口仍走原来的目的地跳转。
  final ValueChanged<DrawerDestination> onOpen;

  /// 点黑纱 / 系统返回 / 进入成员对话后收起面板。
  final VoidCallback onClose;

  /// 背后正在进行的对话；空则只显示提示。
  final String? sessionId;

  static const _radius = BorderRadius.only(
    topLeft: Radius.circular(AppShape.xl),
    bottomLeft: Radius.circular(AppShape.xl),
  );

  @override
  ConsumerState<MountDock> createState() => _MountDockState();
}

class _MountDockState extends ConsumerState<MountDock> {
  /// 收起的分组；默认三层全展开。
  final Set<String> _collapsed = <String>{};

  /// 工作区当前选中的 pane 下标。
  int _workspaceIndex = 0;

  bool _expanded(String group) => !_collapsed.contains(group);

  void _toggle(String group) => setState(() {
    if (_collapsed.contains(group)) {
      _collapsed.remove(group);
    } else {
      _collapsed.add(group);
    }
  });

  // 新文案不依赖本地尚未生成的 l10n key，按系统语言给出中/英两种。
  static String _t(BuildContext context, String zh, String en) =>
      Localizations.localeOf(context).languageCode.toLowerCase().startsWith('zh') ? zh : en;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final sessionId = widget.sessionId;
    final noChat = _empty(_t(context, '先打开一个对话', 'Open a chat first'));
    final content = Material(
      type: MaterialType.transparency,
      child: SafeArea(
        left: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _header(context, theme),
            // 展开的分组用 flex 均分剩余高度，各自内部滚动；收起的分组只占组头。
            // 这样面板下半截不会堆成死空白，也无需硬编码 body 高度。
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _group(
                    context,
                    theme,
                    'overview',
                    _t(context, '概览', 'Overview'),
                    AppIcons.info,
                    expanded: _expanded('overview'),
                    body: sessionId == null ? noChat : ConversationPane.overview.build(sessionId),
                  ),
                  _group(
                    context,
                    theme,
                    'team',
                    _t(context, '团队', 'Team'),
                    AppIcons.team,
                    expanded: _expanded('team'),
                    body: sessionId == null ? noChat : _team(context, theme, sessionId),
                  ),
                  _group(
                    context,
                    theme,
                    'workspace',
                    _t(context, '工作区', 'Workspace'),
                    AppIcons.file,
                    expanded: _expanded('workspace'),
                    body: sessionId == null ? noChat : _workspace(context, theme, sessionId),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
    return SlidingGlass(
      motion: widget.motion,
      tier: GlassTier.sheet,
      borderRadius: MountDock._radius,
      child: content,
    );
  }

  Widget _header(BuildContext context, ThemeData theme) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 14, 20, 10),
      child: Row(
        children: [
          Expanded(
            child: Semantics(
              header: true,
              child: Text(
                _t(context, '挂载台', 'Dock'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.titleLarge,
              ),
            ),
          ),
          IconButton(
            tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
            onPressed: widget.onClose,
            icon: Icon(Icons.close, color: theme.colorScheme.onSurfaceVariant),
          ),
        ],
      ),
    );
  }

  Widget _group(
    BuildContext context,
    ThemeData theme,
    String group,
    String label,
    IconData icon, {
    required bool expanded,
    required Widget body,
  }) {
    // 组头对齐 quick_panel._Row：icon 20 + gap 12 + minHeight 48。
    final header = InkWell(
      key: ValueKey('dock-group-$group'),
      onTap: () => _toggle(group),
      customBorder: Squircle.border(AppShape.md),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 48),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          child: Row(
            children: [
              Icon(icon, size: 20, color: theme.colorScheme.onSurfaceVariant),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleMedium,
                ),
              ),
              Icon(
                expanded ? Icons.expand_less : Icons.expand_more,
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ],
          ),
        ),
      ),
    );
    final inner = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        header,
        if (expanded)
          Expanded(
            // 详情起点对齐组头文字：icon(20) + gap(12) = 32。
            child: Padding(
              padding: const EdgeInsets.fromLTRB(32, 0, 10, 8),
              child: body,
            ),
          ),
      ],
    );
    return expanded ? Expanded(child: inner) : inner;
  }

  Widget _team(BuildContext context, ThemeData theme, String sessionId) {
    final agents = ref.watch(headerAgentsProvider(sessionId));
    final leadId = agents.leadId;
    if (leadId == null) {
      return _empty(_t(context, '当前对话未启用团队', 'No team on this chat'));
    }
    final team = ref.watch(teamProvider(leadId)).value;
    if (team == null) {
      return _empty(_t(context, '团队数据读取中或不可用', 'Team data unavailable'));
    }
    final sessions = ref.watch(hostSessionsProvider);
    final members = teamMembers(team, sessions);
    if (members.isEmpty) {
      return _empty(_t(context, '团队暂无成员', 'No members yet'));
    }
    // 用 ListView：成员多时在分配到的高度内滚动，不会溢出父 Column。
    return ListView(
      children: [for (final view in members) _memberRow(context, theme, leadId, view)],
    );
  }

  Widget _memberRow(BuildContext context, ThemeData theme, String leadId, TeamMemberView view) {
    final member = view.member;
    final failed = member.error != null || member.phase == 'failed';
    final subtitle = failed ? (member.error ?? _t(context, '失败', 'Failed')) : view.stateLabel;
    return InkWell(
      key: ValueKey('dock-member-${member.id}'),
      onTap: member.id.isEmpty ? null : () => _openMember(leadId, member),
      borderRadius: BorderRadius.circular(12),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
        child: Row(
          children: [
            Icon(
              failed ? Icons.error_outline : Icons.circle,
              size: 12,
              color: failed ? theme.colorScheme.error : Colors.green,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(member.name, maxLines: 1, style: theme.textTheme.bodyLarge),
                  Text(
                    subtitle,
                    maxLines: 2,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: failed ? theme.colorScheme.error : null,
                    ),
                  ),
                ],
              ),
            ),
            Icon(Icons.chevron_right, size: 18, color: theme.colorScheme.onSurfaceVariant),
          ],
        ),
      ),
    );
  }

  void _openMember(String leadId, TeamMember member) {
    if (member.lead) {
      selectConversation(ref, member.id);
    } else {
      selectSubagent(
        ref,
        SubagentAddress(
          parentSessionId: leadId,
          childSessionId: member.id,
          mode: SubagentMode.continuable,
        ),
      );
    }
    // 成员对话已经切到前台，收起挂载台（它是 overlay，不是 push 的 route）。
    widget.onClose();
  }

  Widget _workspace(BuildContext context, ThemeData theme, String sessionId) {
    final panes = <ConversationPane>[
      ConversationPane.ofTab(SessionTab.files),
      ConversationPane.ofTab(SessionTab.changes),
      ConversationPane.ofTab(SessionTab.progress),
      ConversationPane.ofTab(SessionTab.context),
    ];
    final index = _workspaceIndex.clamp(0, panes.length - 1).toInt();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: [
              for (var i = 0; i < panes.length; i++)
                _chip(
                  context: context,
                  theme: theme,
                  label: panes[i].label(),
                  icon: panes[i].icon,
                  selected: i == index,
                  onTap: () => setState(() => _workspaceIndex = i),
                ),
              _chip(
                context: context,
                theme: theme,
                label: _t(context, '插件', 'Plugins'),
                icon: AppIcons.plugin,
                selected: false,
                onTap: () => widget.onOpen(DrawerDestination.plugins),
              ),
            ],
          ),
        ),
        const SizedBox(height: 8),
        // 选中的 pane 占满工作区分配到的高度，内部自行滚动。
        Expanded(child: panes[index].build(sessionId)),
      ],
    );
  }

  Widget _chip({
    required BuildContext context,
    required ThemeData theme,
    required String label,
    required IconData icon,
    required bool selected,
    required VoidCallback onTap,
  }) {
    return Padding(
      padding: const EdgeInsets.only(right: 6),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(16),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: BoxDecoration(
            color: selected
                ? theme.colorScheme.primaryContainer
                : theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.5),
            borderRadius: BorderRadius.circular(16),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 16),
              const SizedBox(width: 5),
              Text(label, style: theme.textTheme.labelMedium),
            ],
          ),
        ),
      ),
    );
  }

  Widget _empty(String message) => Padding(
    padding: const EdgeInsets.all(20),
    child: Text(message, style: const TextStyle(color: Colors.grey)),
  );
}
