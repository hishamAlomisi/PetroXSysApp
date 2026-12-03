import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:petrox_app/api.dart';
import 'package:petrox_app/app.dart';
import 'package:petrox_app/login_credentials.dart';
import 'package:shared_preferences/shared_preferences.dart';

const address = 'http://offline-server:5180';
const savedLogin = LoginCredentials(
  apiUrl: address,
  userName: '7',
  password: 'previous-password',
);

class MemoryCredentials implements LoginCredentialStore {
  MemoryCredentials([this.value]);
  LoginCredentials? value;
  bool failRead = false, failClear = false;
  @override
  bool get supported => true;
  @override
  Future<LoginCredentials?> read() async {
    if (failRead) throw StateError('storage unavailable');
    return value;
  }

  @override
  Future<void> write(LoginCredentials credentials) async => value = credentials;
  @override
  Future<void> clear() async {
    if (failClear) throw StateError('storage unavailable');
    value = null;
  }
}

http.Response response(dynamic data, {int code = 200, bool success = true}) =>
    http.Response(
      jsonEncode({'status': success, 'status_code': code, 'data': data}),
      success ? 200 : (code > 599 ? 401 : code),
      headers: {'content-type': 'application/json; charset=utf-8'},
    );
http.Response loggedIn() => response({
  'token': 'new-verified-token',
  'user': {'userId': 7, 'userName': 'station-user'},
});

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await (FontLoader('Tajawal')
          ..addFont(rootBundle.load('assets/Tajawal-Regular.ttf'))
          ..addFont(rootBundle.load('assets/Tajawal-Bold.ttf')))
        .load();
    await (FontLoader(
      'MaterialIcons',
    )..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'))).load();
  });
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test(
    'first launch shows provider without probing a default address',
    () async {
      var requests = 0;
      final session = AppSession(
        client: ApiClient(
          transport: MockClient((_) async {
            requests++;
            return response({});
          }),
        ),
        credentials: MemoryCredentials(),
      );
      await session.initialize();
      expect(session.loaded, true);
      expect(session.connected, false);
      expect(requests, 0);
      session.api.dispose();
    },
  );

  test(
    'saved provider is probed and goes to login without saved credentials',
    () async {
      SharedPreferences.setMockInitialValues({'api_url': address});
      final requests = <http.Request>[];
      final session = AppSession(
        client: ApiClient(
          transport: MockClient((r) async {
            requests.add(r);
            return response({'ready': true});
          }),
        ),
        credentials: MemoryCredentials(),
      );
      await session.initialize();
      expect(session.connected, true);
      expect(session.user, null);
      expect(requests.single.url.toString(), '$address/api/v1/health');
      session.api.dispose();
    },
  );

  test(
    'failed saved provider returns editable connection and preserves vault',
    () async {
      SharedPreferences.setMockInitialValues({
        'api_url': address,
        'remember_login': true,
        'login_name': '7',
      });
      final vault = MemoryCredentials(savedLogin);
      final session = AppSession(
        client: ApiClient(
          transport: MockClient(
            (_) async => throw http.ClientException('offline'),
          ),
        ),
        credentials: vault,
      );
      await session.initialize();
      expect(session.loaded, true);
      expect(session.connected, false);
      expect(session.api.baseUrl, address);
      expect(session.connectionError, isNotEmpty);
      expect(vault.value, same(savedLogin));
      session.api.dispose();
    },
  );

  test(
    'remember opt-in stores password in vault only and revalidates every startup',
    () async {
      final requests = <http.Request>[];
      final vault = MemoryCredentials();
      ApiClient client() => ApiClient(
        transport: MockClient((r) async {
          requests.add(r);
          return r.url.path.endsWith('/health')
              ? response({'ready': true})
              : loggedIn();
        }),
      );
      final first = AppSession(client: client(), credentials: vault);
      await first.initialize();
      await first.connect(address);
      await first.login(' 7 ', 'previous-password', remember: true);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getKeys(), {'api_url', 'remember_login', 'login_name'});
      expect(prefs.getString('login_name'), '7');
      expect(vault.value?.password, 'previous-password');
      expect(
        prefs.getKeys().any(
          (key) => key.contains('password') || key.contains('token'),
        ),
        false,
      );
      first.api.dispose();
      for (var restart = 0; restart < 2; restart++) {
        requests.clear();
        final restored = AppSession(client: client(), credentials: vault);
        await restored.initialize();
        expect(requests.map((r) => r.url.path), [
          '/api/v1/health',
          '/api/v1/auth/login',
        ]);
        expect(requests.last.method, 'POST');
        expect(jsonDecode(requests.last.body), {
          'userName': '7',
          'password': 'previous-password',
        });
        expect(requests.last.headers.containsKey('Authorization'), false);
        expect(restored.api.token, 'new-verified-token');
        expect(restored.user?['userId'], 7);
        restored.api.dispose();
      }
    },
  );

  test(
    'invalid remembered password keeps username and clears secret',
    () async {
      SharedPreferences.setMockInitialValues({
        'api_url': address,
        'remember_login': true,
        'login_name': '7',
      });
      final vault = MemoryCredentials(savedLogin);
      final session = AppSession(
        client: ApiClient(
          transport: MockClient(
            (r) async => r.url.path.endsWith('/health')
                ? response({'ready': true})
                : response(null, code: 4010, success: false),
          ),
        ),
        credentials: vault,
      );
      await session.initialize();
      expect(session.loaded, true);
      expect(session.connected, true);
      expect(session.user, null);
      expect(session.api.token, null);
      expect(session.lastLoginName, '7');
      expect(session.loginError, contains('غير صحيحة'));
      expect(vault.value, null);
      session.api.dispose();
    },
  );

  test(
    'transient authentication outage preserves credentials for retry',
    () async {
      SharedPreferences.setMockInitialValues({
        'api_url': address,
        'remember_login': true,
      });
      final vault = MemoryCredentials(savedLogin);
      final session = AppSession(
        client: ApiClient(
          transport: MockClient(
            (r) async => r.url.path.endsWith('/health')
                ? response({'ready': true})
                : response(null, code: 503, success: false),
          ),
        ),
        credentials: vault,
      );
      await session.initialize();
      expect(session.connected, false);
      expect(session.connectionError, isNotEmpty);
      expect(vault.value, same(savedLogin));
      session.api.dispose();
    },
  );

  test(
    'credential storage failure cannot strand startup on the loader',
    () async {
      SharedPreferences.setMockInitialValues({
        'api_url': address,
        'remember_login': true,
        'login_name': '7',
      });
      final vault = MemoryCredentials(savedLogin)..failClear = true;
      final session = AppSession(
        client: ApiClient(
          transport: MockClient(
            (r) async => r.url.path.endsWith('/health')
                ? response({'ready': true})
                : response(null, code: 4010, success: false),
          ),
        ),
        credentials: vault,
      );
      await session.initialize();
      expect(session.loaded, true);
      expect(session.connected, true);
      expect(session.rememberLogin, false);
      expect(
        (await SharedPreferences.getInstance()).getBool('remember_login'),
        false,
      );
      session.api.dispose();
    },
  );

  test(
    'provider changes never send saved credentials to another server',
    () async {
      SharedPreferences.setMockInitialValues({
        'api_url': address,
        'remember_login': true,
      });
      final vault = MemoryCredentials(savedLogin);
      final requests = <http.Request>[];
      final session = AppSession(
        client: ApiClient(
          transport: MockClient((r) async {
            requests.add(r);
            return response({'ready': true});
          }),
        ),
        credentials: vault,
      );
      session.api.baseUrl = address;
      await session.connect('http://another-server:5180');
      expect(requests.single.url.host, 'another-server');
      expect(requests.single.url.path, '/api/v1/health');
      expect(vault.value, null);
      expect(session.rememberLogin, false);
      session.api.dispose();
    },
  );

  test(
    'explicit signout removes automatic login while logout request fails',
    () async {
      SharedPreferences.setMockInitialValues({'api_url': address});
      final vault = MemoryCredentials();
      final session = AppSession(
        client: ApiClient(
          transport: MockClient(
            (r) async => r.url.path.endsWith('/logout')
                ? response(null, code: 503, success: false)
                : loggedIn(),
          ),
        ),
        credentials: vault,
      );
      session.connected = true;
      await session.login('7', 'previous-password', remember: true);
      await session.signOut();
      expect(session.user, null);
      expect(session.api.token, null);
      expect(vault.value, null);
      expect(session.rememberLogin, false);
      expect(
        (await SharedPreferences.getInstance()).containsKey('remember_login'),
        false,
      );
      session.api.dispose();
    },
  );

  testWidgets(
    'invalid auto-login keeps editable username, empty password and fits enlarged phone',
    (tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      SharedPreferences.setMockInitialValues({
        'api_url': address,
        'remember_login': true,
        'login_name': '7',
      });
      final vault = MemoryCredentials(savedLogin);
      final session = AppSession(
        client: ApiClient(
          transport: MockClient(
            (r) async => r.url.path.endsWith('/health')
                ? response({'ready': true})
                : response(null, code: 4010, success: false),
          ),
        ),
        credentials: vault,
      );
      await session.initialize();
      await tester.pumpWidget(
        RepaintBoundary(
          key: const Key('loginPreview'),
          child: PetroXApp(session: session),
        ),
      );
      tester.platformDispatcher.textScaleFactorTestValue = 1.4;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await tester.pumpAndSettle();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 200)),
      );
      await tester.pumpAndSettle();
      Future<void> capture(String suffix) async {
        final boundary = tester.renderObject<RenderRepaintBoundary>(
          find.byKey(const Key('loginPreview')),
        );
        await tester.runAsync(() async {
          final snapshot = await boundary.toImage(pixelRatio: 2);
          final png = await snapshot.toByteData(format: ui.ImageByteFormat.png);
          final directory = Directory('../verification/login/flutter-ui')
            ..createSync(recursive: true);
          File(
            '${directory.path}/login-dark-scale1_4-$suffix.png',
          ).writeAsBytesSync(png!.buffer.asUint8List());
          snapshot.dispose();
        });
      }

      await capture('top');
      expect(
        tester
            .widget<TextFormField>(find.byKey(const Key('userName')))
            .controller
            ?.text,
        '7',
      );
      expect(
        tester
            .widget<TextFormField>(find.byKey(const Key('password')))
            .controller
            ?.text,
        '',
      );
      expect(
        find.textContaining('بيانات الدخول المحفوظة غير صحيحة'),
        findsOneWidget,
      );
      expect(
        tester
            .widget<CheckboxListTile>(find.byKey(const Key('rememberLogin')))
            .value,
        true,
      );
      await tester.ensureVisible(find.byKey(const Key('rememberLogin')));
      await tester.pumpAndSettle();
      await capture('bottom');
      await tester.tap(find.byKey(const Key('rememberLogin')));
      await tester.pump();
      expect(
        tester
            .widget<CheckboxListTile>(find.byKey(const Key('rememberLogin')))
            .value,
        false,
      );
      await tester.enterText(find.byKey(const Key('userName')), 'another-user');
      expect(
        tester
            .widget<TextFormField>(find.byKey(const Key('userName')))
            .controller
            ?.text,
        'another-user',
      );
      await tester.ensureVisible(find.byKey(const Key('changeApiAddress')));
      expect(tester.takeException(), null);
      await tester.tap(find.byKey(const Key('changeApiAddress')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('apiAddress')), findsOneWidget);
      expect(
        tester
            .widget<TextField>(find.byKey(const Key('apiAddress')))
            .controller
            ?.text,
        address,
      );
      expect(tester.takeException(), null);
      session.api.dispose();
    },
  );
}
