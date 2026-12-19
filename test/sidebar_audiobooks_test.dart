// Audiobooks in the sidebar, under Podcasts: Home's row and this are the ways to your books (Settings ›
// Audiobooks only signs in and out). Shown only when signed in to Audiobookshelf; folded, it's an icon named
// in a tooltip.
import 'dart:io';
import 'dart:typed_data' show ByteData;
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart' show FontLoader;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:encore/desktop/desktop.dart' show minWindowSize;
import 'package:encore/desktop/shell.dart';

import 'support/ui_rig.dart';

/// The sidebar's Audiobooks row (open: its name; folded: its tooltip), left of the page.
Finder _row({bool folded = false}) => find.byElementPredicate((e) {
  final w = e.widget;
  final mine = folded ? (w is Tooltip && w.message == 'Audiobooks') : (w is Text && w.data == 'Audiobooks');
  if (!mine) return false;
  final box = e.renderObject;
  return box is RenderBox && box.localToGlobal(Offset.zero).dx < 8 + (folded ? sidebarRail : sidebarMin);
});

/// Whether the sidebar's Audiobooks row is drawn as the page you're on.
bool _highlighted(WidgetTester t, {bool folded = false}) {
  final m = t.widget<Material>(find.ancestor(of: _row(folded: folded), matching: find.byType(Material)).first);
  return m.color != Colors.transparent;
}

Future<void> _shot(WidgetTester t, String name) async {
  final dir = Platform.environment['ENCORE_SHOTS'];
  if (dir == null) return;
  final boundary = t.renderObject<RenderRepaintBoundary>(find.byType(RepaintBoundary).first);
  await t.runAsync(() async {
    final image = await boundary.toImage();
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    await File('$dir/$name.png').writeAsBytes(bytes!.buffer.asUint8List());
  });
}

void main() {
  setUpAll(() async {
    await setUpRig();
    // screenshots only: real icons instead of the test font's boxes
    final icons = File('${Platform.environment['FLUTTER_ROOT'] ?? ''}/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf');
    if (Platform.environment['ENCORE_SHOTS'] != null && icons.existsSync()) {
      await (FontLoader('MaterialIcons')..addFont(Future.value(ByteData.view(icons.readAsBytesSync().buffer)))).load();
    }
  });

  testWidgets('not signed in to Audiobookshelf: no Audiobooks in the sidebar', (t) async {
    await pumpDesktop(t, '/home');
    expect(find.text('Podcasts'), findsWidgets);
    expect(_row(), findsNothing);
  });

  testWidgets('signed in: Audiobooks right under Podcasts, a click opens your books', (t) async {
    final r = await pumpDesktop(t, '/home', audiobooks: true);
    expect(_row(), findsOneWidget);
    final podcasts = find.byElementPredicate((e) => e.widget is Text && (e.widget as Text).data == 'Podcasts').first;
    expect(t.getTopLeft(_row()).dy, greaterThan(t.getTopLeft(podcasts).dy));
    expect(t.getTopLeft(_row()).dy - t.getTopLeft(podcasts).dy, lessThan(60)); // the next row
    expect(_highlighted(t), isFalse);
    await t.tap(_row());
    await settle(t);
    expect(r.state.uri.path, '/audiobooks');
    expect(_highlighted(t), isTrue);
    await _shot(t, 'sidebar-dark');
  });

  testWidgets("a book's page keeps Audiobooks highlighted", (t) async {
    await pumpDesktop(t, '/audiobook/b1', audiobooks: true);
    expect(_highlighted(t), isTrue);
    expect(sideAudiobooks.shows('/audiobook/b1'), isTrue);
    expect(sideAudiobooks.shows('/audiobooks'), isTrue);
    expect(sideAudiobooks.shows('/library?tab=1'), isFalse);
    expect(sideAudiobooks.shows('/podcast/1'), isFalse);
  });

  testWidgets('light theme', (t) async {
    await pumpDesktop(t, '/audiobooks', audiobooks: true, theme: 'light');
    expect(_highlighted(t), isTrue);
    await _shot(t, 'sidebar-light');
  });

  testWidgets('folded sidebar (Ctrl+B): an icon named in a hover hint, highlighted on a book', (t) async {
    final r = await pumpDesktop(t, '/audiobook/b1', audiobooks: true, extraPrefs: {'sidebarCollapsed': true});
    expect(_row(), findsNothing);
    expect(_row(folded: true), findsOneWidget);
    expect(_highlighted(t, folded: true), isTrue);
    await hover(t, _row(folded: true));
    await t.pump(const Duration(seconds: 1));
    expect(find.text('Audiobooks'), findsOneWidget); // the hint
    await _shot(t, 'sidebar-folded');
    await t.tap(_row(folded: true));
    await settle(t);
    expect(r.state.uri.path, '/audiobooks');
  });

  testWidgets('fits the narrowest window', (t) async {
    await pumpDesktop(t, '/audiobooks', audiobooks: true, size: minWindowSize);
    expect(_row(), findsOneWidget);
    expect(t.takeException(), isNull);
  });
}
