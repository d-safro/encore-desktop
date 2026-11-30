// Small things that made the desktop look unfinished.
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:encore/desktop/shell.dart';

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
}
