import 'package:flutter/material.dart';
import 'api.dart';
import 'widgets.dart';

List<Json> _rows(dynamic list) =>
    (list as List? ?? const []).whereType<Json>().toList();
String _route(Json op) => (op['route'] as String).replaceFirst('/api/v1', '');
String _label(Json item) =>
    (item['accountName'] ??
            item['name'] ??
            item['label'] ??
            item['title'] ??
            item['id'])
        .toString();
bool _periodEnd(Json screen) => [
  'accounting:account-closure',
  'accounting:exchange-revaluation',
].contains(screen['id']);

class ReportLibrary extends StatefulWidget {
  const ReportLibrary({super.key, required this.api});
  final ApiClient api;
  @override
  State<ReportLibrary> createState() => _ReportLibraryState();
}

class _ReportLibraryState extends State<ReportLibrary> {
  late Future<List<Json>> screens = load();
  Future<List<Json>> load() async {
    final available = _rows(await widget.api.request('/backend/screens'));
    final closure = available
        .where((s) => s['id'] == 'accounting:account-closure')
        .firstOrNull;
    final printing = available
        .where((s) => s['id'] == 'document-print:account-closure')
        .firstOrNull;
    if (closure != null && printing != null) {
      closure['operations'] = [
        ..._rows(closure['operations']),
        ..._rows(printing['operations']),
      ];
    }
    return available
        .where(
          (s) =>
              (s['id'].toString().startsWith('report-') || _periodEnd(s)) &&
              _rows(
                s['operations'],
              ).any((o) => o['kind'] == 'report' || o['kind'] == 'preview'),
        )
        .toList();
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<List<Json>>(
    future: screens,
    builder: (context, snapshot) {
      if (snapshot.hasError) {
        return Center(
          child: TextButton(
            onPressed: () => setState(() => screens = load()),
            child: Text('${snapshot.error} — إعادة المحاولة'),
          ),
        );
      }
      if (!snapshot.hasData) {
        return const Center(child: CircularProgressIndicator());
      }
      final list = snapshot.data!;
      if (list.isEmpty) {
        return const Center(child: Text('لا توجد تقارير متاحة.'));
      }
      return ListView(
        children: [
          for (final s in list)
            ListTile(
              title: Text(s['title']),
              leading: const Icon(Icons.assessment_outlined),
              onTap: () => Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => MobileReport(api: widget.api, screen: s),
                ),
              ),
            ),
        ],
      );
    },
  );
}

class MobileReport extends StatefulWidget {
  const MobileReport({super.key, required this.api, required this.screen});
  final ApiClient api;
  final Json screen;
  @override
  State<MobileReport> createState() => _MobileReportState();
}

class _MobileReportState extends State<MobileReport> {
  late final ops = _rows(widget.screen['operations']);
  late final query = ops.firstWhere(
    (o) => ['report', 'preview'].contains(o['kind']),
  );
  late final fields = _rows(query['fields']);
  final period = PeriodFilter()..mode = 'through';
  final values = <String, dynamic>{};
  final refs = <String, List<Json>>{};
  Json? result, applied;
  int page = 1;
  final selected = <int>{};
  bool busy = false;
  String? error;
  bool get dated => fields.any((f) => f['name'] == 'dateMode');
  String get keyName => widget.screen['id'];
  bool get closure => keyName == 'accounting:account-closure';
  bool get exchange => keyName == 'accounting:exchange-revaluation';
  bool get differences => keyName == 'report-currency-differences';
  bool get trial => keyName == 'report-trial-balance';
  Json? scope;
  int branch = 0;
  bool get scoped => closure || exchange || differences || trial;
  List<Json> get branches => _rows(scope?['branches']);
  List<Json> get scopeAccounts {
    final all = _rows(scope?['accounts']);
    if (branch == 0) return all;
    final membership = scope?['memberships']?['$branch'] as List? ?? [];
    return all
        .where(
          (a) => closure
              ? membership.contains(a['id'])
              : differences
              ? (a['branchIds'] as List).contains(branch)
              : a['branchId'] == branch,
        )
        .toList();
  }

  Future<void> loadScope() async {
    try {
      final data =
          await widget.api.request(
                closure || exchange
                    ? '/accounting/period-end/${closure ? "closure" : "exchange"}/options'
                    : '/backend/reports/${trial ? "trial-balance" : "currency-differences"}/accounts',
              )
              as Json;
      if (closure) {
        final tree = _rows(
          await widget.api.request('/backend/references/account-tree'),
        ).where((a) => a['isLeaf'] == true).toList();
        data['accounts'] = tree;
        refs['closingAccountId'] = tree
            .where((a) => a['accountName'] == 'حساب الأرباح والخسائر')
            .toList();
        values['closingAccountId'] =
            refs['closingAccountId']!.firstOrNull?['id'];
      }
      if (trial) {
        data['accounts'] = _rows(
          data['accounts'],
        ).where((a) => a['isLeaf'] == true).toList();
      }
      if (!mounted) return;
      setState(() {
        scope = data;
        final current = branches.where((b) => b['current'] == true).firstOrNull;
        selectBranch(
          exchange || closure && current?['head'] != true
              ? (current?['id'] ?? branches.firstOrNull?['id'] ?? 0)
              : (data['scope'] ?? 0),
        );
        error = null;
      });
    } catch (e) {
      if (mounted) setState(() => error = e.toString());
    }
  }

  void selectBranch(int id) {
    branch = id;
    result = null;
    applied = null;
    selected.clear();
    page = 1;
    if (exchange) {
      values['branchId'] = id;
      values['differenceAccountId'] =
          branches
              .where((b) => b['id'] == id)
              .firstOrNull?['differenceAccountId'] ??
          0;
      values['accountIds'] = <int>[];
    } else {
      final options = scopeAccounts
          .where((a) => !closure || a['id'] != values['closingAccountId'])
          .toList();
      refs['accountIds'] = options;
      values['accountIds'] = options
          .where(
            (a) =>
                !closure || RegExp(r'^[34]').hasMatch(a['accountNumber'] ?? ''),
          )
          .map((a) => a['id'])
          .toList();
      if (differences) {
        values['permissionGroupId'] = id;
        values['onlySelectedAccounts'] = true;
      }
    }
  }

  Widget branchField() {
    final allowAll =
        trial ||
        differences && scope?['scope'] == 0 ||
        closure &&
            branches.any((b) => b['head'] == true && b['current'] == true);
    return DropdownButtonFormField<int>(
      key: ValueKey(branch),
      initialValue: branch,
      decoration: const InputDecoration(labelText: 'الفرع'),
      isExpanded: true,
      items: [
        if (allowAll)
          const DropdownMenuItem(value: 0, child: Text('كافة الفروع')),
        for (final b in branches)
          DropdownMenuItem(value: b['id'] as int, child: Text(_label(b))),
      ],
      onChanged: busy
          ? null
          : (v) {
              if (v != null) setState(() => selectBranch(v));
            },
    );
  }

  String family(Json f) {
    if (scoped && ['accountIds', 'closingAccountId'].contains(f['name'])) {
      return f['name'];
    }
    final k = f['lookup']?.toString();
    final family = k != null && k.isNotEmpty
        ? k
        : _rows(f['fields']).firstOrNull?['lookup'] ?? 'accounts';
    return family == 'times' ? 'work-times' : family;
  }

  @override
  void initState() {
    super.initState();
    for (final f in fields) {
      final n = f['name'] as String;
      if (f['type'] == 'choice' && _rows(f['choices']).isNotEmpty) {
        values[n] = _rows(f['choices']).first['value'];
      }
      if (f['type'] == 'boolean') {
        values[n] = ['hideZero', 'includeUnassigned'].contains(n);
      }
      if (n == 'year') values[n] = DateTime.now().year;
      if (f['type'] == 'date' && (!dated || n == 'date')) {
        values[n] = dateText(DateTime.now());
      }
    }
    if (scoped) loadScope();
    if (differences) values['showBalanceDetails'] = true;
  }

  Future<void> pickList(Json f) async {
    try {
      final multi = ['array', 'ids'].contains(f['type']);
      final path = family(f);
      final all = refs[path] ??=
          _rows(await widget.api.request('/backend/references/$path'))
              .map(
                (r) => <String, dynamic>{
                  for (final e in r.entries)
                    e.key[0].toLowerCase() + e.key.substring(1): e.value,
                },
              )
              .toList();
      if (!mounted) return;
      final ids = multi
          ? Set<int>.from(values[f['name']] ?? [])
          : <int>{if (values[f['name']] is int) values[f['name']]};
      String term = '';
      final picked = await showDialog<Set<int>>(
        context: context,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, redraw) {
            final filtered = all
                .where(
                  (a) =>
                      ('${_label(a)} ${a['accountNumber'] ?? a['number'] ?? ''}')
                          .contains(term),
                )
                .toList();
            return AlertDialog(
              title: Text(f['label']),
              content: SizedBox(
                width: 360,
                height: 380,
                child: Column(
                  children: [
                    TextField(
                      decoration: const InputDecoration(labelText: 'بحث'),
                      onChanged: (s) => redraw(() => term = s),
                    ),
                    Expanded(
                      child: ListView.builder(
                        itemCount: filtered.length,
                        itemBuilder: (_, i) {
                          final a = filtered[i], id = (a['id'] as num).toInt();
                          return CheckboxListTile(
                            title: Text(_label(a)),
                            value: ids.contains(id),
                            onChanged: (yes) {
                              if (!multi) {
                                Navigator.pop(ctx, {id});
                                return;
                              }
                              redraw(
                                () =>
                                    yes == true ? ids.add(id) : ids.remove(id),
                              );
                            },
                          );
                        },
                      ),
                    ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx, <int>{}),
                  child: const Text('مسح'),
                ),
                if (multi)
                  FilledButton(
                    onPressed: () => Navigator.pop(ctx, ids),
                    child: const Text('اعتماد'),
                  ),
              ],
            );
          },
        ),
      );
      if (mounted && picked != null) {
        setState(() {
          values[f['name']] = multi ? picked.toList() : picked.firstOrNull;
        });
      }
    } catch (e) {
      if (mounted) setState(() => error = e.toString());
    }
  }

  Widget input(Json f) {
    final n = f['name'] as String,
        type = f['type'],
        label = f['label'].toString();
    if (['page', 'pageSize', 'version', 'dateMode', 'rowIndexes'].contains(n) ||
        n.startsWith('confirm') ||
        dated && ['from', 'to', 'date'].contains(n)) {
      return const SizedBox.shrink();
    }
    if (exchange && ['accountIds', 'differenceAccountId'].contains(n) ||
        differences &&
            ['permissionGroupId', 'accountId', 'currencyId'].contains(n) ||
        (exchange || closure) && ['notes', 'lockPeriod'].contains(n)) {
      return const SizedBox.shrink();
    }
    final choices = _rows(f['choices']);
    if (choices.isNotEmpty) {
      return DropdownButtonFormField<String>(
        initialValue: values[n]?.toString(),
        isExpanded: true,
        decoration: InputDecoration(labelText: label),
        items: [
          for (final c in choices)
            DropdownMenuItem(
              value: c['value'].toString(),
              child: Text(c['label']),
            ),
        ],
        onChanged: (v) => setState(() => values[n] = v),
      );
    }
    if (type == 'boolean') {
      return CheckboxListTile(
        title: Text(label),
        value: values[n] == true,
        onChanged: (v) => setState(() => values[n] = v),
      );
    }
    if (type == 'id' || type == 'ids' || type == 'array') {
      final ids = values[n] is List
          ? values[n] as List
          : [if (values[n] != null) values[n]];
      final names = (refs[family(f)] ?? <Json>[])
          .where((a) => ids.contains(a['id']))
          .map(_label)
          .toSet();
      return ListTile(
        title: Text(label),
        subtitle: Text(
          ids.isEmpty
              ? 'اختر'
              : ids.length > 1
              ? '${ids.length} محدد'
              : names.firstOrNull ?? '',
        ),
        trailing: const Icon(Icons.arrow_drop_down),
        onTap: () => pickList(f),
      );
    }
    if (type == 'date') {
      return ListTile(
        title: Text(label),
        subtitle: Text(values[n] ?? ''),
        onTap: () async {
          final d = await showDatePicker(
            context: context,
            initialDate: DateTime.tryParse(values[n] ?? '') ?? DateTime.now(),
            firstDate: DateTime(1900),
            lastDate: DateTime(2100),
          );
          if (d != null && mounted) setState(() => values[n] = dateText(d));
        },
      );
    }
    return TextFormField(
      initialValue: values[n]?.toString(),
      keyboardType: type == 'integer'
          ? TextInputType.number
          : TextInputType.text,
      decoration: InputDecoration(labelText: label),
      onChanged: (v) => values[n] = type == 'integer' ? int.tryParse(v) : v,
    );
  }

  Future<void> run(int next, {bool repeat = false}) async {
    if (busy) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final filter = repeat
          ? Map<String, dynamic>.from(applied!)
          : <String, dynamic>{...values, if (dated) ...period.toJson()};
      if (trial && !repeat) {
        if ((filter['accountIds'] as List?)?.isEmpty != false) {
          throw const FormatException('حدد حساباً واحداً على الأقل.');
        }
        if (branch == 0 &&
            (filter['accountIds'] as List).length == scopeAccounts.length) {
          filter['accountIds'] = <int>[];
        }
      }
      filter.removeWhere((k, v) => v == null || v == '');
      for (final n in ['level', 'reportKind']) {
        if (filter[n] != null) filter[n] = int.parse(filter[n].toString());
      }
      final response = await widget.api.request(
        _route(query),
        method: 'POST',
        body: {
          ...filter,
          if (query['kind'] == 'report') ...{'page': next, 'pageSize': 50},
        },
      );
      if (mounted) {
        setState(() {
          result = response as Json;
          applied = filter;
          page = next;
          if (!repeat) selected.clear();
        });
      }
    } catch (e) {
      if (mounted) setState(() => error = e.toString());
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final rows = _rows(result?['rows']);
    final declared = _rows(
      result?['columns'],
    ).where((c) => c['hidden'] != true).toList();
    final cols = declared.isNotEmpty
        ? declared
        : [
            for (final k in (rows.firstOrNull ?? {}).keys.where(
              (k) => !['version', 'rowTone', 'rowKind', 'loss'].contains(k),
            ))
              {
                'key': k,
                'title':
                    const {
                      'accountId': 'معرف الحساب',
                      'accountName': 'الحساب',
                      'currencyId': 'معرف العملة',
                      'amount': 'المبلغ',
                      'mcAmount': 'المقابل',
                      'foreignAmount': 'المبلغ',
                      'historicalAmount': 'المقابل التاريخي',
                      'currentAmount': 'المقابل الحالي',
                      'difference': 'الفارق',
                    }[k] ??
                    k,
              },
          ];
    return Scaffold(
      appBar: AppBar(title: Text(widget.screen['title'])),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(12),
          children: [
            if (scoped && scope != null && branches.isNotEmpty) branchField(),
            if (scoped && scope == null && error != null)
              TextButton(
                onPressed: loadScope,
                child: const Text('إعادة تحميل الفروع'),
              ),
            if (dated) PeriodFields(filter: period),
            for (final f in fields) input(f),
            if (differences)
              CheckboxListTile(
                title: const Text('مع رصيد تفصيلي'),
                value: values['showBalanceDetails'] == true,
                onChanged: busy
                    ? null
                    : (value) => setState(() {
                        values['showBalanceDetails'] = value == true;
                        result = null;
                        applied = null;
                        selected.clear();
                      }),
              ),
            FilledButton(
              onPressed: busy || scoped && scope == null ? null : () => run(1),
              child: const Text('عرض'),
            ),
            if (busy) const LinearProgressIndicator(),
            if (error != null) ErrorNotice(error!),
            if (result != null) ...[
              if (rows.isEmpty)
                const Text('لا توجد سجلات ضمن الخيارات المحددة.'),
              if (rows.isNotEmpty && cols.isNotEmpty)
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: DataTable(
                    columns: [
                      for (final c in cols)
                        DataColumn(label: Text(c['title'].toString())),
                    ],
                    rows: [
                      for (final (i, r) in rows.indexed)
                        DataRow(
                          selected: selected.contains((page - 1) * 50 + i),
                          onSelectChanged: (v) => setState(
                            () => v == true
                                ? selected.add((page - 1) * 50 + i)
                                : selected.remove((page - 1) * 50 + i),
                          ),
                          cells: [
                            for (final c in cols)
                              DataCell(
                                Text(
                                  c['valueType'] == 'decimal'
                                      ? amountText(r[c['key']])
                                      : '${r[c['key']] ?? ''}',
                                ),
                              ),
                          ],
                        ),
                    ],
                  ),
                ),
              Wrap(
                alignment: WrapAlignment.center,
                children: [
                  if (page > 1)
                    TextButton(
                      onPressed: busy
                          ? null
                          : () => run(page - 1, repeat: true),
                      child: const Text('السابق'),
                    ),
                  if (page * 50 < (result?['totalRows'] ?? 0))
                    TextButton(
                      onPressed: busy
                          ? null
                          : () => run(page + 1, repeat: true),
                      child: const Text('التالي'),
                    ),
                  for (final op in ops.where((o) => o['kind'] == 'pdf'))
                    TextButton(
                      onPressed:
                          busy ||
                              op['id'].toString().contains('selected') &&
                                  selected.isEmpty
                          ? null
                          : () => printResponse(
                              context,
                              widget.api,
                              _route(op),
                              body: {
                                ...applied!,
                                if (closure)
                                  'expectedVersion': result?['version'],
                                if (closure &&
                                    op['id'].toString().contains('selected'))
                                  'selectedRowIndexes': selected.toList()
                                    ..sort(),
                                if (op['id'] == 'pdf-selected')
                                  'rowIndexes': selected.toList()..sort(),
                              },
                            ),
                      child: Text(op['title']),
                    ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}
