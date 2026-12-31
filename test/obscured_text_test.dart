import 'dart:typed_data';

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:no_screenshot/obscured_region.dart';
import 'package:no_screenshot/obscured_text.dart';
import 'package:no_screenshot/src/obscuring_blur.dart';

const Color _green = Color(0xFF00FF00);
const Color _black = Color(0xFF000000);
const Color _transparent = Color(0x00000000);

final GlobalKey _screenKey = GlobalKey();

/// A 400x100 green "screen" with [child] at its top left corner.
Widget _screen(Widget child) {
  return Directionality(
    textDirection: TextDirection.ltr,
    child: DefaultTextStyle(
      // In the test font every character is a 20x20 black square.
      style: const TextStyle(color: _black, fontSize: 20, height: 1),
      child: Align(
        alignment: Alignment.topLeft,
        child: RepaintBoundary(
          key: _screenKey,
          child: SizedBox(
            width: 400,
            height: 100,
            child: ColoredBox(
              color: _green,
              child: Align(alignment: Alignment.topLeft, child: child),
            ),
          ),
        ),
      ),
    ),
  );
}

/// The color on the fake screen at [x], [y].
Future<Color> _colorAt(WidgetTester tester, int x, int y) async {
  final RenderRepaintBoundary boundary = tester
      .renderObject<RenderRepaintBoundary>(find.byKey(_screenKey));
  final ByteData bytes = (await tester.runAsync<ByteData?>(() async {
    final image = await boundary.toImage();
    try {
      return await image.toByteData();
    } finally {
      image.dispose();
    }
  }))!;
  final int i = (y * 400 + x) * 4;
  return Color.fromARGB(
    bytes.getUint8(i + 3),
    bytes.getUint8(i),
    bytes.getUint8(i + 1),
    bytes.getUint8(i + 2),
  );
}

/// What [mask] leaves of [text], with a dot for each hidden character.
Future<String> _masked(
  WidgetTester tester,
  String text,
  ObscuringMask mask,
) async {
  await tester.pumpWidget(
    _screen(ObscuredText(text, mask: mask, obscuringCharacter: '•')),
  );
  return tester.widget<RichText>(find.byType(RichText)).text.toPlainText();
}

/// The runs of a text shown by an [ObscuredText]. A `Text` puts the span it
/// is given inside one of its own, which carries the style.
List<InlineSpan> _runs(RichText text) =>
    ((text.text as TextSpan).children!.single as TextSpan).children!;

/// The characters each copy of a blurred text paints, with `_` for those it
/// leaves unpainted.
List<String> _painted(WidgetTester tester) {
  return <String>[
    for (final RichText copy in tester.widgetList<RichText>(
      find.byType(RichText),
    ))
      <String>[
        for (final TextSpan run in _runs(copy).cast<TextSpan>())
          run.style == null ? run.text! : '_' * run.text!.length,
      ].join(),
  ];
}

class _Registrar implements SelectionRegistrar {
  @override
  void add(Selectable selectable) {}

  @override
  void remove(Selectable selectable) {}
}

void main() {
  setUp(() {
    final TestWidgetsFlutterBinding binding =
        TestWidgetsFlutterBinding.ensureInitialized();
    binding.platformDispatcher.implicitView!.devicePixelRatio = 1.0;
    addTearDown(binding.platformDispatcher.implicitView!.reset);
  });

  group('ObscuringMask', () {
    testWidgets('all hides every character', (WidgetTester tester) async {
      expect(
        await _masked(tester, 'Jane Appleseed', ObscuringMask.all),
        '••••••••••••••',
      );
    });

    testWidgets('money keeps the currency and hides the amount', (
      WidgetTester tester,
    ) async {
      const ObscuringMask mask = ObscuringMask.money;
      expect(await _masked(tester, r'$4,250.00', mask), r'$••••••••');
      expect(await _masked(tester, '1.234,56 €', mask), '•••••••• €');
      expect(await _masked(tester, 'USD 100', mask), 'USD •••');
      expect(await _masked(tester, r'-$12.50', mask), r'-$•••••');
      expect(await _masked(tester, '(1 234,56) kr', mask), '(••••••••) kr');
      // Digits of any script.
      expect(await _masked(tester, '٤٢٥٠ ر.س', mask), '•••• ر.س');
      // And what counts without being a digit: a fraction, a Roman numeral.
      expect(await _masked(tester, r'$4½', mask), r'$••');
      expect(await _masked(tester, '¾ oz', mask), '• oz');
      expect(await _masked(tester, 'Ⅻ kr', mask), '• kr');
    });

    testWidgets('date, ssn and phone keep the separators', (
      WidgetTester tester,
    ) async {
      expect(
        await _masked(tester, '04/23/1987', ObscuringMask.date),
        '••/••/••••',
      );
      expect(
        await _masked(tester, 'Apr 23, 1987', ObscuringMask.date),
        '••• ••, ••••',
      );
      expect(
        await _masked(tester, '078-05-1120', ObscuringMask.ssn),
        '•••-••-••••',
      );
      expect(
        await _masked(tester, '+1 (555) 010-9999', ObscuringMask.phone),
        '+• (•••) •••-••••',
      );
    });

    testWidgets('cardNumber keeps the last four digits', (
      WidgetTester tester,
    ) async {
      expect(
        await _masked(tester, '4242 4242 4242 4242', ObscuringMask.cardNumber),
        '•••• •••• •••• 4242',
      );
    });

    testWidgets('alphanumeric keeps as many characters as asked', (
      WidgetTester tester,
    ) async {
      expect(
        await _masked(
          tester,
          '078-05-1120',
          const ObscuringMask.alphanumeric(keepLast: 4),
        ),
        '•••-••-1120',
      );
      expect(
        await _masked(
          tester,
          'GB82 WEST 1234',
          const ObscuringMask.alphanumeric(keepFirst: 2, keepLast: 2),
        ),
        'GB•• •••• ••34',
      );
    });

    testWidgets('email keeps the first character and the domain', (
      WidgetTester tester,
    ) async {
      const ObscuringMask mask = ObscuringMask.email;
      expect(
        await _masked(tester, 'jane.doe@example.com', mask),
        'j•••••••@example.com',
      );
      expect(await _masked(tester, 'j@example.com', mask), '•@example.com');
    });

    testWidgets('matching hides what the pattern matches', (
      WidgetTester tester,
    ) async {
      expect(
        await _masked(
          tester,
          'GB82 WEST 1234',
          ObscuringMask.matching(RegExp(r'\d')),
        ),
        'GB•• WEST ••••',
      );
      expect(
        await _masked(
          tester,
          'PIN: 1234',
          const ObscuringMask.matching('1234'),
        ),
        'PIN: ••••',
      );
    });

    testWidgets('custom hides the ranges it returns', (
      WidgetTester tester,
    ) async {
      // In any order, overlapping, and reaching past the end.
      final ObscuringMask mask = ObscuringMask.custom(
        (String text) => const <TextRange>[
          TextRange(start: 6, end: 99),
          TextRange(start: 0, end: 2),
          TextRange(start: 1, end: 3),
          TextRange(start: 4, end: 4),
          TextRange.empty,
        ],
      );

      expect(await _masked(tester, 'abcdefgh', mask), '•••def••');
    });

    testWidgets('money leaves what is around the amount as it is', (
      WidgetTester tester,
    ) async {
      const ObscuringMask mask = ObscuringMask.money;
      // A currency written after the amount without a space...
      expect(await _masked(tester, '1,000円', mask), '•••••円');
      expect(await _masked(tester, '100kr', mask), '•••kr');
      // ...which is also where a magnitude goes, and that says a lot.
      expect(await _masked(tester, r'$1.2M', mask), r'$•••M');
      expect(await _masked(tester, '1.2 million', mask), '••• million');
    });

    testWidgets('custom takes ranges however they come', (
      WidgetTester tester,
    ) async {
      Future<String> hide(List<TextRange> ranges) =>
          _masked(tester, '0123456789', ObscuringMask.custom((_) => ranges));

      // The wrong way round, alone and next to one that is not.
      expect(
        await hide(const <TextRange>[TextRange(start: 9, end: 4)]),
        '0123•••••9',
      );
      expect(
        await hide(const <TextRange>[
          TextRange(start: 0, end: 2),
          TextRange(start: 9, end: 4),
        ]),
        '••23•••••9',
      );
      // Past the end of the text, and from before its start.
      expect(
        await hide(const <TextRange>[
          TextRange(start: 0, end: 1),
          TextRange(start: 7, end: 99),
        ]),
        '•123456•••',
      );
      expect(
        await hide(const <TextRange>[
          TextRange(start: -1, end: 2),
          TextRange(start: 9, end: 10),
        ]),
        '••2345678•',
      );
      // One inside another, and after it one that starts later.
      expect(
        await hide(const <TextRange>[
          TextRange(start: 1, end: 7),
          TextRange(start: 2, end: 3),
          TextRange(start: 8, end: 9),
        ]),
        '0••••••7•9',
      );
      // An empty one hides nothing, wherever it is.
      expect(
        await hide(const <TextRange>[
          TextRange(start: 0, end: 1),
          TextRange.collapsed(5),
          TextRange.empty,
        ]),
        '•123456789',
      );
      expect(
        await _masked(
          tester,
          'a😀b',
          ObscuringMask.custom(
            (_) => const <TextRange>[
              TextRange(start: 0, end: 1),
              TextRange.collapsed(2),
            ],
          ),
        ),
        '•😀b',
      );
    });

    testWidgets('hides everything rather than nothing', (
      WidgetTester tester,
    ) async {
      // A value the mask does not recognize must not be shown as it is.
      expect(await _masked(tester, 'pending', ObscuringMask.money), '•••••••');
      expect(await _masked(tester, '--/--', ObscuringMask.date), '•••••');
      expect(
        await _masked(tester, 'no at sign', ObscuringMask.email),
        '••••••••••',
      );
      expect(
        await _masked(
          tester,
          '1120',
          const ObscuringMask.alphanumeric(keepLast: 4),
        ),
        '••••',
      );
      expect(
        await _masked(
          tester,
          'abc',
          ObscuringMask.custom((String text) => const <TextRange>[]),
        ),
        '•••',
      );
      expect(await _masked(tester, '', ObscuringMask.all), '');
    });

    testWidgets('never splits a character', (WidgetTester tester) async {
      // An accented letter in two code points, and a family of three people
      // in eight code units.
      expect(
        await _masked(tester, 'e\u0301te\u0301', ObscuringMask.all),
        '•••',
      );
      expect(
        await _masked(
          tester,
          'a👨‍👩‍👧b',
          ObscuringMask.custom(
            (String text) => const <TextRange>[TextRange(start: 2, end: 3)],
          ),
        ),
        'a•b',
      );
    });

    test('masks that hide alike are equal', () {
      // ignore: prefer_const_constructors
      expect(ObscuringMask.alphanumeric(), ObscuringMask.date);
      expect(
        // ignore: prefer_const_constructors
        ObscuringMask.alphanumeric(keepLast: 4),
        ObscuringMask.cardNumber,
      );
      expect(ObscuringMask.cardNumber, isNot(ObscuringMask.ssn));
      // ignore: prefer_const_constructors
      expect(ObscuringMask.matching('a'), ObscuringMask.matching('a'));
      Iterable<TextRange> none(String text) => const <TextRange>[];
      expect(ObscuringMask.custom(none), ObscuringMask.custom(none));
      expect(
        // ignore: prefer_const_constructors
        <ObscuringMask>{ObscuringMask.alphanumeric(), ObscuringMask.date},
        hasLength(1),
      );
    });
  });

  group('ObscuredText', () {
    testWidgets('blurs the hidden characters and leaves the others sharp', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        _screen(const ObscuredText(r'$4,250', mask: ObscuringMask.money)),
      );

      // One copy with only the amount painted, which is blurred, and above
      // it one with only the currency symbol painted.
      expect(_painted(tester), <String>[r'_4,250', r'$_____']);
      expect(
        find.descendant(
          of: find.byType(ObscuringBlur),
          matching: find.byType(RichText),
        ),
        findsOneWidget,
      );
      // The symbol is as black as ever, while the end of the amount has
      // melted into the background.
      expect(await _colorAt(tester, 10, 10), _black);
      expect(await _colorAt(tester, 118, 10), isNot(_black));

      await tester.tap(find.byType(ObscuredText));
      await tester.pump();

      expect(find.byType(ObscuringBlur), findsNothing);
      expect(
        tester.widget<RichText>(find.byType(RichText)).text.toPlainText(),
        r'$4,250',
      );
      expect(await _colorAt(tester, 10, 10), _black);
      expect(await _colorAt(tester, 118, 10), _black);
    });

    testWidgets('does not move when it is revealed', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        _screen(const ObscuredText('04/23/1987', mask: ObscuringMask.date)),
      );
      final Size hidden = tester.getSize(find.byType(ObscuredText));

      await tester.tap(find.byType(ObscuredText));
      await tester.pump();

      expect(hidden, const Size(200, 20));
      expect(tester.getSize(find.byType(ObscuredText)), hidden);
    });

    testWidgets('blurs everything when nothing stays readable', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(_screen(const ObscuredText('Jane')));

      expect(_painted(tester), <String>['Jane']);
      expect(find.byType(ObscuringBlur), findsOneWidget);
    });

    testWidgets('blurs in step with the size of the text', (
      WidgetTester tester,
    ) async {
      RenderObscuringBlur blur() =>
          tester.renderObject<RenderObscuringBlur>(find.byType(ObscuringBlur));

      await tester.pumpWidget(_screen(const ObscuredText('1234')));
      expect(blur().sigma, 8);

      await tester.pumpWidget(
        _screen(const ObscuredText('1234', style: TextStyle(fontSize: 50))),
      );
      expect(blur().sigma, 20);

      await tester.pumpWidget(
        _screen(
          const ObscuredText(
            '1234',
            style: TextStyle(fontSize: 5),
            textScaler: TextScaler.linear(2),
          ),
        ),
      );
      expect(blur().sigma, 4);

      await tester.pumpWidget(
        _screen(const ObscuredText('1234', blurSigma: 3)),
      );
      expect(blur().sigma, 3);
    });

    testWidgets('leaves nothing of an unpainted run to see', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        _screen(
          ObscuredText(
            r'$4',
            mask: ObscuringMask.money,
            style: TextStyle(
              foreground: Paint()..color = _black,
              decoration: TextDecoration.underline,
              shadows: const <Shadow>[Shadow(offset: Offset(2, 2))],
            ),
          ),
        ),
      );

      final TextStyle unpainted = _runs(
        tester.widgetList<RichText>(find.byType(RichText)).last,
      ).last.style!;
      // A color next to the foreground of the style would be an error.
      expect(unpainted.color, isNull);
      expect(unpainted.foreground!.color, _transparent);
      expect(unpainted.decorationColor, _transparent);
      expect(unpainted.shadows, isEmpty);
      expect(tester.takeException(), isNull);
    });

    testWidgets('replaces the hidden characters when given one to use', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        _screen(
          const ObscuredText(
            '078-05-1120',
            mask: ObscuringMask.ssn,
            obscuringCharacter: 'X',
          ),
        ),
      );

      expect(find.byType(ObscuringBlur), findsNothing);
      expect(find.text('XXX-XX-XXXX', findRichText: true), findsOneWidget);
      expect(find.text('078-05-1120', findRichText: true), findsNothing);

      await tester.tap(find.byType(ObscuredText));
      await tester.pump();

      expect(find.text('078-05-1120', findRichText: true), findsOneWidget);
    });

    testWidgets('passes the text settings on, hidden or not', (
      WidgetTester tester,
    ) async {
      final ObscuredRegionController controller = ObscuredRegionController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        _screen(
          SizedBox(
            width: 100,
            child: ObscuredText(
              '078-05-1120 078-05-1120',
              mask: ObscuringMask.ssn,
              controller: controller,
              style: const TextStyle(fontSize: 10),
              textAlign: TextAlign.end,
              textDirection: TextDirection.rtl,
              softWrap: false,
              overflow: TextOverflow.ellipsis,
              maxLines: 1,
              textScaler: const TextScaler.linear(2),
            ),
          ),
        ),
      );

      void check() {
        for (final RichText text in tester.widgetList<RichText>(
          find.byType(RichText),
        )) {
          expect(text.text.style!.fontSize, 10);
          expect(text.textAlign, TextAlign.end);
          expect(text.textDirection, TextDirection.rtl);
          expect(text.softWrap, isFalse);
          expect(text.overflow, TextOverflow.ellipsis);
          expect(text.maxLines, 1);
          expect(text.textScaler, const TextScaler.linear(2));
        }
      }

      expect(find.byType(RichText), findsNWidgets(2));
      check();
      controller.reveal();
      await tester.pump();
      expect(find.byType(RichText), findsOneWidget);
      check();
    });

    testWidgets('follows a controller and can ignore taps', (
      WidgetTester tester,
    ) async {
      final ObscuredRegionController controller = ObscuredRegionController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        _screen(
          ObscuredText(
            '1234',
            controller: controller,
            toggleOnTap: false,
            obscuringCharacter: '*',
          ),
        ),
      );

      await tester.tap(find.byType(ObscuredText), warnIfMissed: false);
      await tester.pump();
      expect(find.text('****', findRichText: true), findsOneWidget);

      controller.reveal();
      await tester.pump();
      expect(find.text('1234', findRichText: true), findsOneWidget);
    });

    testWidgets('announces a label instead of the hidden text', (
      WidgetTester tester,
    ) async {
      final SemanticsHandle handle = tester.ensureSemantics();
      await tester.pumpWidget(
        _screen(
          const ObscuredText(
            r'$4,250',
            mask: ObscuringMask.money,
            semanticsLabel: 'Net pay hidden',
          ),
        ),
      );

      expect(find.bySemanticsLabel('Net pay hidden'), findsOneWidget);
      expect(find.bySemanticsLabel(RegExp('4,250')), findsNothing);

      await tester.tap(find.byType(ObscuredText));
      await tester.pump();

      expect(find.bySemanticsLabel(r'$4,250'), findsOneWidget);
      handle.dispose();
    });

    testWidgets('keeps the hidden text out of text selections', (
      WidgetTester tester,
    ) async {
      final _Registrar registrar = _Registrar();
      await tester.pumpWidget(
        _screen(
          SelectionRegistrarScope(
            registrar: registrar,
            child: const ObscuredText(r'$4,250', mask: ObscuringMask.money),
          ),
        ),
      );

      expect(find.byType(Text), findsNWidgets(2));
      for (final Element text in find.byType(Text).evaluate()) {
        expect(SelectionContainer.maybeOf(text), isNull);
      }

      await tester.tap(find.byType(ObscuredText));
      await tester.pump();

      expect(
        SelectionContainer.maybeOf(tester.element(find.byType(Text))),
        same(registrar),
      );
    });
  });
}
