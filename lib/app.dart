import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'api.dart';
import 'dashboard.dart';
import 'mobile_reports.dart';
import 'statements.dart';
import 'vouchers.dart';
import 'widgets.dart';
import 'recovery.dart';
import 'message_bridge.dart';
import 'messaging.dart';

SemanticsHandle? accessibilityHandle;
void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  accessibilityHandle = SemanticsBinding.instance.ensureSemantics();
  final session = AppSession();
  runApp(PetroXApp(session: session));
  unawaited(session.initialize());
}

class PetroXApp extends StatelessWidget {
  const PetroXApp({super.key, required this.session});
  final AppSession session;
  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: session,
    builder: (context, _) => MaterialApp(
      title: 'PetroX',
      debugShowCheckedModeBanner: false,
      locale: const Locale('ar'),
      supportedLocales: const [Locale('ar'), Locale('en')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      theme: _theme(Brightness.light),
      darkTheme: _theme(Brightness.dark),
      themeMode: session.dark ? ThemeMode.dark : ThemeMode.light,
      themeAnimationDuration: Duration.zero,
      home: !session.loaded
          ? const Scaffold(body: Center(child: CircularProgressIndicator()))
          : !session.connected
          ? ConnectionScreen(session: session)
          : session.user == null
          ? LoginScreen(session: session)
          : HomeScreen(session: session),
    ),
  );
  ThemeData _theme(Brightness brightness) {
    final dark = brightness == Brightness.dark;
    final scheme =
        ColorScheme.fromSeed(
          seedColor: const Color(0xff06aee9),
          brightness: brightness,
        ).copyWith(
          primary: dark ? const Color(0xff36c3f4) : const Color(0xff006d9c),
          secondary: const Color(0xff00cfa4),
          surface: dark ? const Color(0xff102e4e) : Colors.white,
        );
    final text = ThemeData(brightness: brightness).textTheme.apply(
      fontFamily: 'Tajawal',
      bodyColor: scheme.onSurface,
      displayColor: scheme.onSurface,
    );
    return ThemeData(
      colorScheme: scheme,
      brightness: brightness,
      fontFamily: 'Tajawal',
      scaffoldBackgroundColor: dark
          ? const Color(0xff081e3d)
          : const Color(0xffedf3f9),
      appBarTheme: AppBarTheme(
        backgroundColor: dark
            ? const Color(0xff081e3d)
            : const Color(0xffedf3f9),
        centerTitle: false,
        elevation: 0,
        foregroundColor: scheme.onSurface,
      ),
      iconTheme: IconThemeData(color: scheme.onSurface),
      cardTheme: CardThemeData(
        elevation: 0,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: BorderSide(
            color: dark ? const Color(0xff285278) : const Color(0xffd6e2ed),
          ),
        ),
        clipBehavior: Clip.antiAlias,
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: dark ? const Color(0xff183b5e) : const Color(0xfff5f8fb),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide.none,
        ),
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 16,
          vertical: 15,
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          minimumSize: const Size(64, 50),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
        ),
      ),
      textTheme: text.copyWith(
        titleLarge: text.titleLarge?.copyWith(fontWeight: FontWeight.bold),
        titleMedium: text.titleMedium?.copyWith(fontWeight: FontWeight.bold),
        bodyMedium: text.bodyMedium?.copyWith(height: 1.3),
      ),
      useMaterial3: true,
    );
  }
}

class ConnectionScreen extends StatefulWidget {
  const ConnectionScreen({super.key, required this.session});
  final AppSession session;
  @override
  State<ConnectionScreen> createState() => _ConnectionScreenState();
}

class _ConnectionScreenState extends State<ConnectionScreen> {
  late final TextEditingController address = TextEditingController(
    text: widget.session.api.baseUrl,
  );
  bool busy = false;
  late String? error = widget.session.connectionError;
  @override
  void dispose() {
    address.dispose();
    super.dispose();
  }

  Future<void> connect() async {
    if (busy) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await widget.session.connect(address.text);
    } on ApiFailure catch (e) {
      if (mounted) setState(() => error = e.message);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => AuthFrame(
    session: widget.session,
    title: 'الاتصال بالخادم',
    subtitle: 'برنامجك متصل أينما كنت',
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextField(
          key: const Key('apiAddress'),
          controller: address,
          enabled: !busy,
          textDirection: TextDirection.ltr,
          keyboardType: TextInputType.url,
          decoration: const InputDecoration(
            labelText: 'عنوان API',
            hintText: 'https://api.example.com',
          ),
          onSubmitted: (_) => connect(),
        ),
        const SizedBox(height: 12),
        Text(
          'على الهاتف، أدخل عنوان جهاز الخادم على الشبكة بدلاً من localhost.',
          style: Theme.of(context).textTheme.bodySmall,
        ),
        if (error != null) ErrorNotice(error!),
        const SizedBox(height: 22),
        FilledButton.icon(
          key: const Key('connectButton'),
          onPressed: busy ? null : connect,
          icon: busy ? const BusyIcon() : const Icon(Icons.link_rounded),
          label: Text(busy ? 'جارٍ التحقق من الاتصال...' : 'اتصال'),
        ),
      ],
    ),
  );
}

class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key, required this.session});
  final AppSession session;
  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  late final name = TextEditingController(text: widget.session.lastLoginName);
  final password = TextEditingController();
  final form = GlobalKey<FormState>();
  bool busy = false, visible = false;
  late bool remember = widget.session.rememberLogin;
  late String? error = widget.session.loginError;
  Future<void> initialPassword() async {
    final next = TextEditingController(), repeat = TextEditingController();
    final formKey = GlobalKey<FormState>();
    final accepted = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (context) => AlertDialog(
        title: const Text('تعيين كلمة المرور لأول مرة'),
        content: Form(
          key: formKey,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextFormField(
                controller: next,
                obscureText: true,
                decoration: const InputDecoration(
                  labelText: 'كلمة المرور الجديدة',
                ),
                validator: (s) =>
                    s == null || s.isEmpty ? 'أدخل كلمة المرور' : null,
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: repeat,
                obscureText: true,
                decoration: const InputDecoration(
                  labelText: 'تأكيد كلمة المرور',
                ),
                validator: (s) =>
                    s != next.text ? 'كلمتا المرور غير متطابقتين' : null,
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('إلغاء'),
          ),
          FilledButton(
            onPressed: () {
              if (formKey.currentState!.validate()) {
                Navigator.pop(context, true);
              }
            },
            child: const Text('حفظ والدخول'),
          ),
        ],
      ),
    );
    if (accepted == true && mounted) {
      try {
        final data =
            await widget.session.api.request(
                  '/auth/set-initial-password',
                  method: 'POST',
                  body: {
                    'userName': name.text.trim(),
                    'password': password.text,
                    'newPassword': next.text,
                    'confirmPassword': repeat.text,
                  },
                )
                as Json;
        await widget.session.completeLogin(
          data,
          name.text,
          next.text,
          remember: remember,
        );
      } on ApiFailure catch (e) {
        if (mounted) setState(() => error = e.message);
      }
    }
    next.dispose();
    repeat.dispose();
  }

  @override
  void dispose() {
    name.dispose();
    password.dispose();
    super.dispose();
  }

  Future<void> login() async {
    if (busy || !(form.currentState?.validate() ?? false)) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await widget.session.login(name.text, password.text, remember: remember);
    } on ApiFailure catch (e) {
      if (e.code == 4012 && mounted) {
        await initialPassword();
      } else if (mounted) {
        setState(() {
          error = e.message;
          if ([401, 4010, 4011].contains(e.code)) password.clear();
        });
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => AuthFrame(
    session: widget.session,
    title: 'مرحباً بك في PetroX',
    subtitle: 'سجّل الدخول بحسابك في نظام المحطة',
    child: Form(
      key: form,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextFormField(
            key: const Key('userName'),
            controller: name,
            enabled: !busy,
            autofillHints: const [AutofillHints.username],
            decoration: const InputDecoration(
              labelText: 'اسم المستخدم أو رقمه',
              prefixIcon: Icon(Icons.person_outline),
            ),
            validator: (s) => s == null || s.trim().isEmpty
                ? 'أدخل اسم المستخدم أو رقمه'
                : null,
            textInputAction: TextInputAction.next,
          ),
          const SizedBox(height: 16),
          TextFormField(
            key: const Key('password'),
            controller: password,
            enabled: !busy,
            obscureText: !visible,
            autofillHints: const [AutofillHints.password],
            decoration: InputDecoration(
              labelText: 'كلمة المرور',
              prefixIcon: const Icon(Icons.lock_outline),
              suffixIcon: IconButton(
                tooltip: visible ? 'إخفاء كلمة المرور' : 'إظهار كلمة المرور',
                onPressed: () => setState(() => visible = !visible),
                icon: Icon(
                  visible
                      ? Icons.visibility_off_outlined
                      : Icons.visibility_outlined,
                ),
              ),
            ),
            validator: (s) =>
                s == null || s.isEmpty ? 'أدخل كلمة المرور' : null,
            onFieldSubmitted: (_) => login(),
          ),
          if (widget.session.credentials.supported)
            CheckboxListTile(
              key: const Key('rememberLogin'),
              value: remember,
              onChanged: busy
                  ? null
                  : (value) => setState(() => remember = value ?? false),
              title: const Text('تذكّر تسجيل الدخول'),
              controlAffinity: ListTileControlAffinity.leading,
              contentPadding: EdgeInsets.zero,
            ),
          if (error != null) ErrorNotice(error!),
          const SizedBox(height: 24),
          FilledButton.icon(
            key: const Key('loginButton'),
            onPressed: busy ? null : login,
            icon: busy ? const BusyIcon() : const Icon(Icons.login),
            label: Text(busy ? 'جارٍ تسجيل الدخول...' : 'تسجيل الدخول'),
          ),
          const SizedBox(height: 12),
          TextButton.icon(
            key: const Key('changeApiAddress'),
            onPressed: busy ? null : widget.session.changeConnection,
            icon: const Icon(Icons.dns_outlined),
            label: const Text('تغيير عنوان API'),
          ),
        ],
      ),
    ),
  );
}

class AuthFrame extends StatelessWidget {
  const AuthFrame({
    super.key,
    required this.session,
    required this.title,
    required this.subtitle,
    required this.child,
  });
  final AppSession session;
  final String title, subtitle;
  final Widget child;
  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      actions: [
        IconButton(
          tooltip: 'تغيير المظهر',
          onPressed: session.toggleTheme,
          icon: Icon(
            session.dark ? Icons.light_mode_outlined : Icons.dark_mode_outlined,
          ),
        ),
      ],
    ),
    body: SafeArea(
      child: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 440),
            child: Column(
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 24,
                    vertical: 20,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(22),
                  ),
                  child: Image.asset(
                    'assets/logo.png',
                    width: 255,
                    height: 138,
                    fit: BoxFit.contain,
                  ),
                ),
                const SizedBox(height: 30),
                Text(
                  title,
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 8),
                Text(subtitle, textAlign: TextAlign.center),
                const SizedBox(height: 28),
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: child,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key, required this.session});
  final AppSession session;
  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  int page = 0;
  @override
  void initState() {
    super.initState();
    final userId =
        (widget.session.user?['userId'] ?? widget.session.user?['id'] ?? '')
            .toString();
    unawaited(
      MessageBridge.resumeForSession(widget.session.api.baseUrl, userId),
    );
  }

  late bool recovering =
      widget.session.pendingWrite != null || widget.session.pendingCorrupt;
  bool get recoveryVisible {
    if (widget.session.pendingWrite == null && !widget.session.pendingCorrupt) {
      recovering = false;
    }
    return recovering;
  }

  static const titles = [
    'الإحصائيات',
    'قيد بسيط',
    'صرف عملاء',
    'قبض عملاء',
    'كشف كافة الحسابات',
    'كشف حساب واحد',
    'الرسائل وواتساب',
    'تقارير المحطة والحسابات',
  ];
  static const icons = [
    Icons.space_dashboard_outlined,
    Icons.swap_horiz_rounded,
    Icons.north_east_rounded,
    Icons.south_west_rounded,
    Icons.account_tree_outlined,
    Icons.receipt_long_outlined,
    Icons.message_outlined,
    Icons.assessment_outlined,
  ];
  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(
        recoveryVisible &&
                (widget.session.pendingWrite != null ||
                    widget.session.pendingCorrupt)
            ? 'التحقق من العملية المحفوظة'
            : titles[page],
      ),
      actions: [
        IconButton(
          tooltip: 'تغيير المظهر',
          onPressed: widget.session.toggleTheme,
          icon: Icon(
            widget.session.dark
                ? Icons.light_mode_outlined
                : Icons.dark_mode_outlined,
          ),
        ),
      ],
    ),
    drawer: Drawer(
      child: SafeArea(
        child: Column(
          children: [
            Container(
              color: Colors.white,
              padding: const EdgeInsets.all(22),
              child: Image.asset(
                'assets/logo.png',
                width: 240,
                height: 129,
                fit: BoxFit.contain,
              ),
            ),
            ListTile(
              leading: const CircleAvatar(child: Icon(Icons.person_outline)),
              title: Text(widget.session.userName),
              subtitle: const Text('PetroX · نظام المحطة'),
            ),
            const Divider(),
            Expanded(
              child: ListView(
                children: List.generate(
                  titles.length,
                  (i) => ListTile(
                    key: Key('nav$i'),
                    selected: page == i,
                    leading: Icon(icons[i]),
                    title: Text(titles[i]),
                    onTap: () {
                      if (widget.session.financialOperationActive ||
                          widget.session.pendingWrite != null ||
                          widget.session.pendingCorrupt) {
                        Navigator.pop(context);
                        notice(
                          context,
                          'انتظر تأكيد نتيجة العملية المالية قبل تغيير الشاشة.',
                        );
                        return;
                      }
                      setState(() => page = i);
                      Navigator.pop(context);
                    },
                  ),
                ),
              ),
            ),
            ListTile(
              leading: const Icon(Icons.logout_rounded),
              title: const Text('تسجيل الخروج'),
              onTap: () async {
                Navigator.pop(context);
                if (widget.session.financialOperationActive) {
                  notice(
                    context,
                    'تحقّق من نتيجة العملية المالية قبل تسجيل الخروج.',
                  );
                  return;
                }
                if (await confirm(
                      context,
                      'تسجيل الخروج',
                      'هل تريد إنهاء جلسة الدخول؟',
                    ) &&
                    mounted) {
                  await widget.session.signOut();
                }
              },
            ),
            const Padding(
              padding: EdgeInsets.all(16),
              child: Text('PetroX 1.1', style: TextStyle(fontSize: 12)),
            ),
          ],
        ),
      ),
    ),
    body: SafeArea(
      child:
          recoveryVisible &&
              (widget.session.pendingWrite != null ||
                  widget.session.pendingCorrupt)
          ? RecoveryScreen(session: widget.session)
          : switch (page) {
              0 => DashboardScreen(session: widget.session),
              1 => VoucherScreen(
                key: const ValueKey('simple'),
                session: widget.session,
                kind: 'simple',
              ),
              2 => VoucherScreen(
                key: const ValueKey('payment'),
                session: widget.session,
                kind: 'payment',
              ),
              3 => VoucherScreen(
                key: const ValueKey('receipt'),
                session: widget.session,
                kind: 'receipt',
              ),
              4 => StatementScreen(
                key: const ValueKey('accounts'),
                session: widget.session,
                single: false,
              ),
              5 => StatementScreen(
                key: const ValueKey('account'),
                session: widget.session,
                single: true,
              ),
              6 => MessagingScreen(session: widget.session),
              _ => ReportLibrary(api: widget.session.api),
            },
    ),
  );
}
