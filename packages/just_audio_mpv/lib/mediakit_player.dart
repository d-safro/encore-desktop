import 'dart:async';
import 'dart:io' show Platform, SecureSocket, SecurityContext;
import 'dart:math' show pow;

import 'package:flutter/services.dart' show PlatformException;
import 'package:just_audio_platform_interface/just_audio_platform_interface.dart';
import 'package:logging/logging.dart';
import 'package:media_kit/media_kit.dart';

import 'just_audio_mpv.dart';
import 'relay.dart';

/// An [AudioPlayerPlatform] which wraps `package:media_kit`'s [Player]
class MediaKitPlayer extends AudioPlayerPlatform {
  static const kErrorCode = 1;

  /// `package:media_kit`'s [Player]
  late final Player _player;

  /// The subscriptions that have to be disposed
  late final List<StreamSubscription> _streamSubscriptions;

  final _readyCompleter = Completer<void>();

  /// Completes when the player is ready
  Future<void> ready() => _readyCompleter.future;

  static final _logger = Logger('MediaKitPlayer');

  final _eventController = StreamController<PlaybackEventMessage>.broadcast();
  final _dataController = StreamController<PlayerDataMessage>.broadcast();

  ProcessingStateMessage _processingState = ProcessingStateMessage.idle;
  Duration _bufferedPosition = Duration.zero;
  Duration _position = Duration.zero;
  Duration? _duration;
  bool _playing = false;
  bool _mediaOpened = false;
  int? _errorCode;
  String? _errorMessage;
  Completer<Duration?>? _loadCompleter;

  /// The index that's currently playing
  int _currentIndex = 0;

  /// The song mpv is on, followed through queue edits (see [PlayingSong]).
  final _song = PlayingSong<Media>();

  /// [LoadRequest.initialPosition] or [seek] request before [Player.play] was called and/or finished loading.
  Duration? _setPosition;

  /// Where a song still to be opened starts (its place in the queue, and in the song): see [_startIn].
  (int, Duration)? _startAt;

  /// That place in the song again, shown until the song itself says where it is.
  Duration? _landing;

  /// How much of the song has played, and how many pieces of it couldn't be before any did (see [_nothingPlays]).
  Duration _heard = Duration.zero;
  int _damaged = 0;

  /// When mpv went on to this song from another one in the queue.
  DateTime? _wentOn;

  Media? get _currentMedia {
    var medias = _player.state.playlist.medias;
    if (medias.isEmpty) return null;
    return medias[_player.state.playlist.index];
  }

  MediaKitPlayer(super.id) {
    _player = Player(
        configuration: PlayerConfiguration(
      // pitch is Encore's own filter (rubberband), so speed and pitch stay separate
      pitch: false,
      protocolWhitelist: JustAudioMpv.protocolWhitelist,
      title: JustAudioMpv.title,
      bufferSize: JustAudioMpv.bufferSize,
      logLevel: MPVLogLevel.error,
      ready: () => _readyCompleter.complete(),
    ));
    // the next song opens before this one ends (gapless), and the sound server shows "Encore"
    _set('prefetch-playlist', 'yes');
    _set('gapless-audio', 'yes');
    _set('audio-client-name', JustAudioMpv.title);
    // never hand a failed address to youtube-dl, and keep the read-ahead in memory
    _set('ytdl', 'no');
    _set('cache-on-disk', 'no');
    // a server can need a while to find a song before the first of it comes (Conductor up to 25 seconds). media_kit
    // gives up after 5; whether the server is there at all is found out sooner than this, by the app itself
    _set('network-timeout', '30');
    // an https server has to prove it's the one asked for, before it's told the address (which has the login in it).
    // On Windows the relay sees to that (see JustAudioMpv.relay)
    if (Platform.isLinux) {
      _set('tls-verify', 'yes');
      if (JustAudioMpv.trustedCertificates case final file?) _set('tls-ca-file', file);
    }
    // room above 100 % for the extra gain, where mpv has no volume filter (see applyVolume); nothing else goes there
    _set('volume-max', '400');
    final native = _player.platform;
    if (native is NativePlayer) native.onLoadHooks.add(_opening);
    if (native is NativePlayer) unawaited(native.observeProperty('current-ao', _outputIs));

    _streamSubscriptions = [
      _player.stream.duration.listen((duration) {
        if (_currentMedia?.extras?['overrideDuration'] != null) return;

        if (_setPosition != null && duration.inSeconds > 0) {
          unawaited(_player.seek(_setPosition!));
          _setPosition = null;
        }
        _updateDuration(duration);
        _updatePlaybackEvent();
      }),
      _player.stream.position.listen((position) {
        // (media_kit says 0:00 while a song opens)
        if (_landing != null && (_startAt != null || position <= Duration.zero)) return;
        _landing = null;
        final was = _position;
        _position = position;
        final start = _currentMedia?.start;
        if (start != null) _position -= start;
        if (_position < Duration.zero) _position = Duration.zero;
        final step = _position - was;
        if (step > Duration.zero && step < const Duration(seconds: 1)) _heard += step;
        _updatePlaybackEvent();
      }),
      _player.stream.buffering.listen((isBuffering) {
        final start = _currentMedia?.start;
        if (!isBuffering && start != null && _bufferedPosition <= start) {
          // Not ready yet, will be triggered by _player.stream.buffer
          return;
        }
        if (_processingState == ProcessingStateMessage.loading) {
          if (!isBuffering && _mediaOpened) {
            _processingState = ProcessingStateMessage.ready;
            if (_loadCompleter?.isCompleted != true) {
              _loadCompleter?.complete(_duration);
            }
          }
        } else if (_processingState != ProcessingStateMessage.completed ||
            isBuffering) {
          _processingState = isBuffering
              ? ProcessingStateMessage.buffering
              : ProcessingStateMessage.ready;
          if (_duration == null) {
            _updateDuration(_player.state.duration);
          }
        }
        _errorCode = null;
        _errorMessage = null;
        _updatePlaybackEvent();
      }),
      _player.stream.buffer.listen((buffer) {
        _bufferedPosition = buffer;
        // Detect ready for clipping audio source
        final start = _currentMedia?.start;
        if (!_player.state.buffering &&
            _mediaOpened &&
            start != null &&
            _bufferedPosition > start) {
          _processingState = ProcessingStateMessage.ready;
          if (_loadCompleter?.isCompleted != true) {
            _loadCompleter?.complete(_duration);
          }
        }
        _updatePlaybackEvent();
      }),
      _player.stream.completed.listen((completed) {
        if (completed) _landing = null;
        _bufferedPosition = Duration.zero;
        _position = _landing ?? Duration.zero;
        if (completed &&
            // is at the end of the [Playlist]
            _currentIndex == _player.state.playlist.medias.length - 1 &&
            // is not looping (technically this shouldn't be fired if the player is looping)
            _player.state.playlistMode == PlaylistMode.none) {
          _processingState = ProcessingStateMessage.completed;
        }
        _errorCode = null;
        _errorMessage = null;

        _updatePlaybackEvent();
      }),
      _player.stream.error.listen((error) async {
        // a stream sent as it's made can only be played from its start: it plays, just not from where it was asked
        if (error.startsWith('Cannot seek in this stream') || error.startsWith('You can force it with')) return;
        // a damaged spot in the file: mpv leaves it out and plays on
        if (error.startsWith('Error decoding audio') && !_nothingPlays()) return;
        // (mpv's first word on a song it can't open: which song, it says in the next one)
        final unnamed = error.startsWith('tcp:') || error.startsWith('Cannot open file');
        if (unnamed && _processingState != ProcessingStateMessage.loading && await _isTheNextSong()) return;
        final errorUri = RegExp(r'Failed to open (.*)\.').firstMatch(error)?[1];
        final song = Uri.tryParse(errorUri ?? '');
        if (song != null && song.isScheme('https')) unawaited(_wasItTheCertificate(song));
        if (errorUri == null || errorUri == _currentMedia?.uri) {
          _processingState = ProcessingStateMessage.idle;
          _errorCode = kErrorCode;
          _errorMessage = error;
          _updatePlaybackEvent();
          // a song that won't open fails its load (as on Android), instead of loading forever
          final c = _loadCompleter;
          if (c != null && !c.isCompleted) {
            c.completeError(PlatformException(code: '$kErrorCode', message: error));
          }
        }
        _logger.severe('ERROR OCCURRED: $error');
      }),
      _player.stream.playlist.listen((playlist) {
        _currentIndex = playlist.index;
        // only another song starts at 0:00 with its length still to come. The song that's playing keeps both when
        // the queue changes around it (a song added, taken out or moved): mpv says its length once, so one
        // dropped here stayed unknown for the rest of the song (no crossfade, no seek bar for a song whose
        // length the server doesn't give), and a paused song showed 0:00, and was saved there, until it played
        if (_song.changed(playlist.medias, playlist.index)) {
          _heard = Duration.zero;
          _damaged = 0;
          _wentOn = DateTime.now();
          if (_landing == null) _setPosition = null; // (it was for the song before, which never said its length)
          _bufferedPosition = Duration.zero;
          _position = _landing ?? Duration.zero;
          _duration = _currentMedia?.extras?['overrideDuration'];
        }
        _updatePlaybackEvent();
      }),
      _player.stream.playlistMode.listen((playlistMode) {
        _dataController.add(
            PlayerDataMessage(loopMode: _playlistModeToLoopMode(playlistMode)));
      }),
      _player.stream.rate.listen((rate) {
        _dataController.add(PlayerDataMessage(speed: rate));
      }),
      _player.stream.log.listen((event) {
        _logger.warning('mpv ${event.prefix}: ${event.text}');
      }),
      _player.stream.audioDevices.listen((_) => unawaited(_devicesChanged())),
    ];
  }

  /// mpv opens the next song while this one plays. "Connection refused" is about this one only while mpv is still
  /// fetching it.
  Future<bool> _isTheNextSong() async {
    final playing = _currentMedia;
    try {
      // ('' while no song is open)
      return await _get('demuxer-cache-idle') != 'no' || !identical(playing, _currentMedia);
    } catch (_) {
      return true; // the player was closed meanwhile
    }
  }

  /// A piece of the song couldn't be decoded: is it so with the whole song? (Of a song opened paused mpv would say
  /// nothing more, and it would seem to play forever.) True once per song.
  bool _nothingPlays() {
    if (_heard >= const Duration(milliseconds: 300)) return false;
    // right after another song it can still be about that one's end
    final since = _wentOn;
    if (since != null && DateTime.now().difference(since) < const Duration(milliseconds: 300)) return false;
    return ++_damaged == 20;
  }

  /// A song from an https server didn't open: was it for the server's certificate? mpv's own reason isn't always heard
  /// (FFmpeg tells only the first player), so the app looks for itself, sending nothing.
  Future<void> _wasItTheCertificate(Uri song) async {
    final trusted = JustAudioMpv.trustedCertificates;
    try {
      final c = await SecureSocket.connect(song.host, song.port,
          context: trusted == null ? null : (SecurityContext()..setTrustedCertificates(trusted)),
          timeout: const Duration(seconds: 5));
      c.destroy();
    } catch (e) {
      if (refusesCertificate(e)) JustAudioMpv.onUntrusted?.call(song.host);
    }
  }

  void _updateDuration(Duration duration) {
    final start = _currentMedia?.start;
    final end = _currentMedia?.end;
    if (end != null) duration = end;
    if (start != null) duration -= start;
    _duration = duration;
  }

  PlaylistMode _loopModeToPlaylistMode(LoopModeMessage loopMode) {
    return switch (loopMode) {
      LoopModeMessage.off => PlaylistMode.none,
      LoopModeMessage.one => PlaylistMode.single,
      LoopModeMessage.all => PlaylistMode.loop,
    };
  }

  LoopModeMessage _playlistModeToLoopMode(PlaylistMode playlistMode) {
    return switch (playlistMode) {
      PlaylistMode.none => LoopModeMessage.off,
      PlaylistMode.single => LoopModeMessage.one,
      PlaylistMode.loop => LoopModeMessage.all,
    };
  }

  @override
  Stream<PlaybackEventMessage> get playbackEventMessageStream =>
      _eventController.stream;

  @override
  Stream<PlayerDataMessage> get playerDataMessageStream =>
      _dataController.stream;

  /// Updates the playback event
  void _updatePlaybackEvent() {
    _eventController.add(PlaybackEventMessage(
      processingState: _processingState,
      updateTime: DateTime.now(),
      updatePosition: _position,
      bufferedPosition: _bufferedPosition,
      duration: _duration,
      icyMetadata: null,
      currentIndex: _currentIndex,
      androidAudioSessionId: null,
      errorCode: _errorCode,
      errorMessage: _errorMessage,
    ));
  }

  @override
  Future<LoadResponse> load(LoadRequest request) async {
    _logger.finest('load(${request.toMap()})');
    _mediaOpened = false;
    _loadCompleter = Completer();
    _currentIndex = request.initialIndex ?? 0;
    _song.forget(); // a new queue
    _heard = Duration.zero;
    _damaged = 0;
    _wentOn = null;
    final relayed = [..._relayed];
    _relayed.clear();
    _setPosition = null;
    _startAt = _landing = null;
    _bufferedPosition = Duration.zero;
    _position = request.initialPosition ?? Duration.zero;
    _duration = null;
    _processingState = ProcessingStateMessage.loading;
    _errorCode = null;
    _errorMessage = null;
    _updatePlaybackEvent();

    if (request.audioSourceMessage is ConcatenatingAudioSourceMessage) {
      final audioSource =
          request.audioSourceMessage as ConcatenatingAudioSourceMessage;
      final playable = Playlist(
          audioSource.children.map(_convertAudioSourceIntoMediaKit).toList(),
          index: _currentIndex);

      _startIn(playable.medias.elementAtOrNull(_currentIndex), _currentIndex, _position);
      await _player.open(playable, play: _playing);
    } else {
      final playable =
          _convertAudioSourceIntoMediaKit(request.audioSourceMessage);
      _logger.finest('playable is ${playable.toString()}');
      _startIn(playable, 0, _position);
      await _player.open(playable, play: _playing);
    }
    _mediaOpened = true;
    _forgetRelayed(relayed);

    _updatePlaybackEvent();
    final duration = await _loadCompleter?.future;
    return LoadResponse(duration: duration);
  }

  @override
  Future<PlayResponse> play(PlayRequest request) async {
    _playing = true;
    if (_mediaOpened) {
      await _player.play();
    }
    return PlayResponse();
  }

  @override
  Future<PauseResponse> pause(PauseRequest request) async {
    _playing = false;
    if (_mediaOpened) {
      await _player.pause();
    }
    return PauseResponse();
  }

  // ── Encore's additions: volume, sound filters, output device ──

  double _volume = 1, _pitch = 1;

  Future<void> _set(String key, String value) async {
    final p = _player.platform;
    if (p is NativePlayer) await p.setProperty(key, value);
  }

  Future<String> _get(String key) async {
    final p = _player.platform;
    return p is NativePlayer ? await p.getProperty(key) : '';
  }

  /// The song mpv opens next, [media] at [index] in the queue, starts at [position].
  void _startIn(Media? media, int index, Duration position) {
    _setPosition = null;
    if (position <= Duration.zero) return;
    _landing = position;
    if (media?.start case final start?) {
      _setPosition = start + position; // a piece of a file: media_kit has a "start" of its own for it
    } else {
      _startAt = (index, position);
    }
  }

  /// mpv is about to open a song (it waits for this): the one a [seek] asked for starts at the place it asked for.
  /// (media_kit takes the "start" back when the song ends.)
  Future<void> _opening() async {
    // the queue isn't over any more: media_kit notices only while it plays, and would start the queue again on Play
    final native = _player.platform;
    if (native is NativePlayer) native.state = native.state.copyWith(completed: false);
    final to = _startAt;
    // another song can still be on its way in, when the queue changed right before
    if (to == null || await _get('playlist-playing-pos') != '${to.$1}') return;
    _startAt = null;
    await _set('start', (to.$2.inMilliseconds / 1000).toStringAsFixed(3));
  }

  /// This player's volume times the app's volume. The extra gain is a filter; an mpv without that filter (the one
  /// for Windows) gets it here, as a volume above 100 %.
  Future<void> applyVolume() => _player.setVolume(mpvVolume(_volume, JustAudioMpv.masterVolume) *
      (JustAudioMpv.has('volume') ? 1 : pow(10, JustAudioMpv.boostDb / 60)));

  /// mpv's volume (0..100) for a player volume and the app's volume. mpv's volume is cubic: 50 % is a gain of
  /// 0.125 (−18 dB). just_audio's volume is linear, as on Android, and Encore sets it to exact levels (ReplayGain:
  /// −6 dB is 0.5; crossfades; the dip under the DJ), so it goes in as its cube root and comes out as asked. The app's
  /// own volume stays as mpv has it (a slider that feels even all the way).
  static double mpvVolume(double volume, double master) =>
      (pow(volume.clamp(0.0, 1.0), 1 / 3) * master.clamp(0.0, 1.0) * 100).toDouble();

  /// The filter chain mpv runs: pitch, then the shared filters, then the extra gain, then (with [meter]) the
  /// level meter, which changes nothing in the sound. With [has] (see findFilters), what mpv lacks is left out.
  static String filterChain(String shared, double pitch, double gainDb, {bool meter = false, Set<String>? has}) {
    bool can(String filter) => has?.contains(filter) ?? true;
    final lavfi = [
      for (final f in shared.split(','))
        if (f.isNotEmpty && can(f.split('=').first)) f,
      if (gainDb.abs() > 0.01 && can('volume')) 'volume=volume=${gainDb.toStringAsFixed(2)}dB',
    ].join(',');
    return [
      if ((pitch - 1).abs() > 0.001 && can('rubberband')) 'rubberband=pitch-scale=${pitch.toStringAsFixed(4)}',
      // the equalizer takes no FLAC as it is, and libavfilter converts it with aresample: without that, mpv does
      if (lavfi.isNotEmpty && !can('aresample')) 'format=format=floatp',
      if (lavfi.isNotEmpty) 'lavfi=[$lavfi]',
      if (meter) meterFilter,
    ].join(',');
  }

  // ── How loud the sound is right now (the full-screen player's sound wave) ──

  /// Measures the sound as it passes, about 40 times a second: the highest peak and the average loudness of
  /// each short piece, left for [level] to read. It sits last, so it measures what the equalizer made of the
  /// song, before the volume (the wave is as tall at a quiet volume). Costs about half a percent of one core.
  static const meterFilter =
      '@meter:lavfi=[asetnsamples=n=1024:p=0,astats=metadata=1:reset=1:measure_perchannel=none:measure_overall=Peak_level+RMS_level]';

  /// Whether this FFmpeg (mpv's "ffmpeg-version") has the meter's options (findFilters says whether it has the
  /// filters at all). A filter mpv can't build leaves a song with no sound, so an FFmpeg older than 5 gets no
  /// meter. Builds named after a commit rather than a number ("N-112233-g…", "git-2025-…") are newer than that.
  static bool meterWorksOn(String ffmpegVersion) {
    final v = ffmpegVersion.trim();
    if (v.isEmpty) return false;
    final m = RegExp(r'^n?(\d+)\.').firstMatch(v);
    if (m != null) return int.parse(m.group(1)!) >= 5;
    return v.startsWith('N-') || v.startsWith('git-');
  }

  /// The meter's reading out of mpv's "af-metadata/meter" ({"lavfi.astats.Overall.Peak_level":"-3.2",…}):
  /// (peak, average) in dB below full scale, or null when there's no reading. Silence reads -inf: -120.
  static (double, double)? parseLevel(String metadata) {
    double? db(String key) {
      final m = RegExp('"lavfi\\.astats\\.Overall\\.$key"\\s*:\\s*"([^"]*)"').firstMatch(metadata);
      if (m == null) return null;
      final v = double.tryParse(m.group(1)!);
      if (v == null || v.isNaN) return m.group(1)!.contains('inf') ? -120 : null;
      return v.clamp(-120.0, 0.0).toDouble();
    }

    final peak = db('Peak_level'), rms = db('RMS_level');
    return peak == null || rms == null ? null : (peak, rms);
  }

  bool _meter = false;

  /// (peak, average) in dB of what this player is playing right now, or null: paused, nothing loaded, or no
  /// meter. Asked as a whole and never by key: mpv 0.37 crashes on "af-metadata/meter/by-key/…".
  Future<(double, double)?> level() async {
    final p = _player.platform;
    if (!_meter || !_playing || !_mediaOpened || p is! NativePlayer) return null;
    try {
      return parseLevel(await p.getProperty('af-metadata/meter'));
    } catch (_) {
      return null; // the player was closed meanwhile
    }
  }

  Future<void> applyFilters() async {
    try {
      final p = _player.platform;
      _meter = JustAudioMpv.meter &&
          JustAudioMpv.has('asetnsamples') &&
          JustAudioMpv.has('astats') &&
          p is NativePlayer &&
          meterWorksOn(await p.getProperty('ffmpeg-version'));
      await _set(
          'af',
          filterChain(JustAudioMpv.filters, _pitch, JustAudioMpv.boostDb,
              meter: _meter, has: JustAudioMpv.filtersHere));
      if (!JustAudioMpv.has('volume')) await applyVolume(); // the extra gain goes there
    } catch (e) {
      _logger.warning('sound filters not applied: $e');
      _meter = false;
      await _set('af', '');
    }
  }

  /// Where the sound goes: the device chosen, or the system's default ('auto') while that one can't be used
  /// (headphones off, a cable out). mpv has no fallback for a device it's told to use: every song would fail.
  String? get deviceNow => JustAudioMpv.device == null ? null : (_deviceGone ? 'auto' : JustAudioMpv.device);
  bool _deviceGone = false;

  /// "wasapi/{…}": a device of the computer's, not one of mpv's own names ('auto', 'null').
  static bool _isReal(String device) => device.contains('/');

  /// A device was chosen, or [devices] changed.
  Future<void> applyDevice() async {
    final d = JustAudioMpv.device;
    if (d == null) return;
    final listed = devices.map((x) => x.name); // (empty, or only 'auto', before mpv has looked)
    _deviceGone = _isReal(d) && listed.any(_isReal) && !listed.contains(d);
    await _useDevice(d);
  }

  String? _deviceSet;
  Future<void> _useDevice(String d) async {
    final to = _deviceGone ? 'auto' : d;
    if (to == _deviceSet) return; // (another device came or went)
    _deviceSet = to;
    // it can go in the middle of a song: with this mpv goes on without sound, instead of ending the song, and
    // [_outputIs] hears of it
    await _set('audio-fallback-to-null', _isReal(to) ? 'yes' : 'no');
    await _set('audio-device', to);
  }

  Future<void> _devicesChanged() async {
    try {
      await applyDevice();
    } catch (_) {} // the player was closed meanwhile
  }

  /// mpv's output is [ao] now. 'null' is the silent one: the chosen device couldn't be opened.
  Future<void> _outputIs(String ao) async {
    final d = JustAudioMpv.device;
    if (ao != 'null' || d == null || !_isReal(d) || _deviceGone) return;
    _logger.warning("$d can't be used: the sound goes to the default device");
    _deviceGone = true;
    await _useDevice(d);
  }

  List<AudioDevice> get devices => _player.state.audioDevices;
  Stream<List<AudioDevice>> get devicesStream => _player.stream.audioDevices;

  @override
  Future<SetVolumeResponse> setVolume(SetVolumeRequest request) async {
    _volume = request.volume;
    await applyVolume();
    return SetVolumeResponse();
  }

  @override
  Future<SetSkipSilenceResponse> setSkipSilence(SetSkipSilenceRequest request) async =>
      SetSkipSilenceResponse(); // a shared filter on desktop (see JustAudioMpv.setFilters)

  @override
  Future<SetSpeedResponse> setSpeed(SetSpeedRequest request) {
    return _player.setRate(request.speed).then((_) => SetSpeedResponse());
  }

  @override
  Future<SetPitchResponse> setPitch(SetPitchRequest request) async {
    _pitch = request.pitch;
    await applyFilters();
    _dataController.add(PlayerDataMessage(pitch: _pitch));
    return SetPitchResponse();
  }

  @override
  Future<SetLoopModeResponse> setLoopMode(SetLoopModeRequest request) async {
    await _player.setPlaylistMode(_loopModeToPlaylistMode(request.loopMode));
    return SetLoopModeResponse();
  }

  @override
  Future<SetShuffleModeResponse> setShuffleMode(
      SetShuffleModeRequest request) async {
    bool shuffling = request.shuffleMode != ShuffleModeMessage.none;
    await _player.setShuffle(shuffling);

    _dataController.add(PlayerDataMessage(
        shuffleMode:
            shuffling ? ShuffleModeMessage.all : ShuffleModeMessage.none));
    return SetShuffleModeResponse();
  }

  @override
  Future<SeekResponse> seek(SeekRequest request) async {
    _logger.finest('seek(${request.toMap()})');
    _startAt = _landing = null;
    final index = request.index, position = request.position;
    // another song: mpv can't seek in it before it's open, and until then still has the last one's length. It's
    // told where to start as it opens the song (mpv leaves the song it's already on as it is)
    final opens = index != null && await _get('playlist-pos') != '$index';
    if (opens) _startIn(_player.state.playlist.medias.elementAtOrNull(index), index, position ?? Duration.zero);
    if (index != null) {
      // (media_kit's jump starts the player; paused, the song before could then even end, and Play begin at 0:00)
      _playing ? await _player.jump(index) : await _set('playlist-pos', '$index');
    }

    if (position != null) {
      _position = position;

      final start = _currentMedia?.start;
      var nativePosition = position;
      if (start != null) nativePosition += start;
      if (opens) {
        // (see _opening; 0:00 is where it starts anyway)
      } else {
        // a song mpv is still opening (its turn has just come) can't be sought in yet: once its length is known
        _setPosition = nativePosition;
        if (await _get('duration') != '' || await _get('time-pos') != '') {
          _setPosition = null;
          await _player.seek(nativePosition);
        }
      }
    } else {
      _position = Duration.zero;
    }

    // the queue isn't over any more: mpv doesn't say so for the song it's already on
    if (!opens && _processingState == ProcessingStateMessage.completed) _processingState = ProcessingStateMessage.ready;

    // reset position on seek
    _updatePlaybackEvent();
    return SeekResponse();
  }

  @override
  Future<ConcatenatingInsertAllResponse> concatenatingInsertAll(
      ConcatenatingInsertAllRequest request) async {
    // _logger.fine('concatenatingInsertAll(${request.toMap()})');
    // each one is added at the end, then moved to its place (mpv's playlist-move puts it before `to`)
    var at = request.index;
    for (final source in request.children) {
      await _player.add(_convertAudioSourceIntoMediaKit(source));
      final last = _player.state.playlist.medias.length - 1;
      if (at >= 0 && at < last) await _player.move(last, at);
      at++;
    }

    return ConcatenatingInsertAllResponse();
  }

  @override
  Future<ConcatenatingRemoveRangeResponse> concatenatingRemoveRange(
      ConcatenatingRemoveRangeRequest request) async {
    for (var i = request.startIndex; i < request.endIndex; i++) {
      await _player.remove(request.startIndex);
    }

    return ConcatenatingRemoveRangeResponse();
  }

  @override
  Future<ConcatenatingMoveResponse> concatenatingMove(
      ConcatenatingMoveRequest request) {
    return _player
        .move(
            request.currentIndex,
            // not sure why, but apparently there's an underlying difference between just_audio's move implementation
            // and media_kit, so let's fix it
            request.currentIndex > request.newIndex
                ? request.newIndex
                : request.newIndex + 1)
        .then((_) => ConcatenatingMoveResponse());
  }

  /// Release the resources used by this player.
  Future<void> release() async {
    _logger.info('releasing player resources');
    _mediaOpened = false;
    await _player.dispose();
    _forgetRelayed(_relayed);
    // cancel all stream subscriptions
    for (final StreamSubscription subscription in _streamSubscriptions) {
      unawaited(subscription.cancel());
    }
    _streamSubscriptions.clear();
  }

  final _relayed = <String>[];

  /// The address mpv gets for [uri]: where mpv can't check an https server itself, one that carries your login goes
  /// through [JustAudioMpv.relay]. (A radio station has nothing of yours to give away, and goes straight.)
  String _checked(String uri, Uri? u) {
    final relay = JustAudioMpv.relay;
    if (relay == null || u == null || !u.isScheme('https')) return uri;
    if (!u.queryParameters.keys.any(const {'t', 'p', 'token', 'apiKey'}.contains)) return uri;
    if (u.path.toLowerCase().endsWith('.m3u8')) return uri; // a station too: its pieces are found beside this address
    _relayed.add(relay.address(u));
    return _relayed.last;
  }

  void _forgetRelayed(List<String> old) {
    for (final a in old) {
      JustAudioMpv.relay?.forget(a);
    }
  }

  /// Converts an [AudioSourceMessage] into a [Media] for playback
  Media _convertAudioSourceIntoMediaKit(AudioSourceMessage audioSource) {
    switch (audioSource) {
      case final UriAudioSourceMessage uriSource:
        final u = Uri.tryParse(uriSource.uri);
        // where it comes from, without the login (t, s, u, p)
        _logger.fine('open ${u?.scheme}://${u?.host}${u?.path} '
            '${u?.queryParameters.keys.where((k) => !const {'t', 's', 'u', 'p'}.contains(k)).map((k) => '$k=${u.queryParameters[k]}').join('&')}');
        return Media(_checked(uriSource.uri, u), httpHeaders: audioSource.headers);

      // removed because it doesn't seem to be actually working.
      // Related media-kit issue: https://github.com/media-kit/media-kit/issues/28
      // case final SilenceAudioSourceMessage silenceSource:
      //   // from https://github.com/bleonard252/just_audio_mpv/blob/main/lib/src/mpv_player.dart#L137
      //   return Media(
      //     'av://lavfi:anullsrc=d=${silenceSource.duration.inMilliseconds}ms',
      //     extras: {'overrideDuration': silenceSource.duration},
      //   );

      case final ClippingAudioSourceMessage clippingSource:
        return Media(clippingSource.child.uri,
            start: clippingSource.start, end: clippingSource.end);

      default:
        throw UnsupportedError(
            '${audioSource.runtimeType} is currently not supported');
    }
  }
}

/// Which song mpv is on, followed through changes to the queue. media_kit announces every change (a song added,
/// taken out, moved) as a new playlist, and a moved song first at its old place, its new place a moment later.
/// Only a different song is a song change; the same song at another place is the queue changing around it.
class PlayingSong<T extends Object> {
  T? _song;
  int _index = -1;

  /// A new queue is being loaded: its first playlist says which song it starts on.
  void forget() {
    _song = null;
    _index = -1;
  }

  /// Takes the playlist as media_kit just gave it. True when mpv has moved on to another song.
  bool changed(List<T> songs, int index) {
    final at = index >= 0 && index < songs.length ? songs[index] : null;
    final was = _song;
    if (was == null) {
      // the first playlist of a queue: where it starts (load sets the starting position and length itself)
      _song = at;
      _index = index;
      return false;
    }
    if (index != _index) {
      _index = index;
      if (identical(at, was)) return false; // the same song at a new place: songs before it came or went
      _song = at;
      return true;
    }
    if (identical(at, was)) return false; // the queue changed somewhere else
    // another song at the same place. The playing one is still in the queue: it was moved, or a song was put
    // before it, and its new place is yet to come. It's gone: it was taken out, and the next one plays
    if (songs.any((s) => identical(s, was))) return false;
    _song = at;
    return true;
  }
}
