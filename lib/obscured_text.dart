import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:no_screenshot/obscured_region.dart';
import 'package:no_screenshot/src/obscuring_blur.dart';

final RegExp _number = RegExp(r'\p{N}', unicode: true);
final RegExp _letterOrDigit = RegExp(r'[\p{L}\p{N}]', unicode: true);

/// Chooses which characters of an [ObscuredText] are hidden, and which stay
/// readable while the rest is.
///
/// Use one of the masks below, or extend this class to write your own.
@immutable
abstract class ObscuringMask {
  /// Lets subclasses be const.
  const ObscuringMask();

  /// Hides every character. For names, addresses and anything else without a
  /// format worth keeping.
  static const ObscuringMask all = _AllMask();

  /// For an amount of money: hides the amount and leaves the currency symbol
  /// or code readable, as in `$▒▒▒▒▒▒▒▒` and `▒▒▒▒▒▒ EUR`.
  ///
  /// Everything from the first digit to the last one is hidden, separators
  /// included: left readable, the grouping of `▒,▒▒▒.▒▒` would say how large
  /// the amount is. Digits of any script count, and so do fractions such as
  /// `½`.
  ///
  /// What comes before the first digit and after the last one is taken for
  /// the currency, whatever it is. A sign in front of the amount stays
  /// readable, and so does a magnitude written after it, as in `$1.2M`,
  /// `1万円` and `1.2 million`: hide such a text with [all] or with a mask of
  /// your own.
  static const ObscuringMask money = _MoneyMask();

  /// For a date, such as a date of birth: hides the digits and the letters
  /// and leaves the separators readable, as in `▒▒/▒▒/▒▒▒▒`.
  static const ObscuringMask date = ObscuringMask.alphanumeric();

  /// For a social security number or another identification number: hides
  /// the digits and the letters and leaves the separators readable, as in
  /// `▒▒▒-▒▒-▒▒▒▒`.
  ///
  /// Use `ObscuringMask.alphanumeric(keepLast: 4)` to leave the last four
  /// digits readable, as tax documents do.
  static const ObscuringMask ssn = ObscuringMask.alphanumeric();

  /// For a phone number: hides the digits and leaves the punctuation
  /// readable, as in `+▒ (▒▒▒) ▒▒▒-▒▒▒▒`.
  static const ObscuringMask phone = ObscuringMask.alphanumeric();

  /// For a payment card number: hides all but the last four digits, as in
  /// `▒▒▒▒ ▒▒▒▒ ▒▒▒▒ 4242`.
  static const ObscuringMask cardNumber = ObscuringMask.alphanumeric(
    keepLast: 4,
  );

  /// For an email address: hides the name except for its first character and
  /// leaves the domain readable, as in `j▒▒▒▒▒▒@example.com`.
  static const ObscuringMask email = _EmailMask();

  /// Hides letters and digits, and leaves punctuation, symbols and spaces
  /// readable.
  ///
  /// The first [keepFirst] and the last [keepLast] letters and digits stay
  /// readable as well. A text with no more letters and digits than that is
  /// hidden completely.
  const factory ObscuringMask.alphanumeric({int keepFirst, int keepLast}) =
      _AlphanumericMask;

  /// Hides whatever [pattern] matches.
  ///
  /// ```dart
  /// // Hides the digits of an IBAN but not its country code.
  /// ObscuringMask.matching(RegExp(r'\d'))
  /// ```
  const factory ObscuringMask.matching(Pattern pattern) = _PatternMask;

  /// Hides the parts of the text that [hiddenRanges] returns; see
  /// [ObscuringMask.hiddenRanges].
  const factory ObscuringMask.custom(
    Iterable<TextRange> Function(String text) hiddenRanges,
  ) = _CustomMask;

  /// Returns the parts of [text] to hide, as ranges of UTF-16 code units like
  /// the ones [String.substring] takes.
  ///
  /// The ranges may come in any order and may overlap. A character that is
  /// only partly inside a range is hidden. A range that is the wrong way
  /// round hides what is between its two ends, and one that reaches past the
  /// text hides up to there. When nothing is returned for a text that is not
  /// empty, all of it is hidden: a mask that does not recognize what it is
  /// given must not end up showing it.
  Iterable<TextRange> hiddenRanges(String text);
}

class _AllMask extends ObscuringMask {
  const _AllMask();

  @override
  Iterable<TextRange> hiddenRanges(String text) => <TextRange>[
    TextRange(start: 0, end: text.length),
  ];
}

class _MoneyMask extends ObscuringMask {
  const _MoneyMask();

  @override
  Iterable<TextRange> hiddenRanges(String text) {
    final List<RegExpMatch> digits = _number.allMatches(text).toList();
    if (digits.isEmpty) return const <TextRange>[];
    return <TextRange>[
      TextRange(start: digits.first.start, end: digits.last.end),
    ];
  }
}

class _AlphanumericMask extends ObscuringMask {
  const _AlphanumericMask({this.keepFirst = 0, this.keepLast = 0})
    : assert(keepFirst >= 0),
      assert(keepLast >= 0);

  final int keepFirst;
  final int keepLast;

  @override
  Iterable<TextRange> hiddenRanges(String text) {
    final List<RegExpMatch> matches = _letterOrDigit.allMatches(text).toList();
    if (matches.length <= keepFirst + keepLast) return const <TextRange>[];
    return <TextRange>[
      for (final RegExpMatch match in matches.sublist(
        keepFirst,
        matches.length - keepLast,
      ))
        TextRange(start: match.start, end: match.end),
    ];
  }

  @override
  bool operator ==(Object other) =>
      other is _AlphanumericMask &&
      other.keepFirst == keepFirst &&
      other.keepLast == keepLast;

  @override
  int get hashCode => Object.hash(_AlphanumericMask, keepFirst, keepLast);
}

class _EmailMask extends ObscuringMask {
  const _EmailMask();

  @override
  Iterable<TextRange> hiddenRanges(String text) {
    final int at = text.lastIndexOf('@');
    if (at <= 0) return const <TextRange>[];
    final int first = text.characters.first.length;
    // A one-character name is hidden rather than left as it is.
    return <TextRange>[TextRange(start: first < at ? first : 0, end: at)];
  }
}

class _PatternMask extends ObscuringMask {
  const _PatternMask(this.pattern);

  final Pattern pattern;

  @override
  Iterable<TextRange> hiddenRanges(String text) => <TextRange>[
    for (final Match match in pattern.allMatches(text))
      TextRange(start: match.start, end: match.end),
  ];

  @override
  bool operator ==(Object other) =>
      other is _PatternMask && other.pattern == pattern;

  @override
  int get hashCode => Object.hash(_PatternMask, pattern);
}

class _CustomMask extends ObscuringMask {
  const _CustomMask(this.ranges);

  final Iterable<TextRange> Function(String text) ranges;

  @override
  Iterable<TextRange> hiddenRanges(String text) => ranges(text);

  @override
  bool operator ==(Object other) =>
      other is _CustomMask && other.ranges == ranges;

  @override
  int get hashCode => Object.hash(_CustomMask, ranges);
}

/// A stretch of text that is either hidden or left readable.
typedef _Run = ({String text, bool hidden});

/// Splits [text] into the runs [mask] hides and the runs it leaves readable,
/// without ever splitting a character.
List<_Run> _split(String text, ObscuringMask mask) {
  if (text.isEmpty) return const <_Run>[];
  final List<TextRange> ranges = <TextRange>[
    for (final TextRange range in mask.hiddenRanges(text))
      // A range that is the wrong way round, or reaches past the text, still
      // says what to hide. Dropping it would show that.
      if (range.start != range.end)
        TextRange(
          start: math.min(range.start, range.end),
          end: math.max(range.start, range.end),
        ),
  ]..sort((TextRange a, TextRange b) => a.start.compareTo(b.start));

  final List<_Run> runs = <_Run>[];
  final StringBuffer run = StringBuffer();
  bool runHidden = false;
  bool anyHidden = false;
  int offset = 0;
  int next = 0;
  for (final String character in text.characters) {
    final int end = offset + character.length;
    while (next < ranges.length && ranges[next].end <= offset) {
      next++;
    }
    final bool hidden = next < ranges.length && ranges[next].start < end;
    if (hidden != runHidden && run.isNotEmpty) {
      runs.add((text: run.toString(), hidden: runHidden));
      run.clear();
    }
    runHidden = hidden;
    anyHidden = anyHidden || hidden;
    run.write(character);
    offset = end;
  }
  runs.add((text: run.toString(), hidden: runHidden));
  return anyHidden ? runs : <_Run>[(text: text, hidden: true)];
}

/// Shows a text that is hidden on screen until the user asks to see it, and
/// leaves readable the part of it that says what it is: the currency symbol
/// of an amount, the separators of a date or of an identification number.
///
/// ```dart
/// ObscuredText('\$4,250.00', mask: ObscuringMask.money)    // $▒▒▒▒▒▒▒▒
/// ObscuredText('04/23/1987', mask: ObscuringMask.date)     // ▒▒/▒▒/▒▒▒▒
/// ObscuredText('078-05-1120', mask: ObscuringMask.ssn)     // ▒▒▒-▒▒-▒▒▒▒
/// ObscuredText('Jane Appleseed')                           // ▒▒▒▒▒▒▒▒▒▒▒▒▒▒
/// ```
///
/// The hidden characters are blurred beyond recognition, in place, so the
/// text does not move when it is revealed. Set [obscuringCharacter] to
/// replace them with a character instead, as in `•••-••-••••`. Pass another
/// [mask], or one of your own, to change which characters are hidden.
///
/// Everything else works as it does for an [ObscuredRegion], which this
/// widget is built on: tapping reveals and hides the text unless
/// [toggleOnTap] is false, a [controller] reveals and hides it from
/// elsewhere, and it is hidden again whenever the app leaves the foreground.
/// Like an [ObscuredRegion] it only protects against onlookers; wrap it in a
/// `SecureRegion` to also keep it out of screenshots and screen recordings.
///
/// To hide something other than a text, or to hide a text in a way of your
/// own, use an [ObscuredRegion].
class ObscuredText extends StatelessWidget {
  const ObscuredText(
    this.data, {
    super.key,
    this.mask = ObscuringMask.all,
    this.obscuringCharacter,
    this.blurSigma,
    this.controller,
    this.toggleOnTap = true,
    this.semanticsLabel = 'Hidden',
    this.style,
    this.textAlign,
    this.textDirection,
    this.softWrap,
    this.overflow,
    this.maxLines,
    this.textScaler,
  }) : assert(obscuringCharacter == null || obscuringCharacter != ''),
       assert(blurSigma == null || blurSigma > 0);

  /// The text to show once revealed.
  final String data;

  /// Which characters of [data] are hidden. Defaults to all of them.
  final ObscuringMask mask;

  /// Shown in place of each hidden character.
  ///
  /// When null, which is the default, the hidden characters are blurred
  /// instead.
  final String? obscuringCharacter;

  /// The strength of the blur, in logical pixels. When null it follows the
  /// size of the text.
  final double? blurSigma;

  /// Reveals and hides the text; see [ObscuredRegion.controller].
  final ObscuredRegionController? controller;

  /// Whether tapping the text reveals and hides it; see
  /// [ObscuredRegion.toggleOnTap].
  final bool toggleOnTap;

  /// What accessibility services announce in place of the hidden text.
  final String semanticsLabel;

  /// The style of the text, merged with the ambient [DefaultTextStyle] like
  /// [Text.style].
  final TextStyle? style;

  /// See [Text.textAlign].
  final TextAlign? textAlign;

  /// See [Text.textDirection].
  final TextDirection? textDirection;

  /// See [Text.softWrap].
  final bool? softWrap;

  /// See [Text.overflow].
  final TextOverflow? overflow;

  /// See [Text.maxLines].
  final int? maxLines;

  /// See [Text.textScaler].
  final TextScaler? textScaler;

  Widget _text(InlineSpan span) {
    return Text.rich(
      span,
      style: style,
      textAlign: textAlign,
      textDirection: textDirection,
      softWrap: softWrap,
      overflow: overflow,
      maxLines: maxLines,
      textScaler: textScaler,
    );
  }

  Widget _buildHidden(BuildContext context) {
    final List<_Run> runs = _split(data, mask);
    final String? character = obscuringCharacter;
    if (character != null) {
      return _text(
        TextSpan(
          text: <String>[
            for (final _Run run in runs)
              run.hidden ? character * run.text.characters.length : run.text,
          ].join(),
        ),
      );
    }

    // Two copies of the text that are laid out alike: one with only the
    // hidden characters painted, which is blurred, and above it one with
    // only the readable characters painted.
    final TextStyle effectiveStyle = DefaultTextStyle.of(
      context,
    ).style.merge(style);
    const Color unpainted = Color(0x00000000);
    final TextStyle unpaintedStyle = TextStyle(
      color: effectiveStyle.foreground == null ? unpainted : null,
      foreground: effectiveStyle.foreground == null
          ? null
          : (Paint()..color = unpainted),
      decorationColor: unpainted,
      shadows: const <Shadow>[],
    );
    InlineSpan copy({required bool hidden}) {
      return TextSpan(
        children: <InlineSpan>[
          for (final _Run run in runs)
            TextSpan(
              text: run.text,
              style: run.hidden == hidden ? null : unpaintedStyle,
            ),
        ],
      );
    }

    final double fontSize = (textScaler ?? MediaQuery.textScalerOf(context))
        .scale(effectiveStyle.fontSize ?? 14.0);
    final Widget blurred = ObscuringBlur(
      // Spreads every glyph over its neighbors.
      sigma: blurSigma ?? math.max(4.0, fontSize * 0.4),
      child: _text(copy(hidden: true)),
    );
    if (runs.every((_Run run) => run.hidden)) return blurred;
    return Stack(
      alignment: Alignment.topLeft,
      fit: StackFit.passthrough,
      children: <Widget>[blurred, _text(copy(hidden: false))],
    );
  }

  @override
  Widget build(BuildContext context) {
    return ObscuredRegion(
      controller: controller,
      toggleOnTap: toggleOnTap,
      semanticsLabel: semanticsLabel,
      method: ObscuringMethod.builder(
        (BuildContext context, Widget child) => _buildHidden(context),
      ),
      child: _text(TextSpan(text: data)),
    );
  }
}
