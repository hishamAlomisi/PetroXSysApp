import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:petrox_app/api.dart';
import 'package:petrox_app/app.dart';
import 'package:petrox_app/message_bridge.dart';
import 'package:petrox_app/messaging.dart';

http.Response success(dynamic data) => http.Response(
  jsonEncode({
    'status': true,
    'messages': [],
    'errors': [],
    'data': data,
    'status_code': 200,
  }),
  200,
  headers: {'content-type': 'application/json'},
);

class PreviewWhatsAppClient extends LocalWhatsAppClient {
  PreviewWhatsAppClient()
    : super(transport: MockClient((_) async => http.Response('{}', 200)));
  Json state = {'state': 'disconnected', 'hasSavedSession': false};
  @override
  Future<void> ensureStarted({bool resume = false}) async {}
  @override
  Future<Json> request(String path, {String method = 'GET', Json? body}) async {
    if (path == '/v1/session/connect') {
      state = {
        'state': 'connecting',
        'qr': 'petrox-qa-qr-link',
        'message': 'امسح الرمز من الأجهزة المرتبطة في واتساب.',
      };
    }
    return Map<String, dynamic>.from(state);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final calls = <MethodCall>[];
  late Json nativeSettings;
  late bool configured;
  late bool running;
  late List<Map<Object?, Object?>> failed;
  Json status() => {
    'settings': nativeSettings,
    'configured': configured,
    'running': running,
    'phase': running ? 'connected' : 'stopped',
    'smsPermission': false,
  };

  setUpAll(() async {
    final fonts = FontLoader('Tajawal')
      ..addFont(rootBundle.load('assets/Tajawal-Regular.ttf'))
      ..addFont(rootBundle.load('assets/Tajawal-Bold.ttf'));
    await fonts.load();
    await (FontLoader(
      'MaterialIcons',
    )..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'))).load();
  });

  setUp(() async {
    await initializeDateFormatting('ar');
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    SharedPreferences.setMockInitialValues({});
    calls.clear();
    configured = false;
    running = false;
    failed = [];
    nativeSettings = {
      'apiUrl': '',
      'deviceId': '',
      'userId': '',
      'prefix': '',
      'suffix': '',
      'intervalSeconds': 5,
      'autoStart': false,
      'autoReconnect': false,
      'stopOnFailed': true,
      'verifyWhatsApp': true,
      'retryFailed': false,
      'cleanupTemporary': true,
    };
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(MessageBridge.channel, (call) async {
          calls.add(call);
          switch (call.method) {
            case 'status':
              return status();
            case 'failed':
              return failed;
            case 'retryFailed':
              failed = [];
              return status();
            case 'start':
              running = true;
              return status();
            case 'stop':
              running = false;
              return status();
            case 'disconnect':
              configured = false;
              return status();
            case 'configure':
              final values = Map<String, dynamic>.from(call.arguments as Map);
              if (values.containsKey('deviceToken')) {
                configured =
                    (values.remove('deviceToken') as String).isNotEmpty;
              }
              nativeSettings.addAll(values);
              return status();
            case 'requestSmsPermission':
              return true;
            case 'clearTemporary':
              return status();
            default:
              throw PlatformException(code: 'UNEXPECTED', message: call.method);
          }
        });
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(MessageBridge.whatsapp, (call) async {
          if (call.method == 'requestNotificationPermission') return true;
          if (call.method == 'ensureStarted') {
            return {'url': 'http://127.0.0.1:12345', 'token': 'local-test'};
          }
          throw PlatformException(code: 'UNEXPECTED', message: call.method);
        });
  });

  tearDown(() async {
    await MessageBridge.disconnectForSession();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(MessageBridge.channel, null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(MessageBridge.whatsapp, null);
    debugDefaultTargetPlatformOverride = null;
  });

  AppSession session({List<http.Request>? requests}) =>
      AppSession(
          client:
              ApiClient(
                  transport: MockClient((request) async {
                    requests?.add(request);
                    if (request.url.path.endsWith('/messages/device')) {
                      return success({
                        'deviceId': 'device-a',
                        'token': 'device-test-token',
                      });
                    }
                    if (request.url.path.endsWith('/dashboard')) {
                      return success({});
                    }
                    return success({});
                  }),
                )
                ..baseUrl = 'http://localhost:5088'
                ..token = 'jwt-test',
        )
        ..loaded = true
        ..connected = true
        ..user = {'userId': 7, 'displayName': 'Tester'};

  Future<void> pumpMessaging(
    WidgetTester tester,
    AppSession actor, {
    LocalWhatsAppClient? whatsapp,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: MessagingScreen(session: actor, whatsappClient: whatsapp),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> tapText(WidgetTester tester, String value) async {
    final finder = find.text(value);
    await tester.scrollUntilVisible(
      finder,
      300,
      scrollable: find
          .descendant(
            of: find.byType(ListView).first,
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await tester.pumpAndSettle();
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  void androidWidgetTest(
    String description,
    Future<void> Function(WidgetTester) body,
  ) {
    testWidgets(description, (tester) async {
      try {
        await body(tester);
      } finally {
        await tester.pumpWidget(const SizedBox());
        debugDefaultTargetPlatformOverride = null;
      }
    });
  }

  test('pairing converts Arabic local and trunk numbers to Yemen', () {
    expect(normalizePairingPhone('٧٧٧ ١٢٣ ٤٥٦'), '967777123456');
    expect(normalizePairingPhone('0777123456'), '967777123456');
    expect(normalizePairingPhone('00967777123456'), '967777123456');
    expect(normalizePairingPhone('+966 55 123 4567'), '966551234567');
    expect(
      () => normalizePairingPhone('777123456;778123456'),
      throwsFormatException,
    );
  });

  test(
    'resume uses configured state and disconnects another account',
    () async {
      nativeSettings.addAll({
        'apiUrl': 'http://localhost:5088',
        'userId': '7',
        'deviceId': 'stale',
        'autoStart': true,
      });
      await MessageBridge.resumeForSession('http://localhost:5088', '7');
      expect(calls.map((call) => call.method), ['status']);
      calls.clear();
      configured = true;
      await MessageBridge.resumeForSession('http://localhost:5088', '7');
      expect(calls.map((call) => call.method), ['status', 'start']);
      calls.clear();
      await MessageBridge.resumeForSession('http://localhost:5088', '8');
      expect(calls.map((call) => call.method), [
        'status',
        'stop',
        'disconnect',
      ]);
    },
  );

  test('logout and server change disconnect message service', () async {
    final actor = session();
    actor.logout();
    await MessageBridge.resumeForSession(actor.api.baseUrl, '');
    expect(calls.map((call) => call.method).take(2), ['stop', 'disconnect']);
    calls.clear();
    await actor.connect('http://another-server:5088');
    expect(calls.map((call) => call.method), ['stop', 'disconnect']);
  });

  test(
    'expired UI JWT keeps independently authorized sender waiting',
    () async {
      configured = true;
      running = true;
      final actor = session();
      actor.api.onUnauthorized!();
      await Future<void>.delayed(Duration.zero);
      expect(actor.user, isNull);
      expect(actor.api.token, isNull);
      expect(calls, isEmpty);
      expect(running, true);
    },
  );

  androidWidgetTest(
    'saving twice registers once and preserves options and identity',
    (tester) async {
      final requests = <http.Request>[];
      final actor = session(requests: requests);
      await pumpMessaging(tester, actor);
      expect(find.text('المجموعات'), findsNothing);
      final prefix = find.byKey(const Key('messagePrefix'));
      await tester.enterText(prefix, 'بداية');
      await tapText(tester, 'بدء الإرسال تلقائياً');
      await tapText(tester, 'حفظ');
      expect(nativeSettings['prefix'], 'بداية');
      expect(nativeSettings['autoStart'], true);
      expect(nativeSettings['deviceId'], 'device-a');
      expect(nativeSettings['userId'], '7');
      await tapText(tester, 'حفظ');
      expect(
        requests
            .where((request) => request.url.path.endsWith('/messages/device'))
            .length,
        1,
      );
      final saves = calls
          .where((call) => call.method == 'configure')
          .map((call) => Map.from(call.arguments as Map))
          .toList();
      expect(saves.last.containsKey('deviceId'), false);
      expect(saves.last['autoStart'], true);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  androidWidgetTest(
    'native failed maps render and retry calls supported method',
    (tester) async {
      failed = [
        {'id': '42', 'reason': 'راجع رقم الهاتف'},
      ];
      await pumpMessaging(tester, session());
      await tester.scrollUntilVisible(
        find.text('الرسالة 42'),
        300,
        scrollable: find
            .descendant(
              of: find.byType(ListView).first,
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await tester.pumpAndSettle();
      expect(find.text('راجع رقم الهاتف'), findsOneWidget);
      await tapText(tester, 'التحقق وإعادة محاولة المتعثرات');
      expect(calls.any((call) => call.method == 'retryFailed'), true);
      expect(find.text('الرسالة 42'), findsNothing);
      await tapText(tester, 'حذف الملفات المؤقتة الآن');
      expect(calls.any((call) => call.method == 'clearTemporary'), true);
      await tester.pumpWidget(const SizedBox());
    },
  );

  androidWidgetTest(
    'WhatsApp pairing sends normalized phone to local session',
    (tester) async {
      final requests = <http.Request>[];
      final whatsapp = LocalWhatsAppClient(
        transport: MockClient((request) async {
          requests.add(request);
          if (request.url.path == '/v1/session/connect') {
            return http.Response(
              jsonEncode({'state': 'pairing', 'pairingCode': '1234-5678'}),
              200,
            );
          }
          return http.Response(
            jsonEncode({'state': 'disconnected', 'hasSavedSession': false}),
            200,
          );
        }),
      );
      await pumpMessaging(tester, session(), whatsapp: whatsapp);
      await tester.tap(find.widgetWithText(Tab, 'واتساب'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).first, '0777123456');
      await tapText(tester, 'ربط برقم الهاتف');
      final connect = requests.singleWhere(
        (request) => request.url.path == '/v1/session/connect',
      );
      expect(jsonDecode(connect.body), {
        'method': 'pairing',
        'phone': '967777123456',
      });
      expect(connect.headers['authorization'], 'Bearer local-test');
      expect(find.text('1234-5678'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    },
  );

  androidWidgetTest('home menu opens messaging and resumes configured sender', (
    tester,
  ) async {
    configured = true;
    nativeSettings.addAll({
      'apiUrl': 'http://localhost:5088',
      'userId': '7',
      'deviceId': 'device-a',
      'autoStart': true,
    });
    await tester.pumpWidget(MaterialApp(home: HomeScreen(session: session())));
    await tester.pumpAndSettle();
    expect(calls.any((call) => call.method == 'start'), true);
    await tester.tap(find.byTooltip('Open navigation menu'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.byKey(const Key('nav6')),
      300,
      scrollable: find
          .descendant(
            of: find.byType(Drawer),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await tester.tap(find.byKey(const Key('nav6')));
    await tester.pumpAndSettle();
    expect(find.byType(MessagingScreen), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  Future<void> capture(WidgetTester tester, String name) async {
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const Key('messagingPreview')),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      final png = await image.toByteData(format: ui.ImageByteFormat.png);
      final directory = Directory('../verification/messages/flutter-ui')
        ..createSync(recursive: true);
      File(
        '${directory.path}/$name.png',
      ).writeAsBytesSync(png!.buffer.asUint8List());
      image.dispose();
    });
  }

  for (final dark in [false, true]) {
    for (final scale in [1.0, 1.4]) {
      androidWidgetTest('phone messaging visual layout dark=$dark scale=$scale', (
        tester,
      ) async {
        tester.view.physicalSize = const Size(360, 900);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        nativeSettings.addAll({
          'prefix': 'مرحباً بكم في بترو إكس',
          'suffix': 'برنامجك متصل أينما كنت',
        });
        failed = [
          {
            'id': '421',
            'reason':
                'تعذر إرسال الرسالة إلى رقم الهاتف؛ راجع الرقم ومفتاح الدولة ثم أعد المحاولة.',
          },
        ];
        final actor = session();
        final themeSession = AppSession(
          client: ApiClient(transport: MockClient((_) async => success({}))),
        )..loaded = true;
        await tester.pumpWidget(PetroXApp(session: themeSession));
        await tester.pumpAndSettle();
        final app = tester.widget<MaterialApp>(find.byType(MaterialApp));
        final whatsapp = PreviewWhatsAppClient();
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
              key: const Key('messagingPreview'),
              child: Scaffold(
                appBar: AppBar(title: const Text('الرسائل وواتساب')),
                body: MessagingScreen(session: actor, whatsappClient: whatsapp),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('المجموعات'), findsNothing);
        expect(tester.takeException(), isNull);
        final suffix =
            '${dark ? 'dark' : 'light'}-scale${scale.toString().replaceAll('.', '_')}';
        await capture(tester, 'sending-top-$suffix');
        await tester.scrollUntilVisible(
          find.text('حذف الملفات المؤقتة الآن'),
          300,
          scrollable: find
              .descendant(
                of: find.byType(ListView).first,
                matching: find.byType(Scrollable),
              )
              .first,
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        await capture(tester, 'sending-options-$suffix');
        await tester.tap(find.widgetWithText(Tab, 'واتساب'));
        await tester.pumpAndSettle();
        await capture(tester, 'whatsapp-connect-$suffix');
        await tapText(tester, 'ربط بواسطة QR');
        expect(
          whatsapp.state['qr'],
          isNotNull,
          reason: 'QR connect must reach the local runtime',
        );
        await tester.scrollUntilVisible(
          find.text(
              'من واتساب افتح الأجهزة المرتبطة، ثم اختر ربط جهاز وامسح هذا الرمز.',
          ),
          250,
          scrollable: find
              .descendant(
                of: find.byType(ListView).last,
                matching: find.byType(Scrollable),
              )
              .first,
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        await capture(tester, 'whatsapp-qr-$suffix');
      });
    }
  }
}
