import 'package:encore_core/data/local_files.dart' show localSource;
import 'local_folders.dart';
import 'dart:async';
import 'dart:io';

import 'package:audio_service/audio_service.dart';
import 'package:audio_service_mpris/audio_service_mpris.dart';
import 'package:dbus/dbus.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter/foundation.dart' show listEquals, visibleForTesting;
import 'package:flutter/material.dart' show Offset, Rect, Size, debugPrint;
import 'package:flutter/services.dart' show MethodChannel;
import 'package:just_audio_mpv/just_audio_mpv.dart';
import 'package:logging/logging.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:screen_retriever/screen_retriever.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:tray_manager/tray_manager.dart';
import 'package:window_manager/window_manager.dart';

import 'package:encore_core/core/settings.dart';
import 'package:encore_core/data/accounts.dart' show AccountEntry, accountsProvider;
import 'package:encore_core/playback/quiet_handler.dart' show anonymousItem;
import 'package:flutter_riverpod/flutter_riverpod.dart' show ProviderContainer;
import 'account_menu.dart';
import 'package:encore_core/data/episode_alerts.dart' show notifications;
import 'package:encore_core/playback/handler.dart';

/// The desktop app's pieces that the phone doesn't have: mpv for sound, SQLite through FFI, the system's
/// media controls (MPRIS on Linux, Windows' media flyout on Windows), the window (size remembered, close to
/// the tray) and the tray icon.

/// Song addresses carry the login (Subsonic token and salt): never write those to a log.
String scrubLogin(String text) =>
    text.replaceAllMapped(RegExp(r'([?&](?:u|t|s|p|apiKey)=)[^&\s]*'), (m) => '${m[1]}…');

/// Encore's MPRIS name: `org.mpris.MediaPlayer2.encore.instance<pid>` (audio_service_mpris adds the instance; in
/// the Flatpak the pid is the sandbox's, so tools/flatpak/dev.safro.encore.yml allows the whole family).
const mprisName = 'encore';

/// Before anything opens a database or a player (main() calls this first).
Future<void> initDesktopPlatform() async {
  localSource = DesktopFolderSource(); // music in the folders you pick (Settings > Music on this computer)
  // mpv's warnings and errors (a song that won't open, a filter it refuses) go to the log
  Logger.root.level = Level.INFO;
  Logger.root.onRecord.listen((r) => debugPrint('Encore ${r.loggerName}: ${scrubLogin(r.message)}'));
  JustAudioMpv.ensureInitialized();
  JustAudioMpv.onUntrusted = (host) => serverTrouble.value = untrustedMessage(host);
  // sqflite through FFI, with the databases in ~/.local/share/dev.safro.encore (not the current folder)
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;
  final dir = await getApplicationSupportDirectory();
  await databaseFactory.setDatabasesPath(p.join(dir.path, 'databases'));
  // Windows: packages/audio_service_smtc registers itself and needs nothing here
  if (!Platform.isLinux) return;
  // Plasma's media controls, lock screen, media keys and KDE Connect talk to Encore through MPRIS
  AudioServiceMpris.init(
    dBusName: mprisName,
    identity: 'Encore',
    desktopEntry: 'dev.safro.encore',
    canControl: true,
    canPlay: true,
    canPause: true,
    canGoNext: true,
    canGoPrevious: true,
    minimumRate: 0.5,
    maximumRate: 2.0,
    supportedUriSchemes: const ['http', 'https', 'file'],
    onRaiseRequest: () => showWindow(),
    onQuitRequest: () => quitApp(),
  );
}

/// Why nothing plays from [host] (a strip over the player bar): its certificate isn't one this computer trusts.
String untrustedMessage(String host) =>
    'Nothing is played from $host: this computer doesn\'t trust its security certificate, so it could be someone '
    'else\'s. If you made the certificate yourself, add it to the ones this computer trusts, then start Encore again.';

// ── The window ──

/// Close (the window's ×) keeps Encore playing in the tray; Quit in the tray menu ends it.
bool get closeToTray => prefs.getBool('closeToTray') ?? true;
Future<void> setCloseToTray(bool v) => prefs.setBool('closeToTray', v);

/// Windows' ways with a window rather than Linux's (a test sets it).
@visibleForTesting
bool windowsWindow = Platform.isWindows;

class _WindowEvents with WindowListener {
  Timer? _save;

  @override
  void onWindowClose() async {
    // no tray icon to come back from: closing quits, as if the setting were off (the setting is kept)
    if (closeToTray && await trayShown()) {
      await windowManager.hide();
      // the first time: say where it went, so music going on isn't a mystery
      if (prefs.getBool('trayHintShown') != true) {
        await prefs.setBool('trayHintShown', true);
        try {
          await notifications.show(
            id: 7001,
            title: 'Encore is still running',
            body: 'It keeps playing in the system tray. Quit from the tray icon, or turn this off in Settings › Desktop.',
            notificationDetails: desktopNotification,
          );
        } catch (_) {}
      }
    } else {
      await quitApp();
    }
  }

  // size and place remembered (a moment after the last change)
  void _remember() {
    _save?.cancel();
    _save = Timer(const Duration(milliseconds: 600), () async {
      // Linux sends its events for a window still hidden in the tray too, and for one made full screen
      if (!windowsWindow && (!await windowManager.isVisible() || await windowManager.isFullScreen())) return;
      if (await windowManager.isMaximized()) {
        await prefs.setBool('windowMaximized', true);
        return;
      }
      final b = await windowManager.getBounds();
      await prefs.setBool('windowMaximized', false);
      await prefs.setString('windowBounds', '${b.left},${b.top},${b.width},${b.height}');
      if (!windowsWindow) return;
      final px = await _pixels();
      await prefs.setString('windowPixels', '${px.left},${px.top},${px.width},${px.height}');
    });
  }

  // Linux says "resize" and "move" at every step, and never that it's done; Windows says so at the end
  @override
  void onWindowResize() => _remember();
  @override
  void onWindowMove() => _remember();
  @override
  void onWindowResized() => _remember();
  @override
  void onWindowMoved() => _remember();
  @override
  void onWindowMaximize() => _remember();
  @override
  void onWindowUnmaximize() => _remember();

  // shown by a second start of Encore (windows/runner/main.cpp), not by showWindow
  @override
  void onWindowFocus() async {
    _justLeft?.cancel();
    if (_maximizeWhenShown && await windowManager.isVisible()) await _maximizeNow();
  }

  @override
  void onWindowBlur() {
    _justLeft?.cancel();
    _justLeft = Timer(const Duration(milliseconds: 600), () {});
  }
}

/// The saved window place, or null the first time. Sizes smaller than the minimum are ignored.
Rect? savedBounds(String? s) {
  final v = (s ?? '').split(',').map(double.tryParse).toList();
  if (v.length != 4 || v.any((x) => x == null)) return null;
  if (v[2]! < 600 || v[3]! < 400) return null;
  return Rect.fromLTWH(v[0]!, v[1]!, v[2]!, v[3]!);
}

const minWindowSize = Size(760, 520);

/// Windows' screens can each have their own scale. window_manager gives and takes a window's place divided by the
/// scale of the screen it's on right then, so a place saved on one screen and set from another came out somewhere
/// else. In pixels there is one desktop: asked for with a scale of 1, that is what the package gives and takes.
const _window = MethodChannel('window_manager');

Future<Rect> _pixels() async {
  final b = (await _window.invokeMapMethod<String, double>('getBounds', {'devicePixelRatio': 1.0}))!;
  return Rect.fromLTWH(b['x']!, b['y']!, b['width']!, b['height']!);
}

Future<void> _placeInPixels(Rect r) async {
  // its place first: Windows scales a window that comes to a screen with another scale, so its size (and the
  // smallest it may be) counts only once it's there
  final at = {'devicePixelRatio': 1.0, 'x': r.left, 'y': r.top};
  await _window.invokeMethod('setBounds', at);
  await _window.invokeMethod('setBounds', {...at, 'width': r.width, 'height': r.height});
}

/// Windows: where the window goes, in pixels, or null when that's on none of these screens any more. [bounds] is
/// what earlier versions saved, divided by the scale of a screen they didn't say: it's the first one on which
/// the window then lies.
Rect? placeInPixels(String? pixels, String? bounds, List<({Rect area, double scale})> screens) {
  final px = savedBounds(pixels);
  if (px != null) return screens.isEmpty || onSomeScreen(px, [for (final s in screens) s.area]) ? px : null;
  final old = savedBounds(bounds);
  if (old == null) return null;
  for (final (:area, :scale) in screens) {
    final r = old.topLeft * scale & old.size * scale;
    if (onSomeScreen(r, [area])) return r;
  }
  return null;
}

/// Whether enough of the window (a strip along its top, where you grab it) is on one of these screens.
/// A window saved on a screen that's since been unplugged isn't.
bool onSomeScreen(Rect window, List<Rect> screens) {
  final grip = Rect.fromLTWH(window.left, window.top, window.width, 40);
  return screens.any((d) {
    final i = d.intersect(grip);
    return i.width >= 100 && i.height >= 20;
  });
}

/// The screens (the parts not under the taskbar), as the window's place is kept: on Windows in pixels, where
/// each comes divided by its own scale.
Future<List<({Rect area, double scale})>> _screens() async {
  try {
    return [
      for (final d in await screenRetriever.getAllDisplays())
        if (windowsWindow ? (d.scaleFactor ?? 1).toDouble() : 1.0 case final f)
          (area: (d.visiblePosition ?? Offset.zero) * f & (d.visibleSize ?? d.size) * f, scale: f),
    ];
  } catch (_) {
    return const [];
  }
}

Future<void> initWindow() async {
  await windowManager.ensureInitialized();
  Rect? bounds;
  // the saved place is used only if it's still on a screen (no screens found: it's kept)
  if (windowsWindow) {
    bounds = placeInPixels(prefs.getString('windowPixels'), prefs.getString('windowBounds'), await _screens());
  } else {
    bounds = savedBounds(prefs.getString('windowBounds'));
    if (bounds != null && !Platform.environment.containsKey('WAYLAND_DISPLAY')) {
      final screens = await _screens();
      if (screens.isNotEmpty && !onSomeScreen(bounds, [for (final s in screens) s.area])) bounds = null;
    }
  }
  await windowManager.waitUntilReadyToShow(
    WindowOptions(
      title: 'Encore',
      size: windowsWindow && bounds != null ? null : bounds?.size ?? const Size(1280, 820),
      minimumSize: minWindowSize,
      center: bounds == null,
    ),
    () async {
      if (bounds != null && windowsWindow) {
        await _placeInPixels(bounds);
        // Wayland doesn't let apps place their own windows; KWin puts it back where it was itself
      } else if (bounds != null && !Platform.environment.containsKey('WAYLAND_DISPLAY')) {
        await windowManager.setPosition(bounds.topLeft);
      }
      if (prefs.getBool('windowMaximized') == true) {
        // Windows shows a window it maximizes: one started in the tray waits until it's opened
        if (_startHidden && windowsWindow) {
          _maximizeWhenShown = true;
        } else {
          await windowManager.maximize();
        }
      }
      // started hidden (autostart with --hidden): only the tray icon, if there is one
      if (!_startHidden) {
        await windowManager.show();
        await windowManager.focus();
      } else {
        unawaited(_showIfNoTray());
      }
    },
  );
  await windowManager.setPreventClose(true);
  windowManager.addListener(_WindowEvents());
}

bool _startHidden = false;

/// Started hidden: the window comes up after all if no tray shows up (the desktop's tray can take a moment
/// at login), else Encore would run with no way to reach it.
Future<void> _showIfNoTray() async {
  for (var i = 0; i < 15; i++) {
    await Future.delayed(const Duration(seconds: 1));
    if (_trayStarted && await trayShown()) return;
  }
  await showWindow();
}

/// Command-line options: --hidden starts in the tray.
void readArgs(List<String> args) => _startHidden = args.contains('--hidden');

/// Started in the tray, with no window: nobody is looking, so there's no startup animation (see DesktopHost).
bool get startedHidden => _startHidden;

/// Windows, started in the tray: the window was maximized last time, and is again when it's first shown.
bool _maximizeWhenShown = false;
Future<void> _maximizeNow() async {
  if (!_maximizeWhenShown) return;
  _maximizeWhenShown = false;
  await windowManager.maximize();
}

Future<void> showWindow() async {
  await _maximizeNow();
  if (await windowManager.isMinimized()) await windowManager.restore();
  await windowManager.show();
  await windowManager.focus();
}

/// Runs for a moment after the window stopped being the one in front.
Timer? _justLeft;

/// A click on the tray icon (Windows; Linux' tray library opens the menu instead and doesn't say so). The click
/// itself makes the taskbar the window in front, before this is called: one in front until just now was still
/// in front for whoever clicked.
Future<void> toggleWindow() async {
  final inFront = (_justLeft?.isActive ?? false) || await windowManager.isFocused();
  if (inFront && await windowManager.isVisible() && !await windowManager.isMinimized()) {
    await windowManager.hide();
  } else {
    await showWindow();
  }
}

/// Set by the app, before quitting: what anonymous mode downloaded is deleted, and your other devices hear goodbye.
Future<void> Function()? beforeQuit;

/// Saves the queue and where you are, then ends the app.
Future<void> quitApp() async {
  try {
    await (beforeQuit?.call() ?? Future.value()).timeout(const Duration(seconds: 8));
  } catch (_) {}
  try {
    await audioHandler.saveNow().timeout(const Duration(seconds: 3));
    await audioHandler.pause().timeout(const Duration(seconds: 2));
  } catch (_) {}
  try {
    await trayManager.destroy();
  } catch (_) {}
  await windowManager.setPreventClose(false);
  await windowManager.destroy();
  exit(0);
}

/// Settings › Desktop: a notification when the song changes (only while Encore's window isn't in front).
bool get songNotifications => prefs.getBool('songNotifications') ?? false;
Future<void> setSongNotifications(bool v) => prefs.setBool('songNotifications', v);

Future<void> _songNotification(MediaItem m) async {
  if (!songNotifications || m.id == anonymousItem.id) return;
  try {
    if (await windowManager.isVisible() && await windowManager.isFocused()) return;
    await notifications.show(
      id: 7002, // the same id each time: the new song replaces the last one
      title: m.title,
      body: [m.artist, m.album].whereType<String>().where((x) => x.isNotEmpty).join(' — '),
      notificationDetails: desktopNotification,
    );
  } catch (_) {}
}

/// How the desktop's notifications look (the defaults on each system).
const desktopNotification = NotificationDetails(
  linux: LinuxNotificationDetails(),
  windows: WindowsNotificationDetails(),
);

// ── The app's icon ──

const appIconName = 'dev.safro.encore';

String _dataHome() =>
    Platform.environment['XDG_DATA_HOME'] ?? p.join(Platform.environment['HOME'] ?? '', '.local', 'share');

/// Where icon themes live (your own first, then the system's).
List<String> _dataDirs() => [
  _dataHome(),
  ...(Platform.environment['XDG_DATA_DIRS'] ?? '/usr/local/share:/usr/share').split(':').where((d) => d.isNotEmpty),
];

/// Is Encore's icon installed where the desktop looks (by a package, install.sh, or an earlier run)?
bool appIconInstalled([List<String>? dirs]) {
  for (final d in dirs ?? _dataDirs()) {
    for (final size in const ['64x64', '128x128', '256x256', '512x512', '48x48']) {
      if (File(p.join(d, 'icons', 'hicolor', size, 'apps', '$appIconName.png')).existsSync()) return true;
    }
    if (File(p.join(d, 'icons', 'hicolor', 'scalable', 'apps', '$appIconName.svg')).existsSync()) return true;
  }
  return false;
}

/// An earlier run's copy of the icon (below) follows the logo when it changes: the copies in [dataHome] that
/// differ from the ones in [assets] are replaced. Icons an installer put there are left alone (install.sh
/// replaces its own, and it alone leaves a scalable one beside them). True when something was replaced.
bool refreshOwnAppIcon(String assets, String dataHome) {
  final theme = p.join(dataHome, 'icons', 'hicolor');
  if (File(p.join(theme, 'scalable', 'apps', '$appIconName.svg')).existsSync()) return false;
  var replaced = false;
  try {
    for (final size in const [64, 256]) {
      final mine = File(p.join(theme, '${size}x$size', 'apps', '$appIconName.png'));
      final now = File(p.join(assets, 'logo-$size.png'));
      if (!mine.existsSync() || !now.existsSync()) continue;
      final bytes = now.readAsBytesSync();
      if (listEquals(mine.readAsBytesSync(), bytes)) continue;
      mine.writeAsBytesSync(bytes);
      replaced = true;
    }
    if (replaced) {
      // the desktop looks at the icon folder's date to know its pictures changed
      File(p.join(theme, '.encore-icon')).writeAsBytesSync(const []);
      File(p.join(theme, '.encore-icon')).deleteSync();
    }
  } catch (_) {}
  return replaced;
}

/// Once a package has put the icon with the system's (an RPM, a .deb, the Arch package or the Flatpak), the
/// copies an earlier run straight from the build folder left in [dataHome] are removed: your own icon folder
/// comes first, so a leftover copy hid the package's icon (it kept the old logo after 1.28.0 until Encore
/// was opened once). Icons that install.sh put there (it alone leaves a scalable one) are left alone. True
/// when something was removed.
bool removeOwnAppIconCopies(String dataHome) {
  final theme = p.join(dataHome, 'icons', 'hicolor');
  if (File(p.join(theme, 'scalable', 'apps', '$appIconName.svg')).existsSync()) return false;
  var removed = false;
  try {
    for (final size in const [64, 256]) {
      final mine = File(p.join(theme, '${size}x$size', 'apps', '$appIconName.png'));
      if (!mine.existsSync()) continue;
      mine.deleteSync();
      removed = true;
    }
    if (removed) {
      // the desktop looks at the icon folder's date to know its pictures changed
      File(p.join(theme, '.encore-icon')).writeAsBytesSync(const []);
      File(p.join(theme, '.encore-icon')).deleteSync();
    }
  } catch (_) {}
  return removed;
}

/// The icon folders other than your own: where packages put the icon.
List<String> _systemDataDirs() {
  final home = p.normalize(_dataHome());
  return _dataDirs().skip(1).where((d) => p.normalize(d) != home).toList();
}

/// The icon's name for the tray and windows. A build run straight from its folder has no installed icon:
/// then the logo goes into your own icon folder (~/.local/share/icons), as an installer would put it.
Future<String> ensureAppIcon() async {
  if (Platform.isWindows) return appIconName; // Windows takes the icon from encore.exe
  final assets = p.join(p.dirname(Platform.resolvedExecutable), 'data', 'flutter_assets', 'assets', 'icons');
  if (appIconInstalled(_systemDataDirs())) {
    removeOwnAppIconCopies(_dataHome());
    return appIconName;
  }
  if (appIconInstalled([_dataHome()])) {
    refreshOwnAppIcon(assets, _dataHome());
    return appIconName;
  }
  try {
    for (final size in const [64, 256]) {
      final dir = Directory(p.join(_dataHome(), 'icons', 'hicolor', '${size}x$size', 'apps'));
      await dir.create(recursive: true);
      await File(p.join(assets, 'logo-$size.png')).copy(p.join(dir.path, '$appIconName.png'));
    }
    return appIconName;
  } catch (_) {
    return p.join(assets, 'logo-256.png'); // the file itself, if the icon folder can't be written
  }
}

// ── The tray icon (StatusNotifierItem in Plasma's system tray; the notification area on Windows) ──

/// tray_manager's own setIcon turns every icon into a file path inside the app, which Plasma's tray doesn't
/// draw (it shows a generic icon). Its native side takes the icon as given, so Encore hands it the icon's
/// name; the id stays the same between runs, so Plasma remembers where the icon goes in the tray.
///
/// Windows' tray takes an .ico file: tray_manager's own setIcon finds it among the app's assets.
Future<void> _setTrayIcon(String icon) async {
  if (Platform.isWindows) return trayManager.setIcon('assets/icons/encore.ico');
  await const MethodChannel('tray_manager').invokeMethod('setIcon', {
  'id': appIconName,
  'iconPath': icon,
  'isTemplate': false,
  'iconPosition': 'left',
  'iconSize': 18,
  });
}

class _Tray with TrayListener {
  _Tray(this.handler, this.container);
  final AudioHandler handler;
  final ProviderContainer container;
  List<AccountEntry> _accounts = const [];
  String? _notified;
  MediaItem? _item;
  bool _playing = false;

  Future<void> start() async {
    // Plasma's tray draws icons it can look up by name (not a file path): Encore's own icon
    await _setTrayIcon(await ensureAppIcon());
    trayManager.addListener(this);
    handler.mediaItem.listen((m) {
      _item = m;
      _menu();
      // the window's title (taskbar, Alt+Tab): what's playing
      final artist = m?.artist ?? '';
      windowManager.setTitle(m == null ? 'Encore' : '${m.title}${artist.isEmpty ? '' : ' · $artist'} — Encore');
      if (m != null && m.id != _notified) {
        _notified = m.id;
        _songNotification(m);
      }
    });
    handler.playbackState.map((s) => s.playing).distinct().listen((pl) {
      _playing = pl;
      _menu();
    });
    // the accounts saved here, for "Switch account ›" (signed in, out, switched, a new name or one added)
    trayShowWindow = showWindow;
    container.listen(accountsProvider, (_, next) {
      final a = next.value;
      if (a == null) return;
      _accounts = a;
      _menu();
    }, fireImmediately: true);
    await _menu();
  }

  Future<void> _menu() async {
    final m = _item;
    final now = m == null ? 'Nothing playing' : [m.title, if ((m.artist ?? '').isNotEmpty) m.artist].join(' — ');
    try {
      await trayManager.setToolTip(m == null ? 'Encore' : 'Encore: $now');
    } catch (_) {} // not every tray shows tooltips
    final accountItems = trayAccountItems(_accounts);
    await trayManager.setContextMenu(
      Menu(
        items: [
          MenuItem(key: 'now', label: now.length > 60 ? '${now.substring(0, 57)}…' : now, disabled: true),
          MenuItem.separator(),
          MenuItem(key: 'play', label: _playing ? 'Pause' : 'Play'),
          MenuItem(key: 'next', label: 'Next'),
          MenuItem(key: 'previous', label: 'Previous'),
          MenuItem.separator(),
          if (accountItems.isNotEmpty) ...[...accountItems, MenuItem.separator()],
          MenuItem(key: 'show', label: 'Show Encore'),
          MenuItem(key: 'quit', label: 'Quit'),
        ],
      ),
    );
  }

  @override
  void onTrayIconMouseDown() => toggleWindow();

  @override
  void onTrayIconRightMouseDown() => trayManager.popUpContextMenu();

  @override
  void onTrayMenuItemClick(MenuItem item) {
    if (trayAccountClick(item.key, _accounts)) {
      _menu(); // a click on a ticked entry unticks it: the menu says again which account is in use
      return;
    }
    switch (item.key) {
      case 'play':
        _playing ? handler.pause() : handler.play();
      case 'next':
        handler.skipToNext();
      case 'previous':
        handler.skipToPrevious();
      case 'show':
        showWindow();
      case 'quit':
        quitApp();
    }
  }
}

bool _trayStarted = false, _trayFailed = false;

/// Whether the tray icon can be seen: it started, and (Linux) something draws it. GNOME without the
/// AppIndicator extension has no tray; the icon is then made but never shown.
Future<bool> trayShown() async {
  if (_trayFailed) return false;
  if (!Platform.isLinux) return true;
  final bus = DBusClient.session();
  try {
    return await bus.nameHasOwner('org.kde.StatusNotifierWatcher').timeout(const Duration(seconds: 2));
  } catch (_) {
    return true; // can't tell: as before
  } finally {
    unawaited(bus.close());
  }
}

Future<void> startTray(AudioHandler handler, ProviderContainer container) async {
  try {
    await _Tray(handler, container).start();
    _trayStarted = true;
  } catch (e) {
    // no tray: closing the window then quits (your setting is kept, for when there is one), and a copy
    // started hidden shows its window
    debugPrint('Encore: no tray icon: $e');
    _trayFailed = true;
    if (_startHidden) await showWindow();
  }
}
