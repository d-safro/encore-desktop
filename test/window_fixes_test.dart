// Back and Forward past a page opened twice, the player bar's panel buttons in a window too narrow for a panel,
// and songs dropped on the queue.
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:encore/desktop/drag.dart';
import 'package:encore/desktop/shell.dart';
import 'package:encore_core/data/models.dart';
import 'package:encore_core/ui/screens/player.dart' show PlayerScreen, QueueScreen;

import 'support/ui_rig.dart';

Finder _inBar(Finder f) => find.descendant(of: find.byType(PlayerBar), matching: f);

void main() {
  setUpAll(setUpRig);

  group('Back and Forward', () {
    final back = find.widgetWithIcon(IconButton, Icons.arrow_back_ios_new_rounded);
    final forward = find.widgetWithIcon(IconButton, Icons.arrow_forward_ios_rounded);
    String page(WidgetTester t) => t.widget<DesktopShell>(find.byType(DesktopShell)).location;
    bool on(WidgetTester t, Finder button) => t.widget<IconButton>(button).onPressed != null;

    testWidgets('a page opened twice: one Back leaves it, and the next pages keep their history', (t) async {
      final router = await pumpDesktop(t, '/home');
      router.push('/album/al0');
      await settle(t);
      router.push('/album/al0'); // the playing song's album clicked while on that album
      await settle(t);
      await t.tap(back);
      await settle(t);
      expect(page(t), '/home', reason: 'Back showed the same album again and seemed to do nothing');
      expect(on(t, forward), isTrue);
      // somewhere new: Forward has nothing left, and Back returns from it
      await t.tap(find.text('Radio stations').first);
      await settle(t);
      expect(page(t), '/radio');
      expect(on(t, forward), isFalse, reason: 'Forward kept the album from before');
      expect(on(t, back), isTrue);
      await t.tap(back);
      await settle(t);
      expect(page(t), '/home', reason: 'Back from the new page did nothing');
    });

    testWidgets('pages opened once: Back and Forward as before', (t) async {
      final router = await pumpDesktop(t, '/home');
      router.push('/album/al0');
      await settle(t);
      router.push('/artist/ar0');
      await settle(t);
      await t.tap(back);
      await settle(t);
      expect(page(t), '/album/al0');
      await t.tap(back);
      await settle(t);
      expect(page(t), '/home');
      expect(on(t, back), isFalse);
      await t.tap(forward);
      await settle(t);
      expect(page(t), '/album/al0');
      await t.tap(forward);
      await settle(t);
      expect(page(t), '/artist/ar0');
      expect(on(t, forward), isFalse);
    });
  });

  group('a window too narrow for a side panel', () {
    const narrow = Size(1100, 700);

    testWidgets('Queue opens the queue as a page', (t) async {
      await pumpDesktop(t, '/home', size: narrow);
      await t.tap(_inBar(find.byTooltip('Queue (Ctrl+Shift+Q)')));
      await settle(t);
      expect(find.byType(QueueScreen), findsOneWidget, reason: 'the button did nothing');
    });

    testWidgets('Lyrics opens the full-screen player, as Now playing does', (t) async {
      await pumpDesktop(t, '/home', size: narrow);
      await t.tap(_inBar(find.byTooltip('Lyrics (Ctrl+Shift+L)')));
      await settle(t);
      expect(find.byType(PlayerScreen), findsOneWidget, reason: 'the button did nothing');
    });

    testWidgets('a panel left open in a wider window is hidden, and its button isn\'t lit', (t) async {
      await pumpDesktop(t, '/home', size: narrow, extraPrefs: {'sidePanel': 'queue'});
      expect(find.byType(QueueScreen), findsNothing);
      final icon = t.widget<Icon>(
        find.descendant(of: _inBar(find.byTooltip('Queue (Ctrl+Shift+Q)')), matching: find.byType(Icon)),
      );
      expect(icon.color, isNot(Theme.of(t.element(find.byType(PlayerBar))).colorScheme.primary));
    });

    testWidgets('a window with room: the queue is a panel beside the page, its button lit', (t) async {
      await pumpDesktop(t, '/home', size: const Size(1400, 800));
      await t.tap(_inBar(find.byTooltip('Queue (Ctrl+Shift+Q)')));
      await settle(t);
      expect(find.byType(QueueScreen), findsOneWidget);
      expect(find.byTooltip('Hide the queue'), findsOneWidget); // the panel's own header
      final icon = t.widget<Icon>(
        find.descendant(of: _inBar(find.byTooltip('Queue (Ctrl+Shift+Q)')), matching: find.byType(Icon)),
      );
      expect(icon.color, Theme.of(t.element(find.byType(PlayerBar))).colorScheme.primary);
    });
  });

  testWidgets('songs you don\'t have dropped on the queue: nothing is added, and nothing says it was', (t) async {
    await pumpDesktop(t, '/home');
    const missing = Song(id: 'x1', title: 'Not here yet', lookup: LookupState.available);
    await dropOnQueue(t.element(find.byType(PlayerBar)), const [missing]);
    await settle(t);
    expect(find.textContaining('to the queue'), findsNothing);
  });
}
