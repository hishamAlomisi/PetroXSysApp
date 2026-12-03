import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'message_bridge.dart';
import 'display_numbers.dart';
import 'login_credentials.dart';

typedef Json = Map<String, dynamic>;

class StoredWrite {
  StoredWrite({
    required this.key,
    required this.path,
    required this.method,
    required this.model,
    required this.userId,
    required this.userName,
    required this.summary,
    required this.createdAt,
    required this.apiUrl,
  });
  final String key, path, method, userName, summary, createdAt, apiUrl;
  final Json model;
  final int userId;
  Json toJson() => {
    'key': key,
    'path': path,
    'method': method,
    'model': model,
    'userId': userId,
    'userName': userName,
    'summary': summary,
    'createdAt': createdAt,
    'apiUrl': apiUrl,
  };
  factory StoredWrite.fromJson(Json data) => StoredWrite(
    key: data['key'] as String,
    path: data['path'] as String,
    method: data['method'] as String,
    model: data['model'] as Json,
    userId: (data['userId'] as num).toInt(),
    userName: data['userName'] as String,
    summary: data['summary'] as String,
    createdAt: data['createdAt'] as String,
    apiUrl: data['apiUrl'] as String? ?? '',
  );
}

const errorMessages = <int, String>{
  400: 'راجع البيانات المدخلة ثم حاول مرة أخرى.',
  401: 'انتهت جلسة الدخول. سجّل الدخول مجدداً.',
  403: 'ليس لديك صلاحية لتنفيذ هذا الطلب.',
  404: 'لم تعد البيانات المطلوبة متوفرة.',
  405: 'طريقة الطلب غير مدعومة. حدّث التطبيق وتحقق من إعدادات الاتصال.',
  409: 'تم تغيير العملية من جهاز آخر. حدّث البيانات أولاً.',
  422: 'بعض الحقول تحتاج إلى تصحيح.',
  429: 'طلبات كثيرة خلال وقت قصير. انتظر قليلاً ثم أعد المحاولة.',
  500: 'تعذر إكمال الطلب الآن. يرجى المحاولة لاحقاً.',
  503: 'تعذر الاتصال بقاعدة البيانات. تحقّق من اتصال الخادم.',
  4000: 'راجع البيانات المدخلة ثم حاول مرة أخرى.',
  4001: 'راجع الفترة وخيارات الكشف المطلوبة.',
  4004: 'لا توجد بيانات مطابقة لهذا الطلب.',
  4010: 'اسم المستخدم أو كلمة المرور غير صحيحة، أو انتهت جلسة الدخول.',
  4011: 'هذا الحساب محجوب. يرجى مراجعة مدير النظام.',
  4012: 'يجب تعيين كلمة مرور للحساب قبل تسجيل الدخول.',
  4030: 'ليس لديك صلاحية لتنفيذ هذه العملية.',
  4031: 'ليس لديك صلاحية عرض الحساب المطلوب.',
  4032: 'تجاوز الحساب الحد الائتماني، ولا تتوفر صلاحية تجاوزه.',
  4050: 'طريقة الطلب غير مدعومة. حدّث التطبيق وتحقق من إعدادات الاتصال.',
  4090: 'يجب تأكيد العملية أولاً.',
  4091: 'تاريخ العملية مختلف عن تاريخ اليوم. هل تريد المتابعة؟',
  4092: 'تتجاوز هذه العملية الحد الائتماني للحساب. هل تريد المتابعة؟',
  4093: 'تغيّرت بيانات الطلب. راجعها وابدأ محاولة جديدة.',
  4094: 'تغير السند من تطبيق آخر. اجلب أحدث نسخة قبل تعديله أو حذفه.',
  4095: 'يتضمن هذا السند تفاصيل إضافية. عدّله من برنامج المحطة.',
  4096: 'العملية نفسها قيد التنفيذ. انتظر ثم تحقق من نتيجتها بإعادة المحاولة.',
  4099: 'قد يكون هذا السند مضافاً مسبقاً. هل تريد الإضافة على أية حال؟',
  4098: 'لا يمكن إتمام العملية بهذا التاريخ بسبب قيود إقفال العمليات.',
  5000: 'تعذر إكمال الطلب الآن. يرجى المحاولة لاحقاً.',
  5030: 'تعذر الوصول إلى قاعدة البيانات. يرجى المحاولة لاحقاً.',
  5031: 'خادم API غير جاهز للاتصال ببيانات المحطة. راجع مسؤول الخادم.',
  5032: 'خدمة طباعة القوالب غير متاحة على هذا الخادم.',
};

class ApiFailure implements Exception {
  ApiFailure(
    this.code,
    this.message, {
    this.errors = const [],
    this.uncertain = false,
  });
  final int code;
  final String message;
  final List<dynamic> errors;
  final bool uncertain;
  @override
  String toString() => message;
}

String newRequestKey() {
  final random = Random.secure();
  final b = List<int>.generate(16, (_) => random.nextInt(256));
  b[6] = (b[6] & 15) | 64;
  b[8] = (b[8] & 63) | 128;
  final s = b.map((n) => n.toRadixString(16).padLeft(2, '0')).join();
  return '${s.substring(0, 8)}-${s.substring(8, 12)}-${s.substring(12, 16)}-${s.substring(16, 20)}-${s.substring(20)}';
}

class ApiClient {
  ApiClient({http.Client? transport}) : _http = transport ?? http.Client();
  final http.Client _http;
  String baseUrl = const String.fromEnvironment(
    'API_URL',
    defaultValue: 'http://localhost:5088',
  );
  String? token;
  VoidCallback? onUnauthorized;

  Future<dynamic> request(
    String path, {
    String method = 'GET',
    Json? body,
    String? requestKey,
    Duration timeout = const Duration(seconds: 45),
  }) async {
    final requestToken = token;
    final mutation =
        ['POST', 'PUT', 'DELETE'].contains(method) &&
        path.startsWith('/vouchers/');
    try {
      final uri = Uri.parse(
        '${baseUrl.replaceAll(RegExp(r'/+$'), '')}/api/v1$path',
      );
      final response = await _http
          .send(
            http.Request(method, uri)
              ..headers.addAll({
                'Accept': 'application/json',
                'Content-Type': 'application/json; charset=utf-8',
                if (requestToken != null)
                  'Authorization': 'Bearer $requestToken',
                'Idempotency-Key': ?requestKey,
              })
              ..body = body == null ? '' : jsonEncode(body),
          )
          .timeout(timeout);
      final precision = int.tryParse(
        response.headers['x-petrox-decimal-places'] ?? '',
      );
      if (precision != null && token == requestToken) {
        setDisplayDecimalPlaces(precision);
      }
      final text = await response.stream.bytesToString().timeout(timeout);
      Json envelope;
      try {
        envelope = decodeApiJson(text) as Json;
      } catch (_) {
        throw ApiFailure(
          response.statusCode,
          'استجابة الخادم غير مكتملة. تحقّق من عنوان API.',
          uncertain: mutation,
        );
      }
      final code =
          (envelope['status_code'] as num?)?.toInt() ?? response.statusCode;
      final success =
          envelope['status'] == true || envelope['status'] == 'success';
      if (!success || response.statusCode >= 400) {
        if (response.statusCode == 401 &&
            !path.contains('/auth/login') &&
            requestToken == token) {
          onUnauthorized?.call();
        }
        final messages = envelope['messages'];
        final message = messages is List
            ? messages.whereType<String>().join('\n')
            : messages?.toString();
        throw ApiFailure(
          code,
          [5000, 5030, 5031, 5032].contains(code)
              ? errorMessages[code]!
              : (message != null && message.isNotEmpty)
              ? message
              : (errorMessages[code] ??
                    errorMessages[response.statusCode] ??
                    'تعذر تنفيذ الطلب.'),
          errors: envelope['errors'] is List
              ? envelope['errors'] as List
              : [if (envelope['errors'] != null) envelope['errors']],
          uncertain: mutation && (code == 4096 || response.statusCode >= 500),
        );
      }
      return envelope['data'];
    } on ApiFailure {
      rethrow;
    } on TimeoutException {
      throw ApiFailure(
        0,
        mutation
            ? 'انقطع الانتظار قبل تأكيد النتيجة. استخدم إعادة المحاولة للتحقق من نفس العملية دون تكرارها.'
            : 'استغرق الاتصال وقتاً طويلاً. تحقّق من الشبكة وأعد المحاولة.',
        uncertain: mutation,
      );
    } catch (_) {
      throw ApiFailure(
        0,
        mutation
            ? 'تعذر تأكيد نتيجة العملية. أعد المحاولة بنفس البيانات؛ لن تُنفّذ مرتين.'
            : 'تعذر الاتصال بالخادم. تحقّق من الشبكة وعنوان API.',
        uncertain: mutation,
      );
    }
  }

  void dispose() => _http.close();
}

class AppSession extends ChangeNotifier {
  AppSession({ApiClient? client, LoginCredentialStore? credentials})
    : api = client ?? ApiClient(),
      credentials = credentials ?? AndroidLoginCredentialStore() {
    api.onUnauthorized = () => logout(disconnectMessages: false);
  }
  final ApiClient api;
  final LoginCredentialStore credentials;
  bool loaded = false;
  bool connected = false;
  bool dark = true;
  bool rememberLogin = false;
  String lastLoginName = '';
  String? loginError, connectionError;
  Json? user;
  StoredWrite? pendingWrite;
  bool pendingCorrupt = false;
  bool financialOperationActive = false;
  void setFinancialOperationActive(bool value) {
    if (financialOperationActive == value) return;
    financialOperationActive = value;
    notifyListeners();
  }

  bool can(String form, [String control = '']) =>
      !jsonItems(user?['permissions']).any(
        (p) =>
            p['allowed'] == false &&
            p['objectName'].toString().toLowerCase() == form.toLowerCase() &&
            (p['controlName'].toString().isEmpty ||
                p['controlName'].toString().toLowerCase() ==
                    control.toLowerCase()),
      );

  Future<void> initialize() async {
    final prefs = await SharedPreferences.getInstance();
    final savedAddress = prefs.getString('api_url');
    api.baseUrl = savedAddress ?? api.baseUrl;
    dark = prefs.getBool('dark') ?? true;
    rememberLogin =
        credentials.supported && (prefs.getBool('remember_login') ?? false);
    lastLoginName = prefs.getString('login_name') ?? '';
    final saved = prefs.getString('pending_write');
    if (saved != null) {
      try {
        pendingWrite = StoredWrite.fromJson(jsonDecode(saved) as Json);
      } catch (_) {
        pendingCorrupt = true;
      }
    }
    if (savedAddress != null && savedAddress.isNotEmpty) {
      try {
        await api.request('/health', timeout: const Duration(seconds: 12));
        connected = true;
      } on ApiFailure catch (e) {
        connectionError = e.message;
      }
    }
    if (connected && rememberLogin) {
      LoginCredentials? savedLogin;
      try {
        savedLogin = await credentials.read();
      } catch (_) {
        loginError =
            'تعذر قراءة بيانات الدخول المحفوظة. أدخل كلمة المرور مجدداً.';
      }
      if (savedLogin != null && savedLogin.apiUrl == api.baseUrl) {
        lastLoginName = savedLogin.userName;
        try {
          final data = await _authenticate(
            savedLogin.userName,
            savedLogin.password,
          );
          acceptLogin(data);
        } on ApiFailure catch (e) {
          if ([401, 4010, 4011, 4012].contains(e.code)) {
            // A changed password must never be retried on the next launch.
            try {
              await credentials.clear();
            } catch (_) {
              await prefs.setBool('remember_login', false);
              rememberLogin = false;
            }
            loginError = e.code == 401 || e.code == 4010
                ? 'بيانات الدخول المحفوظة غير صحيحة. أدخل كلمة المرور مجدداً.'
                : e.message;
          } else {
            connectionError = e.message;
            connected = false;
          }
        }
      }
    }
    loaded = true;
    notifyListeners();
  }

  Future<void> connect(String address) async {
    final parsed = Uri.tryParse(address.trim());
    if (parsed == null ||
        !['http', 'https'].contains(parsed.scheme) ||
        parsed.host.isEmpty ||
        parsed.hasQuery ||
        parsed.hasFragment ||
        parsed.userInfo.isNotEmpty) {
      throw ApiFailure(
        400,
        'أدخل عنوان خادم صحيحاً يبدأ بـ http:// أو https://.',
      );
    }
    final normalized = address
        .trim()
        .replaceAll(RegExp(r'/api/v1/?$'), '')
        .replaceAll(RegExp(r'/+$'), '');
    if (pendingWrite != null &&
        pendingWrite!.apiUrl.isNotEmpty &&
        pendingWrite!.apiUrl != normalized) {
      throw ApiFailure(
        4090,
        'هناك طلب محفوظ لهذا الخادم. تحقّق من نتيجته قبل تغيير عنوان API.',
      );
    }
    if (api.baseUrl != normalized) await MessageBridge.disconnectForSession();
    api.baseUrl = normalized;
    await api.request('/health');
    final prefs = await SharedPreferences.getInstance();
    final previousAddress = prefs.getString('api_url');
    if (previousAddress != null && previousAddress != api.baseUrl) {
      await forgetLogin();
      lastLoginName = '';
      await prefs.remove('login_name');
    }
    await prefs.setString('api_url', api.baseUrl);
    connected = true;
    connectionError = null;
    loginError = null;
    notifyListeners();
  }

  Future<Json> _authenticate(String name, String password) async {
    final data = await api.request(
      '/auth/login',
      method: 'POST',
      body: {'userName': name.trim(), 'password': password},
    );
    if (data is! Json) throw ApiFailure(500, 'لم يرسل الخادم جلسة صالحة.');
    return data;
  }

  Future<void> login(
    String name,
    String password, {
    bool remember = false,
  }) async {
    final data = await _authenticate(name, password);
    await completeLogin(data, name, password, remember: remember);
  }

  Future<void> completeLogin(
    Json data,
    String name,
    String password, {
    bool remember = false,
  }) async {
    if ((data['token'] ?? data['accessToken']) is! String ||
        (data['token'] ?? data['accessToken']).toString().isEmpty) {
      throw ApiFailure(500, 'لم يرسل الخادم جلسة صالحة.');
    }
    lastLoginName = name.trim();
    try {
      if (remember && credentials.supported) {
        await credentials.write(
          LoginCredentials(
            apiUrl: api.baseUrl,
            userName: lastLoginName,
            password: password,
          ),
        );
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString('login_name', lastLoginName);
        await prefs.setBool('remember_login', true);
        rememberLogin = true;
      } else {
        await forgetLogin();
      }
    } catch (_) {
      throw ApiFailure(
        0,
        'تعذر حفظ خيار تذكّر الدخول. أعد المحاولة أو ألغِ تحديده.',
      );
    }
    loginError = null;
    acceptLogin(data);
  }

  Future<void> forgetLogin() async {
    final prefs = await SharedPreferences.getInstance();
    final previouslyRemembered =
        rememberLogin || prefs.getBool('remember_login') == true;
    await prefs.remove('remember_login');
    await prefs.remove('login_name');
    rememberLogin = false;
    if (previouslyRemembered) await credentials.clear();
  }

  void acceptLogin(Json data) {
    final token = data['token'] ?? data['accessToken'];
    if (token is! String || token.isEmpty) {
      throw ApiFailure(500, 'لم يرسل الخادم جلسة صالحة.');
    }
    api.token = token;
    user = data['user'] is Json ? data['user'] as Json : data;
    setDisplayDecimalPlaces(user?['displayDecimalPlaces']);
    notifyListeners();
  }

  Future<void> rememberWrite(
    String key,
    String path,
    String method,
    Json model, {
    String summary = '',
  }) async {
    final actor = (user?['userId'] ?? user?['id']) as num?;
    if (actor == null) throw ApiFailure(4010, 'سجّل الدخول قبل تنفيذ العملية.');
    if (pendingWrite != null && pendingWrite!.userId != actor.toInt()) {
      throw ApiFailure(
        4030,
        'هناك عملية محفوظة لمستخدم آخر. يجب التحقق من نتيجتها أولاً.',
      );
    }
    final item = StoredWrite(
      key: key,
      path: path,
      method: method,
      model: jsonDecode(jsonEncode(model)) as Json,
      userId: actor.toInt(),
      userName: userName,
      summary: summary.isEmpty ? (pendingWrite?.summary ?? path) : summary,
      createdAt:
          pendingWrite?.createdAt ?? DateTime.now().toUtc().toIso8601String(),
      apiUrl: api.baseUrl,
    );
    pendingWrite = item;
    final prefs = await SharedPreferences.getInstance();
    if (!await prefs.setString('pending_write', jsonEncode(item.toJson()))) {
      throw ApiFailure(
        0,
        'تعذر حفظ الطلب على الجهاز. لم يُرسل طلب جديد إلى الخادم؛ أعد المحاولة.',
        uncertain: true,
      );
    }
    notifyListeners();
  }

  Future<void> clearPendingWrite() async {
    final prefs = await SharedPreferences.getInstance();
    if (!await prefs.remove('pending_write')) {
      throw ApiFailure(
        0,
        'تأكدت نتيجة العملية، لكن تعذر تحديث حالتها على الجهاز. أعد التحقق دون إضافة عملية جديدة.',
        uncertain: true,
      );
    }
    pendingWrite = null;
    pendingCorrupt = false;
    notifyListeners();
  }

  void logout({bool disconnectMessages = true}) {
    if (disconnectMessages) {
      unawaited(MessageBridge.disconnectForSession());
    }
    api.token = null;
    user = null;
    financialOperationActive = false;
    notifyListeners();
  }

  Future<void> signOut() async {
    final pending = api
        .request('/auth/logout', method: 'POST')
        .catchError((_) => null);
    logout();
    try {
      await forgetLogin();
      await pending;
    } catch (_) {
      /* The local session is already cleared. */
    }
  }

  void changeConnection() {
    logout();
    connected = false;
    connectionError = null;
    loginError = null;
    notifyListeners();
  }

  Future<void> toggleTheme() async {
    dark = !dark;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('dark', dark);
  }

  String get userName =>
      (user?['displayName'] ?? user?['userName'] ?? user?['name'] ?? '')
          .toString();
}

List<Json> jsonItems(dynamic value) {
  if (value is List) return value.whereType<Json>().toList();
  if (value is Json) return jsonItems(value['items'] ?? value['rows']);
  return [];
}

double number(dynamic value) => value is num
    ? value.toDouble()
    : double.tryParse(value?.toString() ?? '') ?? 0;
