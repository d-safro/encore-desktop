/// just_audio on Linux (and Windows) through libmpv, via package:media_kit.
///
/// Based on just_audio_media_kit 2.1.0 by Pato05 (public domain, see LICENSE). Encore's changes: songs
/// inserted in the middle of the queue land where they were asked to go; sound filters (equalizer, pitch,
/// skip silence, extra gain), a volume for the whole app, and the output device list, which just_audio
/// itself has no way to reach.
library;

import 'dart:async';
import 'dart:collection';
import 'dart:io' show File, Platform;

import 'package:flutter/services.dart';
import 'package:just_audio_platform_interface/just_audio_platform_interface.dart';
import 'package:logging/logging.dart';
import 'package:media_kit/media_kit.dart';

import 'filters.dart';
import 'mediakit_player.dart';
import 'pipewire.dart';
import 'relay.dart';

export 'mediakit_player.dart' show MediaKitPlayer;
export 'package:media_kit/media_kit.dart' show AudioDevice;

class JustAudioMpv extends JustAudioPlatform {
  JustAudioMpv._();

  /// The name the sound server shows for Encore (KDE's volume applet, pavucontrol).
  static String title = 'Encore';

  /// Network protocols mpv may open.
  static List<String> protocolWhitelist = const ['udp', 'rtp', 'tcp', 'tls', 'data', 'file', 'http', 'https', 'crypto'];

  /// mpv's read-ahead buffer.
  static int bufferSize = 32 * 1024 * 1024;

  static final _players = HashMap<String, MediaKitPlayer>();
  static final _disposing = HashMap<String, Future<void>>();

  /// Use mpv for just_audio.
  static void ensureInitialized({String? libmpv}) {
    avoidPipeWireHang();
    JustAudioPlatform.instance = JustAudioMpv._();
    MediaKit.ensureInitialized(libmpv: libmpv);
  }

  // ── What this computer's mpv can do ──

  /// The sound filters this mpv has, of those Encore uses (see [findFilters]). Null: it couldn't be asked.
  static Set<String>? filtersHere = _findFilters();
  static Set<String>? _findFilters() {
    try {
      return findFilters();
    } catch (e) {
      Logger('JustAudioMpv').warning('which filters mpv has is not known: $e');
      return null;
    }
  }

  /// Whether this mpv has a filter.
  static bool has(String filter) => filtersHere?.contains(filter) ?? true;

  // ── Whether an https server is really yours ──

  /// Hears of each server whose certificate this computer doesn't trust: nothing is played from it.
  static void Function(String host)? onUntrusted;

  /// The certificates mpv trusts on Linux: the file Dart takes for the app's own calls to the server (its list, in its
  /// order), so what lets you sign in lets you play. Some FFmpeg builds trust none at all without being told a file.
  /// Null where there's none of them: mpv's own default.
  static String? trustedCertificates = Platform.isLinux
      ? const [
          '/etc/ssl/certs/ca-certificates.crt',
          '/etc/pki/tls/certs/ca-bundle.crt',
          '/etc/ssl/ca-bundle.pem',
          '/etc/pki/tls/cacert.pem',
          '/etc/pki/ca-trust/extracted/pem/tls-ca-bundle.pem',
        ].where((f) => File(f).existsSync()).firstOrNull
      : null;

  /// Set on Windows, whose mpv can't check a server: see [SecureRelay]. (Not with a proxy set for http: FFmpeg would
  /// ask that for the relay's address too.)
  static SecureRelay? relay;
  static bool useRelay = Platform.isWindows &&
      !Platform.environment.keys.any((k) => k.toLowerCase() == 'http_proxy');

  // ── Things shared by every player ──

  static String _filters = '';
  static double _master = 1;
  static String? _device;

  /// libavfilter filters every player runs its sound through (comma-separated, e.g.
  /// `equalizer=f=60:t=o:w=2:g=3,silenceremove=...`), or '' for none.
  static String get filters => _filters;
  static Future<void> setFilters(String f) async {
    if (f == _filters) return;
    _filters = f;
    await Future.wait(_players.values.map((p) => p.applyFilters()));
  }

  static double _boost = 0;

  /// Extra loudness in dB (ReplayGain above the reference level; mpv's volume can't go past 100 %).
  static double get boostDb => _boost;
  static Future<void> setBoost(double db) async {
    if ((db - _boost).abs() < 0.01) return;
    _boost = db;
    await Future.wait(_players.values.map((p) => p.applyFilters()));
  }

  static bool _meterOn = true;

  /// Whether the players measure how loud the sound is (see [level]).
  static bool get meter => _meterOn;
  static Future<void> setMeter(bool on) async {
    if (on == _meterOn) return;
    _meterOn = on;
    await Future.wait(_players.values.map((p) => p.applyFilters()));
  }

  /// (peak, average) in dB below full scale of what's playing right now: the loudest of the players that are
  /// playing (during a crossfade there are two). Null when nothing plays or nothing is measured.
  static Future<(double, double)?> level() async {
    (double, double)? loudest;
    for (final p in _players.values.toList()) {
      final l = await p.level();
      if (l != null && (loudest == null || l.$1 > loudest.$1)) loudest = l;
    }
    return loudest;
  }

  /// The app's own volume (0..1), on top of each player's volume.
  static double get masterVolume => _master;
  static Future<void> setMasterVolume(double v) async {
    _master = v.clamp(0.0, 1.0);
    await Future.wait(_players.values.map((p) => p.applyVolume()));
  }

  /// Where the sound goes ('auto' is the sound server's default), as mpv names them.
  static String? get device => _device;
  static Future<void> setDevice(String name) async {
    _device = name;
    await Future.wait(_players.values.map((p) => p.applyDevice()));
  }

  /// Where it goes right now: 'auto' too while the chosen device isn't there. Null before the first player.
  static String? get deviceNow => _players.values.firstOrNull?.deviceNow;

  /// The output devices mpv can play to, from any open player (empty before the first one starts).
  static List<AudioDevice> get devices => _players.values.firstOrNull?.devices ?? const [];
  static Stream<List<AudioDevice>> get devicesStream =>
      _players.values.firstOrNull?.devicesStream ?? const Stream.empty();

  @override
  Future<AudioPlayerPlatform> init(InitRequest request) async {
    if (_players.containsKey(request.id)) {
      throw PlatformException(code: 'error', message: 'Player ${request.id} already exists!');
    }
    if (useRelay) relay ??= await SecureRelay.start(untrusted: (host) => onUntrusted?.call(host));
    final player = MediaKitPlayer(request.id);
    _players[request.id] = player;
    await player.ready();
    await player.applyFilters();
    if (_device != null) await player.applyDevice();
    return player;
  }

  @override
  Future<DisposePlayerResponse> disposePlayer(DisposePlayerRequest request) async {
    if (_disposing.containsKey(request.id)) {
      await _disposing[request.id]!; // just_audio can ask twice
      return DisposePlayerResponse();
    }
    final player = _players.remove(request.id);
    if (player == null) return DisposePlayerResponse();
    final future = player.release();
    _disposing[request.id] = future;
    await future;
    _disposing.remove(request.id);
    return DisposePlayerResponse();
  }

  @override
  Future<DisposeAllPlayersResponse> disposeAllPlayers(DisposeAllPlayersRequest request) async {
    // off the list first: just_audio doesn't wait for this before it makes its first player, which stays
    final old = _players.values.toList();
    _players.clear();
    await Future.wait(old.map((e) => e.release()));
    return DisposeAllPlayersResponse();
  }
}
