import 'package:flutter/material.dart';

import 'app_state.dart';
import 'db.dart';
import 'perms.dart';
import 'store.dart';
import 'util.dart';
import '../widgets.dart';

// ====================================================================== record types
const tUnit = 'unit'; // branch / department: the scope a person is assigned to
const tAgent = 'agent';
const tDelivery = 'delivery';
const tSettle = 'settle';
const tAudit = 'audit';
const tSettings = 'settings';
const entityTypes = {tUnit, tAgent, tDelivery, tSettle, tAudit, tSettings};
/// Types where the newest write simply wins (no conflict dialog).
const lastWriterWinsTypes = {tAudit, tSettings};
/// Types that must reach a new device before the records that refer to them.
const syncFirstTypes = {tUnit, tAgent};

// ====================================================================== field model
enum FT { text, multiline, number, money, date, time, choice, ref, multiref, flag, phone, email }

class Fld {
  final String key, label;
  final FT t;
  final List<String> opts;
  final String? ref; // record type this field points to
  final bool req;
  final String? hint;
  final String? def;
  const Fld(this.key, this.label, this.t, {this.opts = const [], this.ref, this.req = false, this.hint, this.def});
}

/// A one-tap workflow button on a record (Approve, Resolve, Check out ...): sets fields and saves.
class RecAction {
  final String label;
  final IconData icon;
  final Set<String>? roles; // null = anyone who may edit the record
  final bool Function(Rec) visible;
  final Map<String, dynamic> Function(Rec) apply;
  final String? confirm;
  const RecAction(this.label, this.icon, this.visible, this.apply, {this.roles, this.confirm});
}

/// Records of another type that point to this one (replies of a ticket, movements of an item ...), shown on the detail screen.
class ChildDef {
  final String type, refKey, label;
  const ChildDef(this.type, this.refKey, this.label);
}

typedef SpecBefore = Future<Map<String, dynamic>?> Function(Map<String, dynamic> data, Rec? existing);
typedef SpecAfter = Future<void> Function(Rec rec);

/// 0 = none, 1 = fine (green), 2 = soon (orange), 3 = overdue / expired (light red).
Color? alertTint(int level) => switch (level) { 3 => const Color(0xFFFFDADA), 2 => const Color(0xFFFFE8CC), 1 => const Color(0xFFDDF3E1), _ => null };
Color alertColor(int level) => switch (level) { 3 => const Color(0xFFE5484D), 2 => const Color(0xFFF08A24), _ => const Color(0xFF2EA66B) };

class Spec {
  final String type, title, plural;
  final IconData icon;
  final Color color;
  final List<Fld> fields;
  final String Function(Rec) titleOf;
  final String Function(Rec) subtitleOf;
  final String? statusKey; // field shown as a coloured chip
  final String? numberPrefix; // e.g. 'TKT' -> TKT-2026-001 in field `no`
  final String? dateKey; // used to sort
  final bool descending;
  final int Function(Rec)? alert; // colour coding of a row (see alertTint)
  final List<RecAction> actions;
  final List<ChildDef> children;
  final SpecBefore? beforeSave;
  final SpecAfter? afterSave;
  final int? alertRecent; // the Alerts screen only lists records of the last N days (history types)
  final String? privType; // (not used by the generated apps)
  final List<Fld> privFields;
  const Spec({
    required this.type, required this.title, required this.plural, required this.icon, required this.color, required this.fields,
    required this.titleOf, required this.subtitleOf, this.statusKey, this.numberPrefix, this.dateKey, this.descending = false,
    this.alert, this.actions = const [], this.children = const [], this.beforeSave, this.afterSave, this.alertRecent, this.privType, this.privFields = const [],
  });

  Fld? field(String k) {
    for (final f in [...fields, ...privFields]) {
      if (f.key == k) return f;
    }
    return null;
  }
}

String _s(Rec r, String k) => r.s(k);

/// 1234567.5 -> "12,34,567.50" (Indian digit grouping).
String money(num v) {
  final neg = v < 0;
  final parts = v.abs().toStringAsFixed(2).split('.');
  var i = parts[0];
  if (i.length > 3) {
    final last3 = i.substring(i.length - 3);
    var rest = i.substring(0, i.length - 3);
    final g = <String>[];
    while (rest.length > 2) {
      g.insert(0, rest.substring(rest.length - 2));
      rest = rest.substring(0, rest.length - 2);
    }
    if (rest.isNotEmpty) g.insert(0, rest);
    i = '${g.join(',')},$last3';
  }
  return '${neg ? '-' : ''}$i.${parts[1]}';
}

/// Colour of a status chip.
Color statusColor(String s) {
  const green = {'Active', 'Approved', 'Completed', 'Resolved', 'Closed', 'Done', 'Present', 'Received', 'Valid', 'Delivered', 'Paid', 'Available', 'Verified', 'Passed', 'Fixed'};
  const orange = {'Pending', 'Planned', 'Requested', 'Submitted', 'New', 'Open', 'In progress', 'In Progress', 'On hold', 'On Hold', 'Assigned', 'Waiting', 'Late', 'Half day', 'Draft', 'Scheduled', 'Due soon', 'Low stock'};
  const red = {'Rejected', 'Cancelled', 'Inactive', 'Absent', 'Overdue', 'Expired', 'Breached', 'Urgent', 'Failed', 'Out of stock', 'Suspended'};
  if (green.contains(s)) return const Color(0xFF2E9E5B);
  if (orange.contains(s)) return const Color(0xFFE08A00);
  if (red.contains(s)) return const Color(0xFFD64545);
  return const Color(0xFF3F7FEA);
}

double num_(Rec r, String k) => double.tryParse(r.s(k)) ?? 0;
String _joinNonEmpty(Iterable<String> a, [String sep = ' · ']) => a.where((x) => x.trim().isNotEmpty).join(sep);
int daysTo(String? date) {
  final d = parseDate(date);
  return d == null ? 99999 : d.difference(today()).inDays;
}
/// Light red when the date has passed, orange when it is within [soon] days, green otherwise (0 when there is no date).
int dateAlert(String? date, [int soon = 10]) {
  if (date == null || date.isEmpty) return 0;
  final n = daysTo(date);
  return n < 0 ? 3 : (n <= soon ? 2 : 1);
}

// ====================================================================== choices
const agentShift = ['Morning', 'Evening', 'Night', 'General'];
const agentAvailable = ['Yes', 'No'];
const deliveryPriority = ['Normal', 'High', 'Urgent'];
const deliveryStatus = ['New', 'Assigned', 'Out for delivery', 'Delivered', 'Failed', 'Re-delivery'];
const settleStatus = ['Pending', 'Settled'];

final specUnit = Spec(
  type: tUnit, title: 'Branch', plural: 'Branches', icon: Icons.apartment_rounded, color: const Color(0xFF8B6CF0),
  fields: const [
    Fld('name', 'Name', FT.text, req: true),
    Fld('code', 'Code', FT.text),
    Fld('address', 'Address / location', FT.multiline),
    Fld('head', 'Head / in-charge', FT.text),
  ],
  titleOf: (r) => _s(r, 'name'), subtitleOf: (r) => _joinNonEmpty([_s(r, 'code'), _s(r, 'head')]),
);

final specAgent = Spec(
  type: tAgent, title: 'Agent', plural: 'Agents and vehicles', icon: Icons.people_alt_rounded, color: const Color(0xFF2F6AE0),
  fields: [
    Fld('name', 'Name', FT.text, req: true),
    Fld('mobile', 'Mobile', FT.phone),
    Fld('vehicle', 'Vehicle', FT.text),
    Fld('shift', 'Shift', FT.choice, opts: agentShift, def: 'General'),
    Fld('available', 'Available', FT.choice, opts: agentAvailable, def: 'Yes'),
    Fld('unitId', 'Branch', FT.ref, ref: tUnit),
  ],
  titleOf: (r) => _joinNonEmpty([r.s('name')]),
  subtitleOf: (r) => _joinNonEmpty([r.s('mobile'), r.s('vehicle'), r.s('shift')]),
  beforeSave: agentBefore,
);

final specDelivery = Spec(
  type: tDelivery, title: 'Delivery order', plural: 'Delivery orders', icon: Icons.receipt_long_rounded, color: const Color(0xFF2EA66B),
  fields: [
    Fld('orderRef', 'Order ref', FT.text, req: true),
    Fld('customer', 'Customer', FT.text),
    Fld('mobile', 'Mobile', FT.phone),
    Fld('pickup', 'Pickup', FT.text),
    Fld('dropAddress', 'Drop address', FT.text, req: true),
    Fld('items', 'Items', FT.text),
    Fld('deliveryDate', 'Delivery date', FT.date, req: true),
    Fld('windowFrom', 'Window from', FT.time),
    Fld('windowTo', 'Window to', FT.time),
    Fld('priority', 'Priority', FT.choice, opts: deliveryPriority, def: 'Normal'),
    Fld('cod', 'COD amount', FT.money),
    Fld('agentId', 'Agent', FT.ref, ref: tAgent),
    Fld('route', 'Route', FT.text),
    Fld('sequence', 'Sequence', FT.number),
    Fld('attempts', 'Attempts', FT.number),
    Fld('failReason', 'Fail reason', FT.text),
    Fld('proof', 'Proof', FT.text),
    Fld('status', 'Status', FT.choice, opts: deliveryStatus, def: 'New'),
    Fld('unitId', 'Branch', FT.ref, ref: tUnit),
  ],
  titleOf: (r) => _joinNonEmpty([r.s('no'), r.s('orderRef'), r.s('customer')]),
  subtitleOf: (r) => _joinNonEmpty([fmtDate(r.s('deliveryDate')), r.s('priority'), r.s('agentName'), r.s('status')]),
  statusKey: 'status',
  numberPrefix: 'DEL',
  dateKey: 'deliveryDate',
  descending: true,
  alert: (r) => deliveryAlert(r),
  actions: [
      RecAction('Assign', Icons.person_add_alt_1, (r) => r.s('status') == 'New' || r.s('status') == 'Failed' || r.s('status') == 'Re-delivery', (r) => {'status': 'Assigned'}, roles: {'org_admin', 'manager', 'dispatcher'}, ),
      RecAction('Out for delivery', Icons.local_shipping_rounded, (r) => r.s('status') == 'Assigned', (r) => {'status': 'Out for delivery'}, roles: {'org_admin', 'manager', 'dispatcher', 'agent'}, ),
      RecAction('Delivered', Icons.task_alt, (r) => r.s('status') == 'Out for delivery', (r) => {'status': 'Delivered', 'attempts': (int.tryParse(r.s('attempts')) ?? 0) + 1}, roles: {'org_admin', 'manager', 'dispatcher', 'agent'}, ),
      RecAction('Failed', Icons.report_gmailerrorred, (r) => r.s('status') == 'Out for delivery', (r) => {'status': 'Failed', 'attempts': (int.tryParse(r.s('attempts')) ?? 0) + 1}, roles: {'org_admin', 'manager', 'dispatcher', 'agent'}, confirm: 'Mark as failed? Add the reason in Edit.', ),
      RecAction('Re-deliver', Icons.replay_rounded, (r) => r.s('status') == 'Failed', (r) => {'status': 'Re-delivery'}, roles: {'org_admin', 'manager', 'dispatcher'}, ),
    ],
);

final specSettle = Spec(
  type: tSettle, title: 'COD settlement', plural: 'COD and settlement', icon: Icons.inventory_2_rounded, color: const Color(0xFFF08A24),
  fields: [
    Fld('agentId', 'Agent', FT.ref, ref: tAgent, req: true),
    Fld('settleDate', 'Settle date', FT.date, req: true),
    Fld('collected', 'Collected', FT.money),
    Fld('deposited', 'Deposited', FT.money),
    Fld('difference', 'Difference', FT.money),
    Fld('status', 'Status', FT.choice, opts: settleStatus, def: 'Pending'),
    Fld('unitId', 'Branch', FT.ref, ref: tUnit),
  ],
  titleOf: (r) => _joinNonEmpty([r.s('agentName'), fmtDate(r.s('settleDate'))]),
  subtitleOf: (r) => _joinNonEmpty([(r.s('collected').isEmpty ? '' : money(num_(r, 'collected'))), (r.s('deposited').isEmpty ? '' : money(num_(r, 'deposited'))), (r.s('difference').isEmpty ? '' : money(num_(r, 'difference'))), r.s('status')]),
  statusKey: 'status',
  dateKey: 'settleDate',
  descending: true,
  alert: (r) => settleAlert(r),
  beforeSave: settleBefore,
  actions: [
      RecAction('Settle', Icons.verified_rounded, (r) => r.s('status') == 'Pending', (r) => {'status': 'Settled'}, roles: {'org_admin', 'manager'}, ),
    ],
);

final Map<String, Spec> specs = {
  tUnit: specUnit,
  tAgent: specAgent,
  tDelivery: specDelivery,
  tSettle: specSettle,
};

/// Choices a person may pick (approvals can only be given by the right roles; the spreadsheet script refuses them from anyone else).
List<String> domainOptions(Spec spec, Fld f, Map<String, dynamic> v) {
  return f.opts;
}

/// Called when a field changes in a form (dependent choices).
void domainOnChange(Spec spec, String key, Map<String, dynamic> v) {
}

void _say(String m) {
  final c = navKey.currentContext;
  if (c != null) toast(c, m);
}

double _r2(double v) => double.parse(v.toStringAsFixed(2));

double _nv(dynamic v) => double.tryParse('${v ?? ''}') ?? 0;


Future<Map<String, dynamic>?> agentBefore(Map<String, dynamic> data, Rec? existing) async {
  final d = data;
  if (existing == null && '${d['mobile'] ?? ''}'.isNotEmpty) {
    if ((await Store.list(tAgent)).any((x) => x.s('mobile').toLowerCase() == '${d['mobile'] ?? ''}'.toLowerCase())) {
      _say('This mobile already exists.');
      return null;
    }
  }
  return d;
}

int deliveryAlert(Rec r) {
  if ({'Delivered'}.contains(r.s('status'))) return 1;
  return dateAlert(r.s('deliveryDate'), 0);
}

int settleAlert(Rec r) => r.s('status') == 'Settled' ? 1 : (num_(r, 'difference').abs() > 0.5 ? 3 : 2);

Map<String, dynamic> _calcSettle(Map<String, dynamic> d) {
  d['difference'] = double.parse((_nv(d['collected'])-_nv(d['deposited'])).toStringAsFixed(2));
  return d;
}

Future<Map<String, dynamic>?> settleBefore(Map<String, dynamic> data, Rec? existing) async {
  final d = data;
  _calcSettle(d);
  return d;
}