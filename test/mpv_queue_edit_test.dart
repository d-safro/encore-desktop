import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio_mpv/mediakit_player.dart';

/// The playlists media_kit gives for each change to the queue, as mpv really sends them (taken from a run against
/// libmpv): the playing song must keep its place and length through all of them, and only another song is a change.
void main() {
  // songs are told apart as media_kit's Media are: by being the same object
  final a = Object(), b = Object(), c = Object(), x = Object();

  PlayingSong<Object> playing(List<Object> queue, int index) => PlayingSong<Object>()..changed(queue, index);

  test('the first playlist of a queue is where it starts, not a song change', () {
    final s = PlayingSong<Object>();
    expect(s.changed([a, b, c], 1), isFalse, reason: 'a queue restored at 1:30 of its second song stays there');
    expect(s.changed([a, b, c], 1), isFalse, reason: 'mpv says the same place again once it has opened');
  });

  test('a song added after the playing one: the same song', () {
    final s = playing([a, b], 0);
    expect(s.changed([a, b, x], 0), isFalse); // added at the end
    expect(s.changed([a, x, b], 0), isFalse); // then moved up to play next
  });

  test('a song put before the playing one: the same song, one place on', () {
    final s = playing([a, b], 1);
    expect(s.changed([a, b, x], 1), isFalse); // added at the end
    expect(s.changed([x, a, b], 1), isFalse, reason: 'moved to the front: mpv has yet to say the playing place');
    expect(s.changed([x, a, b], 2), isFalse, reason: 'the playing song at its new place');
  });

  test('a song taken out before the playing one: the same song, one place back', () {
    final s = playing([a, b, c], 2);
    expect(s.changed([b, c], 1), isFalse);
    expect(s.changed([b, c], 1), isFalse);
  });

  test('the playing song dragged to another place: the same song', () {
    final s = playing([a, b, c], 1);
    expect(s.changed([b, a, c], 1), isFalse, reason: 'the queue in its new order, the old place still');
    expect(s.changed([b, a, c], 0), isFalse);
  });

  test('on to the next song, or a song picked: a song change', () {
    final s = playing([a, b, c], 0);
    expect(s.changed([a, b, c], 1), isTrue);
    expect(s.changed([a, b, c], 1), isFalse);
    expect(s.changed([a, b, c], 0), isTrue);
  });

  test('the playing song taken out: the next one plays, at the same place', () {
    final s = playing([a, b, c], 1);
    expect(s.changed([a, c], 1), isTrue);
    expect(s.changed([a, c], 1), isFalse);
  });

  test('the last song taken out while it plays: back to the one before', () {
    final s = playing([a, b], 1);
    expect(s.changed([a], 0), isTrue);
  });

  test('a new queue starts over: its first song is not compared with the old queue\'s', () {
    final s = playing([a, b], 1);
    s.forget();
    expect(s.changed([c, x], 0), isFalse);
    expect(s.changed([c, x], 1), isTrue);
  });

  test('the same file twice in a row is two songs', () {
    final first = Object(), second = Object(); // two queue entries of one file
    final s = playing([first, second], 0);
    expect(s.changed([first, second], 1), isTrue);
  });
}
