// SPDX-FileCopyrightText: 2026 CikeSeven
// SPDX-License-Identifier: MIT
// See THIRD_PARTY_NOTICES.md.

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// 在「往上长」的列表段里,把高度增量从滚动位置扣掉,让视口顶那行不动。
///
/// 聊天列表用 anchor + center 拆成两段:当前边界往上是 reverse 段(打开会话
/// 时已有的行,往上长),往下是 forward 段(新行,向下长)。reverse 段里的
/// 内容变高会把视口顶上的行顶出去,要在布局生效前把增量从滚动位置里扣掉;
/// forward 段向下长不顶上面的行,不做补偿。
///
/// 返回是否真的补偿了(调用方往往只关心做了没有)。与 turn_process 原来的
/// 帧前补偿同一套几何,抽出来供任何在列表里变高的行复用。
bool holdReversedSliver(BuildContext context, double delta) {
  final sliver = context.findAncestorRenderObjectOfType<RenderSliver>();
  if (sliver == null || sliver.constraints.growthDirection != GrowthDirection.reverse) {
    return false;
  }
  final position = Scrollable.maybeOf(context)?.position;
  if (position == null || !position.hasPixels) return false;
  if (delta.abs() > 1) {
    debugPrint('DBGHOLD delta=${delta.toStringAsFixed(1)} ctx=${context.widget.runtimeType} '
        'grow=${sliver.constraints.growthDirection} before=${position.pixels.toStringAsFixed(1)}');
  }
  position.jumpTo(position.pixels - delta);
  return true;
}
