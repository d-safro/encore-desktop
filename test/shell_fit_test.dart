// The window's own parts at every size: a player bar that fits a narrow window, and a sidebar whose sections fold.
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:encore/desktop/desktop.dart' show minWindowSize;
import 'package:encore/desktop/shell.dart';
import 'package:encore_core/core/settings.dart' show prefs;
import 'package:encore_core/ui/screens/player.dart' show PlayerScreen;

import 'support/ui_rig.dart';

/// In the player bar (pages have a "More" button of their own on every row).
Finder _inBar(Finder f) => find.descendant(of: find.byType(PlayerBar), matching: f);

void main() {
  setUpAll(setUpRig);

  group('the player bar\'s middle buttons', () {
    test('a wide bar has them all', () {
      expect(barControlsFit(500, skip: true), (skip: true, modes: true));
    });
    test('the skip buttons go first, then shuffle and repeat', () {
      expect(barControlsFit(300, skip: true), (skip: false, modes: true));
      expect(barControlsFit(200, skip: true), (skip: false, modes: false));
    });
    test('no skip buttons when the setting says so, however wide', () {
      expect(barControlsFit(900, skip: false).skip, isFalse);
    });
  });

  group('the player bar\'s right-hand buttons', () {
    const ids = ['nowPlaying', 'lyrics', 'queue', 'radio', 'devices', 'sound', 'player'];
    test('room for all: all shown, the volume at its full length', () {
      final fit = barActionsFit(440, ids);
      expect(fit.shown, ids.toSet());
      expect(fit.slider, 110);
    });
    test('a little short: the volume gives up some length before any button goes', () {
      final fit = barActionsFit(370, ids);
      expect(fit.shown, ids.toSet());
      expect(fit.slider, inInclusiveRange(64, 109));
    });
    test('narrower: the least needed go to the menu first, the queue stays', () {
      final some = barActionsFit(260, ids);
      expect(some.shown, containsAll(['queue', 'lyrics']));
      expect(some.shown, isNot(contains('player')));
      // song radio (also in every song's menu) leaves before the panels do
      expect(some.shown, isNot(contains('radio')));
      expect(barActionsFit(330, ids).shown, containsAll(['radio', 'nowPlaying', 'lyrics', 'queue']));
      expect(barActionsFit(180, ids).shown, {'queue'});
    });
    test('what\'s shown always fits, with the menu button and the private session\'s badge', () {
      for (var w = 175.0; w < 480; w += 5) {
        for (final fixed in [barAction, 2 * barAction]) {
          final width = w + fixed - barAction;
          final fit = barActionsFit(width, ids, fixed: fixed);
          final more = fit.shown.length < ids.length ? barAction : 0;
          expect(fixed + fit.slider + fit.shown.length * barAction + more, lessThanOrEqualTo(width), reason: '$w');
        }
      }
    });
  });

  group('nothing runs past its space, with the skip buttons on', () {
    for (final width in [minWindowSize.width, 820.0, 900.0, 1000.0, 1100.0, 1280.0]) {
      testWidgets('$width px', (t) async {
        // (a layout that overflows fails the test by itself)
        await pumpDesktop(t, '/home', size: Size(width, 700));
        // the bar's buttons keep their size (they used to be scaled down to fit)
        expect(t.getSize(find.byTooltip('Queue (Ctrl+Shift+Q)')).width, barAction);
        expect(find.byTooltip('Previous (Ctrl+←)'), findsOneWidget);
        expect(find.byTooltip('Next (Ctrl+→)'), findsOneWidget);
      });
    }

    testWidgets('a narrow window: the buttons that left are in the ⋯ menu, and work', (t) async {
      await pumpDesktop(t, '/home', size: Size(minWindowSize.width, 700));
      expect(find.byTooltip('Full-screen player (Ctrl+P)'), findsNothing);
      await t.tap(_inBar(find.byTooltip('More')));
      await settle(t);
      expect(find.text('Now playing'), findsOneWidget);
      expect(find.text('Sound'), findsOneWidget);
      await t.tap(find.text('Full-screen player'));
      await settle(t);
      expect(find.byType(PlayerScreen), findsOneWidget);
    });

    testWidgets('a wide window has no ⋯ menu: every button is on the bar', (t) async {
      await pumpDesktop(t, '/home', size: const Size(1600, 900));
      expect(_inBar(find.byTooltip('More')), findsNothing);
      expect(find.byTooltip('Full-screen player (Ctrl+P)'), findsOneWidget);
      expect(find.byKey(const ValueKey('bar-skip-forward')), findsOneWidget);
    });
  });

  group('sidebar sections fold away', () {
    testWidgets('Playlists: a click hides them, another brings them back, and it\'s remembered', (t) async {
      await pumpDesktop(t, '/home', size: const Size(1280, 1400));
      expect(find.text('Deep Focus'), findsOneWidget);
      await t.tap(find.text('PLAYLISTS'));
      await settle(t);
      expect(find.text('Deep Focus'), findsNothing);
      expect(find.text('Albums'), findsOneWidget); // Browse is still there, and now within reach
      expect(prefs.getStringList('sidebarFolded'), ['Playlists']);
      await t.tap(find.text('PLAYLISTS'));
      await settle(t);
      expect(find.text('Deep Focus'), findsOneWidget);
      expect(prefs.getStringList('sidebarFolded'), isEmpty);
    });

    testWidgets('folded when Encore starts, if you left it folded', (t) async {
      await pumpDesktop(t, '/home', size: const Size(1280, 1400), extraPrefs: {
        'sidebarFolded': ['Playlists'],
      });
      expect(find.text('Deep Focus'), findsNothing);
      expect(find.text('PLAYLISTS'), findsOneWidget);
    });

    testWidgets('Browse folded: the page you\'re on stays in the sidebar', (t) async {
      await pumpDesktop(t, '/stats', size: const Size(1280, 1400), extraPrefs: {
        'sidebarFolded': ['Browse'],
      });
      bool inSidebar(String label) => find.text(label).evaluate().any((e) => t.getTopLeft(find.byWidget(e.widget)).dx < 260);
      expect(inSidebar('Your listening'), isTrue);
      expect(inSidebar('Folders'), isFalse);
    });

    testWidgets('New playlist is beside the Playlists heading', (t) async {
      await pumpDesktop(t, '/home', size: const Size(1280, 1400));
      final add = find.byTooltip('New playlist');
      expect(add, findsOneWidget);
      expect((t.getCenter(add).dy - t.getCenter(find.text('PLAYLISTS')).dy).abs(), lessThan(6));
      await t.tap(add);
      await settle(t);
      expect(find.text('Smart playlist'), findsOneWidget); // the same menu as the Library's New playlist button
    });
  });
}
