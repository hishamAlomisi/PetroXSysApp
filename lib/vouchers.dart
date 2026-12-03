import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'api.dart';
import 'widgets.dart';

class VoucherScreen extends StatefulWidget {
  const VoucherScreen({super.key, required this.session, required this.kind});
  final AppSession session;
  final String kind;
  @override
  State<VoucherScreen> createState() => _VoucherScreenState();
}

class _VoucherScreenState extends State<VoucherScreen>
    with SingleTickerProviderStateMixin {
  late final TabController tabs = TabController(length: 2, vsync: this);
  final form = GlobalKey<FormState>();
  final amountFocus = FocusNode();
  String? exactAmount;
  String get amountValue => exactAmount ?? normalizeNumber(amount.text);
  void showAmount(String value) {
    exactAmount = value;
    amount.text = amountFocus.hasFocus
        ? value
        : amountText(value, group: false);
  }

  void changeAmountFocus() {
    if (amountFocus.hasFocus) {
      if (exactAmount != null) amount.text = exactAmount!;
    } else {
      final value = amountValue;
      if (RegExp(r'^\d+(\.\d+)?$').hasMatch(value)) showAmount(value);
    }
  }

  final amount = TextEditingController(),
      notes = TextEditingController(),
      handedBy = TextEditingController();
  Json? from, to, account, fund, currency, editing;
  DateTime date = DateTime.now();
  bool busy = false, listBusy = false, printing = false, uncertain = false;
  String? error, listError;
  List<Json> records = [];
  int page = 1, totalRows = 0;
  final listPeriod = PeriodFilter();
  String? pendingKey, pendingPath, pendingMethod;
  Json? pendingBody;
  String get title => widget.kind == 'simple'
      ? 'قيد بسيط'
      : widget.kind == 'payment'
      ? 'صرف عملاء'
      : 'قبض عملاء';
  String get permissionForm => widget.kind == 'simple'
      ? 'frmSimpleTies'
      : widget.kind == 'payment'
      ? 'frmSpending'
      : 'frmRecivingFound';
  @override
  void initState() {
    super.initState();
    amountFocus.addListener(changeAmountFocus);
    defaults();
    tabs.addListener(() {
      if (tabs.index == 1 && records.isEmpty && !listBusy) loadList();
    });
  }

  @override
  void dispose() {
    tabs.dispose();
    amountFocus.dispose();
    amount.dispose();
    notes.dispose();
    handedBy.dispose();
    super.dispose();
  }

  Future<void> defaults() async {
    try {
      final rows = jsonItems(
        await widget.session.api.request('/lookups/currencies'),
      );
      if (mounted && currency == null && rows.isNotEmpty) {
        setState(
          () => currency = rows.firstWhere(
            (r) => r['isDefault'] == true,
            orElse: () => rows.first,
          ),
        );
      }
    } on ApiFailure catch (_) {}
  }

  void reset() {
    if (busy || uncertain) return;
    setState(() {
      editing = null;
      from = null;
      to = null;
      account = null;
      fund = null;
      date = DateTime.now();
      exactAmount = null;
      amount.clear();
      notes.clear();
      handedBy.clear();
      error = null;
      pendingKey = null;
      pendingBody = null;
    });
  }

  Future<void> chooseDate() async {
    final selected = await showDatePicker(
      context: context,
      initialDate: date,
      firstDate: DateTime(1900),
      lastDate: DateTime(2100),
    );
    if (selected != null && mounted) setState(() => date = selected);
  }

  Future<void> loadList() async {
    if (listBusy) return;
    setState(() {
      listBusy = true;
      listError = null;
    });
    final f = listPeriod;
    final start = f.mode == 'range' ? f.from : f.date;
    final end = f.mode == 'range' ? f.to : f.date;
    try {
      final result = await widget.session.api.request(
        '/vouchers/${widget.kind}?from=${dateText(start)}&to=${dateText(end)}&page=$page&pageSize=30',
      );
      if (mounted) {
        setState(() {
          records = jsonItems(result);
          totalRows = result is Json
              ? ((result['totalCount'] ?? result['totalRows']) as num?)
                        ?.toInt() ??
                    records.length
              : records.length;
        });
      }
    } on ApiFailure catch (e) {
      if (mounted) setState(() => listError = e.message);
    } finally {
      if (mounted) setState(() => listBusy = false);
    }
  }

  Future<void> open(Json row) async {
    if (busy || uncertain) return;
    setState(() => busy = true);
    try {
      final v =
          await widget.session.api.request(
                '/vouchers/${widget.kind}/${row['entryId']}',
              )
              as Json;
      if (mounted) {
        setState(() {
          editing = v;
          date = DateTime.parse(v['date'].toString());
          showAmount((v['amountText'] ?? v['amount']).toString());
          notes.text = (v['notes'] ?? '').toString();
          handedBy.text = (v['handedBy'] ?? '').toString();
          currency = {'id': v['currencyId'], 'name': v['currencyName']};
          from = {
            'id': v['fromAccountId'],
            'accountNumber': '',
            'accountName': v['fromAccountName'],
          };
          to = {
            'id': v['toAccountId'],
            'accountNumber': '',
            'accountName': v['toAccountName'],
          };
          account = {
            'id': v['accountId'],
            'accountNumber': '',
            'accountName': v['accountName'],
          };
          fund = {
            'id': v['fundAccountId'],
            'accountNumber': '',
            'accountName': v['fundAccountName'],
          };
          error = null;
          pendingKey = null;
          pendingBody = null;
          tabs.animateTo(0);
        });
      }
    } on ApiFailure catch (e) {
      if (mounted) notice(context, e.message);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Json payload() => {
    'date': dateText(date),
    'amount': amountValue,
    'currencyId': currency!['id'],
    if (widget.kind == 'simple') ...{
      'fromAccountId': from!['id'],
      'toAccountId': to!['id'],
    } else ...{
      'accountId': account!['id'],
      'fundAccountId': fund!['id'],
    },
    'notes': notes.text.trim(),
    'handedBy': handedBy.text.trim(),
    'confirmDifferentDate': false,
    'confirmCreditLimit': false,
    'confirmDuplicate': false,
    if (editing != null) 'version': editing!['version'],
  };
  Future<void> save() async {
    if (busy) return;
    if (editing?['canEdit'] == false) {
      setState(
        () => error =
            'هذا السند يحتوي تفاصيل إضافية. يمكن عرضه وطباعته؛ عدّله من برنامج المحطة.',
      );
      return;
    }
    if (!uncertain) {
      if (!(form.currentState?.validate() ?? false)) return;
      if (currency == null ||
          (widget.kind == 'simple'
              ? (from == null || to == null)
              : (account == null || fund == null))) {
        setState(() => error = 'اختر الحسابات والعملة المطلوبة.');
        return;
      }
      if (!await confirm(
            context,
            editing == null ? 'تأكيد إضافة $title' : 'تأكيد تعديل $title',
            '${dateText(date)}\n${amountText(amountValue)} ${currency!['name']}\n${widget.kind == 'simple' ? 'من: ${from!['accountName']}\nإلى: ${to!['accountName']}' : 'الحساب: ${account!['accountName']}\nالصندوق: ${fund!['accountName']}'}',
            accept: editing == null ? 'إضافة' : 'حفظ التعديل',
          ) ||
          !mounted) {
        return;
      }
      pendingBody = payload();
      pendingMethod = editing == null ? 'POST' : 'PUT';
      pendingPath =
          '/vouchers/${widget.kind}${editing == null ? '' : '/${editing!['entryId']}'}';
      pendingKey = newRequestKey();
    }
    await executePending();
  }

  Future<void> executePending() async {
    widget.session.setFinancialOperationActive(true);
    setState(() {
      busy = true;
      error = null;
    });
    try {
      for (var attempt = 0; attempt < 3; attempt++) {
        try {
          await widget.session.rememberWrite(
            pendingKey!,
            pendingPath!,
            pendingMethod!,
            pendingBody!,
            summary:
                '$title\n${dateText(date)}\n${amountText(amountValue)} ${currency?['name'] ?? ''}',
          );
          final result = await widget.session.api.request(
            pendingPath!,
            method: pendingMethod!,
            body: pendingBody,
            requestKey: pendingKey,
          );
          if (!mounted) return;
          if (!await clearStored()) return;
          if (!mounted) return;
          setState(() {
            uncertain = false;
            error = null;
            if (pendingMethod == 'DELETE') {
              editing = null;
              exactAmount = null;
              amount.clear();
              notes.clear();
              handedBy.clear();
            } else if (result is Json) {
              editing = result;
            }
            pendingKey = null;
            pendingBody = null;
          });
          notice(
            context,
            pendingMethod == 'DELETE'
                ? 'حُذفت العملية بنجاح.'
                : 'حُفظت العملية بنجاح.',
          );
          await loadList();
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
          if (flag != null && pendingBody![flag] != true) {
            if (await confirm(context, 'تأكيد العملية', e.message) && mounted) {
              pendingBody![flag] = true;
              pendingKey = newRequestKey();
              continue;
            }
            if (!await clearStored()) return;
            setState(() {
              uncertain = false;
              pendingKey = null;
              pendingBody = null;
            });
            return;
          }
          if (!e.uncertain && !await clearStored()) return;
          setState(() {
            error = e.message;
            uncertain = e.uncertain;
            if (!e.uncertain) {
              pendingKey = null;
              pendingBody = null;
            }
          });
          return;
        }
      }
    } finally {
      if (!uncertain) widget.session.setFinancialOperationActive(false);
      if (mounted) setState(() => busy = false);
    }
  }

  Future<bool> clearStored() async {
    try {
      await widget.session.clearPendingWrite();
      return true;
    } on ApiFailure catch (e) {
      if (mounted) {
        setState(() {
          error = e.message;
          uncertain = true;
        });
      }
      return false;
    }
  }

  Future<void> remove() async {
    if (busy || uncertain || editing == null) return;
    if (!await confirm(
          context,
          'حذف $title',
          'هل تريد حذف السند رقم ${editing!['documentNumber']} وكافة تفاصيل قيده؟',
          accept: 'حذف',
        ) ||
        !mounted) {
      return;
    }
    pendingPath = '/vouchers/${widget.kind}/${editing!['entryId']}';
    pendingMethod = 'DELETE';
    pendingBody = {'version': editing!['version'], 'confirmed': true};
    pendingKey = newRequestKey();
    await executePending();
  }

  Future<void> print() async {
    if (editing == null || printing) return;
    setState(() => printing = true);
    await printResponse(
      context,
      widget.session.api,
      '/print/vouchers/${widget.kind}/${editing!['entryId']}',
    );
    if (mounted) setState(() => printing = false);
  }

  @override
  Widget build(BuildContext context) => Column(
    children: [
      TabBar(
        controller: tabs,
        tabs: const [
          Tab(text: 'السند'),
          Tab(text: 'العمليات المسجلة'),
        ],
      ),
      if (busy) const LinearProgressIndicator(minHeight: 2),
      Expanded(
        child: TabBarView(controller: tabs, children: [_editor(), _records()]),
      ),
    ],
  );
  Widget _editor() {
    final enabled = !busy && !uncertain && editing?['canEdit'] != false;
    return SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 700),
          child: Form(
            key: form,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                editing == null
                                    ? 'سند جديد'
                                    : 'سند رقم ${editing!['documentNumber']}',
                                style: Theme.of(context).textTheme.titleLarge,
                              ),
                            ),
                            if (editing != null)
                              TextButton.icon(
                                onPressed: !busy && !uncertain ? reset : null,
                                icon: const Icon(Icons.add),
                                label: const Text('جديد'),
                              ),
                          ],
                        ),
                        const SizedBox(height: 18),
                        OutlinedButton.icon(
                          key: const Key('voucherDate'),
                          onPressed: enabled ? chooseDate : null,
                          icon: const Icon(Icons.date_range),
                          label: Text(dateText(date)),
                        ),
                        const SizedBox(height: 16),
                        if (widget.kind == 'simple') ...[
                          LookupField(
                            key: const Key('fromAccount'),
                            api: widget.session.api,
                            path: '/lookups/accounts?purpose=debit',
                            label: 'من حساب (مدين)',
                            value: from,
                            enabled: enabled,
                            onChanged: (v) => setState(() => from = v),
                          ),
                          const SizedBox(height: 16),
                          LookupField(
                            key: const Key('toAccount'),
                            api: widget.session.api,
                            path: '/lookups/accounts?purpose=credit',
                            label: 'إلى حساب (دائن)',
                            value: to,
                            enabled: enabled,
                            onChanged: (v) => setState(() => to = v),
                          ),
                        ] else ...[
                          LookupField(
                            key: const Key('customerAccount'),
                            api: widget.session.api,
                            path:
                                '/lookups/accounts?purpose=${widget.kind == 'payment' ? 'debit' : 'credit'}',
                            label: 'حساب العميل',
                            value: account,
                            enabled: enabled,
                            onChanged: (v) => setState(() => account = v),
                          ),
                          const SizedBox(height: 16),
                          LookupField(
                            key: const Key('fundAccount'),
                            api: widget.session.api,
                            path: '/lookups/funds',
                            label: 'الصندوق',
                            value: fund,
                            enabled: enabled,
                            onChanged: (v) => setState(() => fund = v),
                          ),
                        ],
                        const SizedBox(height: 16),
                        LookupField(
                          key: const Key('currency'),
                          api: widget.session.api,
                          path: '/lookups/currencies',
                          label: 'العملة',
                          currency: true,
                          value: currency,
                          enabled: enabled,
                          onChanged: (v) => setState(() => currency = v),
                        ),
                        const SizedBox(height: 16),
                        TextFormField(
                          key: const Key('voucherAmount'),
                          controller: amount,
                          focusNode: amountFocus,
                          onChanged: (_) => exactAmount = null,
                          enabled: enabled,
                          keyboardType: const TextInputType.numberWithOptions(
                            decimal: true,
                          ),
                          textDirection: TextDirection.ltr,
                          inputFormatters: [
                            FilteringTextInputFormatter.allow(
                              RegExp(r'[0-9٠-٩۰-۹.,٫٬]'),
                            ),
                          ],
                          decoration: const InputDecoration(
                            labelText: 'المبلغ',
                          ),
                          validator: (s) {
                            final n = double.tryParse(amountValue);
                            return n == null || !n.isFinite || n <= 0
                                ? 'أدخل مبلغاً أكبر من صفر'
                                : null;
                          },
                        ),
                        const SizedBox(height: 16),
                        if (widget.kind != 'simple') ...[
                          TextFormField(
                            key: const Key('handedBy'),
                            controller: handedBy,
                            enabled: enabled,
                            maxLength: 200,
                            decoration: const InputDecoration(
                              labelText: 'مناولة',
                            ),
                          ),
                          const SizedBox(height: 8),
                        ],
                        TextFormField(
                          key: const Key('voucherNotes'),
                          controller: notes,
                          enabled: enabled,
                          maxLines: 3,
                          maxLength: 200,
                          decoration: const InputDecoration(
                            labelText: 'الملاحظات',
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                if (error != null) ErrorNotice(error!),
                const SizedBox(height: 16),
                if (uncertain)
                  FilledButton.icon(
                    key: const Key('retryVoucher'),
                    onPressed: busy ? null : executePending,
                    icon: busy ? const BusyIcon() : const Icon(Icons.refresh),
                    label: const Text('التحقق وإعادة المحاولة لنفس العملية'),
                  )
                else
                  FilledButton.icon(
                    key: const Key('saveVoucher'),
                    onPressed:
                        busy ||
                            editing?['canEdit'] == false ||
                            !widget.session.can(
                              permissionForm,
                              editing == null ? 'btnAdd' : 'btnEdit',
                            )
                        ? null
                        : save,
                    icon: busy
                        ? const BusyIcon()
                        : const Icon(Icons.check_circle_outline),
                    label: Text(
                      busy
                          ? 'جارٍ انتظار تأكيد الحفظ...'
                          : editing == null
                          ? 'إضافة السند'
                          : 'حفظ التعديل',
                    ),
                  ),
                if (editing != null && !uncertain) ...[
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed:
                              busy ||
                                  printing ||
                                  !widget.session.can(
                                    permissionForm,
                                    'buttonX1',
                                  )
                              ? null
                              : print,
                          icon: printing
                              ? const BusyIcon()
                              : const Icon(Icons.print_outlined),
                          label: const Text('طباعة'),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: TextButton.icon(
                          onPressed:
                              busy ||
                                  editing?['canEdit'] == false ||
                                  !widget.session.can(
                                    permissionForm,
                                    'btnDelete',
                                  )
                              ? null
                              : remove,
                          icon: const Icon(Icons.delete_outline),
                          label: const Text('حذف'),
                          style: TextButton.styleFrom(
                            foregroundColor: Theme.of(
                              context,
                            ).colorScheme.error,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _records() => Column(
    children: [
      Padding(
        padding: const EdgeInsets.all(16),
        child: Row(
          children: [
            Expanded(child: Text(listPeriod.caption)),
            IconButton(
              tooltip: 'تحديد الفترة',
              onPressed: () async {
                final result = await showDialog<bool>(
                  context: context,
                  builder: (context) => AlertDialog(
                    title: const Text('فترة السندات'),
                    content: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [PeriodFields(filter: listPeriod)],
                    ),
                    actions: [
                      FilledButton(
                        onPressed: () => Navigator.pop(context, true),
                        child: const Text('عرض'),
                      ),
                    ],
                  ),
                );
                if (result == true && mounted) {
                  page = 1;
                  loadList();
                }
              },
              icon: const Icon(Icons.date_range),
            ),
            IconButton(
              tooltip: 'تحديث',
              onPressed: listBusy ? null : loadList,
              icon: const Icon(Icons.refresh),
            ),
          ],
        ),
      ),
      if (listBusy) const LinearProgressIndicator(minHeight: 2),
      if (listError != null)
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: ErrorNotice(listError!, retry: loadList),
        ),
      Expanded(
        child: records.isEmpty && !listBusy
            ? const Center(child: Text('لا توجد سندات خلال الفترة'))
            : ListView.separated(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                itemCount: records.length,
                separatorBuilder: (_, _) => const SizedBox(height: 10),
                itemBuilder: (context, i) {
                  final r = records[i];
                  return Card(
                    child: ListTile(
                      onTap: () => open(r),
                      title: Text(
                        '${r['documentNumber']} · ${r['accountName'] ?? r['fromAccountName']}',
                      ),
                      subtitle: Text(
                        '${r['date'].toString().split('T').first}\n${r['notes'] ?? ''}',
                      ),
                      isThreeLine: true,
                      trailing: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Text(
                            amountText(r['amount']),
                            style: const TextStyle(fontWeight: FontWeight.bold),
                          ),
                          Text(
                            '${r['currencyName']}',
                            style: const TextStyle(fontSize: 11),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
      ),
      Padding(
        padding: const EdgeInsets.all(12),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            IconButton(
              tooltip: 'السابق',
              onPressed: page > 1 && !listBusy
                  ? () {
                      page--;
                      loadList();
                    }
                  : null,
              icon: const Icon(Icons.chevron_right),
            ),
            Text('صفحة $page'),
            IconButton(
              tooltip: 'التالي',
              onPressed: page * 30 < totalRows && !listBusy
                  ? () {
                      page++;
                      loadList();
                    }
                  : null,
              icon: const Icon(Icons.chevron_left),
            ),
          ],
        ),
      ),
    ],
  );
}

String normalizeNumber(String value) {
  const arabic = '٠١٢٣٤٥٦٧٨٩', persian = '۰۱۲۳۴۵۶۷۸۹';
  var s = value
      .trim()
      .replaceAll(',', '')
      .replaceAll('٬', '')
      .replaceAll('٫', '.');
  for (var i = 0; i < 10; i++) {
    s = s.replaceAll(arabic[i], '$i').replaceAll(persian[i], '$i');
  }
  return s;
}
