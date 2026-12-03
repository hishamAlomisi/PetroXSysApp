import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:qr_flutter/qr_flutter.dart';

import 'api.dart';
import 'message_bridge.dart';
import 'widgets.dart';

String messagingError(Object error) => switch (error) {
  PlatformException e => e.message ?? 'تعذر إكمال العملية على الهاتف.',
  FormatException e => e.message,
  ApiFailure e => e.message,
  _ => 'تعذر الاتصال. تحقق من الشبكة وحاول مرة أخرى.',
};

String normalizePairingPhone(String value) {
  const arabic = '٠١٢٣٤٥٦٧٨٩';
  const persian = '۰۱۲۳۴۵۶۷۸۹';
  var text = value.trim();
  for (var i = 0; i < 10; i++) {
    text = text.replaceAll(arabic[i], '$i').replaceAll(persian[i], '$i');
  }
  text = text.replaceAll(RegExp(r'[\s()\-]'), '');
  final explicit = text.startsWith('+') || text.startsWith('00');
  if (text.startsWith('+')) text = text.substring(1);
  if (text.startsWith('00')) text = text.substring(2);
  if (!RegExp(r'^[0-9]+$').hasMatch(text)) {
    throw const FormatException('أدخل رقم هاتف واحداً صحيحاً لربط واتساب.');
  }
  final local = text.replaceFirst(RegExp(r'^0'), '');
  if (!explicit && !text.startsWith('967') && local.length <= 9) {
    text = '967$local';
  }
  if (!RegExp(r'^[1-9][0-9]{6,14}$').hasMatch(text)) {
    throw const FormatException(
      'رقم الهاتف غير صالح؛ راجع الرقم ومفتاح الدولة.',
    );
  }
  return text;
}

class MessagingScreen extends StatefulWidget {
  const MessagingScreen({
    super.key,
    required this.session,
    this.whatsappClient,
  });
  final AppSession session;
  final LocalWhatsAppClient? whatsappClient;
  @override
  State<MessagingScreen> createState() => _MessagingScreenState();
}

class _MessagingScreenState extends State<MessagingScreen> {
  final prefix = TextEditingController();
  final suffix = TextEditingController();
  final interval = TextEditingController(text: '5');
  final phone = TextEditingController();
  late final whatsapp = widget.whatsappClient ?? LocalWhatsAppClient();
  final formKey = GlobalKey<FormState>();
  Json settings = {};
  Json status = {};
  Json waSession = {};
  List<Json> failures = [];
  String? error;
  bool busy = false;
  bool loaded = false;
  bool refreshing = false;
  bool whatsappStarted = false;
  Timer? timer;

  String get userId =>
      (widget.session.user?['userId'] ?? widget.session.user?['id'] ?? '')
          .toString();
  bool get connected =>
      status['connected'] == true || status['phase'] == 'connected';

  @override
  void initState() {
    super.initState();
    if (MessageBridge.supported) {
      unawaited(load());
      timer = Timer.periodic(const Duration(seconds: 3), (_) => refresh());
    }
  }

  Future<void> load() async {
    await run(() async {
      await MessageBridge.resumeForSession(widget.session.api.baseUrl, userId);
      status = await MessageBridge.call('status');
      settings = Map<String, dynamic>.from(status['settings'] as Map? ?? {});
      prefix.text = settings['prefix']?.toString() ?? '';
      suffix.text = settings['suffix']?.toString() ?? '';
      interval.text = (settings['intervalSeconds'] ?? 5).toString();
      loaded = true;
      if (settings['autoReconnect'] == true) {
        await whatsapp.ensureStarted(resume: true);
        whatsappStarted = true;
        waSession = await whatsapp.request('/v1/session');
      }
      await loadFailures();
    });
  }

  Future<void> loadFailures() async {
    final data = await MessageBridge.channel.invokeMethod<dynamic>('failed');
    final items = data is Map ? data['items'] : data;
    failures = items is List
        ? items
              .whereType<Map>()
              .map((item) => Map<String, dynamic>.from(item))
              .toList()
        : [];
  }

  Future<void> refresh() async {
    if (!mounted || busy || refreshing) return;
    refreshing = true;
    try {
      final next = await MessageBridge.call('status');
      Json? session;
      if (whatsappStarted) session = await whatsapp.request('/v1/session');
      if (!mounted) return;
      setState(() {
        status = next;
        if (session != null) waSession = session;
      });
    } catch (e) {
      if (mounted) setState(() => error = messagingError(e));
    } finally {
      refreshing = false;
    }
  }

  Future<void> run(Future<void> Function() action) async {
    if (busy) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await action();
    } catch (e) {
      if (mounted) setState(() => error = messagingError(e));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> registerDevice() async {
    final current = await MessageBridge.call('status');
    final saved = Map<String, dynamic>.from(current['settings'] as Map? ?? {});
    if (current['configured'] == true &&
        (saved['deviceId'] ?? '').toString().isNotEmpty &&
        saved['apiUrl'] == widget.session.api.baseUrl &&
        saved['userId'].toString() == userId) {
      return;
    }
    final device =
        await widget.session.api.request(
              '/messages/device',
              method: 'POST',
              body: {'name': 'PetroX Android'},
            )
            as Json;
    final registered = await MessageBridge.call('configure', {
      'apiUrl': widget.session.api.baseUrl,
      'userId': userId,
      'deviceId': device['deviceId'],
      'deviceToken': device['token'],
    });
    settings = Map<String, dynamic>.from(registered['settings'] as Map? ?? {});
  }

  Future<void> save({bool start = false}) async {
    if (!(formKey.currentState?.validate() ?? false)) return;
    await run(() async {
      final options = {
        for (final key in [
          'autoStart',
          'autoReconnect',
          'stopOnFailed',
          'verifyWhatsApp',
          'retryFailed',
          'cleanupTemporary',
        ])
          key: settings[key] == true,
      };
      await registerDevice();
      final saved = await MessageBridge.call('configure', {
        ...options,
        'prefix': prefix.text,
        'suffix': suffix.text,
        'intervalSeconds': int.parse(interval.text),
      });
      settings = Map<String, dynamic>.from(saved['settings'] as Map? ?? {});
      if (start) {
        await MessageBridge.whatsapp.invokeMethod<dynamic>(
          'requestNotificationPermission',
        );
        await MessageBridge.call('start');
      }
      status = await MessageBridge.call('status');
      if (mounted) {
        notice(
          context,
          start ? 'بدأ انتظار الرسائل من الخادم.' : 'حُفظت إعدادات الرسائل.',
        );
      }
    });
  }

  Future<void> connectWhatsApp({bool pairing = false}) async {
    await run(() async {
      final normalized = pairing ? normalizePairingPhone(phone.text) : null;
      await MessageBridge.whatsapp.invokeMethod<dynamic>(
        'requestNotificationPermission',
      );
      await whatsapp.ensureStarted(resume: true);
      whatsappStarted = true;
      final current = await whatsapp.request('/v1/session');
      if (current['state'] == 'connected') {
        waSession = current;
        return;
      }
      waSession = await whatsapp.request(
        '/v1/session/connect',
        method: 'POST',
        body: {
          'method': current['hasSavedSession'] == true || !pairing
              ? 'qr'
              : 'pairing',
          if (current['hasSavedSession'] != true && normalized != null)
            'phone': normalized,
        },
      );
    });
  }

  @override
  void dispose() {
    timer?.cancel();
    for (final controller in [prefix, suffix, interval, phone]) {
      controller.dispose();
    }
    whatsapp.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!MessageBridge.supported) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(24),
          child: Text(
            'إرسال الرسائل وربط واتساب متاحان في تطبيق Android على الهاتف.',
          ),
        ),
      );
    }
    return DefaultTabController(
      length: 2,
      child: Column(
        children: [
          const TabBar(
            tabs: [
              Tab(text: 'الإرسال'),
              Tab(text: 'واتساب'),
            ],
          ),
          if (busy) const LinearProgressIndicator(),
          if (error != null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: ErrorNotice(error!),
            ),
          Expanded(child: TabBarView(children: [sendingTab(), whatsappTab()])),
        ],
      ),
    );
  }

  Widget sendingTab() => ListView(
    padding: const EdgeInsets.all(16),
    children: [
      ListTile(
        contentPadding: EdgeInsets.zero,
        leading: Icon(
          connected ? Icons.cloud_done_outlined : Icons.cloud_outlined,
        ),
        title: Text(
          status['running'] == true
              ? 'خدمة الرسائل تعمل'
              : 'خدمة الرسائل متوقفة',
        ),
        subtitle: Text(
          status['message']?.toString() ??
              (connected
                  ? 'بانتظار الرسائل الجديدة من API.'
                  : 'ابدأ الإرسال للاتصال بالخادم.'),
        ),
      ),
      if ((status['lastError'] ?? '').toString().isNotEmpty)
        ErrorNotice(status['lastError'].toString()),
      const Text(
        'يتلقى الهاتف الرسائل الجديدة تلقائياً. تتحدد قنوات الإرسال والمستلمون وصور السندات وفق إعدادات إشعارات الحساب.',
      ),
      const SizedBox(height: 8),
      const Text('عند وجود اسم مجموعة في الرسالة، يُرسل إليها تلقائياً.'),
      const SizedBox(height: 16),
      Form(
        key: formKey,
        child: Column(
          children: [
            TextFormField(
              key: const Key('messagePrefix'),
              controller: prefix,
              maxLines: 3,
              maxLength: 2000,
              decoration: const InputDecoration(
                labelText: 'نص بداية الرسالة (اختياري)',
              ),
            ),
            const SizedBox(height: 12),
            TextFormField(
              controller: suffix,
              maxLines: 3,
              maxLength: 2000,
              decoration: const InputDecoration(
                labelText: 'نص نهاية الرسالة (اختياري)',
              ),
            ),
            const SizedBox(height: 12),
            TextFormField(
              controller: interval,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(
                labelText: 'الفاصل بين الرسائل بالثواني',
              ),
              validator: (v) {
                final n = int.tryParse(v ?? '');
                return n == null || n < 1 || n > 86400
                    ? 'أدخل مدة من 1 إلى 86400 ثانية.'
                    : null;
              },
            ),
          ],
        ),
      ),
      const SizedBox(height: 12),
      option(
        'autoStart',
        'بدء الإرسال تلقائياً',
        'استئناف انتظار الرسائل عند تشغيل التطبيق.',
      ),
      option(
        'autoReconnect',
        'استعادة جلسة واتساب تلقائياً',
        'إعادة الاتصال باستخدام الجلسة المحفوظة.',
      ),
      option(
        'stopOnFailed',
        'إيقاف الدفعة عند فشل رسالة',
        'حفظ الرسالة ونتائج الوجهات الناجحة للمراجعة.',
      ),
      option(
        'verifyWhatsApp',
        'التحقق من نتيجة واتساب',
        'انتظار تأكيد وصول الرسالة إلى خادم واتساب.',
      ),
      option(
        'retryFailed',
        'إعادة محاولة الرسائل الفاشلة',
        'تُراجع النتائج غير المؤكدة قبل أي إعادة إرسال.',
      ),
      option(
        'cleanupTemporary',
        'حذف صور السندات المؤقتة',
        'حذف الصورة بعد اكتمال معالجتها.',
      ),
      Wrap(
        spacing: 10,
        runSpacing: 10,
        children: [
          FilledButton.icon(
            onPressed: busy || !loaded ? null : () => save(start: true),
            icon: const Icon(Icons.play_arrow),
            label: const Text('بدء الإرسال'),
          ),
          OutlinedButton.icon(
            onPressed: busy || !loaded ? null : save,
            icon: const Icon(Icons.save_outlined),
            label: const Text('حفظ'),
          ),
          OutlinedButton.icon(
            onPressed: busy
                ? null
                : () => run(() async {
                    await MessageBridge.call('stop');
                    status = await MessageBridge.call('status');
                  }),
            icon: const Icon(Icons.stop),
            label: const Text('إيقاف الإرسال'),
          ),
          TextButton(
            onPressed: busy
                ? null
                : () => run(() async {
                    await MessageBridge.channel.invokeMethod<dynamic>(
                      'requestSmsPermission',
                    );
                    status = await MessageBridge.call('status');
                  }),
            child: Text(
              status['smsPermission'] == true ? 'إذن SMS متاح' : 'منح إذن SMS',
            ),
          ),
        ],
      ),
      const Divider(height: 32),
      Row(
        children: [
          const Expanded(
            child: Text(
              'الرسائل المتعثرة',
              style: TextStyle(fontWeight: FontWeight.bold),
            ),
          ),
          IconButton(
            tooltip: 'تحديث النتائج',
            onPressed: busy ? null : () => run(loadFailures),
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      if (failures.isEmpty)
        const Text('لا توجد رسائل متعثرة محفوظة على هذا الهاتف.'),
      for (final failure in failures)
        ListTile(
          contentPadding: EdgeInsets.zero,
          title: Text('الرسالة ${failure['id']}'),
          subtitle: Text(failure['reason']?.toString() ?? ''),
        ),
      if (failures.isNotEmpty)
        TextButton.icon(
          onPressed: busy
              ? null
              : () => run(() async {
                  await MessageBridge.call('retryFailed');
                  await loadFailures();
                }),
          icon: const Icon(Icons.replay),
          label: const Text('التحقق وإعادة محاولة المتعثرات'),
        ),
      TextButton.icon(
        onPressed: busy
            ? null
            : () => run(() async {
                status = await MessageBridge.call('clearTemporary');
                if (mounted) {
                  notice(context, 'حُذفت صور السندات والملفات المؤقتة.');
                }
              }),
        icon: const Icon(Icons.cleaning_services_outlined),
        label: const Text('حذف الملفات المؤقتة الآن'),
      ),
    ],
  );

  Widget option(String key, String title, String subtitle) => SwitchListTile(
    contentPadding: EdgeInsets.zero,
    title: Text(title),
    subtitle: Text(subtitle),
    value: settings[key] == true,
    onChanged: busy ? null : (v) => setState(() => settings[key] = v),
  );

  Widget whatsappTab() => ListView(
    padding: const EdgeInsets.all(16),
    children: [
      ListTile(
        contentPadding: EdgeInsets.zero,
        leading: const Icon(Icons.link),
        title: Text(
          waSession['state'] == 'connected' ? 'واتساب متصل' : 'ربط حساب واتساب',
        ),
        subtitle: Text(
          waSession['message']?.toString() ??
              'اربط هاتفك باستخدام QR أو رمز الربط.',
        ),
      ),
      if (waSession['phoneNumber'] != null)
        Text('+${waSession['phoneNumber']}', textDirection: TextDirection.ltr),
      const SizedBox(height: 12),
      TextField(
        controller: phone,
        keyboardType: TextInputType.phone,
        textDirection: TextDirection.ltr,
        decoration: const InputDecoration(
          labelText: 'رقم واتساب للربط',
          hintText: '+9677xxxxxxxx',
        ),
      ),
      const SizedBox(height: 12),
      Wrap(
        spacing: 10,
        runSpacing: 10,
        children: [
          FilledButton.icon(
            onPressed: busy ? null : connectWhatsApp,
            icon: const Icon(Icons.qr_code),
            label: const Text('ربط بواسطة QR'),
          ),
          OutlinedButton.icon(
            onPressed: busy ? null : () => connectWhatsApp(pairing: true),
            icon: const Icon(Icons.phone_android),
            label: const Text('ربط برقم الهاتف'),
          ),
        ],
      ),
      if ((waSession['qr'] ?? '').toString().isNotEmpty) ...[
        const SizedBox(height: 20),
        const Text(
          'من واتساب افتح الأجهزة المرتبطة، ثم اختر ربط جهاز وامسح هذا الرمز.',
        ),
        Center(
          child: Container(
            color: Colors.white,
            padding: const EdgeInsets.all(12),
            child: QrImageView(data: waSession['qr'].toString(), size: 240),
          ),
        ),
      ],
      if ((waSession['pairingCode'] ?? '').toString().isNotEmpty) ...[
        const SizedBox(height: 20),
        const Text(
          'في الأجهزة المرتبطة اختر الربط برقم الهاتف، ثم أدخل الرمز:',
        ),
        SelectableText(
          waSession['pairingCode'].toString(),
          textDirection: TextDirection.ltr,
          style: const TextStyle(fontSize: 30, letterSpacing: 4),
        ),
        TextButton.icon(
          onPressed: () => Clipboard.setData(
            ClipboardData(text: waSession['pairingCode'].toString()),
          ),
          icon: const Icon(Icons.copy),
          label: const Text('نسخ الرمز'),
        ),
      ],
      const SizedBox(height: 20),
      const Text(
        'تُحفظ الجلسة على الهاتف. يمكن إغلاق الواجهة أثناء عمل خدمة الإرسال.',
      ),
      TextButton.icon(
        onPressed: busy || !whatsappStarted
            ? null
            : () async {
                if (!await confirm(
                  context,
                  'تسجيل خروج واتساب',
                  'سيُطلب الربط مجدداً عند استخدام واتساب.',
                )) {
                  return;
                }
                await run(() async {
                  waSession = await whatsapp.request(
                    '/v1/session/logout',
                    method: 'POST',
                    body: {},
                  );
                });
              },
        icon: const Icon(Icons.link_off),
        label: const Text('تسجيل خروج واتساب'),
      ),
    ],
  );
}
