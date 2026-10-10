/// م472/P1-القائمة — **شاهدُ تكافؤِ القائمةِ المقصورة**: صفوفُ الأسماء
/// (مع إغلاقِ روابط الهوية) تُنتج بطاقاتٍ مطابقةً حرفياً لمسار
/// القراءاتِ الكاملةِ الستّ، في البحث والاحتياط معاً.
///
/// ## لماذا ثلاثةُ اختباراتٍ لا واحد
/// ١) **تكافؤُ الاحتياط** (بلا بحث: دَين/أرشفة/فرزات): المقصورُ يجب أن
///    **يطابق الكاملَ حقلاً بحقلٍ وترتيباً بترتيب** — وهذا هو مكسبُ البند
///    (لا ستُّ قراءاتٍ كاملةٍ عند كلِّ فلتر).
/// ٢) **تكافؤُ البحث**: الاستعلامُ يُطابَق نحيفاً على كون الأسماء ثم تُجلَب
///    صفوفُ المطابَق وحدَها — والناتجُ بعد الترشيح مطابقٌ للكامل.
/// ٣) **الشاهدُ السالبُ للإغلاق**: صفٌّ قديمٌ بلا `patient_id` يرث هاتفَه من
///    دَينٍ باسمٍ **مختلف** — فالجلبُ بالاسم وحده **يجب أن يفشل** (هويةٌ
///    زائفة)، ومع الإغلاق **يجب أن يطابق**. فالإغلاقُ حمْلٌ لا زينة.
///
/// ## البصمةُ المالية
/// مفتاحُ كلِّ بطاقة: الاسم|الهوية|العيادة|الإجمالي|الزيارات|آخرُ تاريخ|
/// مفتاحُ النشاط|آخرُ تعديل|أوّلُ عيادة|إجمالي الدَّين|متبقّيه|شارةُ الدَّين|
/// تركيبة|تقرير|الهواتف|الأرشفة — **صفرُ مساسٍ بأيِّ رقمٍ ماليّ**.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/features/patients/clinic_scope.dart'
    as cs;
import 'package:dental_clinic_flutter/features/patients/patients_logic.dart';
import 'package:dental_clinic_flutter/features/patients/scoped_list_rows.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

typedef JMap = Map<String, Object?>;

const _cx = 'عيادة النور';
const _cy = 'عيادة الشفاء';

String _cardKey(ClinicPatientRow r) => '${r.agg.name}|${r.agg.identity}|'
    '${r.agg.clinic}|${r.agg.total}|${r.agg.visitCount}|${r.agg.lastDate}|'
    '${r.agg.lastActivity}|${r.agg.lastMod}|${r.agg.firstClinic}|'
    '${r.agg.debtTotal}|${r.agg.debtRemaining}|${r.hasDebt}|${r.hasPros}|'
    '${r.hasReport}|${r.phones}|${r.archived}';

List<String> _keys(List<ClinicPatientRow> rows) =>
    [for (final r in rows) _cardKey(r)];

/// سجلٌّ عاديّ عبر مسار الكتابة (`upsertLocal` يختم `patient_id` من الاسم).
void _rec(
  Repositories repos, {
  required String id,
  required String name,
  required String clinic,
  String? pid,
  String? phone,
  String date = '2026-03-01',
  String service = 'كشف',
  num amount = 100,
  String? debtId,
}) {
  repos.records.upsertLocal(<String, Object?>{
    'id': id,
    'patient_id': pid ?? name,
    'patient_name': name,
    'name': name,
    'phone': ?phone,
    'date': date,
    'service': service,
    'amount': amount,
    'clinic': clinic,
    'debtId': ?debtId,
  });
}

/// دينٌ عبر مسار الكتابة (العيادةُ في الكتلة — لا عمودَ عيادةَ في الديون).
void _debt(
  Repositories repos, {
  required String id,
  required String name,
  required String clinic,
  String? phone,
  String status = 'unpaid',
  num total = 200,
  num paid = 0,
  String date = '2026-03-05',
}) {
  repos.debts.upsertLocal(<String, Object?>{
    'id': id,
    'patient_id': name,
    'patient_name': name,
    'name': name,
    'phone': ?phone,
    'clinic': clinic,
    'status': status,
    'total_amount': total,
    'paid_amount': paid,
    'date': date,
  });
}

/// تركيبةٌ عبر مسار الكتابة (العيادةُ في الكتلة — العمودُ `clinic_id`).
void _pros(
  Repositories repos, {
  required String id,
  required String name,
  required String clinic,
  String? phone,
  num total = 500,
}) {
  repos.prosthetics.upsertLocal(<String, Object?>{
    'id': id,
    'patient_id': name,
    'patient_name': name,
    'name': name,
    'phone': ?phone,
    'clinic': clinic,
    'total': total,
    'date': '2026-03-02',
  });
}

/// المسارُ القديمُ حرفياً (ستُّ قراءاتٍ كاملة: ثلاثٌ للخريطة وثلاثٌ
/// للجداول — `moneyTablesProvider` هو `getAll` الثلاث نفسُها).
List<ClinicPatientRow> _fullList(
  Repositories repos,
  String clinic, {
  Set<String> archivedKeys = const {},
}) {
  final recs = repos.records.getAll().cast<JMap>();
  final pros = repos.prosthetics.getAll().cast<JMap>();
  final dbts = repos.debts.getAll().cast<JMap>();
  final map = buildPatientMap(recs, pros, dbts, collectEntries: false);
  return clinicPatients(
    clinic,
    patientMap: map,
    records: recs,
    prosthetics: pros,
    debts: dbts,
    archivedKeys: archivedKeys,
  );
}

void main() {
  late Directory tmp;
  late LocalDb db;
  late Repositories repos;

  setUpAll(() {
    tmp = Directory.systemTemp.createTempSync('m472_sl_');
    db = LocalDb.open(p.join(tmp.path, 'd.db'), encryptionKey: 'a' * 64);
    db.setOwnerUid('m472');
    repos = Repositories(db);

    // ── أ: سميّان بنفس الاسم وهاتفين (انقسامُ هويةٍ حقيقيّ) ──
    _rec(repos, id: 'r-a1', name: 'أحمد محمد', clinic: _cx,
        phone: '0911111111', amount: 100, date: '2026-03-01');
    _pros(repos, id: 'p-a1', name: 'أحمد محمد', clinic: _cx,
        phone: '0911111111');
    _debt(repos, id: 'd-a1', name: 'أحمد محمد', clinic: _cx,
        phone: '0911111111', total: 200, paid: 50);
    _rec(repos, id: 'r-a2', name: 'أحمد محمد', clinic: _cx, pid: 'pid-A2',
        phone: '0922222222', amount: 300, date: '2026-01-01');

    // ── ج: عابرٌ للعيادات (الهاتفُ في Y والبطاقةُ في X) ──
    _rec(repos, id: 'r-cx', name: 'عابر للعيادات', clinic: _cx,
        amount: 120, date: '2026-04-01');
    _rec(repos, id: 'r-cy', name: 'عابر للعيادات', clinic: _cy,
        phone: '0955555555', amount: 80, date: '2026-04-02');

    // ── د: صفٌّ قديمٌ بلا `patient_id` يرث من دَينٍ باسمٍ مختلف ──
    // (صفوفُ المزامنةِ الخام لا تختم — فالخامُ لا `upsertLocal`.)
    repos.records.upsert(<String, Object?>{
      'id': 'r-old',
      'patient_name': 'قديم بلا معرف',
      'name': 'قديم بلا معرف',
      'date': '2024-05-01',
      'service': 'خلع',
      'amount': 150,
      'clinic': _cx,
      'debtId': 'd-old',
    });
    repos.debts.upsert(<String, Object?>{
      'id': 'd-old',
      'patient_name': 'اسم مختلف للدين',
      'name': 'اسم مختلف للدين',
      'phone': '0933333333',
      'clinic': _cx,
      'status': 'unpaid',
      'total_amount': 400,
      'paid_amount': 0,
      'date': '2024-05-02',
    });

    // ── شاراتُ الدَّين ──
    _rec(repos, id: 'r-f1', name: 'مدين مستحق', clinic: _cx, amount: 50,
        date: '2026-05-01');
    _debt(repos, id: 'd-f1', name: 'مدين مستحق', clinic: _cx,
        status: 'unpaid', total: 600, paid: 100);
    _rec(repos, id: 'r-f2', name: 'مسدد بالكامل', clinic: _cx, amount: 70,
        date: '2026-05-02');
    _debt(repos, id: 'd-f2', name: 'مسدد بالكامل', clinic: _cx,
        status: 'paid', total: 600, paid: 600);
    _rec(repos, id: 'r-f3', name: 'مدين عيادة أخرى', clinic: _cx, amount: 60,
        date: '2026-05-03');
    _debt(repos, id: 'd-f3', name: 'مدين عيادة أخرى', clinic: _cy,
        status: 'unpaid', total: 600, paid: 0);

    // ── مؤرشفٌ موحَّد بلا هاتف (المفتاحُ القديمُ «اسم|عيادة») ──
    _rec(repos, id: 'r-g', name: 'مؤرشف قديم', clinic: _cx, amount: 40,
        date: '2026-06-01');

    db.db.execute('ANALYZE');
  });

  tearDownAll(() {
    db.close();
    tmp.deleteSync(recursive: true);
  });

  group('بوّابةُ المقصور (نقيّةٌ بلا قاعدة)', () {
    test('اسمٌ بلا هاتف ⇒ الكاملُ كما كان', () {
      expect(useScopedClinicQuery(query: 'أحمد', phoneMode: true,
          flagEnabled: true), isFalse);
    });
    test('مفتاحٌ مطفأ ⇒ الكاملُ كما كان', () {
      expect(useScopedClinicQuery(query: 'أحمد', phoneMode: false,
          flagEnabled: false), isFalse);
    });
    test('استعلامٌ فارغ ⇒ ليس مقصوراً', () {
      expect(useScopedClinicQuery(query: '   ', phoneMode: false,
          flagEnabled: true), isFalse);
    });
    test('اسمٌ ومفتاحٌ مشتغل ⇒ مقصور', () {
      expect(useScopedClinicQuery(query: 'أحمد', phoneMode: false,
          flagEnabled: true), isTrue);
    });
  });

  group('تكافؤُ الاحتياط (بلا بحث)', () {
    test('الصفوفُ المقصورةُ مجموعةٌ بلا تكرار', () {
      final rows = scopedRowsForNames(allClinicNames(_cx, repos), repos);
      for (final t in [rows.records, rows.prosthetics, rows.debts]) {
        final ids = [for (final r in t) '${r['id']}'];
        expect(ids.toSet().length, ids.length,
            reason: 'تكرارُ معرّفٍ يُضاعف المجاميع');
      }
    });

    test('المرشّحاتُ كلُّها: مطابقةٌ حقلاً بحقلٍ وترتيباً بترتيب', () {
      final full = _fullList(repos, _cx);
      final scoped = clinicScopedRows(_cx, repos);
      expect(scoped, isNotEmpty);
      // بلا مرشّح (الفرزُ الافتراضيّ).
      expect(_keys(scoped), _keys(full));
      // فلترُ الدَّين.
      expect(
        _keys(filterClinicPatients(scoped, query: '', phoneMode: false,
            sortBy: 'activity', debtOnly: true)),
        _keys(filterClinicPatients(full, query: '', phoneMode: false,
            sortBy: 'activity', debtOnly: true)),
      );
      // الفرزاتُ الصريحةُ (مفاتيحُ مالٍ وتواريخ — لا تُرقَّم أبداً).
      for (final sort in ['name', 'amount', 'date', 'modified']) {
        expect(
          _keys(filterClinicPatients(scoped, query: '', phoneMode: false,
              sortBy: sort)),
          _keys(filterClinicPatients(full, query: '', phoneMode: false,
              sortBy: sort)),
          reason: 'افتراقٌ في فرز $sort',
        );
      }
    });

    test('الأرشفةُ: الوسمُ والحجبُ والإظهارُ مطابقة', () {
      final keys = {cs.clinicScopedKey('مؤرشف قديم', _cx)};
      List<ClinicPatientRow> full() => _fullList(repos, _cx,
          archivedKeys: keys);
      List<ClinicPatientRow> scoped() {
        final rows = scopedRowsForNames(allClinicNames(_cx, repos), repos);
        final map = buildPatientMap(rows.records, rows.prosthetics,
            rows.debts, collectEntries: false);
        return clinicPatients(_cx, patientMap: map, records: rows.records,
            prosthetics: rows.prosthetics, debts: rows.debts,
            archivedKeys: keys);
      }
      // الوسمُ نفسُه.
      expect(_keys(scoped()), _keys(full()));
      // الحجبُ الافتراضيُّ يُخفيه في الطرفين.
      final hiddenFull = filterClinicPatients(full(), query: '',
          phoneMode: false, sortBy: 'activity');
      final hiddenScoped = filterClinicPatients(scoped(), query: '',
          phoneMode: false, sortBy: 'activity');
      expect(hiddenScoped.any((r) => r.agg.name == 'مؤرشف قديم'), isFalse);
      expect(_keys(hiddenScoped), _keys(hiddenFull));
      // والإظهارُ الصريحُ يُظهره موسوماً في الطرفين.
      final shownFull = filterClinicPatients(full(), query: '',
          phoneMode: false, sortBy: 'activity', showArchived: true);
      final shownScoped = filterClinicPatients(scoped(), query: '',
          phoneMode: false, sortBy: 'activity', showArchived: true);
      expect(shownScoped.any(
          (r) => r.agg.name == 'مؤرشف قديم' && r.archived), isTrue);
      expect(_keys(shownScoped), _keys(shownFull));
    });
  });

  group('تكافؤُ البحث المقصور', () {
    test('احتواءٌ: النتائجُ مطابقة', () {
      const q = 'أحمد';
      final rows = clinicQueryRows(_cx, q, repos);
      expect(rows, isNotEmpty);
      final full = _fullList(repos, _cx);
      expect(
        _keys(filterClinicPatients(rows, query: q, phoneMode: false,
            sortBy: 'activity')),
        _keys(filterClinicPatients(full, query: q, phoneMode: false,
            sortBy: 'activity')),
      );
    });

    test('ذيلٌ ضبابيٌّ (إبدالٌ بلا احتواء): لا يُفقَد', () {
      const q = 'أخمد محمد'; // ح↔خ: مسافةُ تحريرٍ بلا احتواء.
      final matched = matchedClinicNamesForQuery(_cx, q, repos);
      expect(matched, contains('أحمد محمد'));
      final rows = clinicQueryRows(_cx, q, repos);
      final full = _fullList(repos, _cx);
      expect(
        _keys(filterClinicPatients(rows, query: q, phoneMode: false,
            sortBy: 'activity')),
        _keys(filterClinicPatients(full, query: q, phoneMode: false,
            sortBy: 'activity')),
      );
    });

    test('بحثٌ مع دينٍ وفرزٍ صريح: مطابقة', () {
      const q = 'مدين';
      final rows = clinicQueryRows(_cx, q, repos);
      final full = _fullList(repos, _cx);
      expect(
        _keys(filterClinicPatients(rows, query: q, phoneMode: false,
            sortBy: 'amount', debtOnly: true)),
        _keys(filterClinicPatients(full, query: q, phoneMode: false,
            sortBy: 'amount', debtOnly: true)),
      );
    });

    test('لا مطابقَ ⇒ فراغٌ في الطرفين (لا رجوعَ أعمى)', () {
      const q = 'غير موجود إطلاقا';
      expect(clinicQueryRows(_cx, q, repos), isEmpty);
      expect(filterClinicPatients(_fullList(repos, _cx), query: q,
          phoneMode: false, sortBy: 'activity'), isEmpty);
    });
  });

  group('الشاهدُ السالبُ: إغلاقُ الروابط حمْلٌ لا زينة', () {
    test('بلا إغلاق: هويةٌ زائفة (يثبت الفخَّ حقيقياً)', () {
      const names = {'قديم بلا معرف'};
      final recs =
          repos.records.getByBlobNames(names).cast<JMap>().toList();
      final pros =
          repos.prosthetics.getByBlobNames(names).cast<JMap>().toList();
      final dbts = repos.debts.getByBlobNames(names).cast<JMap>().toList();
      expect(recs, isNotEmpty, reason: 'الصفُّ القديمُ موجودٌ بالاسم');
      expect(dbts, isEmpty,
          reason: 'الدَّينُ باسمٍ مختلف فلا يجلبه الاسمُ وحده');
      final map = buildPatientMap(recs, pros, dbts, collectEntries: false);
      final rows = clinicPatients(_cx, patientMap: map, records: recs,
          prosthetics: pros, debts: dbts);
      final card = rows.firstWhere((r) => r.agg.name == 'قديم بلا معرف');
      expect(card.agg.identity, isNot('p:0933333333'),
          reason: 'بلا الأبِّ انقطعت الوراثةُ فوجب الاختلاف');
    });

    test('مع الإغلاق: مطابقةُ الكامل (يثبت الدواءَ شافياً)', () {
      final rows = scopedRowsForNames({'قديم بلا معرف'}, repos);
      expect(rows.debts.any((d) => '${d['id']}' == 'd-old'), isTrue,
          reason: 'الإغلاقُ جلب الأبَ بالمعرّف');
      final map = buildPatientMap(rows.records, rows.prosthetics,
          rows.debts, collectEntries: false);
      final scoped = clinicPatients(_cx, patientMap: map,
          records: rows.records, prosthetics: rows.prosthetics,
          debts: rows.debts);
      final full = _fullList(repos, _cx);
      final s = scoped.firstWhere((r) => r.agg.name == 'قديم بلا معرف');
      final f = full.firstWhere((r) => r.agg.name == 'قديم بلا معرف');
      expect(s.agg.identity, f.agg.identity);
      expect(_cardKey(s), _cardKey(f));
    });
  });
}
