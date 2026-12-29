import 'dart:io';

import 'package:dbus/dbus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:encore/playback/desktop_audio.dart';
import 'package:encore/playback/mpris_volume.dart';
import 'package:encore_core/core/settings.dart' show prefs;

// Encore's own volume as Plasma's media controls, KDE Connect and playerctl see it.

const _iface = 'org.mpris.MediaPlayer2.Player';

/// The Volume of audio_service_mpris: 100 % at the start, and every change over the bus goes to Encore's handler.
class _Player extends DBusObject {
  _Player() : super(DBusObjectPath('/org/mpris/MediaPlayer2'));
  double volume = 1;

  @override
  Future<DBusMethodResponse> getProperty(String interface, String name) async =>
      DBusGetPropertyResponse(DBusDouble(volume));

  @override
  Future<DBusMethodResponse> setProperty(String interface, String name, DBusValue value) async {
    volume = value.asDouble();
    final v = volume;
    Future(() => setDesktopVolume(v)); // (its handler, a moment later)
    return DBusMethodSuccessResponse();
  }
}

Future<void> _soon([int ms = 400]) => Future.delayed(Duration(milliseconds: ms));

void main() {
  late DBusServer server;
  late _Player player;
  late DBusRemoteObject plasma;

  setUp(() async {
    SharedPreferences.setMockInitialValues({'desktopVolume': 0.4});
    prefs = await SharedPreferences.getInstance();
    server = DBusServer();
    final address = await server.listenAddress(DBusAddress.unix(dir: Directory.systemTemp));
    final plugin = DBusClient(address), other = DBusClient(address);
    player = _Player();
    await plugin.registerObject(player);
    final name = 'org.mpris.MediaPlayer2.encore.instance$pid';
    await plugin.requestName(name);
    plasma = DBusRemoteObject(other, name: name, path: player.path);
    final mine = <DBusClient>[];
    mprisVolume = MprisVolume('encore', connect: () {
      mine.add(DBusClient(address));
      return mine.last;
    });
    addTearDown(() async {
      mprisVolume = null;
      for (final c in [plugin, other, ...mine]) {
        await c.close();
      }
      await server.close();
    });
  });

  Future<double> shown() async => (await plasma.getProperty(_iface, 'Volume')).asDouble();
  Future<void> step(double by) async =>
      plasma.setProperty(_iface, 'Volume', DBusDouble(((await shown()) + by).clamp(0, 1)));

  test('they start from Encore\'s volume, so a step down is a step down', () async {
    await mprisVolume!.tell(desktopVolume); // (as the app does when the player is there)
    expect(await shown(), 0.4);
    await step(-0.05);
    await _soon();
    expect(desktopVolume, closeTo(0.35, 0.001));
    expect(await shown(), desktopVolume);
  });

  test('Encore\'s slider dragged: they get where it ends, and nothing pulls it back', () async {
    final seen = <double>[];
    final sub = desktopVolumeChanges.listen(seen.add);
    for (var i = 0; i <= 50; i++) {
      await setDesktopVolume(0.4 + i / 100);
      await _soon(7);
    }
    await _soon(600);
    expect(desktopVolume, 0.9);
    expect(await shown(), 0.9);
    expect(seen, [...seen]..sort());
    await sub.cancel();
  });

  test('quick steps from outside all count', () async {
    await mprisVolume!.tell(desktopVolume);
    for (var i = 0; i < 4; i++) {
      await step(-0.05);
      await _soon(30);
    }
    await _soon();
    expect(desktopVolume, closeTo(0.2, 0.001));
    expect(await shown(), desktopVolume);
  });
}
