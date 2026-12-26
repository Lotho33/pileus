import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:fixnum/fixnum.dart' show Int64;
// ignore: deprecated_member_use, material_ui migration pending (docs/FLUTTER_UPGRADE.md)
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:grpc/grpc.dart' show GrpcError, StatusCode;

import '../../core/di/injection.dart';
import '../../core/grpc/clients/media_client.dart';
import '../../core/theme/app_theme.dart';
import '../../core/utils/image_sizing.dart' show backdropSrc;
import '../../shared/utils/tap_guard.dart';
import '../player/episode_poster.dart' show episodeBadge;
import 'remote_access.dart';
import 'remote_cast.dart';

// "Telecomando" on a phone (mobile app and PWA): drives a Pileus TV on the
// same mycelium — its arrows/OK/Back (Android TV), the player (play/pause,
// seek, episodes, tracks, mute) and typing into its search. Through the
// server only, from the home network only (SendRemoteCommand answers
// "not_lan" otherwise). The TV side is remote_receiver.dart.
//
// Profiles (mycelium 2.1.2+): a TV on another profile is LOCKED — shown as
// "In uso da <profilo>" with no details — until it accepts this phone's
// request (RequestRemoteAccess → the TV's dialog → GRANTED or DENIED).
// UNSPECIFIED (an older server) counts as OPEN.

class RemoteControlScreen extends StatefulWidget {
  const RemoteControlScreen({super.key});

  @override
  State<RemoteControlScreen> createState() => _RemoteControlScreenState();
}

class _RemoteControlScreenState extends State<RemoteControlScreen> {
  final _client = getIt<MediaGrpcClient>();
  final _text = TextEditingController();
  Timer? _textDebounce;
  Timer? _tick;

  bool _loading = true;
  String? _error;
  bool _lan = true;
  List<RemoteTarget> _targets = const [];
  RemoteTarget? _target;

  // The chosen TV's state, followed with a long poll.
  RemotePlayerState? _state;
  RemoteAccess _access = RemoteAccess.REMOTE_ACCESS_UNSPECIFIED;
  // A refusal holds the request back for a minute (the server answers
  // DENIED again until then): "Riprova" comes on when it's over.
  static const _retryAfter = Duration(seconds: 60);
  DateTime? _deniedAt;
  Timer? _retryTimer;

  /// Sets [_access] (inside a setState); a new refusal starts the wait.
  void _setAccess(RemoteAccess a) {
    if (a == RemoteAccess.REMOTE_ACCESS_DENIED &&
        _access != RemoteAccess.REMOTE_ACCESS_DENIED) {
      _deniedAt = DateTime.now();
      _retryTimer?.cancel();
      _retryTimer = Timer(_retryAfter, () {
        if (mounted) setState(() {});
      });
    }
    _access = a;
  }

  bool get _retryWaiting =>
      _access == RemoteAccess.REMOTE_ACCESS_DENIED &&
      _deniedAt != null &&
      DateTime.now().difference(_deniedAt!) < _retryAfter;
  bool _asking = false;
  // "Guarda qui" in progress: its chip stays off while it waits for the TV.
  bool _watching = false;
  bool _online = true;
  Int64 _version = Int64.ZERO;
  int _watchGeneration = 0;
  // When _state arrived: the position moves on locally between reports.
  DateTime _stateAt = DateTime.now();
  double? _dragging;

  @override
  void initState() {
    super.initState();
    _refresh();
    // Opened by a launch sent to the TV (remote_cast.dart): say if it failed.
    final pending = RemoteCast.instance.pending;
    RemoteCast.instance.pending = null;
    pending?.then((err) {
      if (err != null && mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(err)));
      }
    });
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted && _state?.phase == RemotePlayerState_Phase.PLAYING) {
        setState(() {});
      }
    });
  }

  @override
  void dispose() {
    _watchGeneration++;
    _tick?.cancel();
    _retryTimer?.cancel();
    _textDebounce?.cancel();
    _text.dispose();
    super.dispose();
  }

  Future<void> _refresh() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final r = await _client.listRemoteTargets();
      if (!mounted) return;
      final want =
          _target?.deviceId ?? RemoteCast.instance.target.value?.deviceId;
      final keep = r.targets.where((t) => t.deviceId == want).firstOrNull;
      setState(() {
        _loading = false;
        _lan = r.lan;
        _targets = r.targets;
      });
      _select(keep ?? (r.targets.length == 1 ? r.targets.first : null));
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e is GrpcError && e.code == StatusCode.unimplemented
            ? 'Il server non ha ancora il telecomando: aggiorna Mycelium.'
            : 'Impossibile raggiungere il server.';
      });
    }
  }

  void _select(RemoteTarget? t) {
    final gen = ++_watchGeneration;
    setState(() {
      // Re-selecting the same TV ("Aggiorna") keeps its refusal hold — and
      // the countdown already armed for it; only a different TV resets it.
      if (t?.deviceId != _target?.deviceId) _deniedAt = null;
      _target = t;
      _setAccess(t?.access ?? RemoteAccess.REMOTE_ACCESS_UNSPECIFIED);
      _state = t?.state;
      _stateAt = DateTime.now();
      _online = true;
      _version = Int64.ZERO;
    });
    if (t != null) _watch(gen, t.deviceId);
  }

  Future<void> _watch(int gen, String deviceId) async {
    while (mounted && gen == _watchGeneration) {
      try {
        final r = await _client.watchRemoteState(deviceId, _version);
        if (!mounted || gen != _watchGeneration) return;
        setState(() {
          _online = r.online;
          if (r.access != RemoteAccess.REMOTE_ACCESS_UNSPECIFIED) {
            _setAccess(r.access);
          }
          if (r.hasState()) _state = r.state;
          _stateAt = DateTime.now();
          _version = r.version;
        });
        if (!r.online) {
          await Future<void>.delayed(const Duration(seconds: 3));
        }
      } catch (_) {
        await Future<void>.delayed(const Duration(seconds: 3));
      }
    }
  }

  Future<void> _send(RemoteCommand c, {bool haptic = true}) async {
    final t = _target;
    if (t == null) return;
    if (haptic) HapticFeedback.lightImpact();
    try {
      final r = await _client.sendRemoteCommand(t.deviceId, c);
      if (!mounted || r.delivered) return;
      if (r.reason == 'not_allowed') {
        // The TV moved to another profile, or the grant ran out.
        setState(() => _setAccess(RemoteAccess.REMOTE_ACCESS_LOCKED));
        return;
      }
      final msg = switch (r.reason) {
        'not_lan' =>
          'Il telecomando funziona dalla rete di casa o da Tailscale, non dal dominio pubblico.',
        'offline' => 'Il TV non risponde: Pileus è aperto?',
        'rate_limited' => null,
        _ => 'Comando non inviato.',
      };
      if (msg != null) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(SnackBar(content: Text(msg)));
      }
      if (r.reason == 'offline') setState(() => _online = false);
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(const SnackBar(
            content: Text('Impossibile raggiungere il server.')));
    }
  }

  void _action(RemoteAction a) => _send(RemoteCommand(action: a));

  /// "Chiedi di usarla": the TV shows the request; its answer arrives with
  /// the watched state (GRANTED / DENIED), or the request expires (LOCKED).
  Future<void> _requestAccess() async {
    final t = _target;
    if (t == null || _asking) return;
    setState(() => _asking = true);
    try {
      final r = await _client.requestRemoteAccess(t.deviceId);
      if (!mounted || t.deviceId != _target?.deviceId) return;
      final msg = switch (r.reason) {
        '' => null,
        'not_lan' =>
          'Il telecomando funziona dalla rete di casa o da Tailscale, non dal dominio pubblico.',
        'offline' => 'Il TV non risponde: Pileus è aperto?',
        _ => 'Richiesta non inviata, riprova tra poco.',
      };
      setState(() {
        if (r.access != RemoteAccess.REMOTE_ACCESS_UNSPECIFIED) {
          _setAccess(r.access);
        }
      });
      if (msg != null) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(SnackBar(content: Text(msg)));
      }
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(const SnackBar(
            content: Text('Impossibile raggiungere il server.')));
    } finally {
      if (mounted) setState(() => _asking = false);
    }
  }

  double get _position {
    final s = _state;
    if (s == null) return 0;
    var p = s.position;
    if (s.phase == RemotePlayerState_Phase.PLAYING) {
      p += DateTime.now().difference(_stateAt).inMilliseconds / 1000;
    }
    return s.duration > 0 ? p.clamp(0, s.duration) : p;
  }

  static String _time(double secs) {
    final t = secs.round();
    final h = t ~/ 3600, m = (t % 3600) ~/ 60, s = t % 60;
    final mm = m.toString().padLeft(h > 0 ? 2 : 1, '0');
    final ss = s.toString().padLeft(2, '0');
    return h > 0 ? '$h:$mm:$ss' : '$mm:$ss';
  }

  // ── UI ────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppTheme.bg,
      appBar: AppBar(
        leading: const GuardedBackButton(),
        backgroundColor: AppTheme.bg,
        title: const Text('Telecomando'),
        actions: [
          IconButton(
            tooltip: 'Aggiorna',
            onPressed: _loading ? null : _refresh,
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      body: SafeArea(child: _body()),
    );
  }

  Widget _body() {
    if (_loading && _targets.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null) return _message(Icons.cloud_off_rounded, _error!);
    if (!_lan) {
      return _message(
          Icons.home_rounded,
          'Il telecomando funziona dalla rete di casa o da Tailscale.\n'
          'Ora sei collegato al server dal dominio pubblico: aprilo con '
          'il suo indirizzo di casa o di Tailscale.');
    }
    if (_targets.isEmpty) {
      return _message(
          Icons.tv_off_rounded,
          'Nessun TV trovato.\nApri Pileus sul TV (Android TV o Fire TV), '
          'entra in un profilo e premi Aggiorna.');
    }
    final t = _target;
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
      children: [
        _targetPicker(),
        if (t == null)
          const Padding(
            padding: EdgeInsets.only(top: 24),
            child: Text('Scegli il TV da comandare.',
                textAlign: TextAlign.center,
                style: TextStyle(color: AppTheme.textMid)),
          ),
        if (t != null && !remoteAccessAllowed(_access))
          _locked(t)
        else if (t != null) ...[
          _castSwitch(t),
          const SizedBox(height: 8),
          if (!_online) _banner('Il TV non risponde: Pileus è ancora aperto?'),
          _nowPlaying(),
          if (_isPlayer && (_state?.skipLabel ?? '').isNotEmpty) ...[
            const SizedBox(height: 12),
            Center(
              child: FilledButton.icon(
                onPressed: () => _action(RemoteAction.REMOTE_SKIP),
                icon: const Icon(Icons.fast_forward_rounded),
                label: Text(_state!.skipLabel),
              ),
            ),
          ],
          if (_isPlayer) ...[
            const SizedBox(height: 8),
            _progress(),
            const SizedBox(height: 8),
            _transport(),
            const SizedBox(height: 8),
            _secondary(),
          ],
          if (t.navigation) ...[
            const SizedBox(height: 24),
            _dpad(),
          ],
          if (_state?.textInput ?? false) ...[
            const SizedBox(height: 24),
            _keyboard(),
          ],
        ],
      ],
    );
  }

  bool get _isPlayer {
    final p = _state?.phase;
    return p != null && p != RemotePlayerState_Phase.IDLE;
  }

  Widget _message(IconData icon, String text) => Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Icon(icon, size: 48, color: AppTheme.textLow),
            const SizedBox(height: 16),
            Text(text,
                textAlign: TextAlign.center,
                style: const TextStyle(color: AppTheme.textMid, height: 1.4)),
            const SizedBox(height: 16),
            OutlinedButton(onPressed: _refresh, child: const Text('Aggiorna')),
          ]),
        ),
      );

  Widget _banner(String text) => Container(
        margin: const EdgeInsets.only(bottom: 12),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: AppTheme.surface,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: AppTheme.border),
        ),
        child: Text(text, style: const TextStyle(color: AppTheme.textMid)),
      );

  Widget _targetPicker() {
    IconData iconOf(RemoteTarget t) =>
        t.platform == 'desktop' ? Icons.computer_rounded : Icons.tv_rounded;
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        for (final t in _targets)
          ChoiceChip(
            showCheckmark: false,
            avatar: Icon(
                t.deviceId == _target?.deviceId
                    ? (remoteAccessAllowed(_access)
                        ? iconOf(t)
                        : Icons.lock_rounded)
                    : (remoteAccessAllowed(t.access)
                        ? iconOf(t)
                        : Icons.lock_rounded),
                size: 18),
            label: Text(t.label),
            selected: t.deviceId == _target?.deviceId,
            onSelected: (_) => _select(t),
          ),
      ],
    );
  }

  /// A TV on another profile: who has it, and the request to use it.
  Widget _locked(RemoteTarget t) {
    final who = (_state?.profileName ?? '').isNotEmpty
        ? _state!.profileName
        : t.state.profileName;
    final (IconData icon, String title, String body) = switch (_access) {
      RemoteAccess.REMOTE_ACCESS_PENDING => (
          Icons.hourglass_top_rounded,
          'In attesa della TV…',
          'Sul TV è comparsa la richiesta: rispondi con il telecomando.',
        ),
      RemoteAccess.REMOTE_ACCESS_DENIED => (
          Icons.block_rounded,
          'La TV ha rifiutato',
          _retryWaiting
              ? 'Puoi riprovare tra un minuto.'
              : 'Puoi chiedere di nuovo.',
        ),
      _ => (
          Icons.lock_rounded,
          who.isNotEmpty ? 'In uso da $who' : 'In uso da un altro profilo',
          'Per comandarla serve il permesso di chi la sta usando.',
        ),
    };
    final pending = _access == RemoteAccess.REMOTE_ACCESS_PENDING;
    return Padding(
      padding: const EdgeInsets.only(top: 32),
      child: Column(children: [
        Icon(icon, size: 48, color: AppTheme.textLow),
        const SizedBox(height: 16),
        Text(title,
            textAlign: TextAlign.center,
            style: const TextStyle(
                color: AppTheme.textHigh,
                fontSize: 18,
                fontWeight: FontWeight.w700)),
        const SizedBox(height: 8),
        Text(body,
            textAlign: TextAlign.center,
            style: const TextStyle(color: AppTheme.textMid, height: 1.4)),
        const SizedBox(height: 20),
        if (pending)
          const SizedBox(
              width: 28, height: 28, child: CircularProgressIndicator())
        else
          FilledButton.icon(
            onPressed: _asking || _retryWaiting ? null : _requestAccess,
            icon: const Icon(Icons.front_hand_rounded),
            label: Text(_access == RemoteAccess.REMOTE_ACCESS_DENIED
                ? 'Riprova'
                : 'Chiedi di usarla'),
          ),
      ]),
    );
  }

  Widget _nowPlaying() {
    final s = _state;
    final idle = !_isPlayer;
    final title = idle
        ? 'Nessuna riproduzione'
        : (s!.showTitle.isNotEmpty ? s.showTitle : s.title);
    final badge = idle
        ? ''
        : episodeBadge(s!.seasonNumber, s.episodeNumber,
            numbering: s.episodeNumbering);
    final sub = idle
        ? (_target?.navigation ?? false)
            ? 'Usa le frecce o la ricerca per scegliere cosa guardare.'
            : 'Scegli cosa guardare dal telefono con «Guarda su», '
                'o con la ricerca qui sotto.'
        : [
            if (badge.isNotEmpty) badge,
            if (s!.showTitle.isNotEmpty && s.title != s.showTitle) s.title,
            if (s.live) 'In diretta',
            _phaseLabel(s.phase),
          ].where((x) => x.isNotEmpty).join(' · ');
    final art = s == null || idle ? '' : remoteArt(s);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Landscape, cropped 16:9: the episode still or the backdrop (a
        // vertical poster only as the last resort, cropped the same way).
        ClipRRect(
          borderRadius: BorderRadius.circular(12),
          child: AspectRatio(
            aspectRatio: 16 / 9,
            child: art.isEmpty
                ? Container(
                    color: AppTheme.surface,
                    child: const Icon(Icons.tv_rounded,
                        color: AppTheme.textLow, size: 40))
                : LayoutBuilder(
                    builder: (context, c) => CachedNetworkImage(
                      imageUrl: backdropSrc(
                          art,
                          (c.maxWidth * MediaQuery.devicePixelRatioOf(context))
                              .round()),
                      fit: BoxFit.cover,
                      alignment: Alignment.topCenter,
                      errorWidget: (_, __, ___) =>
                          Container(color: AppTheme.surface),
                    ),
                  ),
          ),
        ),
        const SizedBox(height: 12),
        Text(title,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
                color: AppTheme.textHigh,
                fontSize: 18,
                fontWeight: FontWeight.w700)),
        const SizedBox(height: 6),
        Text(sub,
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(color: AppTheme.textMid)),
        if (s != null && s.error.isNotEmpty) ...[
          const SizedBox(height: 6),
          Text(s.error,
              maxLines: 2, style: const TextStyle(color: Colors.redAccent)),
        ],
      ],
    );
  }

  static String _phaseLabel(RemotePlayerState_Phase p) => switch (p) {
        RemotePlayerState_Phase.LOADING => 'Caricamento…',
        RemotePlayerState_Phase.BUFFERING => 'Caricamento…',
        RemotePlayerState_Phase.PAUSED => 'In pausa',
        RemotePlayerState_Phase.ENDED => 'Finito',
        RemotePlayerState_Phase.ERROR => 'Errore',
        _ => '',
      };

  Widget _progress() {
    final s = _state!;
    if (s.live || s.duration <= 0) return const SizedBox.shrink();
    final pos = _dragging ?? _position;
    return Column(children: [
      Slider(
        value: pos.clamp(0, s.duration),
        max: s.duration,
        activeColor: AppTheme.primary,
        onChanged: (v) => setState(() => _dragging = v),
        onChangeEnd: (v) {
          setState(() => _dragging = null);
          _send(RemoteCommand(seekTo: v));
        },
      ),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 24),
        child: Row(children: [
          Text(_time(pos), style: const TextStyle(color: AppTheme.textMid)),
          const Spacer(),
          Text('-${_time(s.duration - pos)}',
              style: const TextStyle(color: AppTheme.textMid)),
        ]),
      ),
    ]);
  }

  Widget _round(IconData icon, String tip, VoidCallback? onTap,
      {bool big = false}) {
    final size = big ? 72.0 : 52.0;
    return Tooltip(
      message: tip,
      child: Material(
        color: big ? AppTheme.primary : AppTheme.surface2,
        shape: const CircleBorder(),
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: onTap,
          child: SizedBox(
            width: size,
            height: size,
            child: Icon(icon,
                size: big ? 40 : 26,
                color: onTap == null ? AppTheme.textLow : AppTheme.textHigh),
          ),
        ),
      ),
    );
  }

  Widget _transport() {
    final s = _state!;
    final playing = s.phase == RemotePlayerState_Phase.PLAYING ||
        s.phase == RemotePlayerState_Phase.BUFFERING;
    final center = s.live
        ? _round(
            s.muted ? Icons.volume_off_rounded : Icons.volume_up_rounded,
            s.muted ? 'Audio' : 'Muto',
            () => _action(RemoteAction.REMOTE_TOGGLE),
            big: true)
        : _round(
            playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
            playing ? 'Pausa' : 'Riproduci',
            () => _action(RemoteAction.REMOTE_TOGGLE),
            big: true);
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
      children: [
        _round(Icons.skip_previous_rounded, 'Episodio precedente',
            s.hasPrev ? () => _action(RemoteAction.REMOTE_PREVIOUS) : null),
        _round(Icons.replay_10_rounded, '-10 s',
            s.live ? null : () => _send(RemoteCommand(seekBy: -10))),
        center,
        _round(Icons.forward_10_rounded, '+10 s',
            s.live ? null : () => _send(RemoteCommand(seekBy: 10))),
        _round(Icons.skip_next_rounded, 'Episodio successivo',
            s.hasNext ? () => _action(RemoteAction.REMOTE_NEXT) : null),
      ],
    );
  }

  Widget _secondary() {
    final s = _state!;
    return Wrap(
      alignment: WrapAlignment.center,
      spacing: 8,
      runSpacing: 8,
      children: [
        if (s.audio.length > 1)
          ActionChip(
            avatar: const Icon(Icons.audiotrack_rounded, size: 18),
            label: const Text('Audio'),
            onPressed: () => _pickTrack('Audio', s.audio, s.audioId,
                (id) => _send(RemoteCommand(audioId: id)),
                allowOff: false),
          ),
        if (s.subtitles.isNotEmpty)
          ActionChip(
            avatar: const Icon(Icons.subtitles_rounded, size: 18),
            label: const Text('Sottotitoli'),
            onPressed: () => _pickTrack('Sottotitoli', s.subtitles,
                s.subtitleId, (id) => _send(RemoteCommand(subtitleId: id)),
                allowOff: true),
          ),
        if (!s.live)
          ActionChip(
            avatar: Icon(
                s.muted ? Icons.volume_off_rounded : Icons.volume_up_rounded,
                size: 18),
            label: Text(s.muted ? 'Riattiva audio' : 'Muto'),
            onPressed: () => _action(s.muted
                ? RemoteAction.REMOTE_UNMUTE
                : RemoteAction.REMOTE_MUTE),
          ),
        if (s.mediaId.isNotEmpty && s.pluginId.isNotEmpty)
          ActionChip(
            avatar: const Icon(Icons.smartphone_rounded, size: 18),
            label: const Text('Guarda qui'),
            onPressed: _watching ? null : _watchHere,
          ),
        ActionChip(
          avatar: const Icon(Icons.stop_rounded, size: 18),
          label: const Text('Chiudi player'),
          onPressed: () => _action(RemoteAction.REMOTE_STOP),
        ),
      ],
    );
  }

  /// "Usa questo TV per guardare": the phone's Guarda buttons play there.
  Widget _castSwitch(RemoteTarget t) => ValueListenableBuilder<RemoteTarget?>(
        valueListenable: RemoteCast.instance.target,
        builder: (_, cast, __) => SwitchListTile(
          contentPadding: EdgeInsets.zero,
          value: cast?.deviceId == t.deviceId,
          onChanged: (on) => RemoteCast.instance.target.value = on ? t : null,
          title: Text('Guarda su «${t.label}»',
              style: const TextStyle(color: AppTheme.textHigh)),
          subtitle: const Text(
              'I pulsanti Guarda e Riprendi del telefono avviano la '
              'riproduzione sul TV.',
              style: TextStyle(color: AppTheme.textLow, fontSize: 12)),
        ),
      );

  /// "Guarda qui": the TV's title on this phone, from the same second; the
  /// TV's player closes.
  Future<void> _watchHere() async {
    final s = _state;
    if (s == null || _watching) return;
    final t = _target;
    final pos = _position;
    setState(() => _watching = true);
    RemoteCast.instance.target.value = null;
    try {
      await _send(RemoteCommand(action: RemoteAction.REMOTE_STOP));
      // Until the TV has closed its player it still holds the profile's
      // playback ("in riproduzione su un altro dispositivo"): wait for it to
      // report idle, a few seconds at most. The cap has to sit on the poll
      // itself: the server holds each one open for ~25 s (its RPC deadline is
      // 35 s), so checking the clock only between calls let the first poll
      // run for its whole hold — the phone sat on the button for tens of
      // seconds, and a second press opened another poll.
      if (t != null) {
        final until = DateTime.now().add(const Duration(seconds: 5));
        var version = _version;
        while (mounted && DateTime.now().isBefore(until)) {
          try {
            final r = await _client
                .watchRemoteState(t.deviceId, version)
                .timeout(until.difference(DateTime.now()));
            version = r.version;
            if (!r.online ||
                !r.hasState() ||
                r.state.phase == RemotePlayerState_Phase.IDLE) {
              break;
            }
          } catch (_) {
            break;
          }
        }
      }
    } finally {
      if (mounted) setState(() => _watching = false);
    }
    if (!mounted) return;
    context.push(
      '/player/${s.pluginId}/${Uri.encodeComponent(s.mediaId)}',
      extra: <String, dynamic>{
        'remoteLocal': true,
        'takeOver': true,
        'streamId': s.mediaId,
        'seekTo': pos.round(),
        'poster': s.poster,
        if (s.backdrop.isNotEmpty) 'backdrop': s.backdrop,
        'parentId': s.parentId,
        if (s.title.isNotEmpty) 'title': s.title,
        'showTitle': s.showTitle,
        if (s.parentId.isNotEmpty) 'pluginId': s.pluginId,
        if (s.live) ...{'isLive': true, 'livePluginId': s.pluginId},
      },
    );
  }

  Future<void> _pickTrack(String title, List<RemoteTrack> tracks,
      String current, void Function(String id) onPick,
      {required bool allowOff}) async {
    final picked = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: AppTheme.surface,
      builder: (ctx) => SafeArea(
        child: ListView(shrinkWrap: true, children: [
          Padding(
            padding: const EdgeInsets.all(16),
            child: Text(title,
                style: const TextStyle(
                    color: AppTheme.textHigh,
                    fontSize: 18,
                    fontWeight: FontWeight.w700)),
          ),
          if (allowOff)
            ListTile(
              title: const Text('Disattivati'),
              trailing: current.isEmpty ? const Icon(Icons.check) : null,
              onTap: () => Navigator.pop(ctx, ''),
            ),
          for (final t in tracks)
            ListTile(
              title: Text(t.label.isNotEmpty ? t.label : t.id),
              trailing: t.id == current ? const Icon(Icons.check) : null,
              onTap: () => Navigator.pop(ctx, t.id),
            ),
        ]),
      ),
    );
    if (picked != null) onPick(picked);
  }

  Widget _dpad() {
    Widget key(IconData icon, String tip, RemoteAction a) =>
        _round(icon, tip, () => _action(a));
    return Column(children: [
      key(Icons.keyboard_arrow_up_rounded, 'Su', RemoteAction.REMOTE_KEY_UP),
      const SizedBox(height: 8),
      Row(mainAxisAlignment: MainAxisAlignment.center, children: [
        key(Icons.keyboard_arrow_left_rounded, 'Sinistra',
            RemoteAction.REMOTE_KEY_LEFT),
        const SizedBox(width: 16),
        _round(Icons.circle_outlined, 'OK',
            () => _action(RemoteAction.REMOTE_KEY_OK),
            big: true),
        const SizedBox(width: 16),
        key(Icons.keyboard_arrow_right_rounded, 'Destra',
            RemoteAction.REMOTE_KEY_RIGHT),
      ]),
      const SizedBox(height: 8),
      key(Icons.keyboard_arrow_down_rounded, 'Giù',
          RemoteAction.REMOTE_KEY_DOWN),
      const SizedBox(height: 16),
      Row(mainAxisAlignment: MainAxisAlignment.center, children: [
        key(Icons.arrow_back_rounded, 'Indietro', RemoteAction.REMOTE_KEY_BACK),
        const SizedBox(width: 32),
        key(Icons.home_rounded, 'Home', RemoteAction.REMOTE_KEY_HOME),
      ]),
    ]);
  }

  Widget _keyboard() {
    return TextField(
      controller: _text,
      textInputAction: TextInputAction.search,
      style: const TextStyle(color: AppTheme.textHigh),
      decoration: InputDecoration(
        prefixIcon: const Icon(Icons.keyboard_rounded),
        hintText: 'Scrivi nella ricerca del TV',
        filled: true,
        fillColor: AppTheme.surface,
        border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: BorderSide.none),
      ),
      onChanged: (v) {
        _textDebounce?.cancel();
        _textDebounce = Timer(const Duration(milliseconds: 400),
            () => _send(RemoteCommand(text: v), haptic: false));
      },
      onSubmitted: (v) {
        _textDebounce?.cancel();
        _send(RemoteCommand(text: v), haptic: false);
      },
    );
  }
}
