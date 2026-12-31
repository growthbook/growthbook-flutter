/// How a [GBUrlTarget] pattern is matched against the URL.
enum GBUrlTargetType {
  /// Compares the URL part by part, with `*` as a wildcard.
  simple,

  /// Tests a regular expression against the full URL, and against the URL
  /// without its origin.
  ///
  /// Runs on the calling isolate with no time limit, so avoid nested
  /// repetition such as `(.*a+)+`: on some URLs it takes long enough to freeze
  /// the app.
  regex,

  /// A type this SDK version does not know. It never matches.
  unknown,
}

/// A single URL targeting rule of an experiment.
class GBUrlTarget {
  const GBUrlTarget({
    required this.type,
    required this.pattern,
    this.include = true,
  });

  final GBUrlTargetType type;

  /// The pattern to match. A rule without one never matches.
  final String? pattern;

  /// Whether a match includes the URL (`true`) or excludes it (`false`).
  final bool include;

  /// Never throws: a malformed rule becomes one that doesn't match, instead of
  /// failing everything decoded along with it.
  factory GBUrlTarget.fromJson(Map<String, dynamic> json) {
    final pattern = json['pattern'];
    return GBUrlTarget(
      type: switch (json['type']) {
        'simple' => GBUrlTargetType.simple,
        'regex' => GBUrlTargetType.regex,
        _ => GBUrlTargetType.unknown,
      },
      pattern: pattern is String ? pattern : null,
      // As in the JS SDK, only an explicit `false` excludes
      include: json['include'] != false,
    );
  }

  Map<String, dynamic> toJson() => {
        'type': type.name,
        'pattern': pattern,
        'include': include,
      };

  /// Decodes the `urlPatterns` of an experiment. Anything present but not a
  /// list decodes to no rules, which targets no URL.
  static List<GBUrlTarget>? listFromJson(Object? json) {
    if (json == null) return null;
    if (json is! List) return const [];
    return [
      for (final item in json)
        if (item is Map) GBUrlTarget.fromJson(Map<String, dynamic>.from(item)),
    ];
  }

  @override
  String toString() =>
      'type: ${type.name}, pattern: $pattern, include: $include';
}
