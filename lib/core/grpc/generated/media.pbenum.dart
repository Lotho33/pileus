// This is a generated file - do not edit.
//
// Generated from media.proto.

// @dart = 3.3

// ignore_for_file: annotate_overrides, camel_case_types, comment_references
// ignore_for_file: constant_identifier_names
// ignore_for_file: curly_braces_in_flow_control_structures
// ignore_for_file: deprecated_member_use_from_same_package, library_prefixes
// ignore_for_file: non_constant_identifier_names, prefer_relative_imports

import 'dart:core' as $core;

import 'package:protobuf/protobuf.dart' as $pb;

/// EpisodeNumbering says how a series counts its episodes, so a client can
/// label them without guessing. Set by the plugin on the series (details) and
/// carried by everything that shows an episode number on its own (cards,
/// continue watching, new episodes, downloads).
///   SEASONAL: episode_number restarts in each season — "S2 · E5".
///   ABSOLUTE: episode_number counts from the first episode of the series and
///     season_number is only the index of a block of episodes (SeasonInfo of
///     kind EPISODE_RANGE), not a season: show "Ep. 350", not "S4 · E350".
///   UNSPECIFIED: the plugin didn't say (older servers and plugins): the
///     client keeps its own rule.
class EpisodeNumbering extends $pb.ProtobufEnum {
  static const EpisodeNumbering EPISODE_NUMBERING_UNSPECIFIED =
      EpisodeNumbering._(
          0, _omitEnumNames ? '' : 'EPISODE_NUMBERING_UNSPECIFIED');
  static const EpisodeNumbering EPISODE_NUMBERING_SEASONAL =
      EpisodeNumbering._(1, _omitEnumNames ? '' : 'EPISODE_NUMBERING_SEASONAL');
  static const EpisodeNumbering EPISODE_NUMBERING_ABSOLUTE =
      EpisodeNumbering._(2, _omitEnumNames ? '' : 'EPISODE_NUMBERING_ABSOLUTE');

  static const $core.List<EpisodeNumbering> values = <EpisodeNumbering>[
    EPISODE_NUMBERING_UNSPECIFIED,
    EPISODE_NUMBERING_SEASONAL,
    EPISODE_NUMBERING_ABSOLUTE,
  ];

  static final $core.List<EpisodeNumbering?> _byValue =
      $pb.ProtobufEnum.$_initByValueList(values, 2);
  static EpisodeNumbering? valueOf($core.int value) =>
      value < 0 || value >= _byValue.length ? null : _byValue[value];

  const EpisodeNumbering._(super.value, super.name);
}

/// SeasonKind: what a SeasonInfo stands for.
///   SEASON: a real season (the default).
///   EPISODE_RANGE: a block of episodes of a series numbered ABSOLUTE
///     (first_episode..last_episode), used to page a long series. Its number
///     is still the block's index (1, 2, 3…), the same value the episodes'
///     season_number carries.
class SeasonKind extends $pb.ProtobufEnum {
  static const SeasonKind SEASON_KIND_SEASON =
      SeasonKind._(0, _omitEnumNames ? '' : 'SEASON_KIND_SEASON');
  static const SeasonKind SEASON_KIND_EPISODE_RANGE =
      SeasonKind._(1, _omitEnumNames ? '' : 'SEASON_KIND_EPISODE_RANGE');

  static const $core.List<SeasonKind> values = <SeasonKind>[
    SEASON_KIND_SEASON,
    SEASON_KIND_EPISODE_RANGE,
  ];

  static final $core.List<SeasonKind?> _byValue =
      $pb.ProtobufEnum.$_initByValueList(values, 1);
  static SeasonKind? valueOf($core.int value) =>
      value < 0 || value >= _byValue.length ? null : _byValue[value];

  const SeasonKind._(super.value, super.name);
}

/// What a phone may do with a TV.
class RemoteAccess extends $pb.ProtobufEnum {
  static const RemoteAccess REMOTE_ACCESS_UNSPECIFIED =
      RemoteAccess._(0, _omitEnumNames ? '' : 'REMOTE_ACCESS_UNSPECIFIED');
  static const RemoteAccess REMOTE_ACCESS_OPEN =
      RemoteAccess._(1, _omitEnumNames ? '' : 'REMOTE_ACCESS_OPEN');
  static const RemoteAccess REMOTE_ACCESS_GRANTED =
      RemoteAccess._(2, _omitEnumNames ? '' : 'REMOTE_ACCESS_GRANTED');
  static const RemoteAccess REMOTE_ACCESS_PENDING =
      RemoteAccess._(3, _omitEnumNames ? '' : 'REMOTE_ACCESS_PENDING');
  static const RemoteAccess REMOTE_ACCESS_LOCKED =
      RemoteAccess._(4, _omitEnumNames ? '' : 'REMOTE_ACCESS_LOCKED');
  static const RemoteAccess REMOTE_ACCESS_DENIED =
      RemoteAccess._(5, _omitEnumNames ? '' : 'REMOTE_ACCESS_DENIED');

  static const $core.List<RemoteAccess> values = <RemoteAccess>[
    REMOTE_ACCESS_UNSPECIFIED,
    REMOTE_ACCESS_OPEN,
    REMOTE_ACCESS_GRANTED,
    REMOTE_ACCESS_PENDING,
    REMOTE_ACCESS_LOCKED,
    REMOTE_ACCESS_DENIED,
  ];

  static final $core.List<RemoteAccess?> _byValue =
      $pb.ProtobufEnum.$_initByValueList(values, 5);
  static RemoteAccess? valueOf($core.int value) =>
      value < 0 || value >= _byValue.length ? null : _byValue[value];

  const RemoteAccess._(super.value, super.name);
}

class RemoteAction extends $pb.ProtobufEnum {
  static const RemoteAction REMOTE_ACTION_UNSPECIFIED =
      RemoteAction._(0, _omitEnumNames ? '' : 'REMOTE_ACTION_UNSPECIFIED');
  static const RemoteAction REMOTE_PLAY =
      RemoteAction._(1, _omitEnumNames ? '' : 'REMOTE_PLAY');
  static const RemoteAction REMOTE_PAUSE =
      RemoteAction._(2, _omitEnumNames ? '' : 'REMOTE_PAUSE');
  static const RemoteAction REMOTE_TOGGLE =
      RemoteAction._(3, _omitEnumNames ? '' : 'REMOTE_TOGGLE');
  static const RemoteAction REMOTE_STOP =
      RemoteAction._(4, _omitEnumNames ? '' : 'REMOTE_STOP');
  static const RemoteAction REMOTE_NEXT =
      RemoteAction._(5, _omitEnumNames ? '' : 'REMOTE_NEXT');
  static const RemoteAction REMOTE_PREVIOUS =
      RemoteAction._(6, _omitEnumNames ? '' : 'REMOTE_PREVIOUS');
  static const RemoteAction REMOTE_MUTE =
      RemoteAction._(7, _omitEnumNames ? '' : 'REMOTE_MUTE');
  static const RemoteAction REMOTE_UNMUTE =
      RemoteAction._(8, _omitEnumNames ? '' : 'REMOTE_UNMUTE');
  static const RemoteAction REMOTE_SKIP =
      RemoteAction._(9, _omitEnumNames ? '' : 'REMOTE_SKIP');

  /// The TV's own interface, as its remote's keys (RemoteTarget.navigation).
  static const RemoteAction REMOTE_KEY_UP =
      RemoteAction._(20, _omitEnumNames ? '' : 'REMOTE_KEY_UP');
  static const RemoteAction REMOTE_KEY_DOWN =
      RemoteAction._(21, _omitEnumNames ? '' : 'REMOTE_KEY_DOWN');
  static const RemoteAction REMOTE_KEY_LEFT =
      RemoteAction._(22, _omitEnumNames ? '' : 'REMOTE_KEY_LEFT');
  static const RemoteAction REMOTE_KEY_RIGHT =
      RemoteAction._(23, _omitEnumNames ? '' : 'REMOTE_KEY_RIGHT');
  static const RemoteAction REMOTE_KEY_OK =
      RemoteAction._(24, _omitEnumNames ? '' : 'REMOTE_KEY_OK');
  static const RemoteAction REMOTE_KEY_BACK =
      RemoteAction._(25, _omitEnumNames ? '' : 'REMOTE_KEY_BACK');
  static const RemoteAction REMOTE_KEY_HOME =
      RemoteAction._(26, _omitEnumNames ? '' : 'REMOTE_KEY_HOME');

  static const $core.List<RemoteAction> values = <RemoteAction>[
    REMOTE_ACTION_UNSPECIFIED,
    REMOTE_PLAY,
    REMOTE_PAUSE,
    REMOTE_TOGGLE,
    REMOTE_STOP,
    REMOTE_NEXT,
    REMOTE_PREVIOUS,
    REMOTE_MUTE,
    REMOTE_UNMUTE,
    REMOTE_SKIP,
    REMOTE_KEY_UP,
    REMOTE_KEY_DOWN,
    REMOTE_KEY_LEFT,
    REMOTE_KEY_RIGHT,
    REMOTE_KEY_OK,
    REMOTE_KEY_BACK,
    REMOTE_KEY_HOME,
  ];

  static final $core.Map<$core.int, RemoteAction> _byValue =
      $pb.ProtobufEnum.initByValue(values);
  static RemoteAction? valueOf($core.int value) => _byValue[value];

  const RemoteAction._(super.value, super.name);
}

class RemotePlayerState_Phase extends $pb.ProtobufEnum {
  static const RemotePlayerState_Phase IDLE =
      RemotePlayerState_Phase._(0, _omitEnumNames ? '' : 'IDLE');
  static const RemotePlayerState_Phase LOADING =
      RemotePlayerState_Phase._(1, _omitEnumNames ? '' : 'LOADING');
  static const RemotePlayerState_Phase PLAYING =
      RemotePlayerState_Phase._(2, _omitEnumNames ? '' : 'PLAYING');
  static const RemotePlayerState_Phase PAUSED =
      RemotePlayerState_Phase._(3, _omitEnumNames ? '' : 'PAUSED');
  static const RemotePlayerState_Phase BUFFERING =
      RemotePlayerState_Phase._(4, _omitEnumNames ? '' : 'BUFFERING');
  static const RemotePlayerState_Phase ENDED =
      RemotePlayerState_Phase._(5, _omitEnumNames ? '' : 'ENDED');
  static const RemotePlayerState_Phase ERROR =
      RemotePlayerState_Phase._(6, _omitEnumNames ? '' : 'ERROR');

  static const $core.List<RemotePlayerState_Phase> values =
      <RemotePlayerState_Phase>[
    IDLE,
    LOADING,
    PLAYING,
    PAUSED,
    BUFFERING,
    ENDED,
    ERROR,
  ];

  static final $core.List<RemotePlayerState_Phase?> _byValue =
      $pb.ProtobufEnum.$_initByValueList(values, 6);
  static RemotePlayerState_Phase? valueOf($core.int value) =>
      value < 0 || value >= _byValue.length ? null : _byValue[value];

  const RemotePlayerState_Phase._(super.value, super.name);
}

const $core.bool _omitEnumNames =
    $core.bool.fromEnvironment('protobuf.omit_enum_names');
