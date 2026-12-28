import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';
import 'package:just_audio_mpv/just_audio_mpv.dart';
import 'package:just_audio_mpv/relay.dart';

import 'support/real_mpv.dart';

/// Songs over https: only from a server whose certificate this computer trusts, and the address, which has the login
/// in it, only told to such a server. Certificates are made here with openssl.
void main() {
  final skip = noMpv ?? (Process.runSync('sh', ['-c', 'command -v openssl']).exitCode == 0 ? null : 'no openssl');
  late Directory dir;
  final song = tone(30);

  Future<void> openssl(String args) async {
    final r = await Process.run('sh', ['-c', 'openssl $args'], workingDirectory: dir.path);
    if (r.exitCode != 0) fail('openssl: ${r.stderr}');
  }

  setUpAll(() async {
    if (skip != null) return;
    await setUpMpv();
    dir = Directory.systemTemp.createTempSync('encore-tls');
    // someone's own authority (ca), a server it vouches for (good), one it vouches for under another name (other),
    // and one nobody vouches for (self)
    await openssl('req -x509 -newkey rsa:2048 -nodes -keyout ca.key -out ca.crt -days 30 -subj "/CN=Test authority"');
    for (final (name, san) in [('good', 'IP:127.0.0.1'), ('other', 'DNS:music.example.test')]) {
      File('${dir.path}/$name.ext').writeAsStringSync('subjectAltName=$san');
      await openssl('req -newkey rsa:2048 -nodes -keyout $name.key -out $name.csr -subj "/CN=$name"');
      await openssl('x509 -req -in $name.csr -CA ca.crt -CAkey ca.key -CAcreateserial -days 30 -extfile $name.ext -out $name.crt');
    }
    await openssl('req -x509 -newkey rsa:2048 -nodes -keyout self.key -out self.crt -days 30 -subj "/CN=self" '
        '-addext "subjectAltName=IP:127.0.0.1"');
  });
  tearDownAll(() => skip == null ? dir.deleteSync(recursive: true) : null);

  final asked = <String>[], untrusted = <String>[];

  /// A server with that certificate (null: plain http) and its song's address.
  Future<Uri> server(String? certificate) async {
    final s = certificate == null
        ? await HttpServer.bind(InternetAddress.loopbackIPv4, 0)
        : await HttpServer.bindSecure(
            InternetAddress.loopbackIPv4,
            0,
            SecurityContext()
              ..useCertificateChain('${dir.path}/$certificate.crt')
              ..usePrivateKey('${dir.path}/$certificate.key'),
          );
    addTearDown(() => s.close(force: true));
    s.listen((r) async {
      asked.add('${r.uri}');
      final from = int.parse(RegExp(r'bytes=(\d+)-').firstMatch(r.headers.value('range') ?? '')?[1] ?? '0');
      r.response
        ..statusCode = r.headers.value('range') == null ? 200 : 206
        ..headers.set('content-type', 'audio/wav')
        ..headers.set('accept-ranges', 'bytes')
        ..headers.set('content-range', 'bytes $from-${song.length - 1}/${song.length}')
        ..contentLength = song.length - from
        ..add(song.sublist(from));
      await r.response.close().catchError((_) {});
    }, onError: (_) {});
    return Uri.parse('${certificate == null ? 'http' : 'https'}://127.0.0.1:${s.port}/rest/stream?u=me&t=secret&s=x&id=1');
  }

  Future<bool> plays(Uri uri) async {
    final player = newPlayer();
    addTearDown(player.dispose);
    try {
      await player.setAudioSource(AudioSource.uri(uri)).timeout(const Duration(seconds: 8));
    } on Exception {
      return false;
    }
    player.play().ignore();
    if (!await until(() async => player.position > const Duration(seconds: 1))) return false;
    await player.seek(const Duration(seconds: 20));
    await wait(800);
    expect(player.position, greaterThan(const Duration(seconds: 20)), reason: 'a jump in it works too');
    return true;
  }

  // mpv checking by itself (Linux), and through the app's own connections (Windows)
  for (final relayed in [false, true]) {
    group(relayed ? 'through the relay:' : 'mpv itself:', () {
      setUp(() async {
        asked.clear();
        untrusted.clear();
        JustAudioMpv.onUntrusted = untrusted.add;
        final was = JustAudioMpv.trustedCertificates;
        JustAudioMpv.trustedCertificates = '${dir.path}/ca.crt';
        if (relayed) {
          JustAudioMpv.relay = await SecureRelay.start(
            client: HttpClient(context: SecurityContext()..setTrustedCertificates('${dir.path}/ca.crt')),
            untrusted: untrusted.add,
          );
        }
        addTearDown(() async {
          JustAudioMpv.trustedCertificates = was;
          JustAudioMpv.onUntrusted = null;
          await JustAudioMpv.relay?.close();
          JustAudioMpv.relay = null;
        });
      });

      test('a server with a trusted certificate plays', () async {
        expect(await plays(await server('good')), isTrue);
        expect(untrusted, isEmpty);
      });

      test('a server without https plays', () async {
        expect(await plays(await server(null)), isTrue);
        expect(untrusted, isEmpty);
      });

      for (final (what, certificate) in [('its own certificate', 'self'), ('a certificate for another name', 'other')]) {
        test('a server with $what is told nothing, and the reason is known', () async {
          expect(await plays(await server(certificate)), isFalse);
          expect(asked, isEmpty, reason: 'the address has the login in it');
          expect(await until(() async => untrusted.isNotEmpty), isTrue);
          expect(untrusted.toSet(), {'127.0.0.1'});
        });
      }
    }, skip: skip);
  }

  test('a station whose address is a list of pieces is fetched by mpv itself: the pieces are beside the list, not '
      'in the relay', () async {
    JustAudioMpv.relay = await SecureRelay.start(
      client: HttpClient(context: SecurityContext()..setTrustedCertificates('${dir.path}/ca.crt')),
    );
    addTearDown(() async {
      await JustAudioMpv.relay?.close();
      JustAudioMpv.relay = null;
    });
    final was = JustAudioMpv.trustedCertificates;
    JustAudioMpv.trustedCertificates = '${dir.path}/ca.crt';
    addTearDown(() => JustAudioMpv.trustedCertificates = was);
    final s = await HttpServer.bindSecure(
      InternetAddress.loopbackIPv4,
      0,
      SecurityContext()
        ..useCertificateChain('${dir.path}/good.crt')
        ..usePrivateKey('${dir.path}/good.key'),
    );
    addTearDown(() => s.close(force: true));
    final paths = <String>[];
    s.listen((r) async {
      paths.add(r.uri.path);
      r.response.headers.set('content-type', 'application/vnd.apple.mpegurl');
      r.response.write('#EXTM3U\n#EXT-X-TARGETDURATION:4\n#EXTINF:4,\npiece0.aac\n#EXT-X-ENDLIST\n');
      await r.response.close().catchError((_) {});
    }, onError: (_) {});
    final player = newPlayer();
    addTearDown(player.dispose);
    player.setAudioSource(AudioSource.uri(Uri.parse('https://127.0.0.1:${s.port}/live/list.m3u8?token=x'))).ignore();
    expect(await until(() async => paths.contains('/live/piece0.aac')), isTrue, reason: '$paths');
  }, skip: skip);

  test('the relay asks for the song as it is, not packed: mpv did not ask for that', () async {
    final relay = await SecureRelay.start();
    addTearDown(relay.close);
    final from = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => from.close(force: true));
    final packed = <String?>[];
    from.listen((r) {
      packed.add(r.headers.value('accept-encoding'));
      r.response.close();
    });
    final client = HttpClient();
    addTearDown(() => client.close(force: true));
    await (await client.getUrl(Uri.parse(relay.address(Uri.parse('http://127.0.0.1:${from.port}/x'))))).close();
    expect(packed, ['identity']);
  });

  test('a song that is left is no longer fetched through the relay', () async {
    final relay = await SecureRelay.start();
    addTearDown(relay.close);
    var sent = 0;
    final gone = Completer<void>();
    final from = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(from.close);
    from.listen((s) async {
      s.done.ignore();
      s.listen((_) {}, onDone: () => gone.isCompleted ? null : gone.complete(), onError: (_) {});
      s.write('HTTP/1.1 200 OK\r\nContent-Type: audio/wav\r\nContent-Length: 100000000\r\n\r\n');
      while (!gone.isCompleted && sent < 100) {
        s.add(List.filled(100000, 1));
        sent++;
        await wait(50);
      }
      s.destroy();
    });
    final client = HttpClient();
    final r = await (await client.getUrl(Uri.parse(relay.address(Uri.parse('http://127.0.0.1:${from.port}/x'))))).close();
    await r.first;
    client.close(force: true);
    await gone.future.timeout(const Duration(seconds: 4));
    expect(sent, lessThan(90));
  });
}
