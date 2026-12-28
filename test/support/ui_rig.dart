// The real desktop window (shell, router, screens) with a pretend server and a pretend player, for widget tests
// of the desktop UI. Nothing touches the network, real settings, the queue or a server.
import 'dart:convert';
import 'dart:io';

import 'package:audio_service/audio_service.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:encore_core/app.dart';
import 'package:encore_core/core/settings.dart';
import 'package:encore_core/data/account.dart';
import 'package:encore_core/data/artist_extra.dart';
import 'package:encore_core/data/audiobooks.dart';
import 'package:encore_core/data/db.dart';
import 'package:encore_core/data/follows.dart';
import 'package:encore_core/data/library.dart';
import 'package:encore_core/data/local_files.dart';
import 'package:encore_core/data/models.dart';
import 'package:encore_core/data/online_art.dart';
import 'package:encore_core/data/shows.dart';
import 'package:encore_core/data/subsonic.dart';
import 'package:encore_core/playback/handler.dart';
import 'package:encore_core/ui/screens/player.dart';

import 'fake_server.dart';

export 'fake_server.dart' show serverMode;

import 'package:encore_core/core/host.dart';
import 'package:encore/desktop/host.dart';

const _creds = Credentials('https://music.example.test', 'demo', 'demo');

class _Account extends AccountNotifier {
  @override
  Future<Credentials?> build() async => _creds;

  // a switch is noted and the account changes; the library, downloads and queue stay the rig's
  @override
  Future<void> switchTo(SavedAccount a, {Future<void> Function()? beforeSwitch}) async {
    switchesAsked.add(a.user);
    await beforeSwitch?.call();
    state = AsyncData(a.creds);
  }
}

/// Signed in to a pretend Audiobookshelf, or not (never the real secure storage).
class _Abs extends AbsAccountNotifier {
  _Abs(this.signedIn);
  final bool signedIn;
  @override
  AbsAccount? build() => signedIn ? const AbsAccount('https://books.example.test', 'token', user: 'demo') : null;
}

const _book = Book(id: 'b1', title: 'A Pretend Book', author: 'Someone', duration: 3600);
/// The accounts the switcher was asked to switch to (usernames; cleared by each pumpDesktop).
final switchesAsked = <String>[];

/// The pretend password store (the real keyring is never touched): what pumpDesktop's [accounts] saved.
final keyringStore = <String, String>{};

class _Downloads extends DownloadsNotifier {
  @override
  DownloadsState build() => const DownloadsState();
}

class _Releases extends ReleasesNotifier {
  @override
  List<Release> build() => [
    for (var i = 0; i < 3; i++)
      Release(artistId: 'ar$i', artist: 'Artist $i', title: 'Release $i', date: '2026-11-${10 + i}'),
  ];
}

class _Local extends LocalLibraryNotifier {
  @override
  LocalLibrary build() => LocalLibrary(
    loaded: true,
    tracks: [
      for (var i = 0; i < 4; i++)
        LocalTrack(uri: '/music/t$i.flac', title: 'Local $i', artist: i.isEven ? 'Band' : '', duration: 100 + i),
    ],
  );
}

/// A player that says it's playing a queue, without any sound.
class _Handler extends EncoreAudioHandler {
  _Handler(super.container, this.fake);
  final List<Song> fake;
  @override
  Song? get currentSong => fake.isEmpty ? null : fake.first;
  @override
  List<Song> get songs => fake;
  @override
  Future<void> skipBy(Duration by) async => skipsAsked.add(by);
  @override
  Future<void> play() async => keysDid.add('play');
  @override
  Future<void> skipToNext() async => keysDid.add('next');

  // a song radio: the queue stays, and says it's that song's radio (or the server has no songs like it)
  @override
  Future<bool> songRadio(Song seed) async {
    radiosAsked.add(seed.id);
    if (!radioFindsSongs) return false;
    radioSeed = seed;
    queue.add([...queue.value]); // (a new list, as the real player sends: the same one is no news)
    return true;
  }

  @override
  Future<void> leaveServer() async {}
  @override
  Future<void> enterServer() async {}

  void announce() {
    if (fake.isEmpty) return;
    MediaItem item(Song s) => MediaItem(id: s.id, title: s.title, artist: s.artist, duration: const Duration(minutes: 3));
    queue.add([for (final s in fake) item(s)]);
    mediaItem.add(item(fake.first));
    playbackState.add(PlaybackState(processingState: AudioProcessingState.ready, queueIndex: 0));
  }
}

/// The skips back / forward the pretend player was asked for (cleared by each pumpDesktop).
final skipsAsked = <Duration>[];

/// What else the pretend player was told to do: 'play', 'next' (cleared by each pumpDesktop).
final keysDid = <String>[];

/// The songs the pretend player was asked to start a radio from (cleared by each pumpDesktop), and whether the
/// server has songs like them (set back to true by each pumpDesktop).
final radiosAsked = <String>[];
var radioFindsSongs = true;

bool _ready = false;

/// Once per test file (setUpAll): a database and the plugins the screens ask for.
Future<void> setUpRig() async {
  encoreHost = const DesktopHost(); // the desktop window, layout and menus (encore_core alone has none)
  if (_ready) return;
  _ready = true;
  // the app's typeface, so text has its real size (the test font's is different and overflows the player bar)
  final inter = FontLoader('Inter')
    ..addFont(Future.value(ByteData.view(File('assets/fonts/Inter.ttf').readAsBytesSync().buffer)));
  await inter.load();
  final tmp = await Directory.systemTemp.createTemp('encore-ui-test');
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
    const MethodChannel('plugins.flutter.io/path_provider'),
    (call) async => tmp.path,
  );
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
    const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
    (call) async {
      final args = (call.arguments as Map?) ?? const {};
      final key = args['key'] as String?;
      switch (call.method) {
        case 'read':
          return keyringStore[key];
        case 'write':
          keyringStore[key!] = args['value'] as String;
        case 'delete':
          keyringStore.remove(key);
        case 'deleteAll':
          keyringStore.clear();
        case 'readAll':
          return keyringStore;
        case 'containsKey':
          return keyringStore.containsKey(key);
      }
      return null;
    },
  );
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfiNoIsolate;
  await databaseFactory.setDatabasesPath(tmp.path);
  libraryDb = await LibraryDb.open(file: 'ui-test.db');
}

/// Shows the desktop window at [path] (signed in, a song playing) and waits for the page to load.
/// [theme]: 'dark' or 'light'. Returns the router, to go elsewhere.
Future<GoRouter> pumpDesktop(
  WidgetTester t,
  String path, {
  Size size = const Size(1280, 800),
  String theme = 'dark',
  String server = 'normal',
  bool playing = true,
  Map<String, Object> extraPrefs = const {},
  bool audiobooks = false, // signed in to Audiobookshelf (a pretend one with one book)
  List<(String server, String user)> accounts = const [],
  ({String displayName, String avatar})? profile,
}) async {
  // the accounts saved here: demo on the rig's server (in use), and [accounts] after it
  keyringStore
    ..clear()
    ..addAll({
      'server': _creds.base,
      'user': _creds.username,
      'pass': _creds.password,
      'accounts': jsonEncode([
        {'server': _creds.base, 'user': _creds.username, 'pass': _creds.password, 'db': 'encore.db'},
        for (final (server, user) in accounts) {'server': server, 'user': user, 'pass': 'pw-$user', 'db': 'encore-$user.db'},
      ]),
    });
  switchesAsked.clear();
  serverProfile = profile;
  SharedPreferences.setMockInitialValues({
    'connectDevices': false,
    'settings': jsonEncode({...const Settings().toJson(), 'appTheme': theme}),
    ...extraPrefs,
  });
  prefs = await SharedPreferences.getInstance();
  skipsAsked.clear();
  keysDid.clear();
  radiosAsked.clear();
  radioFindsSongs = true;
  serverMode = server;
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  final container = ProviderContainer(
    overrides: [
      accountProvider.overrideWith(_Account.new),
      absAccountProvider.overrideWith(() => _Abs(audiobooks)),
      booksProvider.overrideWith((ref) async => audiobooks ? const [_book] : const <Book>[]),
      bookProvider.overrideWith((ref, id) async => _book),
      clientProvider.overrideWithValue(SubsonicClient(_creds, httpClient: fakeServer())),
      offlineProvider.overrideWithValue(false),
      downloadsProvider.overrideWith(_Downloads.new),
      releasesProvider.overrideWith(_Releases.new),
      localLibraryProvider.overrideWith(_Local.new),
      onlineArtProvider.overrideWith((ref, k) async => null),
      artSchemeProvider.overrideWith((ref, k) async => null),
      artistExtraProvider.overrideWith((ref, k) async => const ArtistExtra()),
      artistWikiProvider.overrideWith((ref, k) async => ('', '')),
      artistShowsProvider.overrideWith((ref, k) async => const <Show>[]),
      followedShowsProvider.overrideWith((ref) => Stream.value((const <Show>[], true))),
    ],
  );
  addTearDown(container.dispose);
  final h = _Handler(container, playing ? [for (var k = 0; k < 6; k++) Song.fromJson(songJson(k, k % 4))] : const []);
  audioHandler = h;
  h.announce();
  final router = container.read(routerProvider);
  final settings = container.read(settingsProvider);
  ThemeData themed(Brightness b) =>
      encoreTheme(ColorScheme.fromSeed(seedColor: Color(settings.accentColor), brightness: b), settings);
  await t.pumpWidget(UncontrolledProviderScope(
    container: container,
    child: MaterialApp.router(
      themeMode: theme == 'light' ? ThemeMode.light : ThemeMode.dark,
      theme: themed(Brightness.light),
      darkTheme: themed(Brightness.dark),
      routerConfig: router,
      builder: (ctx, child) => MediaQuery(
        data: MediaQuery.of(ctx).copyWith(disableAnimations: true),
        child: child!,
      ),
    ),
  ));
  await t.pump();
  if (path.startsWith('/library') || path.startsWith('/search')) {
    router.go(path);
  } else if (path != '/home') {
    router.push(path);
  }
  await settle(t);
  // let go of the window and its timers when the test ends
  addTearDown(() async {
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(minutes: 5));
  });
  return router;
}

/// Lets requests answer and the page build (fake time; animations are off).
Future<void> settle(WidgetTester t) async {
  for (var i = 0; i < 10; i++) {
    await t.pump(const Duration(milliseconds: 120));
  }
}

/// A mouse pointer resting on [f].
Future<void> hover(WidgetTester t, Finder f) async {
  final g = await t.createGesture(kind: PointerDeviceKind.mouse);
  await g.addPointer(location: Offset.zero);
  addTearDown(g.removePointer);
  await g.moveTo(t.getCenter(f));
  await t.pump();
}
