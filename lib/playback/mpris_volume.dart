import 'dart:async';
import 'dart:io' show pid;

import 'package:dbus/dbus.dart';

/// Encore's own volume, told to Plasma's media controls, KDE Connect and playerctl (Linux). audio_service_mpris says
/// when they change the volume, but starts it at 100 % and has no way to tell them Encore's: a step down from there
/// turned Encore from 40 % up to 95 %. Encore sets it the way they do, over D-Bus.
class MprisVolume {
  MprisVolume(this.name, {DBusClient Function()? connect}) : _connect = connect ?? DBusClient.session;

  /// The player's name on the bus, `org.mpris.MediaPlayer2.<name>.instance<pid>`.
  final String name;
  final DBusClient Function() _connect;
  static const _player = 'org.mpris.MediaPlayer2.Player';

  DBusRemoteObject? _mpris;
  double? _want, _echo;
  bool _telling = false;

  /// Whether a change to [v] is only the plugin repeating what [tell] just set there. (Encore's volume may have
  /// moved on since: that repeat would pull it back.)
  bool isEcho(double v) {
    if (v != _echo) return false;
    _echo = null;
    return true;
  }

  /// Says that Encore's volume is [v] now. While it keeps changing (the slider dragged) only the last one is said;
  /// one set from outside is there already, and isn't said again.
  Future<void> tell(double v) async {
    _want = v;
    if (_telling) return;
    _telling = true;
    try {
      while (_want != null) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
        final now = _want!;
        final mpris = _mpris ??= await _find();
        final there = (await mpris.getProperty(_player, 'Volume')).asDouble();
        if (now != _want) continue;
        _want = null;
        if (there == now) continue;
        _echo = now;
        await mpris.setProperty(_player, 'Volume', DBusDouble(now));
      }
    } catch (_) {
      _want = null; // no session bus, or no media controls: nobody to tell
    } finally {
      _telling = false;
    }
  }

  /// By its connection rather than its name, which it gives up while the player is stopped.
  Future<DBusRemoteObject> _find() async {
    final bus = _connect();
    final owner = await bus.getNameOwner('org.mpris.MediaPlayer2.$name.instance$pid');
    if (owner == null) {
      unawaited(bus.close());
      throw StateError('no media controls');
    }
    return DBusRemoteObject(bus, name: owner, path: DBusObjectPath('/org/mpris/MediaPlayer2'));
  }
}
