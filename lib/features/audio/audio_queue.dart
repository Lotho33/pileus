import 'dart:math';

import 'audio_track.dart';

enum AudioRepeat { off, all, one }

/// One place in the queue. Compared by identity: the same song can be queued
/// twice, and the player must tell the two apart.
class QueueEntry {
  final AudioTrack track;
  QueueEntry(this.track);
}

/// The play queue: what plays now and what comes after. Entries are kept in
/// play order; shuffle reorders what is still to come and turning it off
/// restores the original order.
class AudioQueue {
  AudioQueue({Random? random}) : _random = random ?? Random();
  final Random _random;

  List<QueueEntry> _entries = [];
  // The order before shuffling, while shuffle is on.
  List<QueueEntry>? _original;
  int _index = -1;
  AudioRepeat repeat = AudioRepeat.off;

  List<QueueEntry> get entries => List.unmodifiable(_entries);
  int get index => _index;
  bool get shuffled => _original != null;
  QueueEntry? get current =>
      _index >= 0 && _index < _entries.length ? _entries[_index] : null;
  List<QueueEntry> get upcoming =>
      _index < 0 ? const [] : _entries.sublist(_index + 1);

  /// What follows by itself (`repeat one` is the player's own loop, so it
  /// isn't considered here). null = the queue ends.
  QueueEntry? get next {
    if (_index + 1 < _entries.length) return _entries[_index + 1];
    return repeat == AudioRepeat.all && _entries.length > 1
        ? _entries.first
        : null;
  }

  QueueEntry? get previous {
    if (_index > 0) return _entries[_index - 1];
    return repeat == AudioRepeat.all && _entries.length > 1
        ? _entries.last
        : null;
  }

  void set(List<AudioTrack> tracks, {int index = 0, bool shuffle = false}) {
    _entries = [for (final t in tracks) QueueEntry(t)];
    _original = null;
    _index = _entries.isEmpty ? -1 : index.clamp(0, _entries.length - 1);
    if (shuffle) setShuffle(true);
  }

  void clear() {
    _entries = [];
    _original = null;
    _index = -1;
  }

  bool moveTo(QueueEntry e) {
    final i = _entries.indexOf(e);
    if (i < 0) return false;
    _index = i;
    return true;
  }

  void setShuffle(bool on) {
    if (on == shuffled || current == null) return;
    final playing = current!;
    if (on) {
      _original = List.of(_entries);
      final rest = List.of(_entries)
        ..remove(playing)
        ..shuffle(_random);
      _entries = [playing, ...rest];
      _index = 0;
    } else {
      _entries = _original!;
      _original = null;
      _index = _entries.indexOf(playing);
    }
  }

  void playNext(AudioTrack t) {
    final e = QueueEntry(t);
    _original?.insert(_original!.indexOf(current!) + 1, e);
    _entries.insert(_index + 1, e);
  }

  void addAll(Iterable<AudioTrack> tracks) {
    final added = [for (final t in tracks) QueueEntry(t)];
    _original?.addAll(added);
    _entries.addAll(added);
  }

  /// Only the entry playing now stays, then [tracks].
  void goOnWith(Iterable<AudioTrack> tracks) {
    final playing = current;
    if (playing == null) return;
    _original = null;
    _entries = [playing, for (final t in tracks) QueueEntry(t)];
    _index = 0;
  }

  /// Not the entry playing now: skip it instead.
  void remove(QueueEntry e) {
    final i = _entries.indexOf(e);
    if (i < 0 || i == _index) return;
    _entries.removeAt(i);
    _original?.remove(e);
    if (i < _index) _index--;
  }

  /// Reorders [upcoming]: positions count from the entry after the current.
  void moveUpcoming(int from, int to) {
    final base = _index + 1;
    if (base + from >= _entries.length) return;
    final e = _entries.removeAt(base + from);
    _entries.insert((base + to).clamp(base, _entries.length), e);
  }
}
