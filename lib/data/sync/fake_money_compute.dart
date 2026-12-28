/// T4 — نظيرُ `compute_money_month` (هجرة 0132) في الخادم الوهمي.
///
/// ⚠ مكتوبٌ **من وصف منطق SQL** (انظر 0132 وT4_REPORT.md) لا من نسخ كود Dart المالي:
/// لا يستورد أيَّ ملفٍّ من features/finance ولا core/money ولا js_compat. الغرضُ أن يكون
/// تنفيذاً مستقلاً ثانياً لنفس القواعد؛ فاتفاقُه مع `MoneySnapshotService.buildMonth` للقرش
/// (test/finance/t4_server_calc_parity_test.dart) دليلٌ على أنّ الوصفَ الذي يُنفّذه SQL صحيح.
///
/// [deviations] مفاتيحُ «شاهدٍ سلبيٍّ»: كلٌّ منها يكسر قاعدةً واحدةً عمداً:
///   'nakdAsTransfer'   — «نقد/نقدي» تُعدّان تحويلاً (كاش وحدها كاش)
///   'ignoreIncomeDate' — يومُ دخل التحاليل = date دائماً
///   'fullAmountIgnored'— دفعةُ دين التركيبات تستعمل amount لا _fullAmount
///   'halfEven'         — تقريبُ النصف للزوجي (rint) لا بعيداً عن الصفر
library;


import 'fake_server.dart' show SrvRow;
import 'transport.dart' show ServerSnapshotRow;

typedef _P = Map<String, Object?>;

const int kFakeComputeCalcVersion = 3;

// ── JS-semantics (من وصف m_* في SQL) ────────────────────────────────────

String _ws(String s) => s.replaceAll(RegExp(r'^[\s\u00a0\ufeff]+|[\s\u00a0\ufeff]+$'), '');

bool _truthy(Object? v) {
  if (v == null) return false;
  if (v is bool) return v;
  if (v is num) return v != 0;
  if (v is String) return v.isNotEmpty;
  return true;
}

double _js(Object? v) {
  if (v == null) return 0;
  if (v is num) return v.toDouble();
  if (v is bool) return v ? 1 : 0;
  if (v is String) {
    var t = _ws(v);
    const ar = '٠١٢٣٤٥٦٧٨٩۰۱۲۳۴۵۶۷۸۹';
    final sb = StringBuffer();
    for (final ch in t.runes) {
      final s = String.fromCharCode(ch);
      final i = ar.indexOf(s);
      if (i >= 0) {
        sb.write(i % 10);
      } else if (s == '٫') {
        sb.write('.');
      } else if (s == '٬' || s == '،') {
        // يُسقَط
      } else {
        sb.write(s);
      }
    }
    t = sb.toString();
    if (t.isEmpty) return 0;
    if (t.length <= 40 &&
        RegExp(r'^[+-]?([0-9]+[.]?[0-9]*|[.][0-9]+)([eE][+-]?[0-9]{1,3})?$')
            .hasMatch(t)) {
      return double.parse(t);
    }
    return double.nan;
  }
  return double.nan;
}

double _n0(Object? v) {
  final d = _js(v);
  return d.isNaN ? 0 : d + 0;
}

class _Rounder {
  _Rounder(this.halfEven);
  final bool halfEven;
  // Independent decimal oracle for the SQL numeric conversion. Keep the
  // deliberately broken half-even variant to exercise parity detection.
  int scaled(double value, int multiplier, int divisor) {
    final parts = value.abs().toString().split('e');
    final digits = parts.first.split('.');
    final exponent = (parts.length == 2 ? int.parse(parts.last) : 0)
        - (digits.length == 2 ? digits.last.length : 0);
    final top = BigInt.parse(digits.join(), radix: 10) *
        BigInt.from(multiplier.abs()) *
        BigInt.from(10).pow(exponent > 0 ? exponent : 0);
    final bottom = BigInt.from(divisor) *
        BigInt.from(10).pow(exponent < 0 ? -exponent : 0);
    final q = top ~/ bottom;
    final compare = ((top % bottom) * BigInt.two).compareTo(bottom);
    final increment = compare > 0 || (compare == 0 && (!halfEven || q.isOdd));
    final magnitude = q.toInt() + (increment ? 1 : 0);
    return (value < 0) != (multiplier < 0) ? -magnitude : magnitude;
  }

  int round(double y) {
    if (halfEven) {
      final f = y.floorToDouble();
      final d = y - f;
      if (d > 0.5) return f.toInt() + 1;
      if (d < 0.5) return f.toInt();
      return f.toInt().isEven ? f.toInt() : f.toInt() + 1;
    }
    final a = y.abs();
    final f = a.floorToDouble();
    final r = f.toInt() + (a - f >= 0.5 ? 1 : 0);
    return y < 0 ? -r : r;
  }
}

// ── الحساب ──────────────────────────────────────────────────────────────

class _Agg {
  int recCount = 0, cashC = 0, xferC = 0, shareRawC = 0;
  int pdFullC = 0, pdLabC = 0, pdClinC = 0, pdDocC = 0;
  int pdDocCashC = 0, pdDocXferC = 0;
  int pdAmtC = 0;
  int bCashC = 0, bXferC = 0, bCount = 0, cCount = 0;
  int eCashC = 0, eXferC = 0, anCashC = 0, anXferC = 0;
  int prosCount = 0, ndTotalC = 0, ndLabC = 0, ndClinC = 0, ndDocC = 0;
  int ndDocCashC = 0, ndDocXferC = 0;
}

String _next(String m) {
  final y = int.parse(m.substring(0, 4)), mo = int.parse(m.substring(5, 7));
  return mo == 12
      ? '${(y + 1).toString().padLeft(4, '0')}-01'
      : '${y.toString().padLeft(4, '0')}-${(mo + 1).toString().padLeft(2, '0')}';
}

/// يحسب صفوفَ [month] كما تُرجعها `compute_money_month` (مالك: الكلّ؛ عضو: [memberClinics]).
List<ServerSnapshotRow> fakeComputeMoneyMonth({
  required Map<String, Map<String, SrvRow>> rows,
  required String month,
  required num doctorPct,
  Set<String> deviations = const {},
  List<String>? memberClinics,
}) {
  final rd = _Rounder(deviations.contains('halfEven'));
  int c(double x) => rd.scaled(x, 100, 1);
  final nx = _next(month);
  bool inMonth(Object? d) {
    if (d == null) return false;
    final s = '$d';
    return s.compareTo(month) >= 0 && s.compareTo(nx) < 0;
  }

  Iterable<_P> live(String e) => [
        for (final r in (rows[e] ?? const <String, SrvRow>{}).values)
          if (!r.deleted) r.payload,
      ];
  final debtsById = <String, _P>{
    for (final en in (rows['debts'] ?? const <String, SrvRow>{}).entries)
      if (!en.value.deleted) en.key: en.value.payload,
  };

  bool isCash(Object? pay) {
    if (pay == null) return false;
    final t = _ws('$pay');
    if (deviations.contains('nakdAsTransfer')) return t == 'كاش';
    return t == 'كاش' || t == 'نقد' || t == 'نقدي';
  }

  double pct(_P p) {
    final s = p['_rateSnapshot'];
    if (s is Map) {
      final v = _js(s['doctorPct']);
      if (v.isFinite) return v.clamp(0, 100).toDouble();
    }
    final f = doctorPct.toDouble();
    return f.isFinite ? f.clamp(0, 100).toDouble() : 50;
  }

  double full(_P p) {
    if (deviations.contains('fullAmountIgnored')) return _n0(p['amount']);
    return _n0(_truthy(p['_fullAmount']) ? p['_fullAmount'] : p['amount']);
  }

  final dp = doctorPct.toDouble();
  double payLab(_P p) {
    if (p.containsKey('_labAmount')) return _n0(p['_labAmount']);
    final f = full(p), doc = _n0(p['_docAmount']);
    if (dp <= 0 || f <= 0 || doc <= 0) {
      final v = f - doc * 100 / (dp == 0 ? 1 : dp);
      return v < 0 ? 0 : v;
    }
    final v = rd.round((f - (doc * 100 / dp)) * 100) / 100;
    return v < 0 ? 0 : v;
  }

  double payDoc(_P p) {
    if (p.containsKey('_docAmount')) return _n0(p['_docAmount']);
    final f = full(p), lab = payLab(p);
    return rd.round((f - lab) * dp / 100 * 100) / 100;
  }

  double payClin(_P p) {
    final v = rd.round((full(p) - payLab(p) - payDoc(p)) * 100) / 100;
    return v < 0 ? 0 : v;
  }

  double pdDoc(_P p) =>
      p.containsKey('_docAmount') ? _n0(p['_docAmount']) : _n0(p['amount']);

  String? clinicOf(_P p) {
    final v = p['clinic'];
    return v is String ? v : null;
  }

  final recs = [for (final p in live('records')) if (inMonth(p['date'])) p];
  final pros = [for (final p in live('prosthetics')) if (inMonth(p['date'])) p];

  // مصروفات الشهر (عمودُ REAL: رقمٌ أو نصٌّ رقميٌّ ASCII وإلا 0).
  double expAmt(Object? v) {
    if (v is num) return v.toDouble();
    if (v is String &&
        RegExp(r'^[+-]?([0-9]+[.]?[0-9]*|[.][0-9]+)$').hasMatch(_ws(v))) {
      return double.parse(_ws(v));
    }
    return 0;
  }

  var expC = 0;
  for (final p in live('expenses')) {
    final d = p['date'];
    if (d == null) continue;
    final s = '$d';
    if (s.compareTo('$month-01') >= 0 && s.compareTo('$nx-01') < 0) {
      expC += c(expAmt(p['amount']));
    }
  }


  // yr/analyses: isAnalysis (true/1/'1'/'true') ويومُ الدخل.
  bool anFlag(Object? v) => v == true || v == 1 || v == '1' || v == 'true';
  var anRevC = 0;
  for (final p in live('records')) {
    if (!anFlag(p['isAnalysis'])) continue;
    final inc = p['incomeDate'];
    final useInc = !deviations.contains('ignoreIncomeDate') &&
        inc != null &&
        _ws('$inc').isNotEmpty &&
        '$inc' != 'null';
    final eff = useInc ? '$inc' : '${p['date'] ?? ''}';
    if (eff.startsWith(month)) anRevC += c(_n0(p['amount']));
  }

  // أسماءُ العيادات: نصّيةٌ غيرُ فارغة من سجلات/تركيبات الشهر.
  final names = <String>{
    for (final p in [...recs, ...pros])
      if (clinicOf(p) != null && clinicOf(p)!.isNotEmpty) clinicOf(p)!,
  };

  _Agg agg(String? clinic) {
    final a = _Agg();
    for (final p in recs) {
      if (clinic != null && clinicOf(p) != clinic) continue;
      final an = _truthy(p['isAnalysis']);
      final docOnly = _ws('${p['service'] ?? 'null'}') == 'مراجعة';
      final isDebt = _truthy(p['isDebt']), isPros = _truthy(p['isPros']);
      final isDp = _truthy(p['isDebtPayment']);
      final payLit = p['payment'] is String && p['payment'] == 'دين';
      var pd = false;
      if (isDp && _truthy(p['debtId']) && p['debtId'] is String) {
        final d = debtsById[p['debtId']];
        pd = d != null && d['type'] == 'prosthetic';
      }
      final cash = isCash(p['payment']);
      final amtF = _n0(p['amount']);
      final amtC = c(amtF);
      final fa = !an && !docOnly && !isDebt && !isPros && !isDp && !payLit;
      final fb = isDp && !pd;
      final fe = !an && !isDebt && !isPros && !isDp && !payLit;
      if (fa) a.recCount++;
      if (fa || fb) {
        if (cash) {
          a.cashC += amtC;
        } else {
          a.xferC += amtC;
        }
        a.shareRawC += rd.scaled(pct(p), amtC, 100);
      }
      if (fb) {
        a.bCount++;
        if (cash) {
          a.bCashC += amtC;
        } else {
          a.bXferC += amtC;
        }
      }
      if (pd) {
        a.cCount++;
        a.pdFullC += c(full(p));
        a.pdLabC += c(payLab(p));
        a.pdClinC += c(payClin(p));
        a.pdDocC += c(pdDoc(p));
        if (cash) {
          a.pdDocCashC += c(pdDoc(p));
        } else {
          a.pdDocXferC += c(pdDoc(p));
        }
        a.pdAmtC += amtC;
      }
      if (fe) {
        if (cash) {
          a.eCashC += amtC;
        } else {
          a.eXferC += amtC;
        }
      }
      if (an) {
        if (cash) {
          a.anCashC += amtC;
        } else {
          a.anXferC += amtC;
        }
      }
    }
    for (final p in pros) {
      if (clinic != null && clinicOf(p) != clinic) continue;
      a.prosCount++;
      if (_truthy(p['isDebt'])) continue;
      final cash = isCash(p['payment']);
      a.ndTotalC += c(_n0(p['total']));
      a.ndLabC += c(_n0(p['labValue']));
      a.ndClinC += c(_n0(p['clinicShare']));
      a.ndDocC += c(_n0(p['doctorShare']));
      if (cash) {
        a.ndDocCashC += c(_n0(p['doctorShare']));
      } else {
        a.ndDocXferC += c(_n0(p['doctorShare']));
      }
    }
    return a;
  }

  // مشتقّاتُ مجموعةٍ.
  ({
    int docRec,
    int totalC,
    int recClinC,
    int prosRevC,
    int labC,
    int prosClinC,
    int pcashC,
    int pxferC,
    int pdocC,
    int grandC,
    int doctorC,
    int clinicC,
  }) derive(_Agg a) {
    final totalC = a.cashC + a.xferC;
    final s = a.shareRawC;
    final docRec = s >= 0 ? (s + 50) ~/ 100 : -((-s + 50) ~/ 100);
    final prosRevC = a.ndTotalC + a.pdFullC;
    final pcashC = a.ndDocCashC + a.pdDocCashC;
    final pxferC = a.ndDocXferC + a.pdDocXferC;
    final pdocC = pcashC + pxferC;
    final recClinC = totalC - docRec * 100;
    final prosClinC = a.ndClinC + a.pdClinC;
    return (
      docRec: docRec,
      totalC: totalC,
      recClinC: recClinC,
      prosRevC: prosRevC,
      labC: a.ndLabC + a.pdLabC,
      prosClinC: prosClinC,
      pcashC: pcashC,
      pxferC: pxferC,
      pdocC: pdocC,
      grandC: totalC + prosRevC,
      doctorC: docRec * 100 + pdocC,
      clinicC: recClinC + prosClinC,
    );
  }

  // uses_fallback.
  bool frozen(_P p) {
    final s = p['_rateSnapshot'];
    return s is Map && _js(s['doctorPct']).isFinite;
  }

  var uses = false;
  for (final p in [...recs, ...pros]) {
    if (!frozen(p)) uses = true;
  }
  if (!uses) {
    for (final p in live('records')) {
      if (!inMonth(p['date']) &&
          inMonth(p['incomeDate']) &&
          _truthy(p['isAnalysis']) &&
          !frozen(p)) {
        uses = true;
      }
    }
  }

  List<ServerSnapshotRow> build(double usePct, {required bool all}) {
    // نعيد حسابَ الدوال المعتمدة على النسبة بنسبةٍ بديلة (لمسبار uses_fallback).
    return fakeComputeMoneyMonth(
        rows: rows,
        month: month,
        doctorPct: usePct,
        deviations: deviations,
        memberClinics: null);
  }

  if (!uses && !_probing) {
    _probing = true;
    try {
      String sig(List<ServerSnapshotRow> l) => (l
              .map((r) => '${r.clinicKey}=${_canon(r.fields)}')
              .toList()
            ..sort())
          .join('|');
      uses = sig(build(0, all: true)) != sig(build(100, all: true));
    } finally {
      _probing = false;
    }
  }

  final out = <ServerSnapshotRow>[];
  ServerSnapshotRow row(String key, Map<String, Object?> f) =>
      ServerSnapshotRow(
        clinicKey: key,
        month: month,
        calcVersion: kFakeComputeCalcVersion,
        fields: f,
        usesFallback: uses,
        doctorPct: doctorPct,
      );

  if (memberClinics == null) {
    final a = agg(null);
    final d = derive(a);
    final archProsC = a.ndTotalC + a.pdAmtC;
    out.add(row('*', {
      'report/recCount': a.recCount,
      'report/recCash': a.cashC,
      'report/recXfer': a.xferC,
      'report/recTotal': d.totalC,
      'report/recDoctor': d.docRec * 100,
      'report/recClinic': d.recClinC,
      'report/prosCount': a.prosCount,
      'report/prosRevenue': d.prosRevC,
      'report/prosLabCost': d.labC,
      'report/prosProfit': d.prosRevC - d.labC,
      'report/prosDoctor': d.pdocC,
      'report/prosClinic': d.prosClinC,
      'report/doctorTotal': d.doctorC,
      'report/clinicTotal': d.clinicC,
      'report/grandTotal': d.grandC,
      'treasury/cash': a.cashC,
      'treasury/xfer': a.xferC,
      'treasury/prosDoc': a.ndDocC + a.pdDocC,
      'treasury/prosPaid': d.prosRevC,
      'treasury/grand': a.cashC + a.xferC + d.prosRevC,
      'analyses/total': a.anCashC + a.anXferC,
      'analyses/cash': a.anCashC,
      'analyses/transfer': a.anXferC,
      'archive/cash': a.cashC,
      'archive/xfer': a.xferC,
      'archive/prosDoc': d.pdocC,
      'archive/prosTotal': archProsC,
      'archive/total': a.cashC + a.xferC + archProsC,
      'archive/inMem':
          (a.recCount + a.bCount + a.cCount + a.prosCount) > 0 ? 1 : 0,
      'yt/cash': a.eCashC + a.bCashC,
      'yt/xfer': a.eXferC + a.bXferC,
      'yt/prosDoc': d.pdocC,
      'yt/prosCash': d.pcashC,
      'yt/prosXfer': d.pxferC,
      'yr/analyses': anRevC,
      'exp/total': expC,
    }));
  }

  final cl = <({String nm, int grand, int doc, int clin, int lab})>[];
  for (final nm in names) {
    final d = derive(agg(nm));
    if (d.grandC != 0 || d.doctorC != 0 || d.clinicC != 0) {
      cl.add((nm: nm, grand: d.grandC, doc: d.doctorC, clin: d.clinicC, lab: d.labC));
    }
  }
  cl.sort((x, y) {
    final k = y.grand.compareTo(x.grand);
    return k != 0 ? k : x.nm.compareTo(y.nm);
  });
  for (var i = 0; i < cl.length; i++) {
    final x = cl[i];
    if (memberClinics != null && !memberClinics.contains(x.nm)) continue;
    out.add(row('c:${x.nm}', {
      'revenue': x.grand,
      'doctor': x.doc,
      'clinicShare': x.clin,
      'lab': x.lab,
      'ord': i,
    }));
  }
  return out;
}

bool _probing = false;

String _canon(Map<String, Object?> f) =>
    (f.entries.map((e) => '${e.key}:${e.value}').toList()..sort()).join(',');

