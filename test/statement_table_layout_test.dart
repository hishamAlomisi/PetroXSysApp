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
import 'package:petrox_app/statements.dart';
import 'package:shared_preferences/shared_preferences.dart';

Rect bounds(WidgetTester tester, Finder finder) {
  final box = tester.renderObject<RenderBox>(finder);
  return Rect.fromPoints(
    box.localToGlobal(Offset.zero),
    box.localToGlobal(box.size.bottomRight(Offset.zero)),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    final fonts = FontLoader('Tajawal')
      ..addFont(rootBundle.load('assets/Tajawal-Regular.ttf'))
      ..addFont(rootBundle.load('assets/Tajawal-Bold.ttf'));
    await fonts.load();
    final icons = FontLoader('MaterialIcons')
      ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'));
    await icons.load();
  });
  for (final single in [false, true]) {
    for (final dark in [false, true]) {
      for (final scale in [1.0, 1.4]) {
        testWidgets(
          'statement column grid and cell alignment, single=$single dark=$dark scale=$scale',
          (tester) async {
            tester.view.physicalSize = const Size(360, 900);
            tester.view.devicePixelRatio = 1;
            addTearDown(tester.view.resetPhysicalSize);
            addTearDown(tester.view.resetDevicePixelRatio);
            SharedPreferences.setMockInitialValues({});
            const accountName = 'شركة إبراهيم عبد الله للمنتجات البترولية';
            const description =
                'مقابل سداد فاتورة توريد المنتجات البترولية للصندوق الرئيسي';
            final columns = <Json>[
              {'key': 'debit', 'title': 'مدين'},
              {'key': 'credit', 'title': 'دائن'},
              {'key': 'currency', 'title': 'العملة'},
              {'key': 'accountName', 'title': 'الحساب'},
              {'key': 'mcDebit', 'title': 'المقابل مدين'},
              if (single) ...[
                {'key': 'date', 'title': 'التاريخ'},
                {'key': 'documentNumber', 'title': 'رقمها'},
                {'key': 'documentType', 'title': 'العملية'},
                {'key': 'notes', 'title': 'البيان'},
              ],
              {'key': 'entryId', 'title': 'EntryID', 'hidden': true},
            ];
            final api = ApiClient(
              transport: MockClient((request) async {
                dynamic data;
                if (request.url.path.endsWith('/options')) {
                  data = {'documentTypes': []};
                } else if (request.url.path.contains('/lookups/accounts')) {
                  data = [
                    {
                      'id': 12,
                      'accountNumber': '12110012345',
                      'accountName': accountName,
                    },
                  ];
                } else {
                  data = {
                    'title': single ? 'كشف حساب العميل' : 'تقرير كافة الحسابات',
                    'columns': columns,
                    'rows': [
                      {
                        'debit': 93305,
                        'credit': '2,345,678.125',
                        'currency': 'يمني',
                        'accountName': accountName,
                        'mcDebit': '-1,234.125',
                        'date': '18/11/2026',
                        'documentNumber': '00421',
                        'documentType': 'سند قبض عملاء',
                        'notes': description,
                        'entryId': 123,
                      },
                      {
                        'debit': '',
                        'credit': 4903.5,
                        'currency': 'دولار',
                        'accountName': 'إبراهيم',
                        'mcDebit': 4903.5,
                        'date': '17/11/2026',
                        'documentNumber': '00420',
                        'documentType': 'سند صرف عملاء',
                        'notes': 'ملاحظات العملية',
                        'entryId': 122,
                      },
                    ],
                    'totals': [],
                    'totalRows': 2,
                  };
                }
                return http.Response(
                  jsonEncode({
                    'status': true,
                    'messages': [],
                    'errors': [],
                    'status_code': 200,
                    'data': data,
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
                  key: const Key('statementPhonePreview'),
                  child: Scaffold(
                    appBar: AppBar(
                      title: Text(
                        single ? 'كشف حساب واحد' : 'كشف كافة الحسابات',
                      ),
                    ),
                    body: StatementScreen(session: session, single: single),
                  ),
                ),
              ),
            );
            await tester.pumpAndSettle();
            if (single) {
              await tester.tap(find.byKey(const Key('statementAccount')));
              await tester.pumpAndSettle();
              await tester.tap(find.text(accountName));
              await tester.pumpAndSettle();
            }
            final load = find.byKey(const Key('loadStatement'));
            await tester.ensureVisible(load);
            await tester.tap(load);
            await tester.pumpAndSettle();
            final table = tester.widget<DataTable>(find.byType(DataTable));
            expect(table.border!.verticalInside.style, BorderStyle.solid);
            expect(table.border!.verticalInside.width, greaterThanOrEqualTo(1));
            expect(table.border!.verticalInside.color.a, greaterThan(.15));
            expect(table.rows.length, 2);
            expect(table.columns.length, single ? 9 : 5);
            final shown = columns.where((c) => c['hidden'] != true).toList();
            const centeredKeys = {
              'debit',
              'credit',
              'currency',
              'mcDebit',
              'date',
              'documentNumber',
            };
            for (var i = 0; i < shown.length; i++) {
              final centered = centeredKeys.contains(shown[i]['key']);
              final cell = table.rows.first.cells[i].child;
              final cellFinder = find.byWidget(cell);
              final textFinder = find.descendant(
                of: cellFinder,
                matching: find.byType(Text),
              );
              final text = tester.widget<Text>(textFinder);
              final cellBounds = bounds(tester, cellFinder);
              final textBounds = bounds(tester, textFinder);
              expect(
                text.textAlign,
                centered ? TextAlign.center : TextAlign.right,
              );
              if (centered) {
                expect(textBounds.center.dx, closeTo(cellBounds.center.dx, .5));
                final headerBounds = bounds(
                  tester,
                  find.byWidget(table.columns[i].label),
                );
                expect(
                  headerBounds.center.dx,
                  closeTo(cellBounds.center.dx, .5),
                );
              } else {
                expect(textBounds.right, closeTo(cellBounds.right, .5));
              }
            }
            final horizontal = find.descendant(
              of: find.byKey(const Key('statementTable')),
              matching: find.byWidgetPredicate(
                (w) =>
                    w is SingleChildScrollView &&
                    w.scrollDirection == Axis.horizontal,
              ),
            );
            final scrollable = find.descendant(
              of: horizontal,
              matching: find.byType(Scrollable),
            );
            final position = tester.state<ScrollableState>(scrollable).position;
            expect(position.maxScrollExtent, greaterThan(0));
            if (scale == 1.0) {
              await tester.runAsync(() async {
                final boundary = tester.renderObject<RenderRepaintBoundary>(
                  find.byKey(const Key('statementPhonePreview')),
                );
                final image = await boundary.toImage(pixelRatio: 2);
                final png = await image.toByteData(
                  format: ui.ImageByteFormat.png,
                );
                final directory = Directory('../verification/android-layout')
                  ..createSync(recursive: true);
                File(
                  '${directory.path}/${single ? 'one-account' : 'all-accounts'}-${dark ? 'dark' : 'light'}.png',
                ).writeAsBytesSync(png!.buffer.asUint8List());
                image.dispose();
              });
            }
            await tester.drag(horizontal, const Offset(280, 0));
            await tester.pumpAndSettle();
            expect(position.pixels, greaterThan(0));
            expect(tester.takeException(), isNull);
            await tester.pumpWidget(const SizedBox.shrink());
            api.dispose();
          },
        );
      }
    }
  }
}
