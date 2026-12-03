import 'package:flutter/material.dart';
import 'api.dart';
import 'widgets.dart';

class StatementScreen extends StatefulWidget {
  const StatementScreen({
    super.key,
    required this.session,
    required this.single,
  });
  final AppSession session;
  final bool single;
  @override
  State<StatementScreen> createState() => _StatementScreenState();
}

class _StatementScreenState extends State<StatementScreen> {
  final period = PeriodFilter();
  Json? account, currency, branch, data, lastRequest;
  String reportType = 'balances', side = 'all', currencyMode = 'total';
  String? documentType, error;
  bool hideZero = true,
      hideRevenue = false,
      revenueDetails = false,
      showBalance = true,
      withoutOpening = false,
      invoiceDetails = false,
      busy = false,
      printing = false,
      filters = true;
  int page = 1, generation = 0;
  Json? options;
  @override
  void initState() {
    super.initState();
    period.mode = 'through';
    loadOptions();
  }

  Future<void> loadOptions() async {
    try {
      final value =
          await widget.session.api.request('/reports/options') as Json;
      if (mounted) setState(() => options = value);
    } on ApiFailure catch (e) {
      if (mounted) setState(() => error = e.message);
    }
  }

  @override
  void dispose() {
    generation++;
    super.dispose();
  }

  Json request() => {
    ...period.toJson(),
    if (widget.single) ...{
      'accountId': account!['id'],
      'currencyMode': currencyMode,
      'documentType': documentType,
      'showBalance': showBalance,
      'withoutOpeningBalance': withoutOpening,
      'showInvoiceDetails': invoiceDetails,
    } else ...{
      'reportType': reportType,
      'branchId': branch?['id'],
      'side': side,
      'hideZero': hideZero,
      'hideRevenueExpenses': hideRevenue,
      'showRevenueExpenseDetails': revenueDetails,
    },
    'currencyId': currency?['id'],
    'page': page,
    'pageSize': 50,
  };
  Future<void> load({bool reset = true}) async {
    if (busy) return;
    if (widget.single && account == null) {
      setState(() => error = 'اختر الحساب المطلوب لعرض كشفه.');
      return;
    }
    if (widget.single && currencyMode == 'single' && currency == null) {
      setState(() => error = 'اختر العملة المطلوبة.');
      return;
    }
    if (reset) page = 1;
    final body = request(), id = ++generation;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final result =
          await widget.session.api.request(
                widget.single
                    ? '/reports/account/query'
                    : '/reports/accounts/query',
                method: 'POST',
                body: body,
              )
              as Json;
      if (mounted && id == generation) {
        setState(() {
          data = result;
          lastRequest = body;
          filters = false;
        });
      }
    } on ApiFailure catch (e) {
      if (mounted && id == generation) setState(() => error = e.message);
    } finally {
      if (mounted && id == generation) setState(() => busy = false);
    }
  }

  Future<void> chooseDocument() async {
    try {
      if (options == null) await loadOptions();
      final result = options?['documentTypes'];
      final names = result is List
          ? result
                .map(
                  (e) => e is Json
                      ? (e['name'] ?? e['documentType']).toString()
                      : e.toString(),
                )
                .toList()
          : <String>[];
      if (!mounted) return;
      final chosen = await showDialog<String>(
        context: context,
        builder: (context) => SimpleDialog(
          title: const Text('نوع المستند'),
          children: [
            SimpleDialogOption(
              onPressed: () => Navigator.pop(context, ''),
              child: const Text('كافة المستندات'),
            ),
            ...names.map(
              (n) => SimpleDialogOption(
                onPressed: () => Navigator.pop(context, n),
                child: Text(n),
              ),
            ),
          ],
        ),
      );
      if (chosen != null && mounted) {
        setState(() => documentType = chosen.isEmpty ? null : chosen);
      }
    } on ApiFailure catch (e) {
      if (mounted) notice(context, e.message);
    }
  }

  Future<void> print() async {
    if (busy || printing || lastRequest == null) return;
    setState(() => printing = true);
    await printResponse(
      context,
      widget.session.api,
      widget.single ? '/print/reports/account' : '/print/reports/accounts',
      body: lastRequest,
    );
    if (mounted) setState(() => printing = false);
  }

  @override
  Widget build(BuildContext context) => Column(
    children: [
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Row(
          children: [
            Expanded(
              child: Text(
                period.caption,
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ),
            IconButton(
              tooltip: 'فلترة الكشف',
              onPressed: busy ? null : () => setState(() => filters = !filters),
              icon: const Icon(Icons.tune),
            ),
            IconButton(
              tooltip: 'تحديث',
              onPressed: busy ? null : () => load(reset: false),
              icon: const Icon(Icons.refresh),
            ),
            IconButton(
              key: const Key('printStatement'),
              tooltip: 'طباعة',
              onPressed:
                  data == null ||
                      busy ||
                      printing ||
                      !widget.session.can(
                        'frmAccountsReports',
                        widget.single ? 'btnPrintAll2' : 'btnPrintAll1',
                      )
                  ? null
                  : print,
              icon: printing
                  ? const BusyIcon()
                  : const Icon(Icons.print_outlined),
            ),
          ],
        ),
      ),
      if (busy) const LinearProgressIndicator(minHeight: 2),
      Expanded(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            if (filters) _filters(),
            if (error != null)
              ErrorNotice(error!, retry: () => load(reset: false)),
            if (data != null) ...[
              _table(),
              const SizedBox(height: 12),
              _totals(),
              _paging(),
            ] else if (!busy && !filters)
              const Center(child: Text('حدد الفلترة ثم اضغط عرض الكشف')),
          ],
        ),
      ),
    ],
  );
  Widget _filters() => Card(
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (widget.single) ...[
            LookupField(
              key: const Key('statementAccount'),
              api: widget.session.api,
              path: '/lookups/accounts?purpose=report',
              label: 'الحساب',
              value: account,
              enabled: !busy,
              onChanged: (v) => setState(() => account = v),
            ),
            const SizedBox(height: 16),
          ],
          PeriodFields(filter: period),
          const SizedBox(height: 16),
          if (widget.single) ...[
            DropdownButtonFormField<String>(
              initialValue: currencyMode,
              decoration: const InputDecoration(labelText: 'العملة في الكشف'),
              items: const [
                DropdownMenuItem(value: 'total', child: Text('إجمالي العملات')),
                DropdownMenuItem(value: 'all', child: Text('كل العملات')),
                DropdownMenuItem(value: 'single', child: Text('عملة واحدة')),
              ],
              onChanged: busy ? null : (s) => setState(() => currencyMode = s!),
            ),
            const SizedBox(height: 16),
            if (currencyMode == 'single') ...[
              _currency(),
              const SizedBox(height: 16),
            ],
            OutlinedButton.icon(
              onPressed: busy ? null : chooseDocument,
              icon: const Icon(Icons.description_outlined),
              label: Text(documentType ?? 'كافة أنواع المستندات'),
            ),
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('عرض الرصيد'),
              value: showBalance,
              onChanged: busy ? null : (v) => setState(() => showBalance = v!),
            ),
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('بدون رصيد افتتاحي'),
              value: withoutOpening,
              onChanged: busy
                  ? null
                  : (v) => setState(() => withoutOpening = v!),
            ),
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('إظهار تفاصيل الفواتير'),
              value: invoiceDetails,
              onChanged: busy
                  ? null
                  : (v) => setState(() => invoiceDetails = v!),
            ),
          ] else ...[
            DropdownButtonFormField<String>(
              initialValue: reportType,
              decoration: const InputDecoration(labelText: 'نوع الكشف'),
              items: const [
                DropdownMenuItem(value: 'balances', child: Text('كشف الأرصدة')),
                DropdownMenuItem(
                  value: 'totals',
                  child: Text('كشف الإجماليات'),
                ),
                DropdownMenuItem(
                  value: 'converted',
                  child: Text('كشف بالعملة المحددة'),
                ),
              ],
              onChanged: busy ? null : (s) => setState(() => reportType = s!),
            ),
            const SizedBox(height: 16),
            _currency(),
            const SizedBox(height: 8),
            TextButton(
              onPressed: busy || currency == null
                  ? null
                  : () => setState(() => currency = null),
              child: const Text('كافة العملات'),
            ),
            const SizedBox(height: 8),
            if (options?['branchFilteringSupported'] == true) ...[
              DropdownButtonFormField<int>(
                initialValue: branch?['id'] as int?,
                decoration: const InputDecoration(labelText: 'الفرع'),
                items: [
                  const DropdownMenuItem<int>(
                    value: null,
                    child: Text('كافة الفروع'),
                  ),
                  ...jsonItems(options?['branches']).map(
                    (b) => DropdownMenuItem<int>(
                      value: (b['id'] as num).toInt(),
                      child: Text('${b['name']}'),
                    ),
                  ),
                ],
                onChanged: busy
                    ? null
                    : (v) =>
                          setState(() => branch = v == null ? null : {'id': v}),
              ),
              const SizedBox(height: 16),
            ],
            DropdownButtonFormField<String>(
              initialValue: side,
              decoration: const InputDecoration(labelText: 'نوع الرصيد'),
              items: const [
                DropdownMenuItem(value: 'all', child: Text('كل الحسابات')),
                DropdownMenuItem(
                  value: 'debit',
                  child: Text('الحسابات المدينة'),
                ),
                DropdownMenuItem(
                  value: 'credit',
                  child: Text('الحسابات الدائنة'),
                ),
              ],
              onChanged: busy ? null : (s) => setState(() => side = s!),
            ),
            const SizedBox(height: 8),
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('إخفاء الأرصدة الصفرية'),
              value: hideZero,
              onChanged: busy ? null : (v) => setState(() => hideZero = v!),
            ),
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('إخفاء الإيرادات والمصروفات'),
              value: hideRevenue,
              onChanged: busy ? null : (v) => setState(() => hideRevenue = v!),
            ),
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('إظهار تفاصيل الإيرادات والمصروفات'),
              value: revenueDetails,
              onChanged: busy
                  ? null
                  : (v) => setState(() => revenueDetails = v!),
            ),
          ],
          const SizedBox(height: 12),
          FilledButton.icon(
            key: const Key('loadStatement'),
            onPressed: busy ? null : () => load(),
            icon: busy ? const BusyIcon() : const Icon(Icons.search_rounded),
            label: Text(busy ? 'جارٍ تجهيز الكشف...' : 'عرض الكشف'),
          ),
        ],
      ),
    ),
  );
  Widget _currency() => LookupField(
    key: const Key('statementCurrency'),
    api: widget.session.api,
    path: '/lookups/currencies',
    label: 'العملة',
    currency: true,
    value: currency,
    enabled: !busy,
    onChanged: (v) => setState(() => currency = v),
  );
  Widget _table() {
    final columns = jsonItems(
          data!['columns'],
        ).where((c) => c['hidden'] != true).toList(),
        rows = jsonItems(data!['rows']);
    return Card(
      key: const Key('statementTable'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.all(16),
            child: Text(
              '${data!['title'] ?? 'كشف الحساب'}',
              style: Theme.of(context).textTheme.titleMedium,
            ),
          ),
          if (rows.isEmpty)
            const Padding(
              padding: EdgeInsets.all(24),
              child: Text(
                'لا توجد بيانات مطابقة للفلترة',
                textAlign: TextAlign.center,
              ),
            )
          else
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: DataTable(
                border: TableBorder(
                  verticalInside: BorderSide(
                    color: Theme.of(context).colorScheme.onSurface.withValues(
                      alpha: Theme.of(context).brightness == Brightness.dark
                          ? .24
                          : .2,
                    ),
                  ),
                ),
                headingRowColor: WidgetStatePropertyAll(
                  Theme.of(context).colorScheme.primary.withValues(alpha: .1),
                ),
                columnSpacing: 22,
                dataRowMinHeight: 46,
                dataRowMaxHeight: 84,
                columns: columns
                    .map(
                      (c) => DataColumn(
                        headingRowAlignment: _centerStatementColumn(c)
                            ? MainAxisAlignment.center
                            : MainAxisAlignment.start,
                        label: Text(
                          '${c['title']}',
                          textAlign: _centerStatementColumn(c)
                              ? TextAlign.center
                              : TextAlign.right,
                          style: const TextStyle(fontWeight: FontWeight.bold),
                        ),
                      ),
                    )
                    .toList(),
                rows: rows
                    .map(
                      (r) => DataRow(
                        cells: columns.map((c) {
                          final value = r[c['key']];
                          final centered = _centerStatementColumn(c);
                          return DataCell(
                            Align(
                              alignment: centered
                                  ? Alignment.center
                                  : Alignment.centerRight,
                              child: ConstrainedBox(
                                constraints: const BoxConstraints(
                                  maxWidth: 240,
                                ),
                                child: Text(
                                  [
                                        'debit',
                                        'credit',
                                        'balance',
                                        'mcDebit',
                                        'mcCredit',
                                      ].contains(c['key'])
                                      ? amountText(value)
                                      : value?.toString() ?? '',
                                  maxLines: 3,
                                  overflow: TextOverflow.ellipsis,
                                  textAlign: centered
                                      ? TextAlign.center
                                      : TextAlign.right,
                                  textDirection:
                                      value is num ||
                                          c['key'] == 'date' ||
                                          c['key'] == 'documentNumber' ||
                                          c['key'] == 'accountNumber'
                                      ? TextDirection.ltr
                                      : TextDirection.rtl,
                                ),
                              ),
                            ),
                          );
                        }).toList(),
                      ),
                    )
                    .toList(),
              ),
            ),
        ],
      ),
    );
  }

  bool _centerStatementColumn(Json column) => const {
    'debit',
    'credit',
    'mcDebit',
    'mcCredit',
    'balance',
    'currency',
    'sourceCurrency',
    'date',
    'documentNumber',
    'accountNumber',
    'entryId',
  }.contains(column['key']);

  Widget _totals() {
    final totals = jsonItems(data!['totals']);
    if (totals.isEmpty) return const SizedBox.shrink();
    return SectionCard(
      title: 'الإجماليات',
      icon: Icons.calculate_outlined,
      child: Column(
        children: totals
            .map(
              (t) => Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      '${t['currencyName'] ?? ''}',
                      style: const TextStyle(fontWeight: FontWeight.bold),
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 20,
                      runSpacing: 8,
                      children: [
                        Text('مدين: ${amountText(t['debit'])}'),
                        Text('دائن: ${amountText(t['credit'])}'),
                        Text('الرصيد: ${amountText(t['balance'])}'),
                        if (t['mcDebit'] != null)
                          Text('المقابل مدين: ${amountText(t['mcDebit'])}'),
                        if (t['mcCredit'] != null)
                          Text('المقابل دائن: ${amountText(t['mcCredit'])}'),
                      ],
                    ),
                  ],
                ),
              ),
            )
            .toList(),
      ),
    );
  }

  Widget _paging() {
    final total = (data!['totalRows'] as num?)?.toInt() ?? 0;
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        IconButton(
          tooltip: 'السابق',
          onPressed: page > 1 && !busy
              ? () {
                  page--;
                  load(reset: false);
                }
              : null,
          icon: const Icon(Icons.chevron_right),
        ),
        Text('صفحة $page · $total سجل'),
        IconButton(
          tooltip: 'التالي',
          onPressed: page * 50 < total && !busy
              ? () {
                  page++;
                  load(reset: false);
                }
              : null,
          icon: const Icon(Icons.chevron_left),
        ),
      ],
    );
  }
}
