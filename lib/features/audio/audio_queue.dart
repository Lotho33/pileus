import 'dart:math';

import 'audio_track.dart';

enum AudioRepeat { off, all, one }

/// One place in the queue. Compared by identity: the same song can be queued
/// twice, and the player must tell the two apart.
class QueueEntry {
  /// Replaced only by the same one, told in more detail (its album).
  AudioTrack track;

  /// Asked for by hand ("Aggiungi alla coda") and not played yet: it comes
  /// before the rest of the album or playlist, and outlives it.
  bool queued;
  QueueEntry(this.track, {this.queued = false});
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

  /// The songs asked for by hand, still to come.
  List<QueueEntry> get queued => [
        for (final e in upcoming)
          if (e.queued) e
      ];

  /// Another list to play. What was queued by hand still comes first.
  void set(List<AudioTrack> tracks, {int index = 0, bool shuffle = false}) {
    final waiting = tracks.isEmpty ? const <QueueEntry>[] : queued;
    _entries = [for (final t in tracks) QueueEntry(t)];
    _original = null;
    _index = _entries.isEmpty ? -1 : index.clamp(0, _entries.length - 1);
    _entries.insertAll(_index + 1, waiting);
    if (shuffle) setShuffle(true);
  }

  void clear() {
    _entries = [];
    _original = null;
    _index = -1;
  }

  bool moveTo(QueueEntry e) {
    if (!_entries.contains(e)) return false;
    // Going elsewhere in the list, what was queued by hand comes along.
    final waiting = e.queued ? const <QueueEntry>[] : queued;
    _entries.removeWhere(waiting.contains);
    _index = _entries.indexOf(e);
    _entries.insertAll(_index + 1, waiting);
    e.queued = false;
    return true;
  }

  void setShuffle(bool on) {
    if (on == shuffled || current == null) return;
    final playing = current!;
    if (on) {
      _original = List.of(_entries);
      final waiting = queued;
      final rest = List.of(_entries)
        ..remove(playing)
        ..removeWhere(waiting.contains)
        ..shuffle(_random);
      _entries = [playing, ...waiting, ...rest];
      _index = 0;
    } else {
      final waiting = queued;
      _entries = _original!..removeWhere(waiting.contains);
      _original = null;
      _index = _entries.indexOf(playing);
      _entries.insertAll(_index + 1, waiting);
    }
  }

  /// [t] among those queued by hand and still to come.
  QueueEntry? queuedEntryOf(AudioTrack t) {
    for (final e in queued) {
      if (e.track.id == t.id && e.track.pluginId == t.pluginId) return e;
    }
    return null;
  }

  /// Right after the song playing. Queued already, it moves up.
  QueueEntry playNext(AudioTrack t) {
    final old = queuedEntryOf(t);
    if (old != null) remove(old);
    return _queue(t, _index + 1);
  }

  /// After the song playing and those queued before this one; null when it is
  /// waiting there already.
  QueueEntry? enqueue(AudioTrack t) =>
      queuedEntryOf(t) != null ? null : _queue(t, _index + 1 + queued.length);

  QueueEntry _queue(AudioTrack t, int at) {
    final e = QueueEntry(t, queued: true);
    _original?.insert(_original!.indexOf(current!) + 1, e);
    _entries.insert(at, e);
    return e;
  }

  void clearQueued() {
    final waiting = queued;
    _entries.removeWhere(waiting.contains);
    _original?.removeWhere(waiting.contains);
  }

  void addAll(Iterable<AudioTrack> tracks) {
    final added = [for (final t in tracks) QueueEntry(t)];
    _original?.addAll(added);
    _entries.addAll(added);
  }

  /// Only the entry playing now stays (and what was queued by hand), then
  /// [tracks].
  void goOnWith(Iterable<AudioTrack> tracks) {
    final playing = current;
    if (playing == null) return;
    _original = null;
    _entries = [playing, ...queued, for (final t in tracks) QueueEntry(t)];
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
