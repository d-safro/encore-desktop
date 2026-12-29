import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:encore_core/core/settings.dart' show prefs;
import 'package:encore_core/ui/screens/player.dart' show QueueScreen;

import 'support/ui_rig.dart';

// The side panel dragged wide in a window of the size Encore opens with: it stops where the page needs its room.

final linux = TargetPlatformVariant.only(TargetPlatform.linux);
final hide = find.byTooltip('Hide the queue');
double width(WidgetTester t) => t.getSize(find.byType(QueueScreen)).width;

Future<void> openQueue(WidgetTester t) async {
  await t.tap(find.byTooltip('Queue (Ctrl+Shift+Q)'), kind: PointerDeviceKind.mouse);
  await settle(t);
}

/// Drags the panel's edge left by [by] in steps, as a mouse does.
Future<void> widen(WidgetTester t, double by) async {
  final edge = find.byWidgetPredicate((w) => w.runtimeType.toString() == '_Splitter').last;
  final g = await t.startGesture(t.getCenter(edge), kind: PointerDeviceKind.mouse);
  for (var x = 0.0; x < by; x += 10) {
    await g.moveBy(const Offset(-10, 0));
    await t.pump();
    expect(hide, findsOneWidget, reason: 'the panel vanished under the mouse');
  }
  await g.up();
  await settle(t);
}

void main() {
  setUpAll(setUpRig);

  testWidgets('dragged wide in a normal window, the panel stops where the page needs its room', (t) async {
    await pumpDesktop(t, '/home', size: const Size(1280, 820));
    await openQueue(t);
    await widen(t, 200);
    expect(width(t), 1280 - 248 - 32 - 520);
    expect(prefs.getDouble('panelWidth'), width(t));
  }, variant: linux);

  testWidgets('a wide window lets it go to its widest, and a smaller one only makes it narrower', (t) async {
    await pumpDesktop(t, '/home', size: const Size(1400, 820));
    await openQueue(t);
    await widen(t, 200);
    expect(width(t), 520);
    t.view.physicalSize = const Size(1280, 820);
    await settle(t);
    expect(width(t), 480);
    t.view.physicalSize = const Size(1000, 820); // no room for one at all
    await settle(t);
    expect(hide, findsNothing);
    t.view.physicalSize = const Size(1400, 820);
    await settle(t);
    expect(width(t), 520);
  }, variant: linux);
}
