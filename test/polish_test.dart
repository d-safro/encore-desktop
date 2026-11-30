// Small things that made the desktop look unfinished.
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:encore/desktop/shell.dart';
import 'package:encore_core/ui/widgets.dart';

import 'support/ui_rig.dart';

SideItem _side(String label) => [...sideSections, ...sideLibrary].firstWhere((i) => i.label == label);

void main() {
  setUpAll(setUpRig);

  test('the sidebar shows where you are: a podcast is under Podcasts, Home\'s album lists under Albums', () {
    expect(_side('Podcasts').shows('/podcast/pc0'), isTrue);
    expect(_side('Podcasts').shows('/podcasts/add'), isTrue);
    expect(_side('Albums').shows('/albums/newest?title=New'), isTrue);
    expect(_side('Songs').shows('/library?tab=4'), isTrue);
    expect(_side('Playlists').shows('/library?tab=4'), isFalse);
  });

  testWidgets('a Library tab goes in the address, so the sidebar follows it (not Playlists on every tab)', (t) async {
    final router = await pumpDesktop(t, '/library');
    await t.tap(find.descendant(of: find.byType(TabBar), matching: find.text('Songs')));
    await settle(t);
    expect(router.routeInformationProvider.value.uri.toString(), '/library?tab=4');
  });

  testWidgets('the player bar\'s position and volume: one plain track, no end dot, visible in the light theme', (t) async {
    await pumpDesktop(t, '/home', theme: 'light');
    for (final s in find.byType(Slider).evaluate()) {
      final theme = SliderTheme.of(s);
      expect(theme.trackShape, isA<RoundedRectSliderTrackShape>());
      expect(theme.inactiveTrackColor!.a, greaterThan(0.1));
    }
    expect(find.byType(Slider), findsAtLeastNWidgets(2));
  });
  testWidgets('a song row\'s hover is a rounded row set in from the page\'s edges', (t) async {
    await pumpDesktop(t, '/album/al2');
    final row = find.byType(SongTile).first;
    final ink = find.descendant(of: row, matching: find.byType(InkWell)).first;
    expect(t.widget<InkWell>(ink).borderRadius, isNotNull);
    expect(t.getTopLeft(ink).dx - t.getTopLeft(row).dx, 8);
    expect(t.getTopRight(row).dx - t.getTopRight(ink).dx, 8);
  });

  testWidgets('Settings: the index beside the page marks the section you\'re reading', (t) async {
    await pumpDesktop(t, '/settings', size: const Size(1600, 1000));
    FontWeight? weight(String name) => t
        .widget<Text>(find.descendant(of: find.byType(InkWell), matching: find.text(name)).first)
        .style
        ?.fontWeight;
    expect(weight('Server'), FontWeight.w600);
    await t.dragFrom(const Offset(1000, 600), const Offset(0, -1500));
    await settle(t);
    expect(weight('Server'), isNot(FontWeight.w600));
    expect(weight('Repertoire · Your mixes'), FontWeight.w600);
  });

  testWidgets('a genre: how many albums and songs, beside its play buttons (the row was empty on the left)', (t) async {
    await pumpDesktop(t, '/genre/Rock');
    final counts = find.textContaining(RegExp(r'^\d+ albums? · \d+ songs?$'));
    expect(counts, findsOneWidget);
    expect(find.ancestor(of: counts, matching: find.byType(PlayButtons)), findsOneWidget);
  });

  testWidgets('the full-window queue: its buttons in the column with the songs, not at the window\'s far edge', (t) async {
    await pumpDesktop(t, '/queue');
    expect(find.descendant(of: find.byType(AppBar), matching: find.byTooltip('Clear')), findsNothing);
    expect(find.byTooltip('Clear'), findsOneWidget);
    expect(t.getCenter(find.byTooltip('Clear')).dx, lessThan(1300));
  });
}
