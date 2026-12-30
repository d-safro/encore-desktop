import 'dart:io';

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';

import 'package:encore/desktop/drag.dart';
import 'package:encore_core/data/account.dart' show clientProvider;
import 'package:encore_core/data/local_files.dart';
import 'package:encore_core/data/models.dart';
import 'package:encore_core/data/subsonic.dart';
import 'package:encore_core/ui/widgets.dart' show SongTile;

import 'support/ui_rig.dart';

// Songs dropped on a playlist or on Liked songs: files that are only on this computer never go to the server, and
// the message says what really happened.

final _local = const LocalTrack(uri: '/m/mine.flac', title: 'Mine').toSong();
Song _song(String id, String title) => Song.fromJson({'id': id, 'title': title});

String _toasts(WidgetTester t) => [
  for (final w in t.widgetList<Text>(find.descendant(of: find.byType(SnackBar), matching: find.byType(Text)))) w.data,
].join(' | ');

/// A page to drop on, with a server that can't be reached for the ids in [down]. Returns the requests it got.
Future<(List<Uri>, WidgetRef, BuildContext)> _rig(WidgetTester t, {Set<String> down = const {}}) async {
  await pumpDesktop(t, '/home');
  final asked = <Uri>[];
  final client = SubsonicClient(
    const Credentials('https://music.example.test', 'demo', 'demo'),
    httpClient: MockClient((r) async {
      asked.add(r.url);
      if (down.contains(r.url.queryParameters['id'])) throw const SocketException('no route');
      return http.Response('{"subsonic-response":{"status":"ok","version":"1.16.1"}}', 200);
    }),
  );
  late WidgetRef ref;
  late BuildContext ctx;
  await t.pumpWidget(ProviderScope(
    overrides: [clientProvider.overrideWithValue(client)],
    child: MaterialApp(home: Scaffold(body: Consumer(builder: (c, r, _) {
      ref = r;
      ctx = c;
      return const SizedBox();
    }))),
  ));
  asked.clear();
  return (asked, ref, ctx);
}

void main() {
  setUpAll(setUpRig);

  testWidgets('a file on this computer dragged onto a playlist in the sidebar: it says why not', (t) async {
    await pumpDesktop(t, '/local');
    expect(find.widgetWithText(SongTile, 'Local 0'), findsOneWidget);
    final to = find.ancestor(of: find.text('Deep Focus'), matching: find.byType(SongDropTarget));
    final g = await t.startGesture(t.getCenter(find.text('Local 0')), kind: PointerDeviceKind.mouse);
    await t.pump();
    await g.moveBy(const Offset(0, 30));
    await t.pump();
    await g.moveTo(t.getCenter(to.first));
    await t.pump();
    await g.up();
    await settle(t);
    expect(_toasts(t), "A file on this computer can't be added to a playlist on your server");
  });

  testWidgets('a mix dropped on a playlist: only the server\'s songs are added', (t) async {
    final (asked, ref, ctx) = await _rig(t);
    await dropOnPlaylist(ctx, ref, 'pl1', 'Road', [_local, _song('s1', 'One')]);
    await settle(t);
    final sent = asked.firstWhere((u) => u.path.contains('updatePlaylist'));
    expect(sent.queryParametersAll['songIdToAdd'], ['s1']);
    expect(_toasts(t), "Added One to Road (files on this computer can't be added)");
  });

  testWidgets('dropped on Liked songs: "Liked" only for what was liked', (t) async {
    final (asked, ref, ctx) = await _rig(t, down: {'s2'});
    await dropOnLiked(ctx, ref, [_local]);
    await settle(t);
    expect(asked.where((u) => u.path.contains('star')), isEmpty);
    expect(_toasts(t), "A file on this computer can't be liked on your server");
    await dropOnLiked(ctx, ref, [_song('s2', 'Two')]);
    await settle(t);
    expect(_toasts(t), startsWith("Couldn't"));
    await t.pump(const Duration(seconds: 5)); // (that message goes)
    await settle(t);
    await dropOnLiked(ctx, ref, [_song('s1', 'One'), _song('s2', 'Two')]);
    await settle(t);
    expect(_toasts(t), 'Liked One, but not Two');
  });
}
