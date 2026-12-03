import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:printing/printing.dart';
import 'api.dart';
import 'display_numbers.dart';
export 'display_numbers.dart' show amountText;

String dateText(DateTime date) => DateFormat('yyyy-MM-dd', 'en').format(date);

class BusyIcon extends StatelessWidget {
  const BusyIcon({super.key});
  @override
  Widget build(BuildContext context) => const SizedBox(
    width: 20,
    height: 20,
    child: CircularProgressIndicator(strokeWidth: 2),
  );
}

class ErrorNotice extends StatelessWidget {
  const ErrorNotice(this.message, {super.key, this.retry});
  final String message;
  final VoidCallback? retry;
  @override
  Widget build(BuildContext context) => Container(
    margin: const EdgeInsets.symmetric(vertical: 14),
    padding: const EdgeInsets.all(14),
    decoration: BoxDecoration(
      color: Theme.of(context).colorScheme.errorContainer,
      borderRadius: BorderRadius.circular(12),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(
              Icons.info_outline,
              color: Theme.of(context).colorScheme.onErrorContainer,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                message,
                style: TextStyle(
                  color: Theme.of(context).colorScheme.onErrorContainer,
                ),
              ),
            ),
          ],
        ),
        if (retry != null)
          TextButton.icon(
            onPressed: retry,
            icon: const Icon(Icons.refresh),
            label: const Text('إعادة المحاولة'),
          ),
      ],
    ),
  );
}

Future<bool> confirm(
  BuildContext context,
  String title,
  String text, {
  String accept = 'تأكيد',
}) async =>
    await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: Text(text),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('إلغاء'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(accept),
          ),
        ],
      ),
    ) ??
    false;
void notice(BuildContext context, String text) =>
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(text), behavior: SnackBarBehavior.floating),
    );

class SectionCard extends StatelessWidget {
  const SectionCard({
    super.key,
    required this.title,
    required this.icon,
    required this.child,
    this.action,
  });
  final String title;
  final IconData icon;
  final Widget child;
  final Widget? action;
  @override
  Widget build(BuildContext context) => Card(
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(
                icon,
                color: Theme.of(context).colorScheme.primary,
                size: 21,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  title,
                  style: Theme.of(context).textTheme.titleMedium,
                ),
              ),
              ?action,
            ],
          ),
          const SizedBox(height: 16),
          child,
        ],
      ),
    ),
  );
}

class LookupField extends StatefulWidget {
  const LookupField({
    super.key,
    required this.api,
    required this.path,
    required this.label,
    required this.onChanged,
    this.value,
    this.enabled = true,
    this.currency = false,
  });
  final ApiClient api;
  final String path, label;
  final Json? value;
  final bool enabled, currency;
  final ValueChanged<Json?> onChanged;
  @override
  State<LookupField> createState() => _LookupFieldState();
}

class _LookupFieldState extends State<LookupField> {
  String text(Json v) => widget.currency
      ? '${v['name']}'
      : '${v['accountNumber']} · ${v['accountName']}';
  Future<void> pick() async {
    final result = await showDialog<Json>(
      context: context,
      builder: (context) => _LookupDialog(
        api: widget.api,
        path: widget.path,
        label: widget.label,
        currency: widget.currency,
      ),
    );
    if (result != null && mounted) widget.onChanged(result);
  }

  @override
  Widget build(BuildContext context) => InkWell(
    onTap: widget.enabled ? pick : null,
    borderRadius: BorderRadius.circular(12),
    child: InputDecorator(
      decoration: InputDecoration(
        labelText: widget.label,
        floatingLabelBehavior: FloatingLabelBehavior.always,
        enabled: widget.enabled,
        suffixIcon: const Icon(Icons.search_rounded),
      ),
      isEmpty: widget.value == null,
      child: Text(
        widget.value == null ? 'اختر ${widget.label}' : text(widget.value!),
        textAlign: TextAlign.start,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
      ),
    ),
  );
}

class _LookupDialog extends StatefulWidget {
  const _LookupDialog({
    required this.api,
    required this.path,
    required this.label,
    required this.currency,
  });
  final ApiClient api;
  final String path, label;
  final bool currency;
  @override
  State<_LookupDialog> createState() => _LookupDialogState();
}

class _LookupDialogState extends State<_LookupDialog> {
  List<Json>? items;
  String? error;
  String search = '';
  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    setState(() => error = null);
    try {
      final result = jsonItems(await widget.api.request(widget.path));
      if (mounted) setState(() => items = result);
    } on ApiFailure catch (e) {
      if (mounted) setState(() => error = e.message);
    }
  }

  @override
  Widget build(BuildContext context) {
    final visible =
        items
            ?.where(
              (item) => item.values
                  .join(' ')
                  .toLowerCase()
                  .contains(search.toLowerCase()),
            )
            .toList() ??
        [];
    return Dialog(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560, maxHeight: 620),
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      widget.label,
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                  ),
                  IconButton(
                    tooltip: 'إغلاق',
                    onPressed: () => Navigator.pop(context),
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              TextField(
                autofocus: true,
                onChanged: (s) => setState(() => search = s),
                decoration: const InputDecoration(
                  hintText: 'ابحث بالاسم أو رقم الحساب',
                  prefixIcon: Icon(Icons.search),
                ),
              ),
              const SizedBox(height: 12),
              if (error != null)
                ErrorNotice(error!, retry: load)
              else if (items == null)
                const Expanded(
                  child: Center(child: CircularProgressIndicator()),
                )
              else
                Expanded(
                  child: visible.isEmpty
                      ? const Center(child: Text('لا توجد نتائج'))
                      : ListView.separated(
                          itemCount: visible.length,
                          separatorBuilder: (_, _) => const Divider(height: 1),
                          itemBuilder: (context, i) {
                            final item = visible[i];
                            return ListTile(
                              title: Text(
                                widget.currency
                                    ? '${item['name']}'
                                    : '${item['accountName']}',
                              ),
                              subtitle: Text(
                                widget.currency
                                    ? 'سعر الصرف: ${amountText(item['exchangePrice'])}'
                                    : '${item['accountNumber']}',
                              ),
                              onTap: () => Navigator.pop(context, item),
                            );
                          },
                        ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class PeriodFilter {
  String mode = 'day';
  DateTime date = DateTime.now(), from = DateTime.now(), to = DateTime.now();
  Json toJson() => {
    'dateMode': mode,
    'date': dateText(date),
    if (mode == 'range') 'from': dateText(from),
    if (mode == 'range') 'to': dateText(to),
  };
  String get caption => switch (mode) {
    'range' => '${dateText(from)} — ${dateText(to)}',
    'month' => DateFormat('MMMM yyyy', 'ar').format(date),
    'year' => '${date.year}',
    'through' => 'حتى ${dateText(date)}',
    _ => dateText(date),
  };
}

class PeriodFields extends StatefulWidget {
  const PeriodFields({super.key, required this.filter, this.onChanged});
  final PeriodFilter filter;
  final VoidCallback? onChanged;
  @override
  State<PeriodFields> createState() => _PeriodFieldsState();
}

class _PeriodFieldsState extends State<PeriodFields> {
  Future<void> pick(int which) async {
    final f = widget.filter;
    final selected = await showDatePicker(
      context: context,
      initialDate: which == 1
          ? f.from
          : which == 2
          ? f.to
          : f.date,
      firstDate: DateTime(1900),
      lastDate: DateTime(2100),
    );
    if (selected != null && mounted) {
      setState(() {
        if (which == 1) {
          f.from = selected;
        } else if (which == 2) {
          f.to = selected;
        } else {
          f.date = selected;
        }
        widget.onChanged?.call();
      });
    }
  }

  @override
  Widget build(BuildContext context) => Column(
    children: [
      DropdownButtonFormField<String>(
        initialValue: widget.filter.mode,
        decoration: const InputDecoration(labelText: 'الفترة'),
        items: const [
          DropdownMenuItem(value: 'day', child: Text('يوم محدد')),
          DropdownMenuItem(value: 'through', child: Text('حتى تاريخ')),
          DropdownMenuItem(value: 'range', child: Text('من تاريخ إلى تاريخ')),
          DropdownMenuItem(value: 'month', child: Text('شهر محدد')),
          DropdownMenuItem(value: 'year', child: Text('سنة محددة')),
        ],
        onChanged: (s) => setState(() {
          widget.filter.mode = s!;
          widget.onChanged?.call();
        }),
      ),
      const SizedBox(height: 12),
      if (widget.filter.mode == 'range')
        Row(
          children: [
            Expanded(
              child: OutlinedButton.icon(
                onPressed: () => pick(1),
                icon: const Icon(Icons.calendar_today, size: 18),
                label: Text(dateText(widget.filter.from)),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: OutlinedButton.icon(
                onPressed: () => pick(2),
                icon: const Icon(Icons.calendar_today, size: 18),
                label: Text(dateText(widget.filter.to)),
              ),
            ),
          ],
        )
      else
        SizedBox(
          width: double.infinity,
          child: OutlinedButton.icon(
            onPressed: () => pick(0),
            icon: const Icon(Icons.calendar_today, size: 18),
            label: Text(dateText(widget.filter.date)),
          ),
        ),
    ],
  );
}

Future<void> printResponse(
  BuildContext context,
  ApiClient api,
  String path, {
  Json? body,
}) async {
  try {
    final result = await api.request(path, method: 'POST', body: body) as Json;
    final bytes = base64Decode(
      (result['base64'] ?? result['contentBase64']) as String,
    );
    await Printing.layoutPdf(
      name: (result['fileName'] ?? 'PetroX.pdf').toString(),
      onLayout: (_) async => bytes,
      usePrinterSettings: true,
    );
  } on ApiFailure catch (e) {
    if (context.mounted) notice(context, e.message);
  } catch (_) {
    if (context.mounted) notice(context, 'تعذر تجهيز الطباعة. أعد المحاولة.');
  }
}
