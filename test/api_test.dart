import 'dart:convert';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:petrox_app/api.dart';
import 'package:petrox_app/app.dart';
import 'package:petrox_app/dashboard.dart';
import 'package:petrox_app/vouchers.dart';

http.Response envelope(
  dynamic data, {
  int code = 200,
  bool status = true,
  List<String> messages = const [],
}) => http.Response(
  jsonEncode({
    'status': status,
    'messages': messages,
    'errors': [],
    'data': data,
    'status_code': code,
  }),
  code < 600 ? code : 400,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('request envelope preserves decimal string and retry key', () async {
    final captured = <http.Request>[];
    final api =
        ApiClient(
            transport: MockClient((r) async {
              captured.add(r);
              return envelope({'entryId': 42});
            }),
          )
          ..baseUrl = 'http://localhost:5180'
          ..token = 'session';
    final key = newRequestKey(),
        body = {'amount': '123456789012345.125', 'date': '2026-11-18'};
    await api.request(
      '/vouchers/simple',
      method: 'POST',
      body: body,
      requestKey: key,
    );
    await api.request(
      '/vouchers/simple',
      method: 'POST',
      body: body,
      requestKey: key,
    );
    expect(captured.length, 2);
    expect(captured[0].headers['Idempotency-Key'], key);
    expect(captured[1].headers['Idempotency-Key'], key);
    expect(captured[0].body, captured[1].body);
    expect(jsonDecode(captured[0].body)['amount'], '123456789012345.125');
    expect(captured[0].headers['Authorization'], 'Bearer session');
    api.dispose();
  });
  test('numeric permission failure becomes a clear Arabic message', () async {
    final api = ApiClient(
      transport: MockClient(
        (_) async => envelope(null, code: 403, status: false),
      ),
    );
    expect(
      () => api.request('/lookups/accounts'),
      throwsA(
        isA<ApiFailure>()
            .having((e) => e.code, 'code', 403)
            .having(
              (e) => e.message,
              'message',
              'ليس لديك صلاحية لتنفيذ هذا الطلب.',
            ),
      ),
    );
    api.dispose();
  });
  test('unconfirmed writes and reads have different retry states', () async {
    final api = ApiClient(
      transport: MockClient(
        (_) async => throw http.ClientException('connection ended'),
      ),
    );
    await expectLater(
      () => api.request(
        '/vouchers/receipt',
        method: 'POST',
        body: {'amount': '10'},
        requestKey: newRequestKey(),
      ),
      throwsA(isA<ApiFailure>().having((e) => e.uncertain, 'uncertain', true)),
    );
    await expectLater(
      () => api.request('/dashboard/query', method: 'POST', body: {}),
      throwsA(isA<ApiFailure>().having((e) => e.uncertain, 'uncertain', false)),
    );
    api.dispose();
  });
  test(
    'late unauthorized response does not terminate a newer session',
    () async {
      final completion = Completer<http.Response>();
      var loggedOut = false;
      final api = ApiClient(transport: MockClient((_) => completion.future))
        ..token = 'old'
        ..onUnauthorized = () => loggedOut = true;
      final pending = api.request('/auth/me');
      api.token = 'new';
      completion.complete(envelope(null, code: 401, status: false));
      await expectLater(pending, throwsA(isA<ApiFailure>()));
      expect(loggedOut, false);
      api.dispose();
    },
  );
  test('only connection and theme are persisted', () async {
    SharedPreferences.setMockInitialValues({});
    final api = ApiClient(
      transport: MockClient(
        (r) async => r.url.path.endsWith('/health')
            ? envelope({'ready': true})
            : envelope({
                'accessToken': 'private-session',
                'user': {'userName': 'tester'},
              }),
      ),
    );
    final session = AppSession(client: api);
    await session.initialize();
    await session.connect('http://localhost:5180/api/v1');
    await session.login('tester', 'password');
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getKeys(), {'api_url'});
    expect(session.api.token, 'private-session');
    session.logout();
    expect(session.api.token, null);
    expect(session.user, null);
    api.dispose();
  });
  test('Arabic monetary input retains fractional precision', () {
    expect(normalizeNumber('١٢٣٬٤٥٦٫١٢٥'), '123456.125');
    expect(normalizeNumber('۱۲۳.۰۵'), '123.05');
  });
  test('server in-progress and malformed mutations stay uncertain', () async {
    var malformed = false;
    final api = ApiClient(
      transport: MockClient(
        (_) async => malformed
            ? http.Response('{partial', 200)
            : envelope(null, code: 4096, status: false),
      ),
    );
    for (var i = 0; i < 2; i++) {
      await expectLater(
        () => api.request(
          '/vouchers/payment',
          method: 'POST',
          body: {},
          requestKey: 'same-key',
        ),
        throwsA(
          isA<ApiFailure>().having((e) => e.uncertain, 'uncertain', true),
        ),
      );
      malformed = true;
    }
    api.dispose();
  });
  test(
    'pending financial request survives restart with original server and actor',
    () async {
      SharedPreferences.setMockInitialValues({});
      ApiClient client() => ApiClient(
        transport: MockClient((_) async => envelope({'ready': true})),
      )..baseUrl = 'http://localhost:5088';
      final first = AppSession(client: client());
      await first.initialize();
      await first.connect('http://localhost:5088');
      first.acceptLogin({
        'accessToken': 'private',
        'user': {'userId': 7, 'userName': 'tester'},
      });
      final model = <String, dynamic>{'amount': '110.125', 'notes': 'original'};
      await first.rememberWrite(
        'durable-key',
        '/vouchers/payment',
        'POST',
        model,
        summary: 'صرف عملاء',
      );
      model['amount'] = 'changed';
      first.logout();
      final restored = AppSession(client: client());
      await restored.initialize();
      expect(restored.pendingWrite?.key, 'durable-key');
      expect(restored.pendingWrite?.model['amount'], '110.125');
      expect(restored.pendingWrite?.apiUrl, 'http://localhost:5088');
      expect(restored.pendingWrite?.userId, 7);
      expect(restored.api.token, null);
      await expectLater(
        () => restored.connect('http://different-server:5088'),
        throwsA(isA<ApiFailure>().having((e) => e.code, 'code', 4090)),
      );
      restored.acceptLogin({
        'accessToken': 'different',
        'user': {'userId': 8, 'userName': 'other'},
      });
      await expectLater(
        () =>
            restored.rememberWrite('other-key', '/vouchers/simple', 'POST', {}),
        throwsA(isA<ApiFailure>().having((e) => e.code, 'code', 4030)),
      );
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.containsKey('token'), false);
      expect(prefs.containsKey('password'), false);
      await restored.clearPendingWrite();
      expect(prefs.containsKey('pending_write'), false);
      first.api.dispose();
      restored.api.dispose();
    },
  );
  testWidgets(
    'phone connection and login screens fit and show original identity',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      SharedPreferences.setMockInitialValues({});
      final session = AppSession(
        client: ApiClient(
          transport: MockClient((_) async => envelope({'ready': true})),
        ),
      );
      await session.initialize();
      await tester.pumpWidget(PetroXApp(session: session));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('apiAddress')), findsOneWidget);
      expect(find.byType(Image), findsOneWidget);
      expect(tester.takeException(), null);
      await tester.tap(find.byKey(const Key('connectButton')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('userName')), findsOneWidget);
      expect(find.byKey(const Key('password')), findsOneWidget);
      expect(tester.takeException(), null);
      session.api.dispose();
    },
  );
  testWidgets('editing uses the server exact decimal text', (tester) async {
    SharedPreferences.setMockInitialValues({});
    const exact = '123456789012345.125';
    final record = <String, dynamic>{
      'entryId': 42,
      'documentNumber': 17,
      'date': '2026-11-18',
      'amount': 123456789012345.12,
      'amountText': exact,
      'currencyId': 1,
      'currencyName': 'يمني',
      'fromAccountId': 2,
      'fromAccountName': 'من حساب',
      'toAccountId': 3,
      'toAccountName': 'إلى حساب',
      'notes': 'exact',
      'canEdit': true,
      'version': 'v1',
    };
    final session = AppSession(
      client: ApiClient(
        transport: MockClient((request) async {
          if (request.url.path.endsWith('/lookups/currencies')) {
            return envelope([
              {'id': 1, 'name': 'يمني', 'isDefault': true},
            ]);
          }
          if (request.url.path.endsWith('/simple/42')) return envelope(record);
          return envelope({
            'items': [record],
            'totalCount': 1,
          });
        }),
      ),
    );
    await session.initialize();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: VoucherScreen(session: session, kind: 'simple'),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('العمليات المسجلة'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('17 · من حساب'));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<TextFormField>(find.byKey(const Key('voucherAmount')))
          .controller
          ?.text,
      exact,
    );
    expect(tester.takeException(), null);
    session.api.dispose();
  });
  testWidgets('one payment and long records keep a bounded phone dashboard', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    SharedPreferences.setMockInitialValues({});
    final snapshot = {
      'metrics': List.generate(
        8,
        (i) => {
          'key': 'metric$i',
          'title': 'بطاقة رقم $i',
          'value': -1234.125,
          'unit': 'ريال',
        },
      ),
      'dailySales': List.generate(
        62,
        (i) => {
          'date': '2026-11-${(i % 28 + 1).toString().padLeft(2, '0')}',
          'liters': i * 10,
          'amount': i * 100,
        },
      ),
      'fuelStocks': [
        {
          'tankId': 1,
          'name': 'الخزان الأول',
          'materialName': 'بنزين',
          'liters': 1200,
          'capacity': 2000,
          'percentage': 60,
        },
      ],
      'payments': [
        {'name': 'الصندوق الرئيسي', 'amount': -500},
      ],
      'pumps': List.generate(
        200,
        (i) => {
          'name': 'المضخة $i',
          'fuel': 'بنزين',
          'status': 'نشط',
          'reading': 10000,
        },
      ),
      'debtAges': List.generate(
        100,
        (i) => {'name': 'الحساب $i', 'amount': i + 1},
      ),
      'operations': [],
      'updatedAt': '2026-11-18T00:00:00',
    };
    final session = AppSession(
      client: ApiClient(transport: MockClient((_) async => envelope(snapshot))),
    );
    await session.initialize();
    session.connected = true;
    session.acceptLogin({
      'token': 'test',
      'user': {'userName': 'tester'},
    });
    await tester.pumpWidget(PetroXApp(session: session));
    await tester.pumpAndSettle();
    expect(find.byType(DashboardScreen), findsOneWidget);
    expect(tester.takeException(), null);
    await tester.drag(find.byType(ListView).first, const Offset(0, -650));
    await tester.pumpAndSettle();
    expect(tester.takeException(), null);
    expect(find.byKey(const Key('salesMore')), findsOneWidget);
    session.api.dispose();
  });
}
