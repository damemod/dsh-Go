// 再次双击锚定：双击选中一个词，间隔后再次双击远处，把选区扩到点击点。
// 核心不变量是纯坐标逻辑（稳、可独立断言），另有一个选词事件的 widget 测试
// 覆盖 delegate 桥接。

import 'package:dsh_app/ui/chat/widgets/message_selection.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/harness.dart';

const _words = 'alpha beta gamma delta';

Offset at(double x, double y) => Offset(x, y);

void main() {
  setUpAll(loadTestFonts);

  group('anchorRange 纯逻辑', () {
    final anchor = SelectionAnchor(at(10, 10), at(50, 10));

    test('点击点在区间之后，end 移到点击点、start 保留最远边', () {
      expect(anchorRange(anchor, at(90, 10)), [at(10, 10), at(90, 10)]);
    });

    test('点击点在区间之前，start 移到点击点、end 保留最远边', () {
      expect(anchorRange(anchor, at(2, 10)), [at(2, 10), at(50, 10)]);
    });

    test('点击点落在区间内部，保持原区间不收缩', () {
      expect(anchorRange(anchor, at(30, 10)), [at(10, 10), at(50, 10)]);
      expect(anchorRange(anchor, at(10, 10)), [at(10, 10), at(50, 10)]);
      expect(anchorRange(anchor, at(50, 10)), [at(10, 10), at(50, 10)]);
    });

    test('反向选区（起点在终点之后）先按阅读顺序规整再扩展', () {
      final backward = SelectionAnchor(at(50, 10), at(10, 10));
      expect(anchorRange(backward, at(90, 10)), [at(10, 10), at(90, 10)]);
      expect(anchorRange(backward, at(2, 10)), [at(2, 10), at(50, 10)]);
    });

    test('多行按先上后下、同行按左右判定', () {
      final multi = SelectionAnchor(at(80, 20), at(10, 10));
      // 规整后 lo=(10,10), hi=(80,20)。点在其下方 → end 下移。
      expect(anchorRange(multi, at(20, 40)), [at(10, 10), at(20, 40)]);
    });

    test('损坏探针：区内锚点若被错误收缩，断言必须变红', () {
      var caught = false;
      try {
        // 模拟坏实现：把区内点击点当成新 hi，区间收缩成 [10,30]。
        final damaged = [anchor.start, at(30, 10)];
        expect(damaged, [at(10, 10), at(50, 10)]);
      } on TestFailure {
        caught = true;
      }
      expect(caught, isTrue, reason: '区内不收缩的断言必须能拦住回归');
    });
  });

  group('SelectionAnchorController 状态', () {
    test('首次双击：无缓存，返回 null（普通选词），并把选中的词缓存下来', () {
      final controller = SelectionAnchorController();
      expect(controller.onSelectWord(at(90, 10)), isNull);
      controller.remember(const SelectionAnchor(Offset(10, 10), Offset(50, 10)));
      expect(controller.anchor, const SelectionAnchor(Offset(10, 10), Offset(50, 10)));
    });

    test('再次双击：有非折叠缓存，返回扩展区间并清掉缓存', () {
      final controller = SelectionAnchorController();
      controller.remember(const SelectionAnchor(Offset(10, 10), Offset(50, 10)));
      expect(controller.onSelectWord(at(90, 10)), [at(10, 10), at(90, 10)]);
      expect(controller.anchor, isNull, reason: '锚定是一次性的，不能连续锚定');
    });

    test('折叠缓存不触发锚定', () {
      final controller = SelectionAnchorController();
      controller.remember(const SelectionAnchor(Offset(30, 10), Offset(30, 10)));
      expect(controller.anchor, isNull);
      expect(controller.onSelectWord(at(90, 10)), isNull);
    });

    test('清空选区（toolbar/引用/收起/滚动）也丢掉缓存', () {
      final controller = SelectionAnchorController();
      controller.remember(const SelectionAnchor(Offset(10, 10), Offset(50, 10)));
      controller.clear();
      expect(controller.anchor, isNull);
      expect(controller.onSelectWord(at(90, 10)), isNull);
    });
  });

  group('delegate 桥接（选词事件）', () {
    // Scrollable 是必需的：MessageSelection 只在有祖先 Scrollable 时挂自己的
    // delegate（message_selection.dart:139-152），真实聊天里消息就在列表里。
    Widget message() => testApp(
      ListView(
        children: [
          Padding(
            padding: const EdgeInsets.all(24),
            child: MessageSelection(text: _words, child: Text(_words, key: const ValueKey('text'))),
          ),
        ],
      ),
    );

    SelectionContainerDelegate delegate(WidgetTester tester) => tester.widget<SelectionContainer>(
      find.ancestor(
        of: find.byKey(const ValueKey('text')),
        matching: find.byType(SelectionContainer),
      ).first,
    ).delegate!;

    // 把双击的选词那一击直接派给 delegate：绕开手势层的连续点计数和 toolbar
    // 复制会清空选区的干扰，精确验证 delegate 的“缓存→锚定重建”这一环。
    Future<void> selectWord(WidgetTester tester, RenderParagraph paragraph, TextSelection range) async {
      final box = paragraph.getBoxesForSelection(range).single.toRect();
      delegate(tester).dispatchSelectionEvent(
        SelectWordSelectionEvent(globalPosition: paragraph.localToGlobal(box.center)),
      );
      await tester.pump();
    }

    testWidgets('首次选词只选一个词，再次选词把区间扩到点击点', (tester) async {
      await tester.pumpWidget(message());
      await tester.pump();
      final paragraph = tester.renderObject<RenderParagraph>(
        find.byWidgetPredicate((w) => w is RichText && w.text.toPlainText() == _words),
      );

      await selectWord(tester, paragraph, const TextSelection(baseOffset: 6, extentOffset: 10)); // beta
      final first = paragraph.selections.where((s) => !s.isCollapsed).toList();
      expect(first, isNotEmpty, reason: '首次选词产生选区');
      expect(paragraph.text.toPlainText().substring(first.first.start, first.first.end), 'beta');

      await selectWord(tester, paragraph, const TextSelection(baseOffset: 11, extentOffset: 16)); // gamma
      final second = paragraph.selections.where((s) => !s.isCollapsed).toList();
      expect(second, isNotEmpty, reason: '再次选词后仍是区间');
      expect(second.first.start, lessThanOrEqualTo(first.first.start + 1), reason: '锚定保留 beta 起点');
      expect(second.first.end, greaterThan(first.first.end), reason: '锚定把区间从 beta 扩到 gamma 点击点');
      expect(tester.takeException(), isNull);
    });
  });
}
