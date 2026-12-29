import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:encore/desktop/desktop.dart';
import 'package:encore_core/core/settings.dart' show prefs;

// The window's size and place kept between runs: the real initWindow() and its listener, with a pretend
// window_manager and screen_retriever that send the events and do the sums of the real ones (window_manager 0.5.2,
// screen_retriever_windows 0.2.2).

class Screen {
  const Screen(this.pixels, this.scale);
  final Rect pixels;
  final double scale;
}

/// The pretend window, in pixels. The first of [screens] is the main one, where the window is made.
class PretendWindow {
  PretendWindow(this.t, this.screens);
  final WidgetTester t;
  final List<Screen> screens;
  late Rect rect = Rect.fromLTWH(15, 15, 1280 * screens.first.scale, 820 * screens.first.scale);
  bool visible = false, maximized = false, minimized = false, front = true;

  /// The scale of the screen most of the window is on, as Windows picks it.
  double get _scale {
    double on(Screen s) => s.pixels.overlaps(rect) ? s.pixels.intersect(rect).width * s.pixels.intersect(rect).height : 0;
    return screens.reduce((a, b) => on(b) > on(a) ? b : a).scale;
  }

  /// SetWindowPos; on Windows the window is then scaled to the screen it came to (WM_DPICHANGED).
  void _set(Offset? at, Size? size) {
    final before = _scale;
    rect = (at ?? rect.topLeft) & (size ?? rect.size);
    if (windowsWindow && _scale != before) rect = rect.topLeft & (rect.size * (_scale / before));
  }

  Future<Object?> _window(MethodCall c) async {
    final a = (c.arguments as Map?) ?? const {};
    // (the package reads the test's own window for the scale, always 3: the main screen's is meant. Encore asks
    // for pixels itself with 1)
    final d = a['devicePixelRatio'] == 1.0 ? 1.0 : screens.first.scale;
    switch (c.method) {
      case 'isFullScreen':
        return false;
      case 'isMinimized':
        return minimized;
      case 'isMaximized':
        return maximized;
      case 'isVisible':
        return visible;
      case 'isFocused':
        return visible && front;
      case 'show':
        visible = true;
      case 'hide':
        visible = false;
      case 'maximize':
        // Windows shows a window it maximizes; GTK only remembers it until the window is shown
        maximized = true;
        if (windowsWindow) visible = true;
      case 'getBounds':
        return {'x': rect.left / d, 'y': rect.top / d, 'width': rect.width / d, 'height': rect.height / d};
      case 'setBounds':
        Offset? at;
        Size? size;
        if (a['x'] != null) at = Offset((a['x'] * d).truncateToDouble(), (a['y'] * d).truncateToDouble());
        if (a['width'] != null) size = Size((a['width'] * d).truncateToDouble(), (a['height'] * d).truncateToDouble());
        _set(at, size);
    }
    return null;
  }

  Map _display(Screen s) {
    final r = s.pixels, f = s.scale;
    final size = {'width': (r.width / f).roundToDouble(), 'height': (r.height / f).roundToDouble()};
    return {
      'id': '', 'name': '', 'scaleFactor': f, 'size': size, 'visibleSize': size,
      'visiblePosition': {'dx': (r.left / f).roundToDouble(), 'dy': (r.top / f).roundToDouble()},
    };
  }

  /// Starts Encore with what the last run left in the settings.
  Future<void> open() async {
    final m = t.binding.defaultBinaryMessenger;
    m.setMockMethodCallHandler(const MethodChannel('window_manager'), _window);
    m.setMockMethodCallHandler(const MethodChannel('dev.leanflutter.plugins/screen_retriever'), (c) async => switch (c.method) {
      'getAllDisplays' => {'displays': [for (final s in screens) _display(s)]},
      'getPrimaryDisplay' => _display(screens.first),
      'getCursorScreenPoint' => {'dx': 10.0, 'dy': 10.0},
      _ => null,
    });
    await initWindow();
    await t.pump();
  }

  /// An event the plugin sends, and [then] (the moment it takes to be remembered).
  Future<void> event(String name, {Duration then = const Duration(seconds: 1)}) async {
    await t.binding.defaultBinaryMessenger.handlePlatformMessage('window_manager',
        const StandardMethodCodec().encodeMethodCall(MethodCall('onEvent', {'eventName': name})), (_) {});
    await t.pump(then);
    await t.pump();
  }
}

Future<void> saved(Map<String, Object> values) async {
  SharedPreferences.setMockInitialValues(values);
  prefs = await SharedPreferences.getInstance();
}

const one = Screen(Rect.fromLTWH(0, 0, 1920, 1080), 1);

void main() {
  tearDown(() {
    windowsWindow = false;
    readArgs(const []);
  });

  testWidgets('Linux: a window resized and moved opens that way again', (t) async {
    windowsWindow = false;
    await saved({});
    final w = PretendWindow(t, const [one]);
    await w.open();
    w.rect = const Rect.fromLTWH(100, 80, 1500, 900);
    await w.event('resize'); // (GTK's events: there is no "resized" or "moved")
    w.rect = const Rect.fromLTWH(200, 90, 1500, 900);
    await w.event('move');
    final next = PretendWindow(t, const [one]);
    await next.open();
    expect(next.rect, const Rect.fromLTWH(200, 90, 1500, 900));
  });

  testWidgets('Linux: a window still hidden in the tray changes nothing that was kept', (t) async {
    windowsWindow = false;
    await saved({'windowMaximized': true, 'windowBounds': '100.0,80.0,1500.0,900.0'});
    final w = PretendWindow(t, const [one]);
    await w.open();
    w
      ..visible = false
      ..maximized = false; // GTK says so until the window is shown
    await w.event('resize');
    expect(prefs.getBool('windowMaximized'), isTrue);
  });

  for (final how in ['the tray icon', 'a second start']) {
    testWidgets('Windows: started in the tray, a window last maximized stays hidden until $how opens it', (t) async {
      windowsWindow = true;
      readArgs(const ['--hidden']);
      await saved({'windowMaximized': true});
      final w = PretendWindow(t, const [one]);
      await w.open();
      expect(w.visible, isFalse);
      await w.event('focus'); // (Windows can say so of a hidden window)
      expect(w.visible, isFalse);
      if (how == 'a second start') {
        w.visible = true; // windows/runner/main.cpp shows it itself
        await w.event('focus');
      } else {
        await showWindow();
      }
      expect((w.visible, w.maximized), (true, true));
      await t.pump(const Duration(seconds: 20)); // (its watch for a tray ends)
    });
  }

  testWidgets('Windows: a click on the tray icon hides the window in front, and shows one that is not', (t) async {
    windowsWindow = true;
    await saved({});
    final w = PretendWindow(t, const [one]);
    await w.open();
    Future<void> clickTray() async {
      // the button going down puts the taskbar in front, coming up it's the click
      if (w.visible && w.front) {
        w.front = false;
        await w.event('blur', then: const Duration(milliseconds: 100));
      }
      await toggleWindow();
    }

    await clickTray();
    expect(w.visible, isFalse);
    await t.pump(const Duration(seconds: 1));
    await clickTray();
    expect(w.visible, isTrue);
    // behind another app's window: it comes to the front instead
    w.front = false;
    await w.event('blur');
    await clickTray();
    expect(w.visible, isTrue);
    // just minimized: it comes back
    w.minimized = true;
    await w.event('blur', then: Duration.zero);
    await toggleWindow();
    expect(w.visible, isTrue);
    await t.pump(const Duration(seconds: 1));
  });

  group('Windows, screens with scales of their own:', () {
    const laptop = Screen(Rect.fromLTWH(0, 0, 1920, 1080), 1.5);
    const right = Screen(Rect.fromLTWH(1920, 0, 1920, 1080), 1);

    /// Leaves the window at [place], and starts again (the window is made on the first screen).
    Future<Rect> again(WidgetTester t, List<Screen> screens, Rect place, {List<Screen>? then}) async {
      windowsWindow = true;
      await saved({});
      final w = PretendWindow(t, screens);
      await w.open();
      w.rect = place;
      await w.event('moved');
      final next = PretendWindow(t, then ?? screens);
      await next.open();
      return next.rect;
    }

    testWidgets('a window on the other screen opens where it was, as big as it was', (t) async {
      for (final x in [1940.0, 2240.0, 2640.0]) {
        final r = Rect.fromLTWH(x, 100, 1200, 800);
        expect(await again(t, const [laptop, right], r), r);
      }
      const main = Screen(Rect.fromLTWH(0, 0, 1920, 1080), 1), small = Screen(Rect.fromLTWH(1920, 0, 1920, 1080), 1.5);
      const r = Rect.fromLTWH(2000, 100, 1500, 900);
      expect(await again(t, const [main, small], r), r);
    });

    testWidgets('that screen unplugged since: the usual size in the middle of the one there is', (t) async {
      final r = await again(t, const [laptop, right], const Rect.fromLTWH(2240, 100, 1200, 800), then: const [laptop]);
      expect(r.size, const Size(1920, 1230));
      expect(r.center.dx, 960);
    });

    testWidgets('a place an earlier version saved still counts', (t) async {
      windowsWindow = true;
      await saved({'windowBounds': '100.0,60.0,1000.0,600.0'}); // on the laptop: divided by 1.5
      final w = PretendWindow(t, const [laptop, right]);
      await w.open();
      expect(w.rect, const Rect.fromLTWH(150, 90, 1500, 900));
      await saved({'windowBounds': '2600.0,100.0,1200.0,800.0'}); // on the other one
      final v = PretendWindow(t, const [laptop, right]);
      await v.open();
      expect(v.rect, const Rect.fromLTWH(2600, 100, 1200, 800));
    });
  });
}
