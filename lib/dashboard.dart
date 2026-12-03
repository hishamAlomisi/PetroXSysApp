import 'dart:math' as math;
import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'api.dart';
import 'widgets.dart';

class DashboardScreen extends StatefulWidget {
  const DashboardScreen({super.key, required this.session});
  final AppSession session;
  @override
  State<DashboardScreen> createState() => _DashboardScreenState();
}

class _DashboardScreenState extends State<DashboardScreen> {
  final period = PeriodFilter();
  bool includeAll = false, busy = false;
  Json? data;
  String? error;
  int generation = 0;
  @override
  void initState() {
    super.initState();
    load();
  }

  @override
  void dispose() {
    generation++;
    super.dispose();
  }

  Future<void> load() async {
    if (busy) return;
    final id = ++generation;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final result =
          await widget.session.api.request(
                '/dashboard/query',
                method: 'POST',
                body: {
                  ...period.toJson(),
                  'includeAllRevenueExpenses': includeAll,
                },
              )
              as Json;
      if (mounted && id == generation) setState(() => data = result);
    } on ApiFailure catch (e) {
      if (mounted && id == generation) setState(() => error = e.message);
    } finally {
      if (mounted && id == generation) setState(() => busy = false);
    }
  }

  Future<void> filter() async {
    var option = includeAll;
    final selection = PeriodFilter()
      ..mode = period.mode
      ..date = period.date
      ..from = period.from
      ..to = period.to;
    final result = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialog) => AlertDialog(
          title: const Text('فلترة الإحصائيات'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                PeriodFields(filter: selection),
                const SizedBox(height: 12),
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  value: option,
                  onChanged: (v) => setDialog(() => option = v!),
                  title: const Text('عرض كافة الإيرادات والمصروفات'),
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
              onPressed: () => Navigator.pop(context, true),
              child: const Text('عرض'),
            ),
          ],
        ),
      ),
    );
    if (result == true && mounted) {
      setState(() {
        includeAll = option;
        period.mode = selection.mode;
        period.date = selection.date;
        period.from = selection.from;
        period.to = selection.to;
      });
      await load();
    }
  }

  @override
  Widget build(BuildContext context) => RefreshIndicator(
    onRefresh: load,
    child: ListView(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                period.caption,
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ),
            IconButton(
              key: const Key('dashboardFilter'),
              tooltip: 'تغيير الفترة',
              onPressed: busy ? null : filter,
              icon: const Icon(Icons.date_range_outlined),
            ),
            IconButton(
              key: const Key('dashboardRefresh'),
              tooltip: 'تحديث البيانات',
              onPressed: busy ? null : load,
              icon: const Icon(Icons.refresh_rounded),
            ),
          ],
        ),
        if (includeAll)
          const Padding(
            padding: EdgeInsets.only(bottom: 8),
            child: Text(
              'كافة الإيرادات والمصروفات',
              style: TextStyle(color: Color(0xff00cfa4)),
            ),
          ),
        if (busy)
          const Padding(
            padding: EdgeInsets.only(bottom: 12),
            child: LinearProgressIndicator(minHeight: 2),
          ),
        if (error != null) ErrorNotice(error!, retry: load),
        if (data != null) ...[
          LayoutBuilder(
            builder: (context, layout) {
              final items = jsonItems(data!['metrics']);
              final count = layout.maxWidth > 900
                  ? 4
                  : layout.maxWidth > 600
                  ? 3
                  : 2;
              return GridView.builder(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: count,
                  crossAxisSpacing: 12,
                  mainAxisSpacing: 12,
                  mainAxisExtent: 134,
                ),
                itemCount: items.length,
                itemBuilder: (context, i) => _MetricCard(metric: items[i]),
              );
            },
          ),
          const SizedBox(height: 16),
          SalesPanel(rows: jsonItems(data!['dailySales'])),
          const SizedBox(height: 16),
          SectionCard(
            title: 'مستويات الخزانات (لتر)',
            icon: Icons.storage_outlined,
            child: _tanks(),
          ),
          const SizedBox(height: 16),
          PaymentPanel(rows: jsonItems(data!['payments'])),
          const SizedBox(height: 16),
          SectionCard(
            title: 'حالة العدادات والمضخات',
            icon: Icons.speed_outlined,
            child: _pumps(),
          ),
          const SizedBox(height: 16),
          SectionCard(
            title: 'أعمار الديون بحسب تاريخ الحركة',
            icon: Icons.history_rounded,
            child: _debts(),
          ),
          const SizedBox(height: 16),
          SectionCard(
            title: 'أحدث الورديات',
            icon: Icons.event_note_outlined,
            child: _shifts(),
          ),
          Padding(
            padding: const EdgeInsets.only(top: 16),
            child: Text(
              'آخر تحديث: ${data!['updatedAt']?.toString().replaceFirst('T', ' ').split('.').first ?? ''}',
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
        ],
      ],
    ),
  );
  Widget _tanks() {
    final rows = jsonItems(data!['fuelStocks']);
    if (rows.isEmpty) {
      return Text(
        data!['fuelStocks'] == null
            ? 'البيانات غير متاحة لهذا المستخدم'
            : 'لا توجد خزانات مهيأة',
      );
    }
    return SizedBox(
      height: 245,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        itemCount: rows.length,
        separatorBuilder: (_, _) => const SizedBox(width: 12),
        itemBuilder: (context, i) => _TankCard(tank: rows[i]),
      ),
    );
  }

  Widget _pumps() {
    final rows = jsonItems(data!['pumps']);
    if (rows.isEmpty) {
      return Text(
        data!['pumps'] == null
            ? 'البيانات غير متاحة لهذا المستخدم'
            : 'لا توجد مضخات',
      );
    }
    return SizedBox(
      height: math.min(260.0, rows.length * 84.0),
      child: ListView.separated(
        itemCount: rows.length,
        separatorBuilder: (_, _) => const Divider(height: 1),
        itemBuilder: (context, i) {
          final r = rows[i];
          return ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text('${r['name']}'),
            subtitle: Text('${r['fuel']} · ${r['status']}'),
            trailing: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text(
                  amountText(r['reading']),
                  style: const TextStyle(
                    color: Color(0xfff6c347),
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const Text('القراءة الحالية', style: TextStyle(fontSize: 11)),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _debts() {
    final rows = jsonItems(data!['debtAges']);
    if (rows.isEmpty) {
      return Text(
        data!['debtAges'] == null
            ? 'البيانات غير متاحة لهذا المستخدم'
            : 'لا توجد ديون',
      );
    }
    final maximum = rows.fold<double>(
      1,
      (a, b) => math.max(a, number(b['amount']).abs()),
    );
    return SizedBox(
      height: math.min(245.0, rows.length * 74.0),
      child: ListView.builder(
        itemCount: rows.length,
        itemBuilder: (context, i) {
          final r = rows[i];
          return Padding(
            padding: const EdgeInsets.only(bottom: 16),
            child: Column(
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        '${r['name']}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    Text(
                      amountText(r['amount']),
                      textDirection: TextDirection.ltr,
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                LinearProgressIndicator(
                  value: (number(r['amount']).abs() / maximum).clamp(0, 1),
                  minHeight: 6,
                  borderRadius: BorderRadius.circular(4),
                  color: i % 3 == 0
                      ? const Color(0xff00cfa4)
                      : i % 3 == 1
                      ? const Color(0xfff6c347)
                      : const Color(0xffff5b60),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _shifts() {
    final rows = jsonItems(data!['operations']);
    if (rows.isEmpty) {
      return Text(
        data!['operations'] == null
            ? 'البيانات غير متاحة لهذا المستخدم'
            : 'لا توجد ورديات',
      );
    }
    return SizedBox(
      height: math.min(245.0, rows.length * 72.0),
      child: ListView.separated(
        itemCount: rows.length,
        separatorBuilder: (_, _) => const Divider(height: 1),
        itemBuilder: (context, i) => ListTile(
          contentPadding: EdgeInsets.zero,
          title: Text('${rows[i]['title']}'),
          subtitle: Text('${rows[i]['subtitle']}'),
          trailing: Text(
            '${rows[i]['status']}',
            style: TextStyle(
              color: rows[i]['status'] == 'مفتوحة'
                  ? const Color(0xff00cfa4)
                  : Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
        ),
      ),
    );
  }
}

class SalesPanel extends StatefulWidget {
  const SalesPanel({super.key, required this.rows});
  final List<Json> rows;
  @override
  State<SalesPanel> createState() => _SalesPanelState();
}

class _SalesPanelState extends State<SalesPanel> {
  int page = 0;
  @override
  Widget build(BuildContext context) {
    final pages = math.max(1, (widget.rows.length / 31).ceil());
    page = math.min(page, pages - 1);
    final days = widget.rows.skip(page * 31).take(31).toList();
    return SectionCard(
      title: 'معدل المبيعات خلال الفترة المحددة (لتر)',
      icon: Icons.show_chart_rounded,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (days.isEmpty)
            const SizedBox(
              height: 150,
              child: Center(child: Text('لا توجد مبيعات خلال الفترة')),
            )
          else
            LayoutBuilder(
              builder: (context, layout) => SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: SizedBox(
                  width: math.max(layout.maxWidth, days.length * 48.0),
                  height: 215,
                  child: Padding(
                    padding: const EdgeInsets.only(top: 18, right: 8, left: 8),
                    child: _line(days),
                  ),
                ),
              ),
            ),
          if (pages > 1)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Row(
                children: [
                  if (page > 0)
                    TextButton.icon(
                      onPressed: () => setState(() => page--),
                      icon: const Icon(Icons.chevron_right),
                      label: const Text('السابق'),
                    ),
                  const Spacer(),
                  Text('${page + 1} / $pages'),
                  const SizedBox(width: 8),
                  if (page + 1 < pages)
                    TextButton.icon(
                      key: const Key('salesMore'),
                      onPressed: () => setState(() => page++),
                      icon: const Icon(Icons.chevron_left),
                      label: const Text('عرض المزيد'),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _line(List<Json> days) => LineChart(
    LineChartData(
      minX: 0,
      maxX: math.max(1, days.length - 1).toDouble(),
      minY: math.min(
        0.0,
        days.map((x) => number(x['liters'])).reduce(math.min),
      ),
      gridData: const FlGridData(show: true, drawVerticalLine: false),
      borderData: FlBorderData(show: false),
      titlesData: FlTitlesData(
        topTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
        rightTitles: const AxisTitles(
          sideTitles: SideTitles(showTitles: false),
        ),
        leftTitles: AxisTitles(
          sideTitles: SideTitles(
            showTitles: true,
            reservedSize: 40,
            getTitlesWidget: (v, meta) =>
                Text(amountText(v), style: const TextStyle(fontSize: 10)),
          ),
        ),
        bottomTitles: AxisTitles(
          sideTitles: SideTitles(
            showTitles: true,
            interval: 1,
            reservedSize: 30,
            getTitlesWidget: (v, meta) {
              final i = v.toInt();
              if (i < 0 || i >= days.length) return const SizedBox.shrink();
              final date = days[i]['date'].toString().split('T').first;
              return Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  date.length >= 10 ? date.substring(5) : date,
                  style: const TextStyle(fontSize: 10),
                ),
              );
            },
          ),
        ),
      ),
      lineBarsData: [
        LineChartBarData(
          spots: List.generate(
            days.length,
            (i) => FlSpot(i.toDouble(), number(days[i]['liters'])),
          ),
          isCurved: false,
          color: const Color(0xff00cfa4),
          barWidth: 3,
          dotData: FlDotData(show: days.length <= 12),
          belowBarData: BarAreaData(
            show: true,
            color: const Color(0xff00cfa4).withValues(alpha: .08),
          ),
        ),
      ],
      lineTouchData: LineTouchData(
        touchTooltipData: LineTouchTooltipData(
          getTooltipItems: (spots) => spots
              .map(
                (s) => LineTooltipItem(
                  '${days[s.spotIndex]['date'].toString().split('T').first}\n${amountText(s.y)} لتر',
                  const TextStyle(color: Colors.white),
                ),
              )
              .toList(),
        ),
      ),
    ),
  );
}

class _TankCard extends StatelessWidget {
  const _TankCard({required this.tank});
  final Json tank;
  @override
  Widget build(BuildContext context) {
    final p = number(tank['percentage']),
        color = levelColor(number(tank['percentage']));
    return SizedBox(
      width: 170,
      child: Column(
        children: [
          Expanded(
            child: Stack(
              alignment: Alignment.bottomCenter,
              children: [
                Container(
                  width: 106,
                  decoration: BoxDecoration(
                    color: Theme.of(
                      context,
                    ).colorScheme.primary.withValues(alpha: .08),
                    borderRadius: BorderRadius.circular(13),
                    border: Border.all(color: color.withValues(alpha: .6)),
                  ),
                ),
                TweenAnimationBuilder<double>(
                  tween: Tween(begin: 0, end: p.clamp(0, 100) / 100),
                  duration: const Duration(milliseconds: 450),
                  builder: (context, value, child) => FractionallySizedBox(
                    heightFactor: value,
                    widthFactor: .62,
                    child: Container(
                      decoration: BoxDecoration(
                        color: color.withValues(alpha: .7),
                        borderRadius: const BorderRadius.vertical(
                          bottom: Radius.circular(12),
                        ),
                      ),
                    ),
                  ),
                ),
                Center(
                  child: Text(
                    '${amountText(p)}%',
                    style: const TextStyle(
                      fontSize: 20,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          Text(
            '${tank['name']}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontWeight: FontWeight.bold),
          ),
          Text(
            '${tank['materialName'] ?? ''}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 12),
          ),
          Text(
            '${amountText(tank['liters'])} / ${amountText(tank['capacity'])}',
            textDirection: TextDirection.ltr,
            style: TextStyle(color: color),
          ),
        ],
      ),
    );
  }
}

class PaymentPanel extends StatelessWidget {
  const PaymentPanel({super.key, required this.rows});
  final List<Json> rows;
  @override
  Widget build(BuildContext context) {
    final total = rows.fold<double>(0, (s, p) => s + number(p['amount']).abs());
    final sectors = rows.take(11).toList();
    if (rows.length > 11) {
      sectors.add({
        'name': 'بقية الحسابات',
        'amount': rows
            .skip(11)
            .fold<double>(0, (s, p) => s + number(p['amount']).abs()),
      });
    }
    const palette = [
      Color(0xff00cfa4),
      Color(0xff00acee),
      Color(0xffff5b60),
      Color(0xfff6c347),
      Color(0xff9179e8),
    ];
    return SectionCard(
      title: 'حركة السيولة ووسائل الدفع',
      icon: Icons.account_balance_wallet_outlined,
      child: rows.isEmpty
          ? const Text('لا توجد أرصدة خلال الفترة')
          : Column(
              children: [
                SizedBox(
                  height: 190,
                  child: Stack(
                    alignment: Alignment.center,
                    children: [
                      PieChart(
                        PieChartData(
                          centerSpaceRadius: 53,
                          sectionsSpace: rows.length == 1 ? 0 : 2,
                          sections: total == 0
                              ? [
                                  PieChartSectionData(
                                    value: 1,
                                    color: Theme.of(
                                      context,
                                    ).colorScheme.outlineVariant,
                                    radius: 35,
                                    showTitle: false,
                                  ),
                                ]
                              : List.generate(
                                  sectors.length,
                                  (i) => PieChartSectionData(
                                    value: number(sectors[i]['amount']).abs(),
                                    color: palette[i % palette.length],
                                    radius: 35,
                                    showTitle: false,
                                  ),
                                ),
                        ),
                      ),
                      Text(
                        total == 0
                            ? '0%'
                            : rows.length == 1
                            ? '100%'
                            : '${amountText(number(rows.first['amount']).abs() / total * 100)}%',
                        style: const TextStyle(
                          fontSize: 26,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                SizedBox(
                  height: math.min(220.0, rows.length * 54.0),
                  child: ListView.builder(
                    itemCount: rows.length,
                    itemBuilder: (context, i) => ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      leading: Container(
                        width: 9,
                        height: 9,
                        decoration: BoxDecoration(
                          color: palette[i % palette.length],
                          shape: BoxShape.circle,
                        ),
                      ),
                      title: Text(
                        '${rows[i]['name']}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      trailing: Text(
                        amountText(rows[i]['amount']),
                        textDirection: TextDirection.ltr,
                        style: const TextStyle(fontWeight: FontWeight.bold),
                      ),
                    ),
                  ),
                ),
              ],
            ),
    );
  }
}

Color levelColor(double p) => p < 30
    ? const Color(0xffff5b60)
    : p < 50
    ? const Color(0xfff6a34a)
    : p < 85
    ? const Color(0xfff6c347)
    : const Color(0xff00cfa4);

class _MetricCard extends StatelessWidget {
  const _MetricCard({required this.metric});
  final Json metric;
  @override
  Widget build(BuildContext context) {
    final key = (metric['key'] ?? '').toString();
    final color = switch (key) {
      'salesReturns' => const Color(0xff9179e8),
      'expenses' =>
        Theme.of(context).brightness == Brightness.dark
            ? const Color(0xfff6c347)
            : const Color(0xffb47500),
      'customerDebt' => const Color(0xffff5b60),
      'supplierDues' => const Color(0xff00acee),
      _ => const Color(0xff00cfa4),
    };
    final icon = switch (key) {
      'sales' => Icons.trending_up_rounded,
      'salesCost' => Icons.price_check_rounded,
      'inventory' => Icons.warehouse_outlined,
      'salesReturns' => Icons.assignment_return_outlined,
      'customerDebt' => Icons.people_alt_outlined,
      'supplierDues' => Icons.local_shipping_outlined,
      'revenue' => Icons.account_balance_wallet_outlined,
      'expenses' => Icons.payments_outlined,
      _ => Icons.bar_chart_rounded,
    };
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Text(
                    '${metric['title']}',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontWeight: FontWeight.bold,
                      color: Theme.of(context).colorScheme.onSurface,
                    ),
                  ),
                ),
                const SizedBox(width: 4),
                Icon(icon, color: color, size: 22),
              ],
            ),
            const Spacer(),
            if (metric['value'] == null)
              const Text('—', style: TextStyle(fontSize: 25))
            else
              TweenAnimationBuilder<double>(
                tween: Tween(begin: 0, end: number(metric['value'])),
                duration: const Duration(milliseconds: 450),
                builder: (context, value, _) => FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    amountText(value),
                    textDirection: TextDirection.ltr,
                    style: TextStyle(
                      fontSize: 25,
                      fontWeight: FontWeight.bold,
                      color: Theme.of(context).colorScheme.onSurface,
                    ),
                  ),
                ),
              ),
            const SizedBox(height: 4),
            Text(
              (metric['unit'] ?? '').toString(),
              style: TextStyle(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
                fontSize: 11,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
