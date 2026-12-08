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

const $core.bool _omitEnumNames =
    $core.bool.fromEnvironment('protobuf.omit_enum_names');
