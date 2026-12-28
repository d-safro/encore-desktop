// Pages that were still a phone's list in the window: a show's page (an album's header now), radio stations and
// folders (cards side by side), Appearance (a drawing of the window, no options for the phone's bar and tabs),
// and Audiobooks, which drew a second back arrow under the window's own.
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:encore/desktop/desktop.dart' show minWindowSize;
import 'package:encore_core/ui/screens/appearance.dart';
import 'package:encore_core/ui/screens/audiobooks.dart';
import 'package:encore_core/ui/screens/browse.dart';
import 'package:encore_core/ui/screens/podcasts.dart';
import 'package:encore_core/ui/screens/settings.dart';
import 'package:encore_core/ui/widgets.dart' show Cover;

import 'support/ui_rig.dart';

Finder _tip(String starts) => find.byWidgetPredicate((w) => w is Tooltip && (w.message ?? '').startsWith(starts));

void main() {
  setUpAll(setUpRig);

  testWidgets('Audiobooks, opened from Settings: no back arrow in the page, the window\'s Back goes back', (t) async {
    final router = await pumpDesktop(t, '/settings');
    router.push('/audiobooks');
    await settle(t);
    expect(find.byType(AudiobooksScreen), findsOneWidget);
    expect(
      find.descendant(of: find.byType(AudiobooksScreen), matching: find.byType(BackButton)),
      findsNothing,
      reason: 'the top bar has Back; a second arrow beside the title pushed the title out of line',
    );
    // the title starts where every other page's does
    final title = find.descendant(of: find.byType(AudiobooksScreen), matching: find.text('Audiobooks'));
    final pane = t.getRect(find.byType(AudiobooksScreen));
    expect(t.getTopLeft(title).dx - pane.left, lessThan(24));
    await t.tap(_tip('Back (Alt'));
    await settle(t);
    expect(find.byType(AudiobooksScreen), findsNothing);
    expect(find.byType(SettingsScreen), findsOneWidget);
  });

  group('a podcast\'s page', () {
    testWidgets('has an album\'s header: a big cover, the show\'s name beside it', (t) async {
      await pumpDesktop(t, '/podcast/pc0');
      final header = find.byType(CollectionHeader);
      expect(header, findsOneWidget);
      final cover = t.getRect(find.byWidgetPredicate((w) => w is Cover && w.size == 200));
      final name = find.descendant(of: header, matching: find.text('The Listening Room'));
      expect(name, findsOneWidget);
      expect(t.getTopLeft(name).dx, greaterThan(cover.right));
      // what you came for is still on the first screenful
      expect(find.textContaining('Play latest'), findsOneWidget);
      expect(t.getRect(find.text('Episodes')).bottom, lessThan(800 - 92));
      expect(t.takeException(), isNull);
    });

    for (final size in [minWindowSize, const Size(900, 600), const Size(2000, 1100)]) {
      testWidgets('fits a ${size.width.toInt()}×${size.height.toInt()} window', (t) async {
        await pumpDesktop(t, '/podcast/pc0', size: size);
        expect(find.byType(PodcastScreen), findsOneWidget);
        expect(find.text('The Listening Room'), findsWidgets);
        expect(t.takeException(), isNull);
      });
    }
  });

  group('Radio', () {
    testWidgets('stations are cards side by side; a click plays one', (t) async {
      await pumpDesktop(t, '/radio', playing: false);
      expect(find.byType(RowCard), findsNWidgets(3));
      final a = t.getRect(find.byType(RowCard).at(0)), b = t.getRect(find.byType(RowCard).at(1));
      expect(a.top, b.top);
      expect(b.left, greaterThan(a.right));
      // "https://" isn't part of what the station is called
      expect(find.textContaining('https://'), findsNothing);
      expect(find.descendant(of: find.byType(RowCard), matching: find.byTooltip('More')), findsNWidgets(3));
      expect(t.takeException(), isNull);
    });

    testWidgets('fits the smallest window, one card a row beside the open sidebar', (t) async {
      await pumpDesktop(t, '/radio', size: minWindowSize);
      await t.tap(find.byTooltip('Open the sidebar (Ctrl+B)')); // (a small window shows it folded)
      await settle(t);
      expect(find.byType(RowCard), findsNWidgets(3));
      final a = t.getRect(find.byType(RowCard).at(0)), b = t.getRect(find.byType(RowCard).at(1));
      expect(b.top, greaterThan(a.top));
      expect(t.takeException(), isNull);
    });
  });

  testWidgets('Folders are cards side by side, and a click opens one', (t) async {
    await pumpDesktop(t, '/folders');
    final cards = find.byType(RowCard);
    expect(cards, findsWidgets);
    final a = t.getRect(cards.at(0)), b = t.getRect(cards.at(1));
    expect(a.top, b.top);
    expect(b.left, greaterThan(a.right));
    await t.tap(find.descendant(of: cards, matching: find.text('Marisol Vega')));
    await settle(t);
    // the folder's own page, named after it
    expect(
      find.byWidgetPredicate((w) => w is FoldersScreen && w.title == 'Marisol Vega', skipOffstage: false),
      findsOneWidget,
    );
    expect(t.takeException(), isNull);
  });

  group('Appearance', () {
    testWidgets('draws each look as a window and leaves out the phone\'s player bar and tabs', (t) async {
      await pumpDesktop(t, '/appearance', size: const Size(1600, 900));
      final drawing = t.getSize(find.byType(LookPreview).first);
      expect(drawing.width, greaterThan(drawing.height));
      final page = find.descendant(
        of: find.byType(AppearanceScreen),
        matching: find.byWidgetPredicate((w) => w is Scrollable && w.axisDirection == AxisDirection.down),
      );
      await t.scrollUntilVisible(find.text('Blurred artwork behind'), 300, scrollable: page);
      await settle(t);
      expect(find.text('Player bar'), findsNothing);
      expect(find.text('Tab names'), findsNothing);
      expect(find.textContaining('phone', findRichText: true), findsNothing);
      expect(t.takeException(), isNull);
    });

    testWidgets('fits the smallest window', (t) async {
      await pumpDesktop(t, '/appearance', size: minWindowSize);
      expect(find.byType(LookPreview), findsWidgets);
      expect(t.takeException(), isNull);
    });
  });
}
