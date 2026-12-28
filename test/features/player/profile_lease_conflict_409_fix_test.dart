// Un errore di riproduzione il cui testo contenga le cifre "409" viene
// scambiato per un conflitto di lease del profilo (HTTP 409 dal proxy) e
// finisce dritto sul prompt "Questo profilo è ora in riproduzione su un
// altro dispositivo" — bloccante, senza "Riprova", senza finestra di grazia
// e senza watchdog (mobile_playback_screen.dart's _onEngineError:
// `if (looksLikeProfileLeaseConflict(msg)) { _onPlaybackTakenOver(''); return; }`).
//
// Il match era `message.contains('409')`. Il testo d'errore dei backend cita
// la richiesta fallita (l'URL risolto dal plugin, con il suo token/id) e i
// numeri che ci camminano intorno (4096, 14090, 409x…): un 403 o un timeout
// su un URL con "409" dentro diventa un falso conflitto → il video non
// riprende più e l'utente deve uscire dal lettore. Il doc di
// profile_lease_conflict.dart motivava i falsi *negativi* ("risale al
// messaggio generico, è sicuro") ma mai i falsi *positivi*, che sono
// quelli bloccanti.
//
// Nessuna rete, nessun timer: è una funzione pura sul testo d'errore.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pileus/features/player/profile_lease_conflict.dart';

const kMobileScreen = 'lib/mobile/mobile_playback_screen.dart';

/// I due testi reali che i backend producono (vedi il doc di
/// profile_lease_conflict.dart): mpv e ExoPlayer.
const _realConflictTexts = [
  'HTTP error 409',
  'mpv/hls: HTTP error 409',
  'androidx.exoplayer.upstream.HttpDataSource\$InvalidResponseCodeException: '
      'responseCode=409, responseHeaders={content-type=[application/vnd.apple.mpegurl]}',
  'PlaybackException: HTTP error 409 (dataSpec=/proxy/playlist.m3u8)',
];

/// Testi d'errore *normali* che contengono "409" ma non sono un 409:
/// l'URL risolto citato dall'engine, byte counts, numeri di stream.
const _ordinaryErrorTexts = [
  // URL risolta con "409" dentro il token,fallita con un 403 vero.
  'androidx.exoplayer.upstream.HttpDataSource\$InvalidResponseCodeException: '
      'responseCode=403, uri=https://node.example.org/proxy/playlist.m3u8'
      '?t=ab409cd&stream=774091',
  // Il numero di un buffer/segmento, non un codice di stato.
  'Buffer overflow reading segment at offset 4096 bytes',
  'decoderStalled: 14090 ms without a keyframe',
  'codec 4096x2160 non supportato da questo dispositivo',
  'Stream non disponibile: URL non risolto. (id 40917)',
];

void main() {
  group('conflitto di lease: i testi veri restano riconosciuti', () {
    for (final msg in _realConflictTexts) {
      test('«$msg»', () {
        expect(looksLikeProfileLeaseConflict(msg), isTrue);
      });
    }
  });

  group('un errore che contiene 409 non è un conflitto di lease', () {
    for (final msg in _ordinaryErrorTexts) {
      test('«$msg»', () {
        expect(looksLikeProfileLeaseConflict(msg), isFalse,
            reason: 'con "409" dentro un numero o dentro un URL questo '
                'errore finisce sul prompt bloccante "profilo in riproduzione '
                'su un altro dispositivo": niente "Riprova", nessun recupero '
                'automatico, il video non riprende dalla posizione salvata');
      });
    }
  });

  // Il matcher sta sul percorso bloccante: senza questa verifica una
  // tightening troppo stretta (che non riconoscesse più i 409 veri)
  // passerebbe silenziosa e riporterebbe il bug opposto.
  test('il lettore mobile decide sul take-over con questo matcher', () {
    final body = _onEngineErrorBody();
    expect(body, contains('looksLikeProfileLeaseConflict(msg)'));
    expect(body, contains('_onPlaybackTakenOver'),
        reason: 'il falso conflitto non deve passare dalla finestra di grazia '
            'e dal "Riprova": per questo un falso positivo è grave');
  });
}

/// Il corpo di `_onEngineError`, con le brace bilanciate.
String _onEngineErrorBody() {
  final src = File(kMobileScreen).readAsStringSync();
  final from = src.indexOf('void _onEngineError(String msg) {');
  expect(from, greaterThan(-1), reason: '$kMobileScreen: _onEngineError');
  var depth = 0;
  for (var i = from; i < src.length; i++) {
    if (src[i] == '{') depth++;
    if (src[i] == '}' && --depth == 0) return src.substring(from, i + 1);
  }
  return '';
}
