import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:audio_service/audio_service.dart';
import 'package:flutter/gestures.dart' show PointerScrollEvent;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import 'package:encore_core/core/appearance.dart';
import 'package:encore_core/core/settings.dart';
import 'package:encore_core/data/anonymous_mode.dart';
import 'package:encore_core/data/devices.dart';
import 'package:encore_core/data/audiobooks.dart' show absAccountProvider;
import 'package:encore_core/data/library.dart';
import 'package:encore_core/data/library_pins.dart';
import 'package:encore_core/data/models.dart';
import 'package:encore_core/data/requests.dart' show requestsOfferedProvider;
import 'package:encore_core/data/song_id.dart' show canIdentify;
import '../playback/desktop_audio.dart';
import 'package:encore_core/playback/handler.dart';
import 'package:encore_core/playback/private_session.dart';
import 'package:encore_core/playback/skip.dart' show skipShownFor;
import 'package:encore_core/ui/actions.dart';
import 'package:encore_core/ui/devices_sheet.dart';
import 'package:encore_core/ui/screens/player.dart';
import 'package:encore_core/ui/screens/search.dart' show searchBoxText;
import 'package:encore_core/ui/screens/smart_playlist.dart' show showNewPlaylistSheet;
import 'package:encore_core/ui/state.dart';
import 'package:encore_core/ui/whats_playing.dart';
import 'package:encore_core/ui/widgets.dart';
import 'account_menu.dart';
import 'desktop.dart';
import 'drag.dart';
import 'focus_ring.dart';
import 'notifications.dart';
import 'now_playing.dart';
import 'sheets.dart';
import 'shortcuts.dart';
import 'song_radio.dart';

/// The desktop window: a sidebar (sections, your library and pins), the page, an optional side panel (queue
/// or lyrics), and a player bar along the bottom. Built for a wide, resizable window and a mouse and keyboard;
/// the pages themselves are the phone's.

/// A place in the sidebar.
class SideItem {
  const SideItem(this.label, this.icon, this.path, {this.match});
  final String label, path;
  final IconData icon;
  final bool Function(String location)? match; // is this the page shown? (default: the path's start)
  bool shows(String loc) => match?.call(loc) ?? (loc == path || loc.startsWith('$path/'));
}

bool _libraryTab(String loc, int tab) =>
    loc.startsWith('/library') && (int.tryParse(Uri.parse(loc).queryParameters['tab'] ?? '0') ?? 0) == tab;

// (no Search: the search box above every page is it, and typing there opens the Search page)
final sideSections = [
  const SideItem('Home', Icons.home_rounded, '/home'),
  const SideItem('Discover', Icons.auto_awesome_rounded, '/discover'),
  SideItem('Playlists', Icons.queue_music_rounded, '/library?tab=0', match: (l) => _libraryTab(l, 0)),
  // (a podcast's page and Add podcast are under Podcasts too)
  SideItem('Podcasts', Icons.podcasts_rounded, '/library?tab=1', match: (l) => _libraryTab(l, 1) || l.startsWith('/podcast')),
  const SideItem('Radio stations', Icons.cell_tower_rounded, '/radio'), // (Song radio keeps radio_rounded)
];

/// Audiobooks, under Podcasts: only when signed in to Audiobookshelf (Settings › Audiobooks). Not one of
/// [sideSections], so Ctrl+1 … 5 go to the same places either way. A book's page is under it too.
final sideAudiobooks = SideItem('Audiobooks', Icons.headphones_rounded, '/audiobooks', match: (l) {
  final p = Uri.parse(l).path;
  return p == '/audiobooks' || p.startsWith('/audiobook/');
});

final sideLibrary = [
  // (and a list of albums from Home's "See all")
  SideItem('Albums', Icons.album_rounded, '/library?tab=2', match: (l) => _libraryTab(l, 2) || l.startsWith('/albums/')),
  SideItem('Artists', Icons.person_rounded, '/library?tab=3', match: (l) => _libraryTab(l, 3)),
  const SideItem('Following', Icons.how_to_reg_rounded, '/following'),
  SideItem('Songs', Icons.music_note_rounded, '/library?tab=4', match: (l) => _libraryTab(l, 4)),
  const SideItem('On this computer', Icons.computer_rounded, '/local'),
  SideItem('Genres', Icons.category_rounded, '/library?tab=6', match: (l) => _libraryTab(l, 6)),
  const SideItem('Folders', Icons.folder_rounded, '/folders'),
  const SideItem('Your listening', Icons.insights_rounded, '/stats'),
  const SideItem('Downloads', Icons.download_done_rounded, '/downloads'),
  const SideItem('Getting', Icons.downloading_rounded, '/getting'), // (only when the server says what it's getting)
];

/// What the side panel shows.
enum SidePanel { none, queue, lyrics, nowPlaying }

double _pref(String k, double d) => prefs.getDouble(k) ?? d;

/// The sidebar's widths: between [sidebarMin] and [sidebarMax] when open, [sidebarRail] folded to its icons.
/// Its edge dragged narrower than [sidebarFoldAt] folds it.
const sidebarMin = 200.0, sidebarMax = 360.0, sidebarRail = 72.0, sidebarFoldAt = 140.0;

/// A window narrower than this shows the sidebar folded by itself (open, it took a third of a small window and
/// squeezed the page into the phone's layouts). Its « » button still opens it there, until the window is wide
/// again; what you chose in a wide window isn't changed by a narrow one.
const sidebarNarrowWindow = 900.0;

class DesktopShell extends ConsumerStatefulWidget {
  const DesktopShell({super.key, required this.location, required this.child, this.banner});
  final String location;
  final Widget child;
  final Widget? banner; // the server-trouble strip
  @override
  ConsumerState<DesktopShell> createState() => _DesktopShellState();
}

class _DesktopShellState extends ConsumerState<DesktopShell> {
  late double _side = _pref('sidebarWidth', 248).clamp(sidebarMin, sidebarMax);
  // the sidebar folded to a strip of icons (its « button, Ctrl+B, or dragged narrow), like the side panel's »
  late bool _rail = prefs.getBool('sidebarCollapsed') ?? false;
  double? _sideDrag; // where a drag of the sidebar's edge has it, before it snaps
  double _sideBefore = 0; // its open width when that drag began (folded by the drag, it opens at this again)
  // a narrow window folds it by itself ([sidebarNarrowWindow]), unless it was opened by hand there
  bool _narrow = false, _openNarrow = false;
  bool get _folded => _rail || (_narrow && !_openNarrow);
  double get _sideWidth => _folded ? sidebarRail : _side;

  void _toggleSidebar() {
    setState(() {
      if (_narrow) {
        // opened here it stays open while the window is narrow; folded again, that's the narrow window's own
        // way and not a choice to remember
        _openNarrow = _folded;
        if (_openNarrow) _rail = false;
      } else {
        _rail = !_rail;
      }
    });
    prefs.setBool('sidebarCollapsed', _rail);
  }

  /// The sidebar's edge dragged by [dx]: between its narrowest and widest it follows the mouse; pulled well past
  /// the narrowest it folds to the strip of icons, and pulled back out it opens again.
  void _dragSidebar(double dx) {
    if (_sideDrag == null) _sideBefore = _side;
    final at = (_sideDrag ?? _sideWidth) + dx;
    _sideDrag = at;
    final fold = at < sidebarFoldAt;
    setState(() {
      if (_narrow) {
        _openNarrow = !fold;
        if (!fold) _rail = false;
      } else {
        _rail = fold;
      }
      if (!fold) _side = at.clamp(sidebarMin, sidebarMax);
    });
  }

  // The page's part of the window, as the keyboard sees it (Tab still goes on from it to the rest of the window).
  final _page = FocusScopeNode(debugLabel: 'page', traversalEdgeBehavior: TraversalEdgeBehavior.parentScope);
  Timer? _opening;

  /// Typing in the search box on another page opens the Search page. A page that opens takes the keyboard, so
  /// for that moment it may not: of "marigold" only the first letter got into the box.
  void _searchTyped() {
    if (_opening != null) return; // (it's on its way: the letters typed meanwhile are in the box)
    _page.canRequestFocus = false;
    _opening = Timer(const Duration(milliseconds: 500), () {
      _opening = null;
      _page.canRequestFocus = true;
    });
    context.go('/search');
  }

  @override
  void dispose() {
    _shells.remove(this);
    _opening?.cancel();
    _page.dispose();
    super.dispose();
  }

  late double _panel = _pref('panelWidth', _panelDefault).clamp(_panelMin, _panelMax);
  late SidePanel _shown = SidePanel.values.firstWhere(
    // debug builds can open with a panel (visual checks: ENCORE_PANEL=nowPlaying)
    (p) => p.name == ((kDebugMode ? Platform.environment['ENCORE_PANEL'] : null) ?? prefs.getString('sidePanel')),
    orElse: () => SidePanel.none,
  );

  // Back and forward like a browser: Back pops (or goes to the page before), Forward undoes a Back.
  final _visited = <String>[];
  final _forward = <String>[];
  bool _byHistory = false, _goingBack = false;
  bool _forgets = false; // the page open now was opened in anonymous mode, which has ended: not one to go back to

  @override
  void didUpdateWidget(DesktopShell old) {
    super.didUpdateWidget(old);
    if (old.location == widget.location) return;
    if (!_byHistory) _forward.clear(); // somewhere new: Forward has nothing to redo
    final back = _goingBack || _forgets;
    _byHistory = _goingBack = _forgets = false;
    // Back took its page off the list: the page it left goes to Forward, not back on the list (else the next
    // Back would return to it, and Back would go to and fro between two pages)
    if (back) return;
    _visited.add(old.location);
    if (_visited.length > 100) _visited.removeAt(0);
  }

  bool get canBack => context.canPop() || _visited.isNotEmpty;

  /// The addresses of the pages on top of each other, the one shown last.
  List<String> _addresses() {
    final open = GoRouter.of(context).routerDelegate.currentConfiguration;
    Iterable<String> of(List<RouteMatchBase> pages) sync* {
      for (final m in pages) {
        if (m is ShellRouteMatch) {
          yield* of(m.matches);
        } else {
          yield (m is ImperativeRouteMatch ? m.matches.uri : open.uri).toString();
        }
      }
    }

    return of(open.matches).toList();
  }

  void back() {
    if (!canBack) return;
    if (context.canPop()) {
      final before = _addresses();
      context.pop();
      final after = _addresses();
      // a page with no address of its own (a folder in Folders, a tool in Discover, Fix details): closing it was
      // the step, and the window's history never knew it
      if (after.length == before.length) return setState(() {});
      // the page under it is the same page (opened twice: a click on the playing song's album while on that
      // album, Ctrl+, in Settings): the window shows what it did, so that wasn't a step back. Back goes on to
      // the page before.
      if (after.last == before.last) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) back();
        });
        return setState(() {});
      }
      if (_visited.isNotEmpty) _visited.removeLast();
    } else {
      context.go(_visited.removeLast());
    }
    _forward.add(widget.location);
    _byHistory = _goingBack = true;
    setState(() {});
  }

  void forward() {
    if (_forward.isEmpty) return;
    _byHistory = true;
    context.push(_forward.removeLast());
    setState(() {});
  }

  void _show(SidePanel p) {
    // a window too narrow for a panel: the queue opens as its own page, Now playing and the lyrics as the
    // full-screen player (its lyrics button is one click away). The buttons did nothing there, the queue's too,
    // the one button that stays on the bar in the narrowest window
    if (!_panelFits && p != SidePanel.none) {
      if (p == SidePanel.queue) {
        context.push('/queue');
      } else if (audioHandler.mediaItem.value != null) {
        context.push('/player');
      }
      return;
    }
    setState(() => _shown = _shown == p ? SidePanel.none : p);
    prefs.setString('sidePanel', _shown.name);
  }

  /// The page keeps at least this much room; below it the side panel stays hidden. A panel made wider than it
  /// comes gives way first, down to the width it comes with.
  static const _minPage = 520.0;
  static const _panelMin = 280.0, _panelMax = 520.0, _panelDefault = 360.0;
  double get _panelRoom => MediaQuery.sizeOf(context).width - _sideWidth - 32 - _minPage;
  bool get _panelFits => _panelRoom >= _panel.clamp(_panelMin, _panelDefault);
  double get _panelWidth => _panel.clamp(_panelMin, _panelRoom); // (only when it fits)

  /// The windows in the app (an artist opened from the full-screen player gets a second one on top of it).
  static final _shells = <_DesktopShellState>[];

  @override
  void initState() {
    super.initState();
    _shells.add(this);
    // The full-screen player and the queue as a page lie over the window, not in it, so their keys never pass
    // the DesktopShortcuts below. They do pass the navigator that holds them all.
    Navigator.of(context, rootNavigator: true).focusNode.onKeyEvent = _keyOverWindow;
  }

  static KeyEventResult _keyOverWindow(FocusNode node, KeyEvent e) {
    final focused = FocusManager.instance.primaryFocus?.context;
    if (_shells.isEmpty || focused == null) return KeyEventResult.ignored;
    final shell = _shells.last;
    final page = ModalRoute.of(focused);
    // only a page over the window: the window itself has its shortcuts, a menu or dialog keeps its own keys
    if (page is! PageRoute || page.navigator?.focusNode != node || page == ModalRoute.of(shell.context)) {
      return KeyEventResult.ignored;
    }
    final id = shortcutOf(e);
    if (id == null) return KeyEventResult.ignored;
    // an editor or form (not one of the router's pages) can have changes that aren't saved yet: only Back leaves it,
    // which lets it ask first, and the window underneath doesn't go anywhere out of sight
    final form = page.settings is! Page;
    if (form && (const {'search', 'player', 'queue', 'settings'}.contains(id) || id.startsWith('tab'))) {
      return KeyEventResult.ignored;
    }
    shell._runOverWindow(id);
    return KeyEventResult.handled;
  }

  /// A shortcut pressed on a page that lies over the window.
  void _runOverWindow(String id) {
    final root = Navigator.of(context, rootNavigator: true);
    final pages = GoRouter.of(context).routerDelegate.currentConfiguration.matches;
    bool on(String path, [int under = 0]) =>
        pages.length > under && pages[pages.length - 1 - under].matchedLocation == path;
    switch (id) {
      case 'goBack':
        root.maybePop();
      case 'player' when on('/player') || (on('/queue') && on('/player', 1)): // closes it, or the queue over it
      case 'queue' when on('/queue'):
        root.maybePop();
      case 'queue':
        context.push('/queue');
      case 'search':
        final window = ModalRoute.of(context);
        root.popUntil((r) => r == window);
        desktopSearchFocus.requestFocus();
      case 'lyrics' || 'nowPlaying' || 'sidebar' || 'goForward': // in the window underneath, out of sight
        break;
      default:
        _run(id);
    }
  }

  void _run(String id) {
    final h = audioHandler;
    final song = h.currentSong;
    switch (id) {
      case 'playPause':
        h.playbackState.value.playing ? h.pause() : h.play();
      case 'next':
        h.skipToNext();
      case 'previous':
        h.skipToPrevious();
      case 'forward':
        h.fastForward(); // the seconds in Settings › Playback (past the end: the next song)
      case 'back':
        h.rewind();
      case 'louder':
        setDesktopVolume((desktopVolume + 0.05).clamp(0, 1));
      case 'quieter':
        setDesktopVolume((desktopVolume - 0.05).clamp(0, 1));
      case 'heart':
        if (song != null && !isPodcastId(song.id)) toggleStarSong(context, ref, song);
      case 'shuffle':
        h.setShuffleKind(switch (h.shuffleKind) {
          ShuffleKind.off => ShuffleKind.on,
          ShuffleKind.on => ShuffleKind.smart,
          ShuffleKind.smart => ShuffleKind.off,
        });
      case 'repeat':
        final r = h.playbackState.value.repeatMode;
        h.setRepeatMode(switch (r) {
          AudioServiceRepeatMode.none => AudioServiceRepeatMode.all,
          AudioServiceRepeatMode.all => AudioServiceRepeatMode.one,
          _ => AudioServiceRepeatMode.none,
        });
      case 'search':
        desktopSearchFocus.requestFocus();
      case 'player':
        if (h.mediaItem.value != null) context.push('/player');
      case 'queue':
        _show(SidePanel.queue);
      case 'lyrics':
        _show(SidePanel.lyrics);
      case 'nowPlaying':
        _show(SidePanel.nowPlaying);
      case 'sidebar':
        _toggleSidebar();
      case 'devices':
        showDevicesSheet(context);
      case 'radio':
        openRadioNow(context, ref);
      case 'goBack':
        back();
      case 'goForward':
        forward();
      case 'settings':
        context.push('/settings');
      case 'quit':
        quitApp();
      default:
        if (id.startsWith('tab')) {
          final i = int.parse(id.substring(3)) - 1;
          if (i < sideSections.length) context.go(sideSections[i].path);
        }
    }
  }

  @override
  Widget build(BuildContext context) {
    // anonymous mode is over: Back and Forward don't lead to what was opened in it (Encore goes to Home now)
    ref.listen(anonymousProvider, (_, on) {
      if (on) return;
      _visited.clear();
      _forward.clear();
      _forgets = Uri.parse(widget.location).path != '/home';
    });
    final cs = Theme.of(context).colorScheme;
    final hasSong = ref.watch(mediaItemProvider).value != null;
    _narrow = MediaQuery.sizeOf(context).width < sidebarNarrowWindow;
    if (!_narrow) _openNarrow = false;
    return DesktopShortcuts(
      onRun: _run,
      // keyboard focus shown with a ring; menus and panels the desktop's way
      child: FocusRing(child: DesktopSheets(child: Scaffold(
        backgroundColor: windowBackground(cs),
        // the player bar (and the server-trouble strip) are the window's bottom bar, not the end of its body:
        // a message ("Added to queue", "Couldn't play …") floats above them instead of lying over the controls
        bottomNavigationBar: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ?widget.banner,
            // (a panel the window has no room for isn't open: its button isn't lit)
            if (hasSong) PlayerBar(panel: _panelFits ? _shown : SidePanel.none, onPanel: _show),
          ],
        ),
        body: Column(
          children: [
            Expanded(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const SizedBox(width: 8),
                  AnimatedContainer(
                    // (folding and opening slide; a drag of the edge follows the mouse)
                    duration: _sideDrag != null ? Duration.zero : motion(context, const Duration(milliseconds: 160)),
                    curve: Curves.easeOutCubic,
                    width: _sideWidth,
                    child: _Pane(
                      // the strip is laid out at its own width while the pane slides, so nothing is squeezed
                      child: _folded
                          ? OverflowBox(
                              alignment: Alignment.topLeft,
                              minWidth: sidebarRail,
                              maxWidth: sidebarRail,
                              child: _Sidebar(location: widget.location, rail: true, onToggle: _toggleSidebar),
                            )
                          : OverflowBox(
                              alignment: Alignment.topLeft,
                              minWidth: _side,
                              maxWidth: _side,
                              child: _Sidebar(location: widget.location, onToggle: _toggleSidebar),
                            ),
                    ),
                  ),
                  _Splitter(
                    onDrag: _dragSidebar,
                    onDone: () {
                      setState(() {
                        if (_folded) _side = _sideBefore;
                        _sideDrag = null;
                      });
                      prefs.setDouble('sidebarWidth', _side);
                      prefs.setBool('sidebarCollapsed', _rail);
                    },
                  ),
                  Expanded(
                    child: _Pane(
                      child: Column(
                        children: [
                          _TopBar(
                            canBack: canBack,
                            canForward: _forward.isNotEmpty,
                            onBack: back,
                            onForward: forward,
                            onType: _searchTyped,
                            // one search box, always here: on the Search page it searches as you type
                            onSearchPage: widget.location.startsWith('/search'),
                            offline: ref.watch(offlineProvider),
                            query: widget.location.startsWith('/search')
                                ? Uri.parse(widget.location).queryParameters['q'] ?? ''
                                : '',
                          ),
                          Expanded(child: FocusScope.withExternalFocusNode(focusScopeNode: _page, child: widget.child)),
                        ],
                      ),
                    ),
                  ),
                  if (_shown != SidePanel.none && _panelFits) ...[
                    _Splitter(
                      onDrag: (dx) {
                        setState(() => _panel = (_panelWidth - dx).clamp(_panelMin, _panelRoom.clamp(_panelMin, _panelMax)));
                      },
                      onDone: () => prefs.setDouble('panelWidth', _panel),
                    ),
                    SizedBox(
                      width: _panelWidth,
                      child: _Pane(
                        child: switch (_shown) {
                          SidePanel.nowPlaying => NowPlayingPanel(
                            onClose: () => _show(SidePanel.nowPlaying),
                            onQueue: () => _show(SidePanel.queue),
                          ),
                          SidePanel.queue => SongDropTarget(
                            radius: 12,
                            onDrop: (songs) => dropOnQueue(context, songs),
                            child: QueueScreen(embedded: true, onClose: () => _show(SidePanel.queue)),
                          ),
                          _ => _LyricsPanel(onClose: () => _show(SidePanel.lyrics)),
                        },
                      ),
                    ),
                  ],
                  const SizedBox(width: 8),
                ],
              ),
            ),
          ],
        ),
      ))),
    );
  }
}

/// The window behind the rounded panes (sidebar, page, side panel), where the player bar sits: darker than the
/// panes on the dark theme; on the light theme a soft gray (half black made it a muddy gray that the player
/// bar's gray text barely showed on).
Color windowBackground(ColorScheme cs) => cs.brightness == Brightness.dark
    ? Color.alphaBlend(Colors.black.withValues(alpha: 0.5), cs.surface)
    : Color.alphaBlend(cs.onSurface.withValues(alpha: 0.10), cs.surface);

/// A rounded page area, like the panes of a desktop music app.
class _Pane extends StatelessWidget {
  const _Pane({required this.child});
  final Widget child;
  @override
  Widget build(BuildContext context) {
    final look = AppLook.of(context);
    final cs = Theme.of(context).colorScheme;
    final radius = BorderRadius.circular(look.r(12));
    return Padding(
      padding: const EdgeInsets.fromLTRB(0, 8, 0, 8),
      child: ClipRRect(
        borderRadius: radius,
        child: Container(
          color: cs.surface,
          // light theme: a hairline round the pane (a near-white pane on a light gray window barely showed
          // its edge); dark panes stand out from the darker window on their own
          foregroundDecoration: cs.brightness == Brightness.light
              ? BoxDecoration(borderRadius: radius, border: Border.all(color: cs.outlineVariant.withValues(alpha: 0.7)))
              : null,
          child: child,
        ),
      ),
    );
  }
}

/// The handle between two panes: drag to resize.
class _Splitter extends StatelessWidget {
  const _Splitter({required this.onDrag, required this.onDone});
  final void Function(double dx) onDrag;
  final VoidCallback onDone;
  @override
  Widget build(BuildContext context) => MouseRegion(
    cursor: SystemMouseCursors.resizeColumn,
    child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      onHorizontalDragUpdate: (d) => onDrag(d.delta.dx),
      onHorizontalDragEnd: (_) => onDone(),
      child: const SizedBox(width: 8),
    ),
  );
}

class _Sidebar extends ConsumerWidget {
  const _Sidebar({required this.location, required this.onToggle, this.rail = false});
  final String location;
  final bool rail; // folded: a strip of icons and covers, each named when the mouse is on it
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final cs = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    final pins = ref.watch(libraryPinsProvider);
    final offline = ref.watch(offlineProvider);
    final online = ref.watch(devicesProvider).online;
    Widget item(SideItem i, {Widget? leading, Widget? railLeading}) {
      final on = i.shows(location);
      if (rail) {
        // just the icon (or the cover, a little bigger than beside a name), named in a tooltip and for screen
        // readers
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
          child: Tooltip(
            message: i.label,
            waitDuration: const Duration(milliseconds: 300),
            preferBelow: false,
            child: Material(
              color: on ? cs.primary.withValues(alpha: 0.14) : Colors.transparent,
              borderRadius: BorderRadius.circular(AppLook.of(context).r(10)),
              clipBehavior: Clip.antiAlias,
              child: Semantics(
                button: true,
                selected: on,
                label: i.label,
                excludeSemantics: true,
                child: InkWell(
                  onTap: () => context.go(i.path),
                  child: SizedBox(
                    height: 44,
                    child: Center(
                      child: railLeading ?? leading ?? Icon(i.icon, size: 22, color: on ? cs.primary : cs.onSurfaceVariant),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      }
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 1),
        child: Material(
          color: on ? cs.primary.withValues(alpha: 0.14) : Colors.transparent,
          borderRadius: BorderRadius.circular(AppLook.of(context).r(10)),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: () => context.go(i.path),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
              child: Row(
                children: [
                  leading ?? Icon(i.icon, size: 20, color: on ? cs.primary : cs.onSurfaceVariant),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Text(
                      i.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: t.labelLarge?.copyWith(
                        color: on ? cs.primary : cs.onSurface,
                        fontWeight: on ? FontWeight.w700 : FontWeight.w500,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    // (folded to icons: a line where a section's name would be)
    const railLine = Divider(height: 17, indent: 20, endIndent: 20);
    Widget header(String text) => rail
        ? railLine
        : Padding(
            padding: const EdgeInsets.fromLTRB(20, 18, 20, 6),
            child: Text(text.toUpperCase(), style: t.labelSmall?.copyWith(color: cs.onSurfaceVariant, letterSpacing: 1.1)),
          );
    final closed = ref.watch(_closedSectionsProvider);
    // a section you can fold away (a long list of playlists pushed Albums, Artists… far down the sidebar)
    Widget folding(String text, {Widget? action}) => rail
        ? railLine
        : _SectionHeader(
            text,
            open: !closed.contains(text),
            onToggle: () => ref.read(_closedSectionsProvider.notifier).toggle(text),
            action: action,
          );
    Widget toggle() => IconButton(
      tooltip: rail ? 'Open the sidebar (Ctrl+B)' : 'Fold the sidebar (Ctrl+B)',
      icon: Icon(
        rail ? Icons.keyboard_double_arrow_right_rounded : Icons.keyboard_double_arrow_left_rounded,
        size: 20,
      ),
      color: cs.onSurfaceVariant,
      onPressed: onToggle,
      // (small beside the name, so the header keeps its height)
      visualDensity: rail ? null : VisualDensity.compact,
      constraints: rail ? null : const BoxConstraints.tightFor(width: 32, height: 32),
      padding: rail ? null : EdgeInsets.zero,
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (rail) ...[
          const Padding(padding: EdgeInsets.only(top: 18, bottom: 6), child: Center(child: EncoreLogo(size: 30))),
          Center(child: toggle()),
          if (offline)
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Tooltip(
                message: 'Offline: playing what\'s on this computer',
                child: Icon(Icons.cloud_off_rounded, size: 18, color: cs.onSurfaceVariant),
              ),
            ),
        ] else
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 18, 12, 8),
            child: Row(
              children: [
                const EncoreLogo(size: 30),
                const SizedBox(width: 10),
                // (the name gives way first while the pane slides shut)
                Expanded(child: Text('Encore', style: t.titleLarge, maxLines: 1, overflow: TextOverflow.clip, softWrap: false)),
                if (offline)
                  Tooltip(
                    message: 'Offline: playing what\'s on this computer',
                    child: Icon(Icons.cloud_off_rounded, size: 18, color: cs.onSurfaceVariant),
                  ),
                toggle(),
              ],
            ),
          ),
        Expanded(
          child: _GutterScroll(
            builder: (ctl) => ListView(
              controller: ctl,
              // the rows stop short of the edge: the scrollbar has its own lane beside them (the strip of icons
              // is centred, its thin scrollbar over the margin)
              padding: EdgeInsets.only(bottom: 8, right: rail ? 0 : 10),
              children: [
                for (final i in sideSections) ...[
                  item(i),
                  if (i.label == 'Podcasts' && ref.watch(absAccountProvider) != null) item(sideAudiobooks),
                ],
                header('Your library'),
                SongDropTarget(
                  onDrop: (songs) => dropOnLiked(context, ref, songs),
                  child: item(
                    const SideItem('Liked songs', Icons.favorite_rounded, '/liked'),
                    leading: Icon(Icons.favorite_rounded, size: 20, color: cs.primary),
                  ),
                ),
                for (final p in pins)
                  GestureDetector(
                    onSecondaryTap: () => showCollectionMenu(
                      context,
                      ref,
                      p.name,
                      () async => p.kind == 'album'
                          ? (await ref.read(repoProvider).album(p.id)).songs
                          : (await ref.read(repoProvider).playlist(p.id)).songs,
                      pin: p,
                    ),
                    child: p.kind == 'playlist'
                        ? SongDropTarget(
                            onDrop: (songs) => dropOnPlaylist(context, ref, p.id, p.name, songs),
                            child: item(
                              SideItem(p.name, Icons.push_pin_rounded, '/${p.kind}/${p.id}'),
                              leading: Cover(p.cover, size: 22, radius: 5),
                              railLeading: Cover(p.cover, size: 36, radius: 6),
                            ),
                          )
                        : item(
                            SideItem(p.name, Icons.push_pin_rounded, '/${p.kind}/${p.id}'),
                            leading: Cover(p.cover, size: 22, radius: 5),
                            railLeading: Cover(p.cover, size: 36, radius: 6),
                          ),
                  ),
                ...switch (ref.watch(playlistsProvider).value) {
                  final lists? when lists.isNotEmpty => [
                    folding(
                      'Playlists',
                      action: offline
                          ? null
                          : _HeaderButton(
                              tooltip: 'New playlist',
                              icon: Icons.add_rounded,
                              onTap: () => showNewPlaylistSheet(context, ref),
                            ),
                    ),
                    if (rail && !offline)
                      Center(
                        child: IconButton(
                          tooltip: 'New playlist',
                          icon: const Icon(Icons.add_rounded, size: 22),
                          color: cs.onSurfaceVariant,
                          onPressed: () => showNewPlaylistSheet(context, ref),
                        ),
                      ),
                    if (!closed.contains('Playlists'))
                    for (final pl in lists.where((pl) => !pins.any((p) => p.kind == 'playlist' && p.id == pl.id)))
                      GestureDetector(
                        onSecondaryTap: () => showCollectionMenu(
                          context,
                          ref,
                          pl.name,
                          () async => (await ref.read(repoProvider).playlist(pl.id)).songs,
                          pin: LibraryPin('playlist', pl.id, pl.name, cover: pl.coverArt, subtitle: 'Playlist'),
                        ),
                        child: SongDropTarget(
                          onDrop: (songs) => dropOnPlaylist(context, ref, pl.id, pl.name, songs),
                          child: item(
                            SideItem(pl.name, Icons.queue_music_rounded, '/playlist/${pl.id}'),
                            leading: Cover(pl.coverArt, size: 22, radius: 5, icon: Icons.queue_music_rounded),
                            railLeading: Cover(pl.coverArt, size: 36, radius: 6, icon: Icons.queue_music_rounded),
                          ),
                        ),
                      ),
                  ],
                  _ => const <Widget>[],
                },
                folding('Browse'),
                // (folded: the page you're on stays, so the sidebar still shows where you are)
                for (final i in sideLibrary)
                  if (i.path != '/getting' || ref.watch(requestsOfferedProvider).value == true)
                    if (!closed.contains('Browse') || i.shows(location)) item(i),
              ],
            ),
          ),
        ),
        // a line between the scrolling list and what stays at the bottom; the same right inset as the rows
        // above (they leave a lane for the scrollbar)
        Divider(height: 9, indent: rail ? 20 : 16, endIndent: rail ? 20 : 26),
        if (online.isNotEmpty)
          rail
              ? Tooltip(
                  message: online.first.state.playing && online.first.state.hasSong
                      ? '${online.first.name}: ${online.first.state.title}'
                      : '${online.first.name} is open',
                  child: IconButton(
                    icon: Icon(
                      deviceIcon(online.first.kind),
                      size: 20,
                      color: online.first.state.playing ? cs.primary : cs.onSurfaceVariant,
                    ),
                    onPressed: () => showDevicesSheet(context),
                  ),
                )
              : Padding(padding: const EdgeInsets.fromLTRB(8, 0, 18, 4), child: _DeviceHint(online.first)),
        Padding(
          padding: EdgeInsets.only(right: rail ? 0 : 10),
          child: item(const SideItem('Settings', Icons.settings_rounded, '/settings')),
        ),
        const SizedBox(height: 8),
      ],
    );
  }
}

/// The sidebar sections folded away (by their names), remembered between runs.
class _ClosedSections extends Notifier<Set<String>> {
  @override
  Set<String> build() => {...?prefs.getStringList('sidebarFolded')};

  void toggle(String name) {
    state = state.contains(name) ? ({...state}..remove(name)) : {...state, name};
    prefs.setStringList('sidebarFolded', state.toList());
  }
}

final _closedSectionsProvider = NotifierProvider<_ClosedSections, Set<String>>(_ClosedSections.new);

/// A sidebar section's name: a click folds the section away or opens it again. [action] sits at its right
/// (Playlists: New playlist).
class _SectionHeader extends StatefulWidget {
  const _SectionHeader(this.text, {required this.open, required this.onToggle, this.action});
  final String text;
  final bool open;
  final VoidCallback onToggle;
  final Widget? action;
  @override
  State<_SectionHeader> createState() => _SectionHeaderState();
}

class _SectionHeaderState extends State<_SectionHeader> {
  bool _hover = false;
  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    final color = _hover ? cs.onSurface : cs.onSurfaceVariant;
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 10, 8, 0),
      child: MouseRegion(
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: Row(
          children: [
            Expanded(
              child: Semantics(
                button: true,
                expanded: widget.open,
                child: InkWell(
                  onTap: widget.onToggle,
                  borderRadius: BorderRadius.circular(AppLook.of(context).r(8)),
                  hoverColor: Colors.transparent, // the name brightens instead (a gray box here read as a row)
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(12, 8, 4, 6),
                    child: Row(
                      children: [
                        Flexible(
                          child: Text(
                            widget.text.toUpperCase(),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: t.labelSmall?.copyWith(color: color, letterSpacing: 1.1),
                          ),
                        ),
                        const SizedBox(width: 2),
                        // the arrow shows what a click does: always when folded (so the missing rows aren't a
                        // puzzle), else only under the mouse
                        AnimatedOpacity(
                          opacity: !widget.open || _hover ? 1 : 0,
                          duration: motion(context, const Duration(milliseconds: 120)),
                          child: Icon(
                            widget.open ? Icons.expand_more_rounded : Icons.chevron_right_rounded,
                            size: 16,
                            color: color,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            ?widget.action,
          ],
        ),
      ),
    );
  }
}

/// A small button at the right of a sidebar section's name.
class _HeaderButton extends StatelessWidget {
  const _HeaderButton({required this.tooltip, required this.icon, required this.onTap});
  final String tooltip;
  final IconData icon;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) => IconButton(
    tooltip: tooltip,
    icon: Icon(icon, size: 18),
    onPressed: onTap,
    visualDensity: VisualDensity.compact,
    constraints: const BoxConstraints.tightFor(width: 28, height: 28),
    padding: EdgeInsets.zero,
    color: Theme.of(context).colorScheme.onSurfaceVariant,
  );
}

/// "Pixel 10a is playing …": a nudge to take it over or control it.
class _DeviceHint extends StatelessWidget {
  const _DeviceHint(this.d);
  final RemoteDevice d;
  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    final s = d.state;
    return Material(
      color: cs.surfaceContainerHigh,
      borderRadius: BorderRadius.circular(AppLook.of(context).r(10)),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => showDevicesSheet(context),
        child: Padding(
          padding: const EdgeInsets.all(10),
          child: Row(
            children: [
              Icon(deviceIcon(d.kind), size: 18, color: s.playing ? cs.primary : cs.onSurfaceVariant),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  s.playing && s.hasSong ? '${d.name}: ${s.title}' : '${d.name} is open',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: t.bodySmall,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _LyricsPanel extends ConsumerWidget {
  const _LyricsPanel({required this.onClose});
  final VoidCallback onClose;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final song = ref.watch(currentSongProvider);
    return Scaffold(
      // the same small header as Now playing and the queue
      appBar: AppBar(
        leading: IconButton(
          tooltip: 'Hide the lyrics',
          icon: const Icon(Icons.keyboard_double_arrow_right_rounded, size: 20),
          onPressed: onClose,
        ),
        centerTitle: true,
        toolbarHeight: 60,
        titleTextStyle: Theme.of(context).textTheme.titleSmall,
        title: const Text('Lyrics'),
        actions: const [SizedBox(width: 48)],
      ),
      body: song == null
          ? const Center(child: Text('Nothing playing'))
          : LyricsView(key: ValueKey('lyrics-${song.id}'), song: song, compact: true), // a narrow panel: smaller words, fewer wrapped lines
    );
  }
}

/// Along the bottom: what's playing, the controls and the seek bar, and volume / queue / lyrics / devices.
class PlayerBar extends ConsumerWidget {
  const PlayerBar({super.key, required this.panel, required this.onPanel});
  final SidePanel panel;
  final void Function(SidePanel) onPanel;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final item = ref.watch(mediaItemProvider).value;
    final song = ref.watch(currentSongProvider);
    final st = ref.watch(playbackStateProvider).value;
    final cs = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    if (item == null) return const SizedBox.shrink();
    final playing = st?.playing ?? false;
    final loading =
        st?.processingState == AudioProcessingState.loading || st?.processingState == AudioProcessingState.buffering;
    final shuffle = audioHandler.shuffleKind;
    final repeat = st?.repeatMode ?? AudioServiceRepeatMode.none;
    Color on(bool v) => v ? cs.primary : cs.onSurfaceVariant;
    final skip = skipShownFor(ref.watch(settingsProvider), item.id);
    // song radio from what's playing (lit while a radio plays: then it opens that radio's page)
    ref.watch(queueProvider);
    final radio = radioSongNow(online: ref.watch(repoProvider).online);
    return SizedBox(
      height: 84,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
        child: Row(
          children: [
            // what's playing (a right click on the cover or the name: the song's menu)
            Expanded(
              flex: 3,
              child: Row(
                children: [
                  PlayingMenuArea(child: MouseRegion(
                    cursor: SystemMouseCursors.click,
                    child: Tappable(
                      onTap: () => context.push('/player'),
                      child: HeroMode(enabled: !MediaQuery.disableAnimationsOf(context), child: Hero(
                        tag: 'cover',
                        child: Cover(
                          song?.coverArt ?? '',
                          size: 56,
                          radius: 8,
                          icon: Icons.music_note_outlined,
                          artist: song?.artist ?? '',
                          album: song?.album ?? '',
                        ),
                      )),
                    ),
                  )),
                  const SizedBox(width: 12),
                  Flexible(
                    child: PlayingMenuArea(child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        _Link(
                          text: item.title,
                          style: t.titleSmall,
                          onTap: song == null || song.albumId.isEmpty
                              ? null
                              : () => context.push('/album/${song.albumId}'),
                        ),
                        _Link(
                          text: item.artist ?? '',
                          style: t.bodySmall?.copyWith(color: cs.onSurfaceVariant),
                          onTap: song == null || song.artistId.isEmpty
                              ? null
                              : () => context.push('/artist/${song.artistId}'),
                        ),
                      ],
                    )),
                  ),
                  if (song != null && !isPodcastId(song.id))
                    IconButton(
                      tooltip: 'Like (Ctrl+L)',
                      icon: Icon(
                        ref.hearted(song) ? Icons.favorite_rounded : Icons.favorite_border_rounded,
                        color: ref.hearted(song) ? cs.primary : cs.onSurfaceVariant,
                        size: 20,
                      ),
                      onPressed: () => toggleStarSong(context, ref, song),
                    ),
                ],
              ),
            ),
            // controls and seek bar
            Expanded(
              flex: 4,
              child: LayoutBuilder(
                builder: (context, box) {
                  // a narrow window: the skip buttons go first (Shift+← / → still skip), then shuffle and repeat
                  // (Ctrl+S, Ctrl+R), so the row never runs past its space
                  final fit = barControlsFit(box.maxWidth, skip: skip, button: _barButton(context));
                  return Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          if (fit.modes)
                            IconButton(
                              tooltip: 'Shuffle (Ctrl+S)',
                              icon: Icon(
                                shuffle == ShuffleKind.smart ? Icons.auto_awesome_rounded : Icons.shuffle_rounded,
                                size: 20,
                                color: on(shuffle != ShuffleKind.off),
                              ),
                              onPressed: () => audioHandler.setShuffleKind(switch (shuffle) {
                                ShuffleKind.off => ShuffleKind.on,
                                ShuffleKind.on => ShuffleKind.smart,
                                ShuffleKind.smart => ShuffleKind.off,
                              }),
                            ),
                          IconButton(
                            tooltip: 'Previous (Ctrl+←)',
                            icon: const Icon(Icons.skip_previous_rounded),
                            onPressed: audioHandler.skipToPrevious,
                          ),
                          if (fit.skip)
                            const SkipButton(key: ValueKey('bar-skip-back'), forward: false, size: 22, shortcut: 'Shift+←'),
                          const SizedBox(width: 4),
                          SizedBox(
                            width: 40,
                            height: 40,
                            child: FilledButton(
                              style: FilledButton.styleFrom(
                                shape: const CircleBorder(),
                                padding: EdgeInsets.zero,
                                backgroundColor: cs.onSurface,
                                foregroundColor: cs.surface,
                              ),
                              onPressed: playing ? audioHandler.pause : audioHandler.play,
                              child: loading
                                  ? SizedBox(
                                      width: 16,
                                      height: 16,
                                      child: CircularProgressIndicator(strokeWidth: 2, color: cs.surface),
                                    )
                                  : Icon(playing ? Icons.pause_rounded : Icons.play_arrow_rounded, size: 26),
                            ),
                          ),
                          const SizedBox(width: 4),
                          if (fit.skip)
                            const SkipButton(key: ValueKey('bar-skip-forward'), forward: true, size: 22, shortcut: 'Shift+→'),
                          IconButton(
                            tooltip: 'Next (Ctrl+→)',
                            icon: const Icon(Icons.skip_next_rounded),
                            onPressed: audioHandler.skipToNext,
                          ),
                          if (fit.modes)
                            IconButton(
                              tooltip: 'Repeat (Ctrl+R)',
                              icon: Icon(
                                repeat == AudioServiceRepeatMode.one ? Icons.repeat_one_rounded : Icons.repeat_rounded,
                                size: 20,
                                color: on(repeat != AudioServiceRepeatMode.none),
                              ),
                              onPressed: () => audioHandler.setRepeatMode(switch (repeat) {
                                AudioServiceRepeatMode.none => AudioServiceRepeatMode.all,
                                AudioServiceRepeatMode.all => AudioServiceRepeatMode.one,
                                _ => AudioServiceRepeatMode.none,
                              }),
                            ),
                        ],
                      ),
                      const _BarSeek(),
                    ],
                  );
                },
              ),
            ),
            // volume and panels
            Expanded(
              flex: 3,
              child: ValueListenableBuilder<CastInfo?>(
                valueListenable: castInfo,
                builder: (context, info, _) {
                  final private = privateSessionOn(ref.watch(privateSessionProvider), DateTime.now());
                  // in the order they're shown; the volume sits between Sound and the full-screen button
                  final actions = [
                    _BarAction(
                      'nowPlaying',
                      'Now playing',
                      'Ctrl+Shift+N',
                      Icons.view_sidebar_outlined,
                      () => onPanel(SidePanel.nowPlaying),
                      on: panel == SidePanel.nowPlaying,
                    ),
                    _BarAction(
                      'lyrics',
                      'Lyrics',
                      'Ctrl+Shift+L',
                      Icons.lyrics_outlined,
                      () => onPanel(SidePanel.lyrics),
                      on: panel == SidePanel.lyrics,
                    ),
                    _BarAction(
                      'queue',
                      'Queue',
                      'Ctrl+Shift+Q',
                      Icons.queue_music_rounded,
                      () => onPanel(SidePanel.queue),
                      on: panel == SidePanel.queue,
                    ),
                    if (radio != null)
                      _BarAction(
                        'radio',
                        audioHandler.radioSeed == null ? 'Song radio' : 'Song radio · ${radio.title}',
                        'Ctrl+Shift+R',
                        Icons.radio_rounded,
                        () => openRadioNow(context, ref),
                        on: audioHandler.radioSeed != null,
                      ),
                    _BarAction(
                      'devices',
                      info == null ? 'Your devices' : 'Playing on ${info.name}',
                      info == null ? 'Ctrl+D' : null,
                      info == null ? Icons.devices_rounded : Icons.cast_connected_rounded,
                      () => showDevicesSheet(context),
                      on: info != null,
                    ),
                    _BarAction('sound', 'Sound', null, Icons.tune_rounded, () => showSoundPanel(context, ref)),
                    _BarAction(
                      'player',
                      'Full-screen player',
                      'Ctrl+P',
                      Icons.open_in_full_rounded,
                      () => context.push('/player'),
                      size: 18,
                    ),
                  ];
                  return LayoutBuilder(
                    builder: (context, box) {
                      // buttons that don't fit go into a ⋯ menu at their real size (scaled down to fit, they were
                      // too small to read or hit in a narrow window)
                      final fit = barActionsFit(box.maxWidth, [for (final a in actions) a.id], fixed: private ? 2 * barAction : barAction);
                      Widget button(_BarAction a) => IconButton(
                        tooltip: a.tooltip,
                        icon: Icon(a.icon, size: a.size, color: on(a.on)),
                        onPressed: a.run,
                      );
                      final shown = [for (final a in actions) if (fit.shown.contains(a.id)) a];
                      final more = [for (final a in actions) if (!fit.shown.contains(a.id)) a];
                      return Align(
                        alignment: Alignment.centerRight,
                        child: IconButtonTheme(
                          // compact buttons, so more of them fit beside the volume
                          data: IconButtonThemeData(style: IconButton.styleFrom(visualDensity: VisualDensity.compact)),
                          child: FittedBox(
                            fit: BoxFit.scaleDown, // (only if even the queue button and the volume don't fit)
                            alignment: Alignment.centerRight,
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.end,
                              children: [
                                for (final a in shown)
                                  if (a.id != 'player') button(a),
                                // the private session's badge (tap: end it)
                                if (private)
                                  IconButton(
                                    tooltip: 'Private session: plays aren\'t counted or shared. Click to end it',
                                    icon: Icon(Icons.lock_rounded, size: 20, color: cs.primary),
                                    onPressed: () => ref.read(privateSessionProvider.notifier).set(false),
                                  ),
                                _Volume(width: fit.slider),
                                for (final a in shown)
                                  if (a.id == 'player') button(a),
                                if (more.isNotEmpty) _BarMore(more),
                              ],
                            ),
                          ),
                        ),
                      );
                    },
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// A button at the right of the player bar (or a row of its ⋯ menu when the window is too narrow for it).
class _BarAction {
  const _BarAction(this.id, this.label, this.keys, this.icon, this.run, {this.on = false, this.size = 20});
  final String id, label;
  final String? keys; // its shortcut, for the tooltip and the menu
  final IconData icon;
  final VoidCallback run;
  final bool on; // lit: its panel is open, or music is on another device
  final double size;
  String get tooltip => keys == null ? label : '$label ($keys)';
}

/// The player bar's buttons that didn't fit, as a menu.
class _BarMore extends StatelessWidget {
  const _BarMore(this.actions);
  final List<_BarAction> actions;
  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    return MenuAnchor(
      alignmentOffset: const Offset(0, 4),
      style: MenuStyle(
        backgroundColor: WidgetStatePropertyAll(cs.surfaceContainerHigh),
        surfaceTintColor: const WidgetStatePropertyAll(Colors.transparent),
        shape: WidgetStatePropertyAll(
          RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppLook.of(context).r(12))),
        ),
        padding: const WidgetStatePropertyAll(EdgeInsets.symmetric(vertical: 6)),
      ),
      menuChildren: [
        for (final a in actions)
          MenuItemButton(
            leadingIcon: Icon(a.icon, size: 20, color: a.on ? cs.primary : cs.onSurfaceVariant),
            trailingIcon: a.keys == null
                ? null
                : Text(a.keys!, style: t.labelSmall?.copyWith(color: cs.onSurfaceVariant)),
            onPressed: a.run,
            child: Padding(
              padding: const EdgeInsets.only(right: 16),
              child: Text(a.label, style: a.on ? TextStyle(color: cs.primary) : null),
            ),
          ),
      ],
      builder: (context, menu, _) => IconButton(
        tooltip: 'More',
        icon: Icon(
          Icons.more_horiz_rounded,
          size: 20,
          color: actions.any((a) => a.on) ? cs.primary : cs.onSurfaceVariant,
        ),
        onPressed: () => menu.isOpen ? menu.close() : menu.open(),
      ),
    );
  }
}

/// How wide a button of the player bar's middle row is (Settings › Appearance › Compact makes them smaller).
double _barButton(BuildContext context) => 48 + Theme.of(context).visualDensity.baseSizeAdjustment.dx;

/// Which of the player bar's middle buttons fit in [width]: everything; without the skip buttons; or only
/// previous, play and next. [button] is one button's width.
({bool skip, bool modes}) barControlsFit(double width, {required bool skip, double button = 48}) {
  const play = 48.0; // the round play button and the gaps beside it
  final modes = width >= 4 * button + play;
  return (skip: skip && width >= 6 * button + play, modes: modes);
}

/// How wide one of the player bar's right-hand buttons is (a compact icon button).
const barAction = 36.0;

/// Which of the player bar's right-hand buttons ([ids], in the order shown) fit in [width] beside the volume,
/// and how long the volume slider is. The slider gives up some length first; then buttons move to a ⋯ menu,
/// the least needed first (the full-screen player is also a click on the cover, song radio is in every song's
/// menu; the queue goes last and stays).
/// [fixed] is what's always there: the mute button, and the private session's badge when it's on.
({Set<String> shown, double slider}) barActionsFit(double width, List<String> ids, {double fixed = barAction}) {
  const button = barAction, longest = 110.0, shortest = 64.0;
  const leaving = ['player', 'sound', 'radio', 'devices', 'nowPlaying', 'lyrics'];
  final shown = {...ids};
  double need(double slider) => fixed + slider + shown.length * button + (shown.length < ids.length ? button : 0);
  var slider = (longest - (need(longest) - width)).clamp(shortest, longest);
  for (final id in leaving) {
    if (need(slider) <= width) break;
    shown.remove(id);
  }
  // room left once buttons have gone: the slider takes it back
  slider = (slider + width - need(slider)).clamp(shortest, longest);
  return (shown: shown, slider: slider);
}

/// The player bar's song and artist: links like every other name (see NameLink).
class _Link extends StatelessWidget {
  const _Link({required this.text, this.style, this.onTap});
  final String text;
  final TextStyle? style;
  final VoidCallback? onTap;
  @override
  Widget build(BuildContext context) => NameLink(text, onTap: onTap, style: style);
}

class _BarSeek extends ConsumerStatefulWidget {
  const _BarSeek();
  @override
  ConsumerState<_BarSeek> createState() => _BarSeekState();
}

class _BarSeekState extends ConsumerState<_BarSeek> {
  double? _drag;
  @override
  Widget build(BuildContext context) {
    var p = ref.watch(positionProvider).value ?? const PositionData(Duration.zero, Duration.zero, Duration.zero);
    final song = ref.watch(currentSongProvider);
    if (p.duration == Duration.zero && (song?.duration ?? 0) > 0) {
      // not loaded yet (paused since the app started): the song's own length
      p = PositionData(p.position, p.buffered, Duration(seconds: song!.duration!));
    }
    final max = p.duration.inMilliseconds.toDouble();
    final v = (_drag ?? p.position.inMilliseconds.toDouble()).clamp(0.0, max > 0 ? max : 1.0);
    final t = Theme.of(context).textTheme.labelSmall?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant);
    return Row(
      children: [
        SizedBox(
          width: 44,
          child: Text(formatDuration(v ~/ 1000), style: t, textAlign: TextAlign.right),
        ),
        Expanded(
          child: SliderTheme(
            data: _barSlider(context),
            child: SizedBox(
              height: 20,
              child: Semantics(label: 'Position', child: Slider(
                value: v,
                max: max > 0 ? max : 1,
                secondaryTrackValue: p.buffered.inMilliseconds.toDouble().clamp(0.0, max > 0 ? max : 1.0),
                onChanged: max > 0 ? (x) => setState(() => _drag = x) : null,
                onChangeEnd: (x) {
                  audioHandler.seek(Duration(milliseconds: x.round()));
                  setState(() => _drag = null);
                },
              )),
            ),
          ),
        ),
        SizedBox(width: 44, child: Text(formatDuration(p.duration.inSeconds), style: t)),
      ],
    );
  }
}

/// The player bar's thin sliders (position, volume): one plain rounded track, like a desktop player's, without
/// Material 3's gap at the thumb and dot at the end; the part still to play is visible on the light theme too.
SliderThemeData _barSlider(BuildContext context) {
  final cs = Theme.of(context).colorScheme;
  return SliderTheme.of(context).copyWith(
    trackHeight: 3,
    trackShape: const RoundedRectSliderTrackShape(),
    thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 5),
    overlayShape: const RoundSliderOverlayShape(overlayRadius: 12),
    inactiveTrackColor: cs.onSurface.withValues(alpha: 0.16),
    secondaryActiveTrackColor: cs.onSurface.withValues(alpha: 0.28),
  );
}

/// Encore's own volume (the "Encore" stream in KDE's volume applet); scroll on it to change it.
class _Volume extends StatefulWidget {
  const _Volume({this.width = 110});
  final double width; // the slider's (shorter in a narrow window)
  @override
  State<_Volume> createState() => _VolumeState();
}

class _VolumeState extends State<_Volume> {
  double _v = desktopVolume, _before = 1;
  StreamSubscription<double>? _sub;

  @override
  void initState() {
    super.initState();
    _sub = desktopVolumeChanges.listen((v) {
      if (mounted) setState(() => _v = v);
    });
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  void _set(double v) {
    setState(() => _v = v.clamp(0, 1));
    setDesktopVolume(_v);
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Listener(
      onPointerSignal: (e) {
        if (e is PointerScrollEvent) _set(_v - e.scrollDelta.dy.sign * 0.05);
      },
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(
            tooltip: _v == 0 ? 'Unmute' : 'Mute',
            icon: Icon(
              _v == 0 ? Icons.volume_off_rounded : (_v < 0.5 ? Icons.volume_down_rounded : Icons.volume_up_rounded),
              size: 20,
              color: cs.onSurfaceVariant,
            ),
            onPressed: () {
              if (_v > 0) {
                _before = _v;
                _set(0);
              } else {
                _set(_before > 0 ? _before : 0.5);
              }
            },
          ),
          SizedBox(
            width: widget.width,
            child: SliderTheme(
              data: _barSlider(context),
              child: Semantics(label: 'Volume', child: Slider(value: _v, onChanged: _set)),
            ),
          ),
        ],
      ),
    );
  }
}

/// How wide each end of the top bar is: back and forward on the left, your picture and the bell on the right.
const topBarSide = 104.0;

/// Above the page: back and forward, a search box in the middle (Enter searches; Ctrl+F jumps here), your
/// picture (the account switcher) and the notifications bell.
class _TopBar extends StatefulWidget {
  const _TopBar({
    required this.canBack,
    required this.canForward,
    required this.onBack,
    required this.onForward,
    required this.onType,
    required this.query,
    this.onSearchPage = false,
    this.offline = false,
  });
  final bool canBack, canForward, onSearchPage, offline;
  final VoidCallback onBack, onForward;
  final VoidCallback onType; // something typed while another page shows
  final String query;

  @override
  State<_TopBar> createState() => _TopBarState();
}

/// So Ctrl+F can put the cursor in the search box.
final desktopSearchFocus = FocusNode(debugLabel: 'desktop search');

class _TopBarState extends State<_TopBar> {
  late final _ctl = TextEditingController(text: widget.query);

  @override
  void initState() {
    super.initState();
    searchBoxText ??= ValueNotifier(''); // the Search page shows no box of its own (search.dart)
  }

  @override
  void didUpdateWidget(_TopBar old) {
    super.didUpdateWidget(old);
    if (old.query != widget.query && !desktopSearchFocus.hasFocus) _ctl.text = widget.query;
    // what the Search page follows: this box's text while it's open, nothing once it's left
    if (old.onSearchPage != widget.onSearchPage || old.query != widget.query) {
      // (once the page is there to hear it: said before, a page opened with text in the box stayed empty)
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) searchBoxText?.value = widget.onSearchPage ? _ctl.text : '';
      });
    }
  }

  @override
  void dispose() {
    _ctl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 8, 12, 0),
      child: Row(
        children: [
          // as wide as the bell's side on the right, so the search box between them sits in the pane's middle
          SizedBox(
            width: topBarSide,
            child: Row(
              children: [
                IconButton(
                  tooltip: 'Back (Alt+←)',
                  icon: const Icon(Icons.arrow_back_ios_new_rounded, size: 18),
                  onPressed: widget.canBack ? widget.onBack : null,
                ),
                IconButton(
                  tooltip: 'Forward (Alt+→)',
                  icon: const Icon(Icons.arrow_forward_ios_rounded, size: 18),
                  onPressed: widget.canForward ? widget.onForward : null,
                ),
              ],
            ),
          ),
          // (in the narrowest window the box is shorter instead of running past the pane's edge)
          Expanded(child: Center(child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 460),
            child: SizedBox(
              height: 40,
              child: ListenableBuilder(
                listenable: _ctl,
                builder: (context, _) => TextField(
                  controller: _ctl,
                  focusNode: desktopSearchFocus,
                  textInputAction: TextInputAction.search,
                  // results as you type (the Search page follows this box); typed on any other page, the first
                  // letter opens the Search page, so there's no Enter to know about
                  onChanged: (q) {
                    if (widget.onSearchPage) {
                      searchBoxText?.value = q;
                    } else if (q.trim().isNotEmpty) {
                      widget.onType();
                    }
                  },
                  onSubmitted: (q) =>
                      context.go(q.trim().isEmpty ? '/search' : '/search?q=${Uri.encodeQueryComponent(q.trim())}'),
                  decoration: InputDecoration(
                    hintText: widget.offline ? 'Search your downloads' : 'What do you want to play?',
                    prefixIcon: const Icon(Icons.search_rounded, size: 20),
                    suffixIcon: _ctl.text.isNotEmpty
                        ? IconButton(
                            tooltip: 'Clear',
                            icon: const Icon(Icons.close_rounded, size: 18),
                            onPressed: () {
                              _ctl.clear();
                              if (widget.onSearchPage) searchBoxText?.value = '';
                            },
                          )
                        // "What's playing?", while the box is empty: on every page, as the box is
                        : !widget.offline && canIdentify
                        ? IconButton(
                            tooltip: 'Pitch · What\'s playing?',
                            icon: const Icon(Icons.hearing_rounded, size: 18),
                            onPressed: () => showWhatsPlaying(context),
                          )
                        : null,
                    contentPadding: EdgeInsets.zero,
                    isDense: true,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(AppLook.of(context).r(12)),
                      borderSide: BorderSide.none,
                    ),
                    fillColor: cs.surfaceContainerHigh,
                    filled: true,
                  ),
                ),
              ),
            ),
          ))),
          // your picture, then the bell
          const SizedBox(
            width: topBarSide,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [TopBarAccountButton(), NotificationsButton()],
            ),
          ),
        ],
      ),
    );
  }
}

/// A list with a thin scrollbar in its own lane at the right (the default one is drawn over the rows): the
/// list gives its rows right padding so a highlighted row never runs under the bar.
class _GutterScroll extends StatefulWidget {
  const _GutterScroll({required this.builder});
  final Widget Function(ScrollController controller) builder;
  @override
  State<_GutterScroll> createState() => _GutterScrollState();
}

class _GutterScrollState extends State<_GutterScroll> {
  final _ctl = ScrollController();

  @override
  void dispose() {
    _ctl.dispose();
    super.dispose();
  }

  /// More rows below: the last visible one fades out instead of being cut through its letters (a short window).
  bool _more = false;

  bool _onMetrics(ScrollMetricsNotification n) {
    _check(n.metrics);
    return false;
  }

  void _check(ScrollMetrics m) {
    final more = m.extentAfter > 1;
    if (more != _more) setState(() => _more = more);
  }

  @override
  Widget build(BuildContext context) => ScrollConfiguration(
    behavior: ScrollConfiguration.of(context).copyWith(scrollbars: false),
    child: RawScrollbar(
      controller: _ctl,
      thickness: 6,
      radius: const Radius.circular(3),
      crossAxisMargin: 2,
      mainAxisMargin: 4,
      thumbColor: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.28),
      child: NotificationListener<ScrollMetricsNotification>(
        onNotification: _onMetrics,
        child: NotificationListener<ScrollUpdateNotification>(
          onNotification: (n) {
            _check(n.metrics);
            return false;
          },
          child: ShaderMask(
            blendMode: BlendMode.dstIn,
            shaderCallback: (r) => LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [Colors.black, Colors.black, if (_more) Colors.transparent else Colors.black],
              stops: [0, r.height <= 32 ? 0 : (r.height - 32) / r.height, 1],
            ).createShader(r),
            child: widget.builder(_ctl),
          ),
        ),
      ),
    ),
  );
}
