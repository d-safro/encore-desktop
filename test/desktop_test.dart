import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show Rect, SingleActivator;
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio_mpv/just_audio_mpv.dart' as mpv;

import 'package:encore_core/data/devices.dart';
import 'package:encore_core/data/models.dart';
import 'package:encore_core/ui/widgets.dart' show NameLink;
import 'package:encore_core/data/pairing.dart';
import 'package:encore_core/data/sync.dart';
import 'package:encore_core/data/updates.dart';
import 'package:encore/desktop/desktop.dart';
import 'package:encore/desktop/desktop_settings.dart';
import 'package:encore/desktop/updater.dart' show restartScript;
import 'package:encore/desktop/shortcuts.dart';
import 'package:encore/playback/desktop_audio.dart';

void main() {
  group('updates on GitHub releases', () {
    test('after a self-update the new copy starts only once the old one has ended', () async {
      if (!Platform.isLinux) return;
      final old = await Process.start('sleep', ['1']);
      final watch = Stopwatch()..start();
      final r = await Process.run('sh', ['-c', restartScript, 'true', '${old.pid}']);
      expect(r.exitCode, 0);
      expect(watch.elapsedMilliseconds, greaterThan(700));
    });

    const assets = [
      'encore-1.8.0-arm64-v8a.apk',
      'encore-1.8.0-armeabi-v7a.apk',
      'encore-1.8.0-x86_64.apk',
      'encore-1.8.0-universal.apk',
      'encore-1.8.0-linux-x86_64.tar.gz',
      'encore-1.8.0-1.fc44.x86_64.rpm',
      'encore_1.8.0_amd64.deb',
      'encore-bin-1.8.0-1-x86_64.pkg.tar.zst',
      'encore-1.8.0-windows-x64-setup.exe',
      'encore-1.8.0-windows-x64.zip',
      'SHA256SUMS.txt',
    ];

    test('the phone still only ever picks an APK', () {
      expect(pickApk(assets, ['arm64-v8a']), 'encore-1.8.0-arm64-v8a.apk');
      expect(pickApk(assets, ['x86_64']), 'encore-1.8.0-x86_64.apk');
      expect(pickApk(assets, ['mips']), 'encore-1.8.0-universal.apk');
      expect(pickApk(['encore-1.8.0-linux-x86_64.tar.gz', 'encore-1.8.0-1.fc44.x86_64.rpm'], ['x86_64']), isNull);
    });

    test('the desktop picks its own archive and RPM, never an APK', () {
      expect(pickLinuxAsset(assets, 'x86_64'), 'encore-1.8.0-linux-x86_64.tar.gz');
      expect(pickLinuxAsset(assets, 'aarch64'), isNull);
      expect(pickLinuxAsset(['encore-1.8.0-x86_64.apk'], 'x86_64'), isNull);
      expect(pickRpm(assets, 'x86_64'), 'encore-1.8.0-1.fc44.x86_64.rpm');
      expect(pickRpm(assets, 'aarch64'), isNull);
    });

    test('each package kind finds only its own file', () {
      expect(pickDeb(assets, 'x86_64'), 'encore_1.8.0_amd64.deb');
      expect(pickDeb(assets, 'aarch64'), isNull);
      expect(pickArchPackage(assets, 'x86_64'), 'encore-bin-1.8.0-1-x86_64.pkg.tar.zst');
      expect(pickArchPackage(assets, 'aarch64'), isNull);
      expect(pickWindowsAsset(assets), 'encore-1.8.0-windows-x64-setup.exe');
      expect(pickWindowsAsset(assets.where((n) => !n.endsWith('.exe')).toList()), isNull);
    });

    test('the new Windows and package files never confuse the phone or the Linux updater', () {
      const others = [
        'encore_1.8.0_amd64.deb',
        'encore-bin-1.8.0-1-x86_64.pkg.tar.zst',
        'encore-1.8.0-windows-x64-setup.exe',
        'encore-1.8.0-windows-x64.zip',
      ];
      expect(pickApk(others, ['x86_64', 'arm64-v8a']), isNull);
      expect(pickLinuxAsset(others, 'x86_64'), isNull);
      expect(pickRpm(others, 'x86_64'), isNull);
    });

    test('a system-installed copy is told the right command', () {
      const u = UpdateInfo(
        version: '1.8.0',
        notes: '',
        apkUrl: '',
        apkName: '',
        size: 0,
        sumsUrl: '',
        pageUrl: '',
        rpmUrl: 'https://x/encore-1.8.0-1.fc44.x86_64.rpm',
        debUrl: 'https://x/encore_1.8.0_amd64.deb',
        archUrl: 'https://x/encore-bin-1.8.0-1-x86_64.pkg.tar.zst',
      );
      expect(systemUpdateCommand(u, 'rpm'), 'sudo dnf install https://x/encore-1.8.0-1.fc44.x86_64.rpm');
      expect(systemUpdateCommand(u, 'deb'),
          'cd "\$(mktemp -d)" && curl -LO https://x/encore_1.8.0_amd64.deb && sudo apt install ./encore_1.8.0_amd64.deb');
      // pacman won't install an unsigned package from a URL: it's downloaded first
      expect(systemUpdateCommand(u, 'arch'),
          'cd "\$(mktemp -d)" && curl -LO https://x/encore-bin-1.8.0-1-x86_64.pkg.tar.zst && sudo pacman -U ./encore-bin-1.8.0-1-x86_64.pkg.tar.zst');
    });

    test("the checksum is the one for this file, not one whose name ends the same", () {
      final a = 'a' * 64, b = 'B' * 64;
      final sums = '$b  old-encore-1.8.0-linux-x86_64.tar.gz\n$a *encore-1.8.0-linux-x86_64.tar.gz\n';
      expect(checksumFor(sums, 'encore-1.8.0-linux-x86_64.tar.gz'), a);
      expect(checksumFor(sums, 'encore-1.8.0-windows-x64-setup.exe'), isNull);
      expect(checksumFor('not a checksum  encore.tar.gz', 'encore.tar.gz'), isNull);
    });

    test('a release with no checksums is never downloaded to be installed', () async {
      const u = UpdateInfo(
        version: '1.8.0',
        notes: '',
        apkUrl: 'https://x/encore-1.8.0-linux-x86_64.tar.gz',
        apkName: 'encore-1.8.0-linux-x86_64.tar.gz',
        size: 0,
        sumsUrl: '',
        pageUrl: '',
      );
      await expectLater(downloadUpdate(u, (_) {}), throwsFormatException);
    });

    test('how a Linux package was installed', () async {
      final root = await Directory.systemTemp.createTemp('encore-pkg');
      addTearDown(() => root.delete(recursive: true));
      // the RPM's copy runs from /usr/lib64/encore; one unpacked by hand isn't the package manager's to update
      expect(linuxPackageKind(root: root.path, exe: '/usr/lib64/encore/encore'), 'rpm');
      expect(linuxPackageKind(root: root.path, exe: '/home/me/Downloads/encore-1.8.0-linux-x86_64/app/encore'), 'none');
      await Directory('${root.path}/var/lib/pacman/local/encore-bin-1.8.0-1').create(recursive: true);
      expect(linuxPackageKind(root: root.path), 'arch');
      await File('${root.path}/var/lib/dpkg/info/encore.list').create(recursive: true);
      expect(linuxPackageKind(root: root.path), 'deb');
    });
  });

  group('desktop sound', () {
    test('nothing on: no filters', () {
      expect(desktopFilters(eq: false, gains: [6, 0, 0, 0, 0], skipSilence: false), '');
      expect(desktopFilters(eq: true, gains: [0, 0, 0, 0, 0], skipSilence: false), '');
    });

    test('equalizer bands and skip silence become libavfilter filters', () {
      final f = desktopFilters(eq: true, gains: [6, 0, -3, 0, 40], skipSilence: true);
      expect(f.split(',equalizer').length, 3); // three bands not flat
      expect(f, contains('equalizer=f=60:t=o:w=2:g=6.0'));
      expect(f, contains('equalizer=f=910:t=o:w=2:g=-3.0'));
      expect(f, contains('equalizer=f=14000:t=o:w=2:g=15.0')); // held to the limit
      expect(f, contains('silenceremove='));
    });

    test('mpv gets pitch, the shared filters and the ReplayGain boost in one chain', () {
      expect(mpv.MediaKitPlayer.filterChain('', 1, 0), '');
      expect(mpv.MediaKitPlayer.filterChain('equalizer=f=60:t=o:w=2:g=3.0', 1, 0), 'lavfi=[equalizer=f=60:t=o:w=2:g=3.0]');
      expect(
        mpv.MediaKitPlayer.filterChain('a=1', 1.1, 2.5),
        'rubberband=pitch-scale=1.1000,lavfi=[a=1,volume=volume=2.50dB]',
      );
    });

    // the libmpv that comes with Encore for Windows: FFmpeg's equalizer and nothing else Encore uses. A filter it
    // hasn't got leaves the song without any sound
    test('an mpv with few filters gets only the ones it has', () {
      const windows = {'equalizer'};
      final eq = desktopFilters(eq: true, gains: [6, 0, 0, 0, 0], skipSilence: true);
      expect(
        mpv.MediaKitPlayer.filterChain(eq, 1.1, 2.5, has: windows),
        'format=format=floatp,lavfi=[equalizer=f=60:t=o:w=2:g=6.0]',
        reason: 'mpv converts the sound for the equalizer: FLAC, which it does not take as it is, too',
      );
      expect(mpv.MediaKitPlayer.filterChain('', 1.1, 2.5, has: windows), '');
      expect(mpv.MediaKitPlayer.filterChain(eq, 1, 0, has: const {}), '');
      const all = {'equalizer', 'silenceremove', 'volume', 'asetnsamples', 'astats', 'aresample', 'rubberband'};
      expect(mpv.MediaKitPlayer.filterChain(eq, 1.1, 2.5, has: all), mpv.MediaKitPlayer.filterChain(eq, 1.1, 2.5));
    });

    test('what mpv lacks is said, and only that', () {
      addTearDown(() => mpv.JustAudioMpv.filtersHere = null);
      const effects = ['pitch', 'skipSilence', 'soundWave'];
      expect(effects.map(soundEffectMissing), everyElement(isNull), reason: 'not asked yet');
      mpv.JustAudioMpv.filtersHere = const {'equalizer'};
      expect(effects.map(soundEffectMissing), everyElement(contains("Doesn't work on this computer")));
      mpv.JustAudioMpv.filtersHere = const {'silenceremove', 'asetnsamples', 'astats'};
      expect(soundEffectMissing('pitch'), isNotNull);
      expect(soundEffectMissing('skipSilence'), isNull);
      expect(soundEffectMissing('soundWave'), isNull);
    });

    test('a server whose certificate is not trusted is named, with what to do', () {
      expect(untrustedMessage('music.example.test'), allOf(contains('music.example.test'), contains('certificate')));
    });

    test('output devices: the system default first, each device once, by kind', () {
      final list = outputDevices(const [
        mpv.AudioDevice('auto', 'Autoselect device'),
        mpv.AudioDevice('pipewire', 'Default (pipewire)'),
        mpv.AudioDevice('pipewire/alsa_output.pci-0000_c5_00.6.analog-stereo', 'Ryzen HD Audio Controller Analog Stereo'),
        mpv.AudioDevice('pipewire/bluez_output.A4_C1_39_18_22_1F.1', 'soundcore P20i'),
        mpv.AudioDevice('pipewire/alsa_output.pci-0000_c5_00.1.hdmi-stereo', 'Radeon HDMI'),
        mpv.AudioDevice('pulse/bluez_output.A4_C1_39_18_22_1F.1', 'soundcore P20i'),
      ]);
      expect(list.map((d) => d.id).first, 'auto');
      expect(list.length, 4);
      expect(list.where((d) => d.name == 'soundcore P20i').single.kind, 'bluetooth');
      expect(list.where((d) => d.name == 'Radeon HDMI').single.kind, 'tv');
    });
  });

  group('devices', () {
    test('what a device plays survives the trip through the server', () {
      const s = RemoteState(
        songId: 's1',
        title: 'Song',
        artist: 'Artist',
        durationMs: 200000,
        positionMs: 10000,
        playing: true,
        volume: 0.4,
        queue: ['s0', 's1', 's2'],
        index: 1,
      );
      final back = RemoteState.fromJson({...s.toJson(), 'at': 1000});
      expect(back.title, 'Song');
      expect(back.queue, ['s0', 's1', 's2']);
      expect(back.index, 1);
      expect(back.volume, 0.4);
      // playing: the position moves on with the time since it was said; never past the end
      expect(back.positionAt(6000), 15000);
      expect(back.positionAt(10000000), 200000);
      expect(RemoteState.fromJson({...s.toJson(), 'playing': false, 'at': 1000}).positionAt(9000), 10000);
    });

    test('rubbish from the server is harmless', () {
      expect(RemoteState.fromJson(null).hasSong, isFalse);
      expect(RemoteState.fromJson({'volume': 7, 'queue': 'x'}).volume, 1.0);
      expect(RemoteDevice.fromJson({'name': 'no id'}), isNull);
    });
  });

  group('sync: the newest change wins', () {
    test('first time on a device: what your other devices have wins', () {
      expect(syncStep(local: '["a"]', last: null, lastAt: 0, server: '["b"]', serverAt: 5), SyncStep.take);
    });
    test('nothing on the server yet: send ours', () {
      expect(syncStep(local: '["a"]', last: null, lastAt: 0, server: null, serverAt: 0), SyncStep.send);
      expect(syncStep(local: null, last: null, lastAt: 0, server: null, serverAt: 0), SyncStep.none);
    });
    test('changed here: send; changed elsewhere: take; both the same: nothing', () {
      expect(syncStep(local: '["a","c"]', last: '["a"]', lastAt: 5, server: '["a"]', serverAt: 5), SyncStep.send);
      expect(syncStep(local: '["a"]', last: '["a"]', lastAt: 5, server: '["a","b"]', serverAt: 9), SyncStep.take);
      expect(syncStep(local: '["a"]', last: '["a"]', lastAt: 5, server: '["a"]', serverAt: 9), SyncStep.none);
    });
  });

  group('sign in with your phone', () {
    test('server addresses as typed', () {
      expect(serverBase('music.example.com/'), 'https://music.example.com');
      expect(serverBase(' http://127.0.0.1:4540 '), 'http://127.0.0.1:4540');
      expect(serverBase(''), '');
    });
    test('codes read in two groups', () {
      expect(const PairingCode('123456', 't', Duration(minutes: 5)).pretty, '123 456');
    });
  });

  group('window and keyboard', () {
    test('the saved window place is used only when it makes sense', () {
      expect(savedBounds('10,20,1280,820')?.width, 1280);
      expect(savedBounds('10,20,300,200'), isNull);
      expect(savedBounds('rubbish'), isNull);
      expect(savedBounds(null), isNull);
    });

    test('a window saved on a screen since unplugged is not put back there', () {
      const laptop = Rect.fromLTWH(0, 0, 1920, 1080);
      const tv = Rect.fromLTWH(1920, 0, 3840, 2160);
      expect(onSomeScreen(const Rect.fromLTWH(100, 100, 1280, 820), [laptop]), isTrue);
      expect(onSomeScreen(const Rect.fromLTWH(2500, 300, 1280, 820), [laptop, tv]), isTrue);
      expect(onSomeScreen(const Rect.fromLTWH(2500, 300, 1280, 820), [laptop]), isFalse);
      // only its bottom edge showing: the title bar can't be grabbed
      expect(onSomeScreen(const Rect.fromLTWH(100, -800, 1280, 820), [laptop]), isFalse);
    });

    test('no two shortcuts share a key', () {
      final seen = <String>{};
      for (final s in desktopShortcuts) {
        for (final a in s.activators.cast<SingleActivator>()) {
          final k = '${a.trigger.keyId}-${a.control}-${a.shift}-${a.alt}';
          expect(seen.add(k), isTrue, reason: '${s.id} shares ${a.trigger.keyLabel}');
        }
      }
    });

    test('space and arrows never fire while typing; search and quit do', () {
      final byId = {for (final s in desktopShortcuts) s.id: s};
      expect(byId['playPause']!.whileTyping, isFalse);
      expect(byId['next']!.whileTyping, isFalse);
      expect(byId['search']!.whileTyping, isTrue);
      final q = byId['quit']!.activators.single as SingleActivator;
      expect((q.trigger, q.control, q.shift), (LogicalKeyboardKey.keyQ, true, false));
    });

    test("the app's icon is found where an installer puts it", () {
      final tmp = Directory.systemTemp.createTempSync('encore-icons');
      expect(appIconInstalled([tmp.path]), isFalse);
      File('${tmp.path}/icons/hicolor/256x256/apps/dev.safro.encore.png').createSync(recursive: true);
      expect(appIconInstalled([tmp.path]), isTrue);
      tmp.deleteSync(recursive: true);
    });

    test("an earlier run's copy of the icon follows the logo; an installer's icons are left alone", () {
      final tmp = Directory.systemTemp.createTempSync('encore-icons');
      final assets = Directory('${tmp.path}/assets')..createSync();
      for (final size in [64, 256]) {
        File('${assets.path}/logo-$size.png').writeAsStringSync('new $size');
      }
      File at(String home, String dir, [String ext = 'png']) =>
          File('${tmp.path}/$home/icons/hicolor/$dir/apps/dev.safro.encore.$ext')..createSync(recursive: true);

      // run from its folder before: Encore's own copies, of the old logo
      at('run', '64x64').writeAsStringSync('old 64');
      at('run', '256x256').writeAsStringSync('old 256');
      expect(refreshOwnAppIcon(assets.path, '${tmp.path}/run'), isTrue);
      expect(at('run', '64x64').readAsStringSync(), 'new 64');
      expect(at('run', '256x256').readAsStringSync(), 'new 256');
      expect(Directory('${tmp.path}/run/icons/hicolor').listSync().whereType<File>(), isEmpty);
      expect(refreshOwnAppIcon(assets.path, '${tmp.path}/run'), isFalse); // nothing left to do

      // install.sh's icons (it leaves a scalable one too) are its own to replace
      at('installed', '64x64').writeAsStringSync('old 64');
      at('installed', 'scalable', 'svg').writeAsStringSync('<svg/>');
      expect(refreshOwnAppIcon(assets.path, '${tmp.path}/installed'), isFalse);
      expect(at('installed', '64x64').readAsStringSync(), 'old 64');

      // no icons of its own (a package's are with the system's): nothing is made
      expect(refreshOwnAppIcon(assets.path, '${tmp.path}/none'), isFalse);
      expect(Directory('${tmp.path}/none').existsSync(), isFalse);
      tmp.deleteSync(recursive: true);
    });

    test("a package's icon is not hidden by copies an earlier run left in your own icon folder", () {
      final tmp = Directory.systemTemp.createTempSync('encore-icons');
      File at(String home, String dir, [String ext = 'png']) =>
          File('${tmp.path}/$home/icons/hicolor/$dir/apps/dev.safro.encore.$ext')..parent.createSync(recursive: true);

      // run from its folder before, then installed from a package: Encore's own copies go
      at('run', '64x64').writeAsStringSync('old 64');
      at('run', '256x256').writeAsStringSync('old 256');
      expect(removeOwnAppIconCopies('${tmp.path}/run'), isTrue);
      expect(at('run', '64x64').existsSync(), isFalse);
      expect(at('run', '256x256').existsSync(), isFalse);
      expect(Directory('${tmp.path}/run/icons/hicolor').listSync().whereType<File>(), isEmpty);
      expect(removeOwnAppIconCopies('${tmp.path}/run'), isFalse); // nothing left to do

      // install.sh's icons (it leaves a scalable one too) are its own
      at('installed', '64x64').writeAsStringSync('old 64');
      at('installed', 'scalable', 'svg').writeAsStringSync('<svg/>');
      expect(removeOwnAppIconCopies('${tmp.path}/installed'), isFalse);
      expect(at('installed', '64x64').readAsStringSync(), 'old 64');

      // no copies at all: nothing changes
      expect(removeOwnAppIconCopies('${tmp.path}/none'), isFalse);
      tmp.deleteSync(recursive: true);
    });

    test('names link to the right pages', () {
      const song = Song(id: 's1', title: 'T', album: 'A', albumId: 'al1', artist: 'X', artistId: 'ar1');
      expect(NameLink.albumOf(song), '/album/al1');
      expect(NameLink.artistOf(song.artistId), '/artist/ar1');
      expect(NameLink.albumOf(const Song(id: 's2', title: 'T', albumId: '')), isNull);
      expect(NameLink.artistOf(''), isNull);
    });

    test('logs never carry the login', () {
      const line = 'Failed to open https://m.example/rest/stream?u=ann&t=abc123&s=salt9&v=1.16.1&id=42.';
      final out = scrubLogin(line);
      expect(out, isNot(contains('abc123')));
      expect(out, isNot(contains('salt9')));
      expect(out, isNot(contains('ann')));
      expect(out, contains('id=42'));
    });

    test('the autostart entry starts Encore in the tray', () {
      final e = autostartEntry('/home/me/.local/share/encore/app/encore');
      expect(e, contains('Exec="/home/me/.local/share/encore/app/encore" --hidden'));
      expect(e, contains('Icon=dev.safro.encore'));
    });

    test('the Flatpak\'s autostart entry is where the desktop reads it, and starts the Flatpak', () {
      const env = {'HOME': '/home/me', 'XDG_CONFIG_HOME': '/home/me/.var/app/dev.safro.encore/config'};
      expect(autostartFolder(env, flatpak: true), '/home/me/.config/autostart');
      expect(autostartFolder(env, flatpak: false), '/home/me/.var/app/dev.safro.encore/config/autostart');
      expect(autostartFolder({'HOME': '/home/me'}, flatpak: false), '/home/me/.config/autostart');
      final e = autostartEntry('/app/lib/encore/encore', flatpak: true);
      expect(e, contains('Exec=flatpak run dev.safro.encore --hidden'));
      expect(e, isNot(contains('/app/')));
    });
  });
}
