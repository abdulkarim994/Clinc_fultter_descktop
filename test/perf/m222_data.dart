/// م222 — مولّدُ بياناتٍ اصطناعيةٍ واقعيةٍ لقياس الأداء تحت حمل.
///
///  **حتميٌّ ببذرةٍ ثابتة**: نفسُ البذرة ⇒ نفسُ الصفوف بايتاً ببايت، فالقياسُ
///  قابلٌ للإعادة والمقارنة بين مرحلةٍ وأخرى.
///
///  ## الحقيقةُ المرجعية — لماذا هي مستقلّةٌ فعلاً
///
///  المولّدُ **لا يُعيد تنفيذَ شرطِ الدخل** ليحسب المتوقَّع (فذلك يستنسخ العيبَ
///  إن وُجد). بل يسجّل **النيّةَ لحظةَ التوليد**: حين يخلق «زيارةً مدفوعةً كاشاً
///  بـ150 في 2026-06-03» يضيف 150 إلى `cash` لذلك الشهر مباشرةً. فإن اختلف
///  ناتجُ SQL عن هذا فأحدُ الأمرين خطأ — وأيُّهما كان فهو **اكتشاف**، لا شيءٌ
///  يُسكَت بتعديل الحقيقة.
///
///  ## قيودٌ مستخرَجةٌ من الشيفرة لا مفترَضة
///
///   • الأموالُ **عشريةٌ** في التخزين والنقل (`money.dart:18-25`) بمنزلتين.
///   • كلُّ الأعلام (`isDebt` · `isPros` · `isDebtPayment` · `isAnalysis` ·
///     `isBreak` · `est_manual`) **أعدادٌ 0/1 لا قيمٌ منطقية** — قيمةٌ منطقية
///     تنجو محلياً وتُفسد تقريرَ الخادم.
///   • **إيرادُ التركيبات في مدوّنة `total` لا في العمود `amount`** — مسارُ
///     الكتابة الحقيقي لا يملأ العمودَ أبداً، و`getMonthlyTotals` يقرأ المدوّنة
///     وحدَها. الخطأُ هنا يجعل كلَّ تقارير التركيبات صفراً.
///   • **الدَّينُ يحتاج `date` و`clinic` في المدوّنة** — لا عمودَ لهما، ومن
///     دونهما يصير الدَّينُ غيرَ مرئيٍّ للتقارير الشهرية ولكلِّ شرائح الخزينة.
///   • **`installments` هي مصدرُ الحقيقة**: `recomputeDebts` يُعيد اشتقاقَ
///     `paidAmount`/`remaining`/`status` منها. فمجموعُها يجب أن يساوي
///     `paid_amount` وإلا أعاد التطبيقُ كتابةَ المجاميع.
///   • `id` المريض = `TRIM(name)` حين هويةُ الهاتف مطفأة (وهي المفترَض) ⇒
///     **الأسماءُ يجب أن تكون فريدة** وإلا تصادمت المفاتيح.
library;

import 'dart:convert';
import 'dart:math';

typedef JMap = Map<String, Object?>;

/// نافذةُ البيانات المطلوبة من المالك.
const kM222Start = '2026-05-01';
const kM222End = '2026-08-27';

/// وسمُ الجولة — يسمح بحذف كلِّ الصفوف بجملةٍ واحدة.
const kM222TestRunId = 'm222';

/// بادئةُ المعرّفات: `t222-<entity>-<n>` — تمييزٌ بصريٌّ فوريٌّ في القاعدة.
const kM222IdPrefix = 't222';

/// العياداتُ الثلاثُ **القائمةُ فعلاً** في حساب الاختبار. لا نُنشئ عيادةً
/// جديدة: ذلك يمسّ إعداداته ويستفزّ حارسَ حدِّ العيادات.
const kM222Clinics = ['55', 'تتنت', 'ع6'];

const _cash = 'كاش';
const _xfer = 'تحويل';
const _debtPay = 'دين';

/// ─── الحقيقةُ المرجعية ────────────────────────────────────────────────────

class MonthTruth {
  double recCash = 0; // زياراتٌ مدفوعةٌ كاشاً + دفعاتُ ديونٍ عادية كاشاً
  double recXfer = 0;
  double analyses = 0; // صفوفُ التحاليل (تُحسب منفصلةً بحكم التصميم)
  double debtOpenRemaining = 0; // متبقّي الديون غيرِ المسدّدة
  int debtOpenCount = 0;
  double prosRevenue = 0; // مدوّنة total للتركيبات
  double prosLab = 0;
  double expTotal = 0;
  double expCash = 0;
  int recordCount = 0;

  double get recTotal => _q(recCash + recXfer);
}

double _q(double v) => (v * 100).round() / 100;

class GroundTruth {
  final Map<String, MonthTruth> months = {};
  final Map<String, int> counts = {};
  MonthTruth m(String ym) => months.putIfAbsent(ym, MonthTruth.new);
  int get totalRows => counts.values.fold(0, (a, b) => a + b);
}

class GenResult {
  GenResult(this.rows, this.truth);
  final Map<String, List<JMap>> rows;
  final GroundTruth truth;
}

/// ─── المولّد ──────────────────────────────────────────────────────────────

class M222Generator {
  M222Generator({required this.total, this.seed = 222});

  final int total;
  final int seed;

  late Random _r;
  late List<String> _days;
  int _n = 0;

  String _id(String kind) => '$kIdP-$kind-${_n++}';
  static const kIdP = kM222IdPrefix;

  /// نِسَبٌ توزيعية واقعية لعيادةٍ عاملة: السجلاتُ أكثرُ شيءٍ، ثم المواعيد.
  static const _mix = {
    'patients': 0.075,
    'records': 0.425,
    'appointments': 0.160,
    'debts': 0.080,
    'prosthetics': 0.070,
    'expenses': 0.090,
    'queue_patients': 0.100,
  };

  GenResult build() {
    _r = Random(seed);
    _n = 0;
    _days = _dayRange(kM222Start, kM222End);

    final want = <String, int>{};
    var assigned = 0;
    final keys = _mix.keys.toList();
    for (var i = 0; i < keys.length; i++) {
      if (i == keys.length - 1) {
        want[keys[i]] = total - assigned; // الأخيرُ يمتصّ الكسور فالمجموعُ دقيق
      } else {
        final c = (total * _mix[keys[i]]!).round();
        want[keys[i]] = c;
        assigned += c;
      }
    }

    final truth = GroundTruth();
    final out = <String, List<JMap>>{};

    // ١) المرضى — أسماءٌ فريدةٌ لأن المفتاحَ هو الاسم.
    final patients = _genPatients(want['patients']!);
    // ٢) السجلات + الديون + التركيبات: مترابطة، فتُولَّد معاً.
    final linked = _genLinked(
      patients: patients,
      nRecords: want['records']!,
      nDebts: want['debts']!,
      nPros: want['prosthetics']!,
      truth: truth,
    );
    final appts = _genAppointments(want['appointments']!, patients);
    final expenses = _genExpenses(want['expenses']!, truth);
    final queue = _genQueue(want['queue_patients']!, patients);

    // آخرُ زيارةٍ لكلِّ مريض تُملأ من سجلاته فعلاً (لا قيمةٌ عشوائية).
    final lastVisit = <String, String>{};
    for (final r in linked['records']!) {
      final pn = '${r['patient_name']}';
      final d = '${r['date']}';
      if (lastVisit[pn] == null || d.compareTo(lastVisit[pn]!) > 0) {
        lastVisit[pn] = d;
      }
    }
    for (final p in patients) {
      final lv = lastVisit['${p['name']}'];
      if (lv != null) p['last_visit'] = lv;
    }

    out['patients'] = patients;
    out['records'] = linked['records']!;
    out['debts'] = linked['debts']!;
    out['prosthetics'] = linked['prosthetics']!;
    out['appointments'] = appts;
    out['expenses'] = expenses;
    out['queue_patients'] = queue;

    // متبقّي الديون المفتوحة يُنسب لشهرِ تاريخِ الدَّين (كما يقرؤه التقرير).
    for (final d in out['debts']!) {
      final blob = jsonDecode('${d['data']}') as JMap;
      final st = '${d['status']}';
      if (st != 'paid') {
        final ym = '${blob['date']}'.substring(0, 7);
        final t = truth.m(ym);
        t.debtOpenRemaining = _q(t.debtOpenRemaining +
            (d['remaining'] as num).toDouble());
        t.debtOpenCount++;
      }
    }

    for (final e in out.entries) {
      truth.counts[e.key] = e.value.length;
    }
    return GenResult(out, truth);
  }

  // ── مرافق ───────────────────────────────────────────────────────────────

  static List<String> _dayRange(String from, String to) {
    final a = DateTime.parse(from);
    final b = DateTime.parse(to);
    final out = <String>[];
    for (var d = a; !d.isAfter(b); d = d.add(const Duration(days: 1))) {
      out.add(_ymd(d));
    }
    return out;
  }

  static String _ymd(DateTime d) =>
      '${d.year}-${d.month.toString().padLeft(2, '0')}'
      '-${d.day.toString().padLeft(2, '0')}';

  /// يومٌ واقعيُّ الكثافة: الجمعةُ أهدأُ بكثير، والسبتُ أعلى.
  String _workDay() {
    for (var tries = 0; tries < 8; tries++) {
      final d = _days[_r.nextInt(_days.length)];
      final w = DateTime.parse(d).weekday;
      if (w == DateTime.friday && _r.nextDouble() < 0.82) continue;
      if (w == DateTime.saturday && _r.nextDouble() < 0.10) continue;
      return d;
    }
    return _days[_r.nextInt(_days.length)];
  }

  String _clinic() => kM222Clinics[_r.nextInt(kM222Clinics.length)];

  /// مبلغٌ عشريٌّ بمنزلتين في نطاقٍ واقعي.
  double _amt(double lo, double hi) {
    final v = lo + _r.nextDouble() * (hi - lo);
    // أغلبُ المبالغ الحقيقية أرقامٌ مستديرة — نحاكي ذلك.
    if (_r.nextDouble() < 0.72) return (v / 5).round() * 5.0;
    return _q(v);
  }

  String _hlc(int i) => '${1746057600000 + i * 997}:${i % 1000}:dM222TEST';

  /// صفٌّ يقرؤه التطبيقُ كأنه **وصل من الخادم ونظيف**.
  JMap _sync(JMap row, int i) => {
        ...row,
        '_hlc': _hlc(i),
        '_dirty': 0,
        '_deleted': 0,
        '_origin': 'dM222TEST',
        'server_seq': 900000 + i,
      };

  // ── المرضى ──────────────────────────────────────────────────────────────

  static const _first = [
    'محمد','أحمد','علي','عمر','يوسف','خالد','إبراهيم','مصطفى','حسن','حسين',
    'عبدالله','عبدالرحمن','طارق','سامي','رامي','زياد','فادي','نبيل','وليد','ماهر',
    'فاطمة','عائشة','مريم','زينب','خديجة','نور','هدى','سارة','ليلى','أمل',
    'سعاد','نجاة','سلمى','رقية','هناء','إيمان','ريم','دعاء','آية','جميلة',
  ];
  static const _father = [
    'محمد','علي','أحمد','سالم','مفتاح','الصادق','المهدي','عبدالسلام','بشير','رمضان',
    'إدريس','ميلاد','عياد','الطاهر','عثمان','جمعة','فرج','خليفة','منصور','نوري',
  ];
  static const _family = [
    'الزوي','الفيتوري','بن سعيد','المصراتي','الترهوني','القذافي','بن نصر','الشريف',
    'العبيدي','الورفلي','المغربي','الزنتاني','السويحلي','الدرسي','بوشناف','قنيوة',
    'الحاسي','الكيلاني','بن عامر','الجربي','العماري','النعاس','بيت المال','الشلوي',
  ];

  List<JMap> _genPatients(int n) {
    final out = <JMap>[];
    final used = <String>{};
    var i = 0;
    while (out.length < n) {
      var name = '${_first[_r.nextInt(_first.length)]} '
          '${_father[_r.nextInt(_father.length)]} '
          '${_family[_r.nextInt(_family.length)]}';
      // س0 — حوضُ الأسماء الثلاثية 19,200 اسماً فقط (40×20×24): فوق ذلك كانت
      // الحلقةُ **لا تنتهي أبداً** (300 ألف صفٍّ فما فوق تعلّق التوليدَ بلا
      // رسالة). فوق 15 ألف مريضٍ نضيف جدّاً رابعاً (×20 ⇒ 384 ألف اسم). وتحتها
      // لا يتغيّر شيءٌ: نفسُ البذرة ⇒ نفسُ الأسماء.
      if (n > 15000) name = '$name ${_father[_r.nextInt(_father.length)]}';
      if (!used.add(name)) continue; // المفتاحُ هو الاسم ⇒ الفرادةُ إلزامية
      final phone = '09${_r.nextInt(9) + 1}'
          '${_r.nextInt(10000000).toString().padLeft(7, '0')}';
      final clinic = _clinic();
      out.add(_sync({
        'id': name,
        'patient_id': name,
        'name': name,
        'phone': phone,
        'notes': _r.nextDouble() < 0.12 ? 'حساسية بنسلين' : '',
        'last_visit': _days.first,
        'clinic_id': clinic,
        'created_at': '${_days.first}T08:00:00.000Z',
        'updated_at': '${_days.last}T08:00:00.000Z',
        '_mod': 1746057600000 + i,
        'data': jsonEncode({'test_run_id': kM222TestRunId, 'clinic': clinic}),
      }, i));
      i++;
    }
    return out;
  }

  // ── السجلات والديون والتركيبات (مترابطة) ────────────────────────────────

  Map<String, List<JMap>> _genLinked({
    required List<JMap> patients,
    required int nRecords,
    required int nDebts,
    required int nPros,
    required GroundTruth truth,
  }) {
    final records = <JMap>[];
    final debts = <JMap>[];
    final pros = <JMap>[];

    String pName() => '${patients[_r.nextInt(patients.length)]['name']}';

    // (١) التركيبات أولاً — بعضُها يولّد ديناً.
    for (var i = 0; i < nPros; i++) {
      final date = _workDay();
      final ym = date.substring(0, 7);
      final clinic = _clinic();
      final name = pName();
      final totalV = _amt(300, 4500);
      final lab = _q(totalV * (0.20 + _r.nextDouble() * 0.25));
      final isDebt = _r.nextDouble() < 0.34 ? 1 : 0;
      final payment = isDebt == 1 ? _debtPay : (_r.nextDouble() < 0.7 ? _cash : _xfer);
      final docShare = _q((totalV - lab) * 0.5);
      final id = _id('pros');
      final blob = <String, Object?>{
        'test_run_id': kM222TestRunId,
        'name': name,
        'clinic': clinic,
        // ⚠ الإيرادُ هنا — لا في العمود `amount`.
        'total': totalV,
        'labValue': lab,
        'doctorShare': docShare,
        'clinicShare': _q(totalV - lab - docShare),
        'payment': payment,
        'isDebt': isDebt, // عددٌ لا قيمةٌ منطقية
        'prosType': ['زيركون', 'بورسلين', 'طقم كامل', 'جسر', 'قشرة'][_r.nextInt(5)],
        'labName': ['مختبر النور', 'مختبر الأمل', 'مختبر دنتال'][_r.nextInt(3)],
        'labStatus': ['sent', 'received', 'delivered'][_r.nextInt(3)],
        'prosUnits': _r.nextInt(6) + 1,
        '_rateSnapshot': {'doctorPct': 50},
        '_t': 'p',
        '_activityAt': 1746057600000 + i * 997,
      };
      pros.add(_sync({
        'id': id,
        'patient_name': name,
        'patient_id': name,
        'date': date,
        'clinic_id': clinic,
        'amount': 0, // مطابقةٌ للواقع: مسارُ الكتابة لا يملأ العمود
        'created_at': '${date}T09:00:00.000Z',
        'updated_at': '${date}T09:00:00.000Z',
        '_mod': 1746057600000 + i * 997,
        'data': jsonEncode(blob),
      }, i));

      final t = truth.m(ym);
      t.prosRevenue = _q(t.prosRevenue + totalV);
      t.prosLab = _q(t.prosLab + lab);

      if (isDebt == 1 && debts.length < nDebts) {
        debts.add(_debtRow(
          type: 'prosthetic',
          date: date,
          clinic: clinic,
          name: name,
          totalV: totalV,
          prostheticId: id,
          recordId: null,
          i: debts.length,
        ));
      }
    }

    // س0 — عند أكثر من 50 ألف سجلٍّ كان `debts.where(...).toList()` داخل
    // حلقة السجلات (O(سجلات × ديون)) يجعل التوليد تربيعياً: 20 ألفاً = ثانية
    // و1 مليون = ساعة. فنُبقي قائمةَ فهارسِ الديون المفتوحة ونحدّثها (إزالةٌ
    // بتبديل الأخير). ≤50 ألف: المسارُ القديمُ حرفياً فلا تتغيّر أيُّ
    // بيانات مولَّدة سابقاً (البذرةُ نفسُها ⇒ النتيجةُ نفسُها).
    final fastOpen = nRecords > 50000;
    final openIdx = <int>[
      if (fastOpen)
        for (var k = 0; k < debts.length; k++)
          if ('${debts[k]['status']}' != 'paid') k,
    ];
    // (٢) السجلات: زياراتٌ مدفوعة · زياراتُ دين · تحاليل · دفعاتُ ديون.
    final visitIds = <String>[];
    for (var i = 0; i < nRecords; i++) {
      final roll = _r.nextDouble();
      final date = _workDay();
      final ym = date.substring(0, 7);
      final clinic = _clinic();
      final name = pName();
      final t = truth.m(ym);
      t.recordCount++;

      if (roll < 0.62) {
        // زيارةٌ مدفوعة — الدخلُ الأساسي.
        final amount = _amt(40, 900);
        final payment = _r.nextDouble() < 0.74 ? _cash : _xfer;
        final id = _id('rec');
        visitIds.add(id);
        records.add(_recRow(
          id: id, name: name, date: date, clinic: clinic, amount: amount,
          payment: payment, service: _service(), i: i,
          extra: {'_rateSnapshot': {'doctorPct': 50}},
        ));
        if (payment == _cash) {
          t.recCash = _q(t.recCash + amount);
        } else {
          t.recXfer = _q(t.recXfer + amount);
        }
      } else if (roll < 0.74) {
        // زيارةٌ بدين: لا تُحتسب دخلاً، وتولّد صفَّ دين.
        final amount = _amt(150, 2200);
        final id = _id('rec');
        visitIds.add(id);
        final debtId = debts.length < nDebts
            ? (debts..add(_debtRow(
                  type: 'regular', date: date, clinic: clinic, name: name,
                  totalV: amount, prostheticId: null, recordId: id,
                  i: debts.length)))
                .last['id']
            : null;
        records.add(_recRow(
          id: id, name: name, date: date, clinic: clinic, amount: amount,
          payment: _debtPay, service: 'دفعة أولى (دين)', i: i,
          cols: {'isDebt': 1, if (debtId != null) 'debtId': '$debtId'},
          extra: {'_rateSnapshot': {'doctorPct': 50}},
        ));
      } else if (roll < 0.86) {
        // تحليلٌ مربوطٌ بزيارة — يُحسب في مسارٍ منفصلٍ بحكم التصميم.
        final amount = _amt(20, 260);
        final payment = _r.nextDouble() < 0.8 ? _cash : _xfer;
        final id = _id('rec');
        records.add(_recRow(
          id: id, name: name, date: date, clinic: clinic, amount: amount,
          payment: payment, service: 'تحاليل', i: i,
          extra: {
            'isAnalysis': 1,
            'analysisName': ['CBC', 'سكر صائم', 'فيتامين د', 'وظائف كبد'][_r.nextInt(4)],
            if (visitIds.isNotEmpty) 'analysisOf': visitIds[_r.nextInt(visitIds.length)],
          },
        ));
        t.analyses = _q(t.analyses + amount);
      } else {
        // دفعةُ قسطٍ على دينٍ قائم.
        final open = fastOpen
            ? const <JMap>[]
            : debts.where((d) => '${d['status']}' != 'paid').toList();
        final openCount = fastOpen ? openIdx.length : open.length;
        if (openCount == 0) {
          final amount = _amt(40, 900);
          final payment = _r.nextDouble() < 0.74 ? _cash : _xfer;
          final id = _id('rec');
          visitIds.add(id);
          records.add(_recRow(
            id: id, name: name, date: date, clinic: clinic, amount: amount,
            payment: payment, service: _service(), i: i,
          ));
          if (payment == _cash) {
            t.recCash = _q(t.recCash + amount);
          } else {
            t.recXfer = _q(t.recXfer + amount);
          }
          continue;
        }
        final pickPos = _r.nextInt(openCount);
        final debt = fastOpen ? debts[openIdx[pickPos]] : open[pickPos];
        final blob = jsonDecode('${debt['data']}') as JMap;
        final rem = (debt['remaining'] as num).toDouble();
        if (rem <= 0.02) continue;
        final pay = _q(min(rem, _amt(30, max(40, rem))));
        final payment = _r.nextDouble() < 0.8 ? _cash : _xfer;
        final isPros = '${blob['type']}' == 'prosthetic';
        final recId = _id('rec');
        final docAmt = isPros ? _q(pay * 0.5) : pay;
        records.add(_recRow(
          id: recId,
          name: '${blob['name']}',
          date: date,
          clinic: '${blob['clinic']}',
          amount: pay,
          payment: payment,
          service: isPros ? 'تركيبات (دفعة دين)' : 'دفعة دين',
          i: i,
          cols: {'isDebtPayment': 1, 'debtId': '${debt['id']}'},
          extra: {
            'debtPaymentType': pay >= rem - 0.01 ? 'full' : 'partial',
            '_docAmount': docAmt,
          },
        ));
        // تحديثُ الدَّين: القسطُ مصدرُ الحقيقة.
        final insts = (blob['installments'] as List).cast<JMap>();
        insts.add({
          'id': _id('inst'),
          'amount': pay,
          'date': date,
          'payment': payment,
          'recordId': recId,
          'createdAt': 1746057600000 + i * 997,
        });
        final paid = _q(insts.fold<double>(
            0, (a, e) => a + (e['amount'] as num).toDouble()));
        final tot = (debt['total_amount'] as num).toDouble();
        final newRem = _q(max(0, tot - paid));
        blob['installments'] = insts;
        blob['paidAmount'] = paid;
        blob['paid_amount'] = paid;
        blob['remaining'] = newRem;
        debt['paid_amount'] = paid;
        debt['remaining'] = newRem;
        debt['status'] =
            newRem <= 0.01 ? 'paid' : (paid > 0.01 ? 'partial' : 'unpaid');
        if (fastOpen && '${debt['status']}' == 'paid') {
          openIdx[pickPos] = openIdx.last;
          openIdx.removeLast();
        }
        debt['data'] = jsonEncode(blob);
        // النيّة: دفعةُ دينٍ **عادية** دخلٌ، ودفعةُ تركيباتٍ لا.
        if (!isPros) {
          if (payment == _cash) {
            t.recCash = _q(t.recCash + pay);
          } else {
            t.recXfer = _q(t.recXfer + pay);
          }
        }
      }
    }

    // (٣) استكمالُ عددِ الديون إن نقص (ديونٌ بلا سجلٍّ مقابل — واقعيٌّ أيضاً:
    //     دينٌ مُدخَلٌ يدوياً).
    while (debts.length < nDebts) {
      final date = _workDay();
      debts.add(_debtRow(
        type: _r.nextDouble() < 0.75 ? 'regular' : 'prosthetic',
        date: date, clinic: _clinic(), name: pName(),
        totalV: _amt(120, 1800), prostheticId: null, recordId: null,
        i: debts.length,
      ));
    }

    return {'records': records, 'debts': debts, 'prosthetics': pros};
  }

  static const _services = [
    'حشو', 'تنظيف جير', 'خلع', 'علاج عصب', 'تبييض', 'أشعة', 'كشف',
    'حشو تجميلي', 'تلبيسة', 'علاج لثة', 'خلع جراحي', 'مثبت تقويم',
  ];
  String _service() => _services[_r.nextInt(_services.length)];

  JMap _recRow({
    required String id,
    required String name,
    required String date,
    required String clinic,
    required double amount,
    required String payment,
    required String service,
    required int i,
    JMap cols = const {},
    JMap extra = const {},
  }) {
    // `incomeDate` يُكتب **فقط** حين يختلف عن `date` — كما في مسار الحفظ.
    final shifted = _r.nextDouble() < 0.06;
    final blob = <String, Object?>{
      'test_run_id': kM222TestRunId,
      'name': name,
      'clinic': clinic,
      if (shifted) 'incomeDate': _days[_r.nextInt(_days.length)],
      if (_r.nextDouble() < 0.10) 'notes': 'مراجعة بعد أسبوع',
      if (_r.nextDouble() < 0.08) 'appointment': _days[_r.nextInt(_days.length)],
      '_t': 'r',
      '_activityAt': 1746057600000 + i * 997,
      'createdBy': ['د. عبدالكريم', 'أ. سمية', 'أ. منال'][_r.nextInt(3)],
      ...extra,
    };
    return _sync({
      'id': id,
      'patient_name': name,
      'patient_id': name,
      'date': date,
      'service': service,
      'amount': amount,
      'clinic': clinic,
      'clinic_id': clinic,
      'payment': payment,
      'isDebt': 0,
      'isPros': 0,
      'isDebtPayment': 0,
      'created_at': '${date}T10:00:00.000Z',
      'updated_at': '${date}T10:00:00.000Z',
      '_mod': 1746057600000 + i * 997,
      ...cols,
      'data': jsonEncode(blob),
    }, i);
  }

  JMap _debtRow({
    required String type,
    required String date,
    required String clinic,
    required String name,
    required double totalV,
    required String? prostheticId,
    required String? recordId,
    required int i,
  }) {
    final id = _id('debt');
    final blob = <String, Object?>{
      'test_run_id': kM222TestRunId,
      'name': name,
      // ⚠ إلزاميّان: لا عمودَ لهما في `debts`.
      'date': date,
      'clinic': clinic,
      'type': type,
      'total': totalV,
      'totalAmount': totalV,
      'paidAmount': 0,
      'remaining': totalV,
      'installments': <JMap>[],
      'prostheticId': ?prostheticId,
      'recordId': ?recordId,
      if (type == 'prosthetic') 'labValue': _q(totalV * 0.3),
      if (type == 'prosthetic') 'labPaid': 0,
      'payment': _debtPay,
      'service': type == 'prosthetic' ? 'تركيبات' : _service(),
      '_t': 'd',
    };
    return _sync({
      'id': id,
      'patient_name': name,
      'patient_id': name,
      'total_amount': totalV,
      'paid_amount': 0,
      'remaining': totalV,
      'status': 'unpaid',
      'clinic_id': clinic,
      'created_at': '${date}T11:00:00.000Z',
      'updated_at': '${date}T11:00:00.000Z',
      '_mod': 1746057600000 + i * 991,
      'data': jsonEncode(blob),
    }, i);
  }

  // ── المواعيد ────────────────────────────────────────────────────────────

  List<JMap> _genAppointments(int n, List<JMap> patients) {
    final out = <JMap>[];
    // نافذةٌ تمتدّ بعد اليوم أيضاً — وإلا كان `getUpcoming` يقيس على فراغ.
    final future = _dayRange(kM222End,
        _ymd(DateTime.parse(kM222End).add(const Duration(days: 45))));
    const workflow = ['upcoming', 'confirmed', 'arrived', 'waiting',
      'in_treatment', 'completed'];
    const terminal = ['completed', 'cancelled', 'no_show'];
    for (var i = 0; i < n; i++) {
      final isFuture = _r.nextDouble() < 0.22;
      final date = isFuture ? future[_r.nextInt(future.length)] : _workDay();
      final name = '${patients[_r.nextInt(patients.length)]['name']}';
      final clinic = _clinic();
      final h = 9 + _r.nextInt(10);
      final m = [0, 15, 30, 45][_r.nextInt(4)];
      final status = isFuture
          ? workflow[_r.nextInt(2)]
          : (_r.nextDouble() < 0.72
              ? terminal[_r.nextInt(terminal.length)]
              : workflow[_r.nextInt(workflow.length)]);
      final isTerm = terminal.contains(status);
      final isBreak = _r.nextDouble() < 0.03 ? 1 : 0;
      out.add(_sync({
        'id': _id('appt'),
        'patient_name': isBreak == 1 ? 'استراحة' : name,
        'patient_id': isBreak == 1 ? 'استراحة' : name,
        'date': date,
        'time': '${h.toString().padLeft(2, '0')}:${m.toString().padLeft(2, '0')}',
        'service': isBreak == 1 ? 'استراحة' : _service(),
        'clinic': clinic,
        'clinic_id': clinic,
        'notes': '',
        'status': status,
        'created_at': '${date}T07:30:00.000Z',
        'updated_at': '${date}T07:30:00.000Z',
        '_mod': 1746057600000 + i * 983,
        'data': jsonEncode({
          'test_run_id': kM222TestRunId,
          'name': isBreak == 1 ? 'استراحة' : name,
          'durationMin': [15, 30, 45, 60][_r.nextInt(4)],
          'archivedOn': isTerm && !isFuture ? date : '',
          'isBreak': isBreak,
          '_t': 'a',
        }),
      }, i));
    }
    return out;
  }

  // ── المصروفات ───────────────────────────────────────────────────────────

  List<JMap> _genExpenses(int n, GroundTruth truth) {
    const cats = ['salary_withdrawal', 'cleaning', 'dental', 'other'];
    const titles = {
      'salary_withdrawal': 'سحب راتب',
      'cleaning': 'مواد تنظيف',
      'dental': 'مواد سنية',
      'other': 'مصروف نثري',
    };
    final employees = [for (var i = 0; i < 6; i++) '$kIdP-emp-$i'];
    final out = <JMap>[];
    for (var i = 0; i < n; i++) {
      final cat = cats[_r.nextInt(cats.length)];
      final date = _workDay();
      final ym = date.substring(0, 7);
      final amount = cat == 'salary_withdrawal'
          ? _amt(100, 1200)
          : _amt(15, 400);
      final isCash = _r.nextDouble() < 0.82;
      final clinic = _clinic();
      out.add(_sync({
        'id': _id('exp'),
        'clinic_id': clinic,
        'category': cat,
        'title': titles[cat],
        'amount': amount,
        'date': date,
        'employee_id': cat == 'salary_withdrawal'
            ? employees[_r.nextInt(employees.length)]
            : null,
        'payment': isCash ? _cash : _xfer,
        'note': '',
        'created_at': '${date}T18:00:00.000Z',
        'updated_at': '${date}T18:00:00.000Z',
        '_mod': 1746057600000 + i * 977,
        'data': jsonEncode(
            {'test_run_id': kM222TestRunId, 'createdBy': 'د. عبدالكريم'}),
      }, i));
      final t = truth.m(ym);
      t.expTotal = _q(t.expTotal + amount);
      if (isCash) t.expCash = _q(t.expCash + amount);
    }
    return out;
  }

  // ── طابور المرضى ────────────────────────────────────────────────────────

  List<JMap> _genQueue(int n, List<JMap> patients) {
    final out = <JMap>[];
    // `seq` يجب أن يكون متتالياً داخل (عيادة، يوم، فترة، حالة=waiting).
    final counters = <String, int>{};
    for (var i = 0; i < n; i++) {
      final date = _workDay();
      final clinic = _clinic();
      final period = _r.nextDouble() < 0.6 ? 'morning' : 'evening';
      final done = _r.nextDouble() < 0.68;
      final state = done ? 'done' : 'waiting';
      final key = '$clinic|$date|$period|$state';
      final seq = (counters[key] = (counters[key] ?? 0) + 1);
      final start = period == 'morning' ? 9 : 16;
      final mins = (seq - 1) * 15;
      final h = start + mins ~/ 60;
      final p = patients[_r.nextInt(patients.length)];
      out.add(_sync({
        'id': _id('q'),
        'clinic': clinic,
        'clinic_id': clinic,
        'date': date,
        'period': period,
        'seq': seq,
        'patient_name': '${p['name']}',
        'phone': '${p['phone']}',
        'status': _r.nextDouble() < 0.85 ? 'new' : 'review',
        'est_time': '${h.toString().padLeft(2, '0')}'
            ':${(mins % 60).toString().padLeft(2, '0')}',
        'est_manual': 0,
        'notes': '',
        'state': state,
        'archive_seq': done ? seq : null,
        'entered_at': done ? '${date}T${period == 'morning' ? '09' : '16'}:05:00.000Z' : null,
        'created_at': '${date}T08:00:00.000Z',
        'updated_at': '${date}T08:00:00.000Z',
        '_mod': 1746057600000 + i * 971,
        'data': jsonEncode({'test_run_id': kM222TestRunId}),
      }, i));
    }
    return out;
  }
}
