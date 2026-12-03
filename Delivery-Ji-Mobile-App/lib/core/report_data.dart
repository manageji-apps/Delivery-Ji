import 'db.dart';
import 'store.dart';
import 'util.dart';

class ReportTable {
  final String title;
  final List<String> headers;
  final List<List<String>> rows;
  final List<String> notes;
  ReportTable(this.title, this.headers, this.rows, {this.notes = const []});
}

class DateRange {
  final DateTime from, to; // inclusive
  const DateRange(this.from, this.to);
  bool has(String? s) {
    final d = parseDate(s);
    return d != null && !d.isBefore(from) && !d.isAfter(to);
  }

  String get label => '${fmtDate(dateStr(from))} to ${fmtDate(dateStr(to))}';
}

String _n(num v) => v % 1 == 0 ? '${v.toInt()}' : v.toStringAsFixed(1);
String d(Rec x, String k) => x.s(k).isEmpty ? '' : fmtDate(x.s(k));

/// The reports of the requirements document. Every figure is calculated from the recorded data, not typed in.
const reportNames = ['Agents and vehicles', 'Delivery orders', 'Delivery orders by status', 'Delivery orders by agent', 'Overdue delivery orders', 'COD and settlement', 'COD and settlement by status', 'Overdue cod and settlement'];

Future<ReportTable> buildReport(String name, DateRange r) async {
  switch (name) {
    case 'Agents and vehicles':
      final rows = [for (final x in await Store.sorted(tAgent)) if (true) [x.s('name'), x.s('mobile'), x.s('vehicle'), x.s('shift'), x.s('available')]];
      return ReportTable(name, ['Name', 'Mobile', 'Vehicle', 'Shift', 'Available'], rows, notes: []);
    case 'Delivery orders':
      final rows = [for (final x in await Store.sorted(tDelivery)) if (r.has(x.s('deliveryDate'))) [x.s('no'), x.s('orderRef'), x.s('customer'), x.s('mobile'), x.s('pickup'), x.s('dropAddress'), x.s('items')]];
      return ReportTable(name, ['No', 'Order ref', 'Customer', 'Mobile', 'Pickup', 'Drop address', 'Items'], rows, notes: []);
    case 'Delivery orders by status':
      final rs = [for (final x in await Store.list(tDelivery)) if (r.has(x.s('deliveryDate'))) x];
      final by = <String, int>{};
      for (final x in rs) {
        final k = x.s('status').isEmpty ? '(none)' : x.s('status');
        by[k] = (by[k] ?? 0) + 1;
      }
      final rows = [for (final e in by.entries) [e.key, '${e.value}']];
      rows.sort((a, b) => a[0].compareTo(b[0]));
      return ReportTable(name, ['Status', 'Count'], rows, notes: [r.label]);
    case 'Delivery orders by agent':
      final rs = [for (final x in await Store.list(tDelivery)) if (r.has(x.s('deliveryDate'))) x];
      final by = <String, List<Rec>>{};
      for (final x in rs) {
        by.putIfAbsent(x.s('agentName').isEmpty ? '(none)' : x.s('agentName'), () => []).add(x);
      }
      final rows = [for (final e in by.entries) [e.key, '${e.value.length}', _n(e.value.fold<double>(0, (a, x) => a + (double.tryParse(x.s('cod')) ?? 0)))]];
      rows.sort((a, b) => a[0].compareTo(b[0]));
      return ReportTable(name, ['Agent', 'Count', 'Cod'], rows, notes: [r.label]);
    case 'Overdue delivery orders':
      final rows = [for (final x in await Store.sorted(tDelivery)) if (r.has(x.s('deliveryDate')) && (deliveryAlert(x) == 3)) [x.s('no'), x.s('orderRef'), x.s('customer'), x.s('mobile'), x.s('pickup'), x.s('dropAddress'), x.s('items')]];
      return ReportTable(name, ['No', 'Order ref', 'Customer', 'Mobile', 'Pickup', 'Drop address', 'Items'], rows, notes: ['Records whose date has passed and which are not finished.']);
    case 'COD and settlement':
      final rows = [for (final x in await Store.sorted(tSettle)) if (r.has(x.s('settleDate'))) [x.s('agentName'), d(x, 'settleDate'), x.s('collected'), x.s('deposited'), x.s('difference'), x.s('status')]];
      return ReportTable(name, ['Agent', 'Settle date', 'Collected', 'Deposited', 'Difference', 'Status'], rows, notes: []);
    case 'COD and settlement by status':
      final rs = [for (final x in await Store.list(tSettle)) if (r.has(x.s('settleDate'))) x];
      final by = <String, int>{};
      for (final x in rs) {
        final k = x.s('status').isEmpty ? '(none)' : x.s('status');
        by[k] = (by[k] ?? 0) + 1;
      }
      final rows = [for (final e in by.entries) [e.key, '${e.value}']];
      rows.sort((a, b) => a[0].compareTo(b[0]));
      return ReportTable(name, ['Status', 'Count'], rows, notes: [r.label]);
    case 'Overdue cod and settlement':
      final rows = [for (final x in await Store.sorted(tSettle)) if (r.has(x.s('settleDate')) && (settleAlert(x) == 3)) [x.s('agentName'), d(x, 'settleDate'), x.s('collected'), x.s('deposited'), x.s('difference'), x.s('status')]];
      return ReportTable(name, ['Agent', 'Settle date', 'Collected', 'Deposited', 'Difference', 'Status'], rows, notes: ['Records whose date has passed and which are not finished.']);
  }
  return ReportTable(name, ['Report'], const [], notes: ['Unknown report']);
}
