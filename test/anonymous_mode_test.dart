// Anonymous mode in the window: the strip that says it's on, and nothing to go back to once it's off.
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:encore/desktop/desktop.dart' show minWindowSize;
import 'package:encore/desktop/shell.dart';
import 'package:encore_core/core/anonymous.dart';
import 'package:encore_core/data/anonymous_mode.dart';
import 'package:encore_core/ui/anonymous.dart';

import 'support/ui_rig.dart';

void main() {
  setUpAll(setUpRig);
  tearDown(endAnonymous);

  String page(WidgetTester t) => t.widget<DesktopShell>(find.byType(DesktopShell).last).location;
  VoidCallback? press(WidgetTester t, IconData i) => t.widget<IconButton>(find.widgetWithIcon(IconButton, i)).onPressed;

  /// Waits for real files too (pretend time doesn't read or write any).
  Future<void> until(WidgetTester t, bool Function() done) async {
    for (var i = 0; i < 100 && !done(); i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await t.pump(const Duration(milliseconds: 100));
    }
    await settle(t);
  }

  testWidgets('turned off: Home, and neither Back nor Forward leads to what was opened in it', (t) async {
    final router = await pumpDesktop(t, '/home');
    final mode = ProviderScope.containerOf(t.element(find.byType(DesktopShell))).read(anonymousProvider.notifier);
    mode.start().ignore();
    await until(t, () => anonymous);
    await until(t, () => find.text('Turn off').evaluate().isNotEmpty);
    router.go('/search?q=secret');
    await settle(t);
    router.push('/album/al0');
    await settle(t);
    await t.sendKeyEvent(LogicalKeyboardKey.escape); // a page for Forward too
    await settle(t);
    expect(press(t, Icons.arrow_back_ios_new_rounded), isNotNull);

    await t.tap(find.text('Turn off'));
    await until(t, () => page(t) == '/home');
    expect((anonymous, page(t)), (false, '/home'));
    expect(find.text('Turn off'), findsNothing);
    expect(press(t, Icons.arrow_back_ios_new_rounded), isNull);
    expect(press(t, Icons.arrow_forward_ios_rounded), isNull);

    router.go('/discover'); // from here on as always
    await settle(t);
    await t.tap(find.widgetWithIcon(IconButton, Icons.arrow_back_ios_new_rounded));
    await settle(t);
    expect(page(t), '/home');
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  testWidgets('the strip fits the smallest window', (t) async {
    beginAnonymous();
    await pumpDesktop(t, '/home', size: minWindowSize);
    expect(find.descendant(of: find.byType(AnonymousStrip), matching: find.text('Turn off')).hitTestable(), findsOneWidget);
    expect(t.takeException(), isNull);
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));
}
