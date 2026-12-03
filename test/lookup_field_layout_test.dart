import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:petrox_app/api.dart';
import 'package:petrox_app/app.dart';
import 'package:petrox_app/vouchers.dart';
import 'package:petrox_app/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

Rect renderedBounds(WidgetTester tester, Finder finder) {
  final box = tester.renderObject<RenderBox>(finder);
  return Rect.fromPoints(
    box.localToGlobal(Offset.zero),
    box.localToGlobal(box.size.bottomRight(Offset.zero)),
  );
}

void expectSeparateLabel(WidgetTester tester, Finder field) {
  final widget = tester.widget<LookupField>(field);
  final label = find.descendant(of: field, matching: find.text(widget.label));
  final content = find.descendant(
    of: field,
    matching: find.byWidgetPredicate(
      (w) => w is Text && w.data != widget.label,
    ),
  );
  expect(label, findsOneWidget);
  expect(content, findsOneWidget);
  final labelBounds = renderedBounds(tester, label);
  final valueBounds = renderedBounds(tester, content);
  expect(
    labelBounds.bottom,
    lessThanOrEqualTo(valueBounds.top),
    reason: '${widget.label}: title must stay above placeholder or account',
  );
  final search = find.descendant(
    of: field,
    matching: find.byIcon(Icons.search_rounded),
  );
  expect(renderedBounds(tester, search).overlaps(valueBounds), isFalse);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    final fonts = FontLoader('Tajawal')
      ..addFont(rootBundle.load('assets/Tajawal-Regular.ttf'))
      ..addFont(rootBundle.load('assets/Tajawal-Bold.ttf'));
    await fonts.load();
    await (FontLoader(
      'MaterialIcons',
    )..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'))).load();
  });
  for (final dark in [false, true]) {
    for (final scale in [1.0, 1.4]) {
      for (final kind in ['simple', 'payment', 'receipt']) {
        testWidgets(
          '$kind labels separate at phone width, dark=$dark scale=$scale',
          (tester) async {
            tester.view.physicalSize = const Size(360, 900);
            tester.view.devicePixelRatio = 1;
            addTearDown(tester.view.resetPhysicalSize);
            addTearDown(tester.view.resetDevicePixelRatio);
            SharedPreferences.setMockInitialValues({});
            const accountName =
                'شركة إبراهيم عبد الله لتوريد المنتجات البترولية';
            final api = ApiClient(
              transport: MockClient((request) async {
                final currency = request.url.path.endsWith('/currencies');
                return http.Response(
                  jsonEncode({
                    'status': true,
                    'messages': [],
                    'errors': [],
                    'status_code': 200,
                    'data': [
                      currency
                          ? {'id': 1, 'name': 'يمني', 'isDefault': true}
                          : {
                              'id': 12,
                              'accountNumber': '12110012345',
                              'accountName': accountName,
                            },
                    ],
                  }),
                  200,
                  headers: {'content-type': 'application/json; charset=utf-8'},
                );
              }),
            );
            final session = AppSession(client: api);
            await session.initialize();
            await tester.pumpWidget(PetroXApp(session: session));
            await tester.pumpAndSettle();
            final app = tester.widget<MaterialApp>(find.byType(MaterialApp));
            await tester.pumpWidget(
              MaterialApp(
                theme: dark ? app.darkTheme : app.theme,
                locale: const Locale('ar'),
                supportedLocales: const [Locale('ar'), Locale('en')],
                localizationsDelegates: GlobalMaterialLocalizations.delegates,
                builder: (context, child) => MediaQuery(
                  data: MediaQuery.of(
                    context,
                  ).copyWith(textScaler: TextScaler.linear(scale)),
                  child: child!,
                ),
                home: RepaintBoundary(
                  key: const Key('voucherPhonePreview'),
                  child: Scaffold(
                    appBar: AppBar(
                      title: Text(
                        kind == 'simple'
                            ? 'قيد بسيط'
                            : kind == 'payment'
                            ? 'صرف عملاء'
                            : 'قبض عملاء',
                      ),
                    ),
                    body: VoucherScreen(session: session, kind: kind),
                  ),
                ),
              ),
            );
            await tester.pumpAndSettle();
            final accountKeys = kind == 'simple'
                ? ['fromAccount', 'toAccount']
                : ['customerAccount', 'fundAccount'];
            for (final key in [...accountKeys, 'currency']) {
              final field = find.byKey(Key(key));
              await tester.ensureVisible(field);
              await tester.pumpAndSettle();
              expectSeparateLabel(tester, field);
            }
            final first = find.byKey(Key(accountKeys.first));
            await tester.ensureVisible(first);
            await tester.tap(first);
            await tester.pumpAndSettle();
            await tester.tap(find.text(accountName));
            await tester.pumpAndSettle();
            expectSeparateLabel(tester, first);
            expect(tester.takeException(), isNull);
            if (scale == 1.0) {
              final boundary = tester.renderObject<RenderRepaintBoundary>(
                find.byKey(const Key('voucherPhonePreview')),
              );
              await tester.runAsync(() async {
                final image = await boundary.toImage(pixelRatio: 2);
                final png = await image.toByteData(
                  format: ui.ImageByteFormat.png,
                );
                final directory = Directory('../verification/android-layout')
                  ..createSync(recursive: true);
                File(
                  '${directory.path}/$kind-${dark ? 'dark' : 'light'}.png',
                ).writeAsBytesSync(png!.buffer.asUint8List());
                image.dispose();
              });
            }
            await tester.pumpWidget(const SizedBox.shrink());
            api.dispose();
          },
        );
      }
    }
  }
}
