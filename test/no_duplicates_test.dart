// Things that were on the window twice, now once (handoff/plans/redundant-ui-review.md #1, #2 and the names):
// the Now playing panel has no Lyrics, Queue, Song radio or full-screen buttons of its own (the player bar right
// under it has them, with their shortcuts), and the sidebar uses the same names as the shared screens.
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:encore/desktop/now_playing.dart';
import 'package:encore/desktop/shell.dart';
import 'package:encore/desktop/shortcuts.dart' show desktopShortcuts;
import 'package:encore_core/data/song_id.dart' show canIdentify;
import 'package:encore_core/ui/screens/player.dart';

import 'support/ui_rig.dart';

Finder _inPanel(Finder f) => find.descendant(of: find.byType(NowPlayingPanel), matching: f);
Finder _inBar(Finder f) => find.descendant(of: find.byType(PlayerBar), matching: f);

void main() {
  setUpAll(setUpRig);

  group('the Now playing panel', () {
    for (final theme in ['dark', 'light']) {
      testWidgets('has no Lyrics, Queue, Song radio or full-screen buttons ($theme)', (t) async {
        await pumpDesktop(t, '/home', size: const Size(1600, 900), theme: theme, extraPrefs: {'sidePanel': 'nowPlaying'});
        expect(find.byType(NowPlayingPanel), findsOneWidget);
        expect(_inPanel(find.byType(ActionChip)), findsNothing);
        for (final name in ['Lyrics', 'Queue', 'Song radio']) {
          expect(_inPanel(find.text(name)), findsNothing, reason: name);
        }
        expect(_inPanel(find.byTooltip('Full-screen player')), findsNothing);
        expect(_inPanel(find.byIcon(Icons.open_in_full_rounded)), findsNothing);
        // the player bar keeps all four, with their shortcuts
        for (final tip in ['Lyrics (Ctrl+Shift+L)', 'Queue (Ctrl+Shift+Q)', 'Song radio (Ctrl+Shift+R)', 'Full-screen player (Ctrl+P)']) {
          expect(_inBar(find.byTooltip(tip)), findsOneWidget, reason: tip);
        }
        // and the panel still closes, opens the song's menu, and shows up next
        expect(_inPanel(find.byTooltip('Hide Now playing')), findsOneWidget);
        expect(_inPanel(find.byTooltip('More')), findsOneWidget);
      });
    }

    testWidgets('a click on the cover still opens the full-screen player', (t) async {
      await pumpDesktop(t, '/home', size: const Size(1600, 900), extraPrefs: {'sidePanel': 'nowPlaying'});
      await t.tap(_inPanel(find.byType(AspectRatio)).first);
      await settle(t);
      expect(find.byType(PlayerScreen), findsOneWidget);
    });
  });

  group('the sidebar\'s names', () {
    testWidgets('Downloads, Radio stations, Your listening, Liked songs, Following', (t) async {
      await pumpDesktop(t, '/home', size: const Size(1280, 1600)); // (tall: the whole sidebar is built)
      await t.pumpAndSettle();
      // (the sidebar: what's left of the page, which starts past 248 px)
      List<double> xs(String name) => [for (final e in find.text(name).evaluate()) t.getTopLeft(find.byElementPredicate((x) => x == e)).dx];
      for (final name in ['Downloads', 'Radio stations', 'Your listening', 'Liked songs', 'Following']) {
        expect(xs(name).where((x) => x < 248), hasLength(1), reason: name);
      }
      for (final old in ['Downloaded', 'Radio', 'Your stats', 'Downloaded music', 'Favourites']) {
        expect(xs(old).where((x) => x < 248), isEmpty, reason: old);
      }
    });

    testWidgets('has no Search of its own: the search box over every page is it', (t) async {
      final router = await pumpDesktop(t, '/home');
      expect([for (final i in sideSections) i.path], isNot(contains('/search')));
      // Ctrl+1 … 5 are the sections in order, with none left over
      expect(desktopShortcuts.where((s) => s.id.startsWith('tab')), hasLength(sideSections.length));
      // "What's playing?" was only on the empty Search page: now it's in the empty box on any page (Linux)
      final pitch = find.byTooltip("Pitch · What's playing?");
      expect(pitch, canIdentify ? findsOneWidget : findsNothing);
      // Enter in the empty box still opens the Search page itself
      final box = find.byWidgetPredicate((w) => w is TextField && w.focusNode == desktopSearchFocus);
      await t.tap(box);
      await t.pump();
      await t.testTextInput.receiveAction(TextInputAction.search);
      await settle(t);
      expect(router.state.uri.toString(), '/search');
      expect(pitch, canIdentify ? findsOneWidget : findsNothing);
      await t.enterText(box, 'marisol');
      await t.pump(const Duration(milliseconds: 600));
      await settle(t);
      expect(pitch, findsNothing); // (the box's × is there instead)
    });

    test('radio stations and Song radio have different icons', () {
      final stations = sideSections.singleWhere((i) => i.path == '/radio');
      expect(stations.label, 'Radio stations');
      expect(stations.icon, Icons.cell_tower_rounded);
      expect(stations.icon, isNot(Icons.radio_rounded)); // Song radio's, in the player bar
      expect(sideLibrary.singleWhere((i) => i.path == '/downloads').label, 'Downloads');
    });
  });
}
