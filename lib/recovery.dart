import 'package:flutter/material.dart';
import 'api.dart';
import 'widgets.dart';

class RecoveryScreen extends StatefulWidget {
  const RecoveryScreen({super.key, required this.session});
  final AppSession session;
  @override
  State<RecoveryScreen> createState() => _RecoveryScreenState();
}

class _RecoveryScreenState extends State<RecoveryScreen> {
  bool busy = false;
  Json? status;
  String? error;
  bool rejected = false;
  bool get owner =>
      widget.session.pendingWrite?.userId ==
      number(
        widget.session.user?['userId'] ?? widget.session.user?['id'],
      ).toInt();
  @override
  void initState() {
    super.initState();
    if (owner) check();
  }

  Future<void> check() async {
    if (busy || !owner) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final result =
          await widget.session.api.request(
                '/vouchers/requests/${widget.session.pendingWrite!.key}',
              )
              as Json;
      if (mounted) setState(() => status = result);
    } on ApiFailure catch (e) {
      if (mounted) setState(() => error = e.message);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> resume() async {
    if (busy || !owner) return;
    widget.session.setFinancialOperationActive(true);
    setState(() {
      busy = true;
      error = null;
    });
    try {
      for (var attempt = 0; attempt < 3; attempt++) {
        final saved = widget.session.pendingWrite!;
        try {
          final result = await widget.session.api.request(
            saved.path,
            method: saved.method,
            body: saved.model,
            requestKey: saved.key,
          );
          if (mounted) {
            setState(() => status = {'state': 'completed', 'result': result});
          }
          return;
        } on ApiFailure catch (e) {
          if (!mounted) return;
          final flag = e.code == 4091
              ? 'confirmDifferentDate'
              : e.code == 4092
              ? 'confirmCreditLimit'
              : e.code == 4099
              ? 'confirmDuplicate'
              : null;
          if (flag != null &&
              saved.model[flag] != true &&
              await confirm(context, 'تأكيد الطلب المحفوظ', e.message) &&
              mounted) {
            await widget.session.rememberWrite(
              newRequestKey(),
              saved.path,
              saved.method,
              {...saved.model, flag: true},
              summary: saved.summary,
            );
            continue;
          }
          setState(() {
            error = e.message;
            rejected =
                !e.uncertain && ![4010, 4011, 4012, 4096].contains(e.code);
          });
          return;
        }
      }
    } on ApiFailure catch (e) {
      if (mounted) setState(() => error = e.message);
    } finally {
      widget.session.setFinancialOperationActive(false);
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> acknowledge() async {
    try {
      await widget.session.clearPendingWrite();
    } on ApiFailure catch (e) {
      if (mounted) setState(() => error = e.message);
    }
  }

  @override
  Widget build(BuildContext context) {
    final saved = widget.session.pendingWrite;
    final complete = status?['state'] == 'completed';
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520),
          child: Card(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Icon(
                    complete ? Icons.check_circle_outline : Icons.sync_rounded,
                    size: 54,
                    color: complete
                        ? const Color(0xff00cfa4)
                        : Theme.of(context).colorScheme.primary,
                  ),
                  const SizedBox(height: 18),
                  Text(
                    complete
                        ? 'تأكدت نتيجة العملية'
                        : 'هناك عملية تحتاج إلى التحقق',
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                  const SizedBox(height: 14),
                  if (widget.session.pendingCorrupt) ...[
                    const Text(
                      'الطلب المحفوظ على الجهاز غير مكتمل. راجع سجل العمليات في برنامج المحطة قبل إنشاء سند جديد.',
                    ),
                    const SizedBox(height: 16),
                    OutlinedButton(
                      onPressed: () async {
                        if (await confirm(
                              context,
                              'تأكيد مراجعة السجل',
                              'هل تحققت من سجل العمليات وحددت نتيجة الطلب السابق؟',
                            ) &&
                            mounted) {
                          await acknowledge();
                        }
                      },
                      child: const Text('راجعت سجل العمليات'),
                    ),
                  ] else if (!owner) ...[
                    const Text(
                      'هذا الطلب محفوظ لمستخدم آخر. سجّل الدخول بحساب المستخدم الذي نفّذ الطلب للتحقق من نتيجته.',
                    ),
                    const SizedBox(height: 16),
                    FilledButton(
                      onPressed: widget.session.signOut,
                      child: const Text('تسجيل الدخول بالحساب السابق'),
                    ),
                  ] else ...[
                    Text(saved?.summary ?? '', textAlign: TextAlign.center),
                    const SizedBox(height: 14),
                    Text(
                      complete
                          ? 'نجحت العملية على الخادم. لن تُضاف مرة أخرى.'
                          : status?['state'] == 'pending'
                          ? 'الخادم ما زال يعالج الطلب نفسه. انتظر قليلاً ثم تحقق من النتيجة.'
                          : 'يُحفظ معرّف الطلب وبياناته حتى بعد إغلاق التطبيق. التحقق وإعادة المحاولة يستخدمان الطلب نفسه لمنع تكراره.',
                      textAlign: TextAlign.center,
                    ),
                    if (error != null) ErrorNotice(error!),
                    const SizedBox(height: 18),
                    if (complete)
                      FilledButton(
                        key: const Key('acknowledgeRecovery'),
                        onPressed: busy ? null : acknowledge,
                        child: const Text('تم، العودة إلى التطبيق'),
                      )
                    else ...[
                      OutlinedButton.icon(
                        key: const Key('checkRecovery'),
                        onPressed: busy ? null : check,
                        icon: busy
                            ? const BusyIcon()
                            : const Icon(Icons.search),
                        label: const Text('التحقق من النتيجة'),
                      ),
                      const SizedBox(height: 12),
                      if (status?['state'] == 'not_found')
                        FilledButton.icon(
                          key: const Key('retryRecovery'),
                          onPressed: busy ? null : resume,
                          icon: busy
                              ? const BusyIcon()
                              : const Icon(Icons.sync),
                          label: const Text('إعادة محاولة الطلب نفسه'),
                        ),
                      if (rejected)
                        TextButton(
                          onPressed: () async {
                            if (await confirm(
                                  context,
                                  'إزالة الطلب المرفوض',
                                  'رفض الخادم تنفيذ هذا الطلب. هل تريد إغلاقه ومراجعة البيانات من جديد؟',
                                ) &&
                                mounted) {
                              await acknowledge();
                            }
                          },
                          child: const Text('إغلاق الطلب بعد رفضه'),
                        ),
                    ],
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
