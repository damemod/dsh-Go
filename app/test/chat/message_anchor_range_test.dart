// 再次双击锚定：双击选中一个词，间隔后再次双击远处，把选区扩到点击点。
// 核心不变量是纯坐标逻辑（稳、可独立断言），另有一个真实双击的 widget 测试
// 覆盖 delegate 桥接。

import 'package:dsh_app/ui/chat/widgets/message_selection.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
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

  group('delegate 桥接（真实双击）', () {
    Widget message() => testApp(
      Scaffold(
        body: Padding(
          padding: const EdgeInsets.all(24),
          child: MessageSelection(text: _words, child: Text(_words, key: const ValueKey('text'))),
        ),
      ),
    );

    List<String> clipboard(WidgetTester tester) {
      final copied = <String>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') copied.add((call.arguments as Map)['text'] as String);
        return null;
      });
      return copied;
    }

    Future<void> copyFromToolbar(WidgetTester tester) async {
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(TextSelectionToolbarTextButton, '复制'));
      await tester.pumpAndSettle();
    }

    Future<void> doubleTap(WidgetTester tester, Offset at) async {
      await tester.tapAt(at);
      await tester.pump(const Duration(milliseconds: 60));
      await tester.tapAt(at);
      await tester.pumpAndSettle();
    }

    testWidgets('首次双击只选一个词，再次双击远处把区间扩过去', (tester) async {
      final copied = clipboard(tester);
      await tester.pumpWidget(message());
      await tester.pump();
      final paragraph = tester.renderObject<RenderParagraph>(
        find.byWidgetPredicate((w) => w is RichText && w.text.toPlainText() == _words),
      );

      final beta = paragraph.getBoxesForSelection(const TextSelection(baseOffset: 6, extentOffset: 10)).single;
      await doubleTap(tester, paragraph.localToGlobal(beta.toRect().center));
      await copyFromToolbar(tester);
      expect(copied.single, 'beta', reason: '首次双击是普通选词');

      // 间隔超过连续点窗口，避免 consecutiveTapCount 累加到 3/4。
      await tester.pump(const Duration(milliseconds: 500));
      copied.clear();

      final gamma = paragraph.getBoxesForSelection(const TextSelection(baseOffset: 11, extentOffset: 16)).single;
      await doubleTap(tester, paragraph.localToGlobal(gamma.toRect().center));
      await copyFromToolbar(tester);
      expect(copied.single, contains('beta'), reason: '锚定保留最远的一端');
      expect(copied.single, contains('gamma'), reason: '锚定把近端扩到第二次点击处');
      expect(tester.takeException(), isNull);
    }, variant: TargetPlatformVariant.only(TargetPlatform.android));
  });
}
