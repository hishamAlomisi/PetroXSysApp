// Explicit real API tests use only the seeded, isolated integration clone.
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:petrox_app/api.dart';
import 'package:petrox_app/app.dart';
import 'package:petrox_app/dashboard.dart';
import 'package:petrox_app/widgets.dart';

class RealNetwork extends HttpOverrides {
  HttpClient open() => super.createHttpClient(null);
}

class LostResponseClient extends http.BaseClient {
  LostResponseClient(this.inner);
  final http.Client inner;
  final lostKinds = <String>{'simple', 'payment'};
  final simpleKeys = <String?>[];
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final kind = request.url.path.split('/').last;
    final create =
        request.method == 'POST' &&
        request.url.path.contains('/vouchers/') &&
        ['simple', 'payment', 'receipt'].contains(kind);
    if (create && kind == 'simple') {
      simpleKeys.add(request.headers['Idempotency-Key']);
    }
    final response = await inner.send(request);
    if (create &&
        response.statusCode >= 200 &&
        response.statusCode < 300 &&
        lostKinds.remove(kind)) {
      await response.stream.drain<void>();
      throw http.ClientException(
        'Intentional lost response after server commit.',
      );
    }
    return response;
  }

  @override
  void close() => inner.close();
}

Future<void> settle(WidgetTester tester) async {
  await tester.runAsync(
    () => Future<void>.delayed(const Duration(milliseconds: 100)),
  );
  await tester.pump(const Duration(milliseconds: 250));
}

Future<void> waitUntil(
  WidgetTester tester,
  bool Function() ready, {
  int seconds = 60,
}) async {
  for (var i = 0; i < seconds * 10; i++) {
    await settle(tester);
    if (ready()) {
      await tester.pump(const Duration(milliseconds: 700));
      return;
    }
  }
  throw TestFailure('The application did not reach the expected state.');
}

Future<void> waitFor(WidgetTester tester, Finder finder) async =>
    waitUntil(tester, () => finder.evaluate().isNotEmpty);
Future<dynamic> perform(
  WidgetTester tester,
  Future<dynamic> Function() action,
) async {
  dynamic result;
  Object? failure;
  var done = false;
  await tester.runAsync(() async {
    action().then(
      (value) {
        result = value;
        done = true;
      },
      onError: (Object error) {
        failure = error;
        done = true;
      },
    );
    await Future<void>.delayed(Duration.zero);
  });
  await waitUntil(tester, () => done);
  if (failure != null) throw failure!;
  return result;
}

Future<void> press(WidgetTester tester, Finder finder) async {
  if (find.byType(SnackBar).evaluate().isNotEmpty) {
    await tester.drag(find.byType(SnackBar).first, const Offset(0, 100));
    await tester.pumpAndSettle();
  }
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  await tester.tap(finder);
  await tester.pump(const Duration(milliseconds: 400));
}

void main() {
  LiveTestWidgetsFlutterBinding.ensureInitialized().framePolicy =
      LiveTestWidgetsFlutterBindingFramePolicy.onlyPumps;
  const enabled = bool.fromEnvironment('RUN_REAL_API');
  testWidgets(
    'real phone UI CRUD, PDF, lost-response retry, restart recovery, reports',
    (tester) async {
      final fixture =
          jsonDecode(
                File(
                  '../petroX_api/.local/test-credentials.json',
                ).readAsStringSync(),
              )
              as Json;
      if (fixture['testOnly'] != true ||
          !(fixture['database'].toString().contains('PetroXApi') ||
              fixture['database'] == 'restored integration clone')) {
        throw TestFailure(
          'Refusing test writes without the isolated clone marker.',
        );
      }
      SharedPreferences.setMockInitialValues({});
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.runAsync(() async {
        final font = FontLoader('Tajawal')
          ..addFont(rootBundle.load('assets/Tajawal-Regular.ttf'))
          ..addFont(rootBundle.load('assets/Tajawal-Bold.ttf'));
        await font.load();
        final icons = FontLoader('MaterialIcons')
          ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'));
        await icons.load();
      });
      final output = Directory('../verification/flutter-ui')
        ..createSync(recursive: true);
      final boundary = GlobalKey();
      final screenshots = <String>[];
      var assertions = 0;
      void check(dynamic actual, Matcher matcher) {
        assertions++;
        expect(actual, matcher);
      }

      Future<void> capture(String name) async {
        await tester.binding.setSurfaceSize(const Size(390, 844));
        for (final image in tester.widgetList<Image>(find.byType(Image))) {
          await perform(
            tester,
            () => precacheImage(
              image.image,
              tester.element(find.byType(Image).first),
            ),
          );
        }
        await tester.pump(const Duration(milliseconds: 800));
        check(tester.takeException(), isNull);
        final render = tester.renderObject<RenderRepaintBoundary>(
          find.byKey(boundary),
        );
        check(render.size, equals(const Size(390, 844)));
        await tester.runAsync(() async {
          final image = await render.toImage(pixelRatio: 2);
          final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
          File(
            '${output.path}/$name.png',
          ).writeAsBytesSync(bytes!.buffer.asUint8List());
          image.dispose();
        });
        screenshots.add('$name.png');
      }

      var client = LostResponseClient(IOClient(RealNetwork().open()));
      var api = ApiClient(transport: client)
        ..baseUrl = const String.fromEnvironment(
          'TEST_API_URL',
          defaultValue: 'http://localhost:5088',
        );
      var session = AppSession(client: api);
      Future<void> mount() async {
        await tester.binding.setSurfaceSize(const Size(390, 844));
        await session.initialize();
        await tester.pumpWidget(
          RepaintBoundary(
            key: boundary,
            child: PetroXApp(session: session),
          ),
        );
        await tester.pump(const Duration(milliseconds: 500));
      }

      Future<void> login({bool photos = false}) async {
        if (!session.connected) {
          if (photos) await capture('connection-dark');
          await press(tester, find.byKey(const Key('connectButton')));
        }
        await waitFor(tester, find.byKey(const Key('loginButton')));
        if (photos) await capture('login-dark');
        await tester.enterText(
          find.byKey(const Key('userName')),
          fixture['userName'].toString(),
        );
        await tester.enterText(
          find.byKey(const Key('password')),
          fixture['password'].toString(),
        );
        await press(tester, find.byKey(const Key('loginButton')));
      }

      Future<void> navigate(int index, {bool photo = false}) async {
        await tester.tap(find.byIcon(Icons.menu));
        await tester.pumpAndSettle();
        if (photo) await capture('drawer-dark');
        await tester.tap(find.byKey(Key('nav$index')));
        await tester.pumpAndSettle();
      }

      Future<void> choose(
        String key,
        Json item, {
        bool currency = false,
      }) async {
        await press(tester, find.byKey(Key(key)));
        await waitFor(
          tester,
          find.byWidgetPredicate((w) => w is ListTile && w.title is Text),
        );
        final search = find.descendant(
          of: find.byType(Dialog),
          matching: find.byType(TextField),
        );
        final label = (currency ? item['name'] : item['accountName'])
            .toString();
        await tester.enterText(
          search,
          currency ? label : item['accountNumber'].toString(),
        );
        await tester.pump(const Duration(milliseconds: 200));
        await tester.tap(find.text(label).last);
        await tester.pumpAndSettle();
        check(
          tester.widget<LookupField>(find.byKey(Key(key))).value?['id'],
          equals(item['id']),
        );
      }

      Future<void> waitSaved() async => waitUntil(
        tester,
        () =>
            find.byKey(const Key('saveVoucher')).evaluate().isNotEmpty &&
            tester
                    .widget<FilledButton>(find.byKey(const Key('saveVoucher')))
                    .onPressed !=
                null &&
            find.textContaining('سند رقم ').evaluate().isNotEmpty,
      );
      await mount();
      await login(photos: true);
      await waitFor(tester, find.byKey(const Key('dashboardRefresh')));
      await waitUntil(
        tester,
        () =>
            tester
                .widget<IconButton>(find.byKey(const Key('dashboardRefresh')))
                .onPressed !=
            null,
      );
      final me = await perform(tester, () => api.request('/auth/me')) as Json;
      check(me['userId'] ?? me['id'], equals(fixture['userId']));
      await capture('dashboard-dark');
      await session.toggleTheme();
      await tester.pump(const Duration(milliseconds: 500));
      await capture('dashboard-light');
      await session.toggleTheme();
      await tester.pump();
      await press(tester, find.byKey(const Key('dashboardFilter')));
      await tester.tap(find.text('يوم محدد'));
      await tester.pump();
      await tester.tap(find.text('سنة محددة').last);
      await tester.pump();
      await tester.tap(find.text('عرض').last);
      await tester.pump();
      await waitUntil(
        tester,
        () =>
            tester
                .widget<IconButton>(find.byKey(const Key('dashboardRefresh')))
                .onPressed !=
            null,
      );
      final outer = find
          .descendant(
            of: find.byType(DashboardScreen),
            matching: find.byType(Scrollable),
          )
          .first;
      await tester.scrollUntilVisible(
        find.text('معدل المبيعات خلال الفترة المحددة (لتر)'),
        300,
        scrollable: outer,
      );
      await capture('dashboard-period');
      await tester.scrollUntilVisible(
        find.text('حركة السيولة ووسائل الدفع'),
        300,
        scrollable: outer,
      );
      await capture('dashboard-tanks-payments');
      final debit = jsonItems(
        await perform(
          tester,
          () => api.request('/lookups/accounts?purpose=debit'),
        ),
      );
      final credit = jsonItems(
        await perform(
          tester,
          () => api.request('/lookups/accounts?purpose=credit'),
        ),
      );
      final funds = jsonItems(
        await perform(tester, () => api.request('/lookups/funds')),
      );
      final currencies = jsonItems(
        await perform(tester, () => api.request('/lookups/currencies')),
      );
      final customer = debit.firstWhere(
        (v) => v['id'] == fixture['customerId'],
      );
      final other = credit.firstWhere((v) => v['id'] == fixture['otherId']);
      final fund = funds.firstWhere((v) => v['id'] == fixture['fundId']);
      final currency = currencies.firstWhere(
        (v) => v['id'] == fixture['currencyId'],
      );
      for (final entry in [(1, 'simple'), (2, 'payment'), (3, 'receipt')]) {
        final kind = entry.$2;
        final testNotes = 'اختبار Flutter تكامل ${newRequestKey()}';
        Future<Json> createdVoucher() async {
          final day = dateText(DateTime.now());
          var page = 1;
          while (true) {
            final data =
                await perform(
                      tester,
                      () => api.request(
                        '/vouchers/$kind?from=$day&to=$day&mineOnly=true&page=$page&pageSize=100',
                      ),
                    )
                    as Json;
            for (final record in jsonItems(data)) {
              if (record['notes'] == testNotes) return record;
            }
            if (page * 100 >= number(data['totalCount'])) {
              throw TestFailure('The created $kind voucher was not listed.');
            }
            page++;
          }
        }

        final before =
            await perform(
                  tester,
                  () => api.request('/vouchers/$kind?page=1&pageSize=1'),
                )
                as Json;
        await navigate(entry.$1, photo: kind == 'simple');
        if (kind == 'simple') {
          await choose('fromAccount', customer);
          await choose('toAccount', other);
        } else {
          await choose('customerAccount', customer);
          await choose('fundAccount', fund);
        }
        await choose('currency', currency, currency: true);
        await tester.enterText(
          find.byKey(const Key('voucherAmount')),
          '110.125',
        );
        await tester.enterText(
          find.byKey(const Key('voucherNotes')),
          testNotes,
        );
        await capture('$kind-voucher');
        await press(tester, find.byKey(const Key('saveVoucher')));
        await tester.tap(find.text('إضافة').last);
        await tester.pump();
        if (kind == 'simple') {
          await waitFor(tester, find.byKey(const Key('retryVoucher')));
          check(session.pendingWrite, isNotNull);
          await press(tester, find.byKey(const Key('retryVoucher')));
          await waitSaved();
          check(client.simpleKeys.length, equals(2));
          check(client.simpleKeys[0], equals(client.simpleKeys[1]));
        } else if (kind == 'payment') {
          await waitFor(tester, find.byKey(const Key('retryVoucher')));
          final persisted = session.pendingWrite!;
          final entryBefore = await createdVoucher();
          await tester.pumpWidget(const SizedBox.shrink());
          client.close();
          client = LostResponseClient(IOClient(RealNetwork().open()))
            ..lostKinds.clear();
          api = ApiClient(transport: client)
            ..baseUrl = const String.fromEnvironment(
              'TEST_API_URL',
              defaultValue: 'http://localhost:5088',
            );
          session = AppSession(client: api);
          await mount();
          check(session.pendingWrite!.key, equals(persisted.key));
          check(session.pendingWrite!.model, equals(persisted.model));
          check(api.token, isNull);
          await login();
          await waitFor(tester, find.byKey(const Key('acknowledgeRecovery')));
          await capture('restart-recovery');
          await press(tester, find.byKey(const Key('acknowledgeRecovery')));
          await waitFor(tester, find.byKey(const Key('dashboardRefresh')));
          check(session.pendingWrite, isNull);
          final recovered =
              await perform(
                    tester,
                    () => api.request('/vouchers/$kind?page=1&pageSize=1'),
                  )
                  as Json;
          check(
            number(recovered['totalCount']),
            equals(number(before['totalCount']) + 1),
          );
          check(
            (await createdVoucher())['entryId'],
            equals(entryBefore['entryId']),
          );
          await navigate(entry.$1);
          await tester.tap(find.text('العمليات المسجلة'));
          await tester.pump();
          await waitFor(
            tester,
            find.textContaining('${entryBefore['documentNumber']} ·'),
          );
          await tester.tap(
            find.textContaining('${entryBefore['documentNumber']} ·').first,
          );
          await waitSaved();
        } else {
          await waitSaved();
        }
        final after =
            await perform(
                  tester,
                  () => api.request('/vouchers/$kind?page=1&pageSize=1'),
                )
                as Json;
        check(
          number(after['totalCount']),
          equals(number(before['totalCount']) + 1),
        );
        final saved = await createdVoucher();
        check(number(saved['amount']), equals(110.125));
        check(saved['currencyId'], equals(fixture['currencyId']));
        check(saved['notes'], equals(testNotes));
        await tester.enterText(
          find.byKey(const Key('voucherAmount')),
          '220.25',
        );
        await tester.enterText(
          find.byKey(const Key('voucherNotes')),
          'تعديل Flutter تكامل',
        );
        await press(tester, find.byKey(const Key('saveVoucher')));
        await tester.tap(find.text('حفظ التعديل').last);
        await tester.pump();
        await waitSaved();
        final updated =
            await perform(
                  tester,
                  () => api.request('/vouchers/$kind/${saved['entryId']}'),
                )
                as Json;
        check(number(updated['amount']), equals(220.25));
        check(updated['notes'], equals('تعديل Flutter تكامل'));
        final pdf =
            await perform(
                  tester,
                  () => api.request(
                    '/print/vouchers/$kind/${saved['entryId']}',
                    method: 'POST',
                  ),
                )
                as Json;
        check(
          base64Decode(pdf['base64']).take(4).toList(),
          equals([37, 80, 68, 70]),
        );
        await press(tester, find.text('حذف'));
        await tester.tap(find.text('حذف').last);
        await tester.pump();
        await waitFor(tester, find.text('سند جديد'));
        final deleted =
            await perform(
                  tester,
                  () => api.request('/vouchers/$kind?page=1&pageSize=1'),
                )
                as Json;
        check(
          number(deleted['totalCount']),
          equals(number(before['totalCount'])),
        );
        check(session.pendingWrite, isNull);
      }
      await navigate(4);
      await press(tester, find.byKey(const Key('loadStatement')));
      await waitFor(tester, find.byKey(const Key('statementTable')));
      await capture('all-statement-dark');
      await navigate(5);
      await choose('statementAccount', funds.first);
      await press(tester, find.byKey(const Key('loadStatement')));
      await waitFor(tester, find.byKey(const Key('statementTable')));
      await capture('one-statement-dark');
      await session.toggleTheme();
      await tester.pump();
      await capture('one-statement-light');
      check(tester.takeException(), isNull);
      await perform(tester, () => session.signOut());
      await tester.pump();
      check(api.token, isNull);
      check(find.byKey(const Key('loginButton')).evaluate().length, equals(1));
      final prefs = await SharedPreferences.getInstance();
      check(prefs.containsKey('pending_write'), isFalse);
      check(prefs.containsKey('token'), isFalse);
      check(prefs.containsKey('password'), isFalse);
      File('../verification/flutter-real-flow.json').writeAsStringSync(
        jsonEncode({
          'passed': true,
          'assertions': assertions,
          'screenshots': screenshots,
          'phoneWidth': 390,
          'phoneHeight': 844,
          'pixelRatio': 2,
          'realApi': api.baseUrl,
          'createdEditedDeletedKinds': ['simple', 'payment', 'receipt'],
          'decimalAmountPreserved': true,
          'sameKeyLostResponseRetry': true,
          'durableRestartRecovery': true,
          'originalTemplatePdfs': 3,
          'credentialsPersisted': false,
          'fonts': 'Original Tajawal regular/bold and MaterialIcons',
        }),
      );
      api.dispose();
    },
    skip: !enabled,
    timeout: const Timeout(Duration(minutes: 10)),
  );
}
