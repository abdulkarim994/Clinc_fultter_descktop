/// م470 — ملفُّ المريض بلا `moneyTablesProvider` ولا `IdentityIndex` الكامل.
///
/// على قاعدةٍ مشفّرةٍ حقيقية، ومرجعُ كلِّ ادّعاءٍ **الصيغةُ القديمة حرفياً**
/// (الجداولُ الكاملة من `getAll()` + `IdentityIndex` فوقها):
///
/// ١) الحلّالُ الكسول عبر [ProfileRevCache] = `IdentityIndex(full)` لكلِّ صفٍّ
///    في صنفَي المثيل (صفوفٌ كانت من moneyTables ⇒ `canon`، وصفوفٌ طازجة)،
///    ولـ`distinctIdentityPhones`/`rowMatchesIdentity`. وشاهدٌ سالب: حلّالٌ
///    كسولٌ **بلا توحيد المثيل** يفترق على صفٍّ يشير إلى نفسه.
/// ٢) [profileAggTables] = الجداولُ الكاملة لـ`patientForClinic`
///    و`treatmentCards` (أسماءٌ بمسافات يونيكود · غيرُ نصّية · فارغة).
/// ٣) [prosByLegacyName] · [rowsByExactBlobName] · [rowsByTrimmedName] ·
///    [debtsLinkedSuperset] = مسحُها القديم بترتيب الجدول («أوّلُ مطابق»).
/// ٤) قصُّ SQLite بـ[kDartTrimChars] = `String.trim` على كلِّ BMP، وكلُّ
///    استعلامٍ مفهرس (لا `SCAN`) في المسار الشائع.
/// ٥) حارسُ المصدر.
library;

import 'dart:convert';
import 'dart:io';

import 'package:dental_clinic_flutter/core/utils/ar_normalize.dart'
    show normPhone;
import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/features/patients/patient_profile_screen.dart';
import 'package:dental_clinic_flutter/features/patients/patients_logic.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

typedef JMap = Map<String, Object?>;

const _owner = 'm470-owner';
const _tables = ['records', 'prosthetics', 'debts'];
const _screen = 'lib/features/patients/patient_profile_screen.dart';

String _live(String path) => File(path).readAsLinesSync().where((l) {
      final t = l.trimLeft();
      return !t.startsWith('//') && !t.startsWith('///');
    }).join('\n');

String _enc(Object? o) => jsonEncode(o, toEncodable: (x) => '$x');

BaseRepository _repo(Repositories r, String t) => switch (t) {
      'records' => r.records,
      'prosthetics' => r.prosthetics,
      _ => r.debts,
    };

/// الأسماءُ العدائية: مسافاتُ يونيكود في الطرفين، بادئةٌ مشتركة، محرفٌ
/// صفريُّ العرض (لا يُقصّ)، أسماءٌ غيرُ نصّية، فارغٌ ومسافات.
const _names = [
  'سالم',
  '\u00A0سالم\u3000',
  ' سالم ',
  'سالمة',
  'سالم\u200B',
  'غيره',
  'X',
  '5',
  ' 5',
  '5.0',
  'true',
  '[1, 2]',
  '{a: 1}',
  '[91, 49]',
  '',
  '  ',
  'غير موجود',
];

void _seed(LocalDb db, Repositories repos) {
  void rec(JMap m) => repos.records.upsert(m);
  void pro(JMap m) => repos.prosthetics.upsert(m);
  void debt(JMap m) => repos.debts.upsert(m);
  const c1 = 'ع١', c2 = 'ع٢';

  // ── الديون أوّلاً: `dz` قبل `d1` في الجدول (والمعرّفُ بعكسه) ⇒ «أوّلُ
  // مطابقٍ» بترتيب الجدول يميّز عن ترتيب المعرّف.
  debt({'id': 'dz', 'name': 'سالم', 'patient_name': 'سالم', 'clinic': c1,
      'recordId': 'r1', 'paidAmount': 30, 'total': 100});
  debt({'id': 'd1', 'name': 'سالم', 'patient_name': 'سالم', 'clinic': c1,
      'recordId': 'r1', 'paidAmount': 40, 'total': 100});
  debt({'id': 'd2', 'name': 'سالم', 'patient_name': 'سالم', 'clinic': c1,
      'prostheticId': 'p1', 'paidAmount': 100, 'total': 500});
  // دورةٌ بلا هاتف، ثم مخرجٌ بـrecordId.
  debt({'id': 'd3', 'name': 'سالم', 'clinic': c1, 'debtId': 'd4',
      'recordId': 'r2'});
  debt({'id': 'd4', 'name': 'سالم', 'clinic': c1, 'debtId': 'd3'});
  // 🔴 صفٌّ يشير إلى نفسه — حسّاسٌ لـ`identical` (شاهدُ التوحيد).
  debt({'id': 'ds', 'name': 'سالم', 'clinic': c1, 'debtId': 'ds',
      'recordId': 'rx', 'prostheticId': 'pp'});
  // recordId غيرُ نصّيّ (5) مقابل سجلٍّ معرّفُه '5'.
  debt({'id': 'd5', 'name': 'سالم', 'clinic': c2, 'recordId': 5,
      'paidAmount': 7});
  debt({'id': 'd6', 'name': '', 'clinic': c1, 'recordId': 'null'});
  // حسابٌ آخر (بهاتف) — لا يُرى.
  debt({'id': 'd7', 'name': 'سالم', 'clinic': c1, 'phone': '0966',
      'recordId': 'r1', 'owner_uid': 'other'});
  // محذوف — لا يُرى.
  debt({'id': 'd8', 'name': 'سالم', 'clinic': c1, 'recordId': 'r1',
      'paidAmount': 999});
  debt({'id': 'd9', 'name': '  ', 'clinic': c1, 'prostheticId': 'p8',
      'paidAmount': 5});
  debt({'id': 'd10', 'name': ' سالم ', 'clinic': c1, 'prostheticId': 'p1',
      'recordId': 'r1', 'paidAmount': 1});
  // recordId يساوي معرّفَ **دَين** (م410: الرابطُ لا يُخطف بجدولٍ آخر).
  debt({'id': 'd11', 'name': 'سالم', 'clinic': c1, 'recordId': 'd2'});
  debt({'id': 'd12', 'name': 5, 'clinic': c1, 'recordId': 'r10'});
  // تحديثُ `dz` بعد `d1` يُبقي rowid (ON CONFLICT DO UPDATE).
  debt({'id': 'dz', 'name': 'سالم', 'patient_name': 'سالم', 'clinic': c1,
      'recordId': 'r1', 'paidAmount': 35, 'total': 100});

  // ── السجلات
  rec({'id': 'r1', 'name': 'سالم', 'patient_name': 'سالم', 'phone': '0911',
      'clinic': c1, 'date': '2024-01-01', 'amount': 100, 'service': 'حشوة',
      'isDebt': 1});
  rec({'id': 'r2', 'name': 'سالم', 'patient_name': 'سالم', 'phone': '0922',
      'clinic': c1, 'date': '2024-01-02', 'amount': 50, 'service': 'قلع'});
  // دفعةٌ بلا هاتف ← d1 ← r1.
  rec({'id': 'r3', 'name': 'سالم', 'patient_name': 'سالم', 'clinic': c1,
      'date': '2024-01-03', 'amount': 20, 'isDebtPayment': 1, 'debtId': 'd1'});
  // تحليلٌ بمسافات يونيكود ← r2.
  rec({'id': 'r4', 'name': '\u00A0سالم\u3000', 'clinic': c1,
      'date': '2024-01-04', 'amount': 30, 'isAnalysis': true,
      'analysisOf': 'r2'});
  // أبٌ محذوف / أبٌ من حسابٍ آخر.
  rec({'id': 'r5', 'name': 'سالم', 'clinic': c1, 'date': '2024-01-05',
      'amount': 11, 'recordId': 'r7'});
  rec({'id': 'r6', 'name': 'سالم', 'clinic': c1, 'date': '2024-01-06',
      'amount': 12, 'debtId': 'd7'});
  rec({'id': 'r7', 'name': 'سالم', 'phone': '0999', 'clinic': c1,
      'date': '2024-01-07', 'amount': 13});
  rec({'id': 'r8', 'name': 'سالمة', 'phone': '0911', 'clinic': c1,
      'date': '2024-01-08', 'amount': 14});
  rec({'id': 'r9', 'name': 'سالم\u200B', 'clinic': c1, 'date': '2024-01-09',
      'amount': 15});
  rec({'id': 'r10', 'name': 5, 'phone': '0955', 'clinic': c1,
      'date': '2024-01-10', 'amount': 16});
  rec({'id': 'r11', 'name': ' 5', 'clinic': c1, 'date': '2024-01-11',
      'amount': 17});
  rec({'id': 'r12', 'name': true, 'clinic': c1, 'date': '2024-01-12',
      'amount': 18});
  rec({'id': 'r13', 'name': '', 'clinic': c1, 'date': '2024-01-13',
      'amount': 19});
  // هاتفٌ مسكوكٌ في patient_id.
  rec({'id': 'r14', 'name': 'سالم', 'patient_id': 'p:0933:سالم', 'clinic': c1,
      'date': '2024-01-14', 'amount': 21});
  rec({'id': 'rx', 'name': 'سالم', 'clinic': c1, 'date': '2024-01-15',
      'amount': 22, 'debtId': 'ds', 'prostheticId': 'pq'});
  // دورةٌ analysisOf بين سجلّين، ومخرجُها تركيبة.
  rec({'id': 'r16', 'name': 'سالم', 'clinic': c1, 'date': '2024-01-16',
      'amount': 23, 'analysisOf': 'r17'});
  rec({'id': 'r17', 'name': 'سالم', 'clinic': c1, 'date': '2024-01-17',
      'amount': 24, 'analysisOf': 'r16', 'prostheticId': 'p1'});
  rec({'id': '5', 'name': 'سالم', 'phone': '0944', 'clinic': c2,
      'date': '2024-01-18', 'amount': 25});
  rec({'id': 'r18', 'name': 'سالم', 'clinic': c1, 'recordId': 'd2',
      'date': '2024-01-19', 'amount': 26});
  rec({'id': 'r19', 'name': 'سالم', 'phone': '0911', 'clinic': c1,
      'date': '2024-01-20', 'amount': 27, 'owner_uid': 'other'});
  rec({'id': 'r20', 'name': {'a': 1}, 'clinic': c1, 'date': '2024-01-21',
      'amount': 28});
  rec({'id': 'r21', 'name': 5.0, 'clinic': c1, 'date': '2024-01-22',
      'amount': 29});

  // ── التركيبات
  pro({'id': 'p1', 'name': 'سالم', 'patient_name': 'سالم', 'phone': '0911',
      'clinic': c1, 'date': '2024-02-01', 'total': 500, 'isDebt': true});
  pro({'id': 'p2', 'name': 'سالم', 'clinic': c1, 'date': '2024-02-02',
      'total': 60, 'debtId': 'd2'});
  pro({'id': 'p3', 'name': 'غيره', 'patient_name': 'سالم', 'clinic': c1,
      'date': '2024-02-03', 'total': 61});
  pro({'id': 'p4', 'name': 'سالم', 'patient_name': 'غيره', 'clinic': c1,
      'date': '2024-02-04', 'total': 62});
  pro({'id': 'p5', 'clinic': c1, 'date': '2024-02-05', 'total': 63});
  pro({'id': 'p6', 'name': 5, 'clinic': c1, 'date': '2024-02-06',
      'total': 64});
  pro({'id': 'pq', 'name': 'سالم', 'phone': '0977', 'clinic': c1,
      'date': '2024-02-07', 'total': 65});
  pro({'id': 'pp', 'name': 'X', 'phone': '0988', 'clinic': c1,
      'date': '2024-02-08', 'total': 66});
  pro({'id': 'p8', 'name': '  ', 'patient_name': '  ', 'clinic': c1,
      'date': '2024-02-09', 'total': 70, 'isDebt': true});
  pro({'id': 'p9', 'name': '', 'patient_name': '', 'clinic': c1,
      'date': '2024-02-10', 'total': 40});
  pro({'id': 'pl', 'name': [1, 2], 'clinic': c1, 'date': '2024-02-11',
      'total': 41});
  pro({'id': 'pw', 'name': '\u00A0سالم\u3000', 'clinic': c1,
      'date': '2024-02-12', 'total': 42, 'debtId': 'd3'});
  pro({'id': 'pt', 'name': true, 'patient_name': null, 'clinic': c1,
      'date': '2024-02-13', 'total': 43});
  // عمودُ patient_name **كتلةٌ ثنائية** (typeof = blob) — لا يكتبها upsert.
  db.execute(
    'INSERT INTO prosthetics (id, patient_name, owner_uid, _deleted, data) '
    "VALUES ('pb', X'5b31', ?, 0, ?)",
    [_owner, jsonEncode({'clinic': c1, 'date': '2024-02-14', 'total': 44})],
  );

  db.softDelete('records', 'r7');
  db.softDelete('debts', 'd8');
}

typedef _Full = ({List<JMap> records, List<JMap> prosthetics, List<JMap> debts});

_Full _full(Repositories r) => (
      records: r.records.getAll(),
      prosthetics: r.prosthetics.getAll(),
      debts: r.debts.getAll(),
    );

List<JMap> _of(_Full f, String t) => switch (t) {
      'records' => f.records,
      'prosthetics' => f.prosthetics,
      _ => f.debts,
    };

String _aggSig(PatientAgg? a) => a == null
    ? 'null'
    : _enc({
        'name': a.name,
        'clinic': a.clinic,
        'identity': a.identity,
        'phone': a.phone,
        'entries': a.entries,
        'total': a.total,
        'gross': a.grossTotal,
        'visits': a.visitCount,
        'lastDate': a.lastDate,
        'lastMod': a.lastMod,
        'lastActivity': a.lastActivity,
        'services': a.services.toList(),
        'debtTotal': a.debtTotal,
        'debtRemaining': a.debtRemaining,
        'labTotal': a.labTotal,
        'labPaid': a.labPaid,
      });

String _cardsSig(List<TreatmentCardGroup> gs) => _enc([
      for (final g in gs)
        {
          'svc': g.service,
          'isPros': g.isPros,
          'paid': g.paidTotal,
          'gross': g.grossTotal,
          'color': g.colorIdx,
          'recs': [
            for (final r in g.records)
              [r.id, r.date, r.amount, r.paid, r.debt?['id'], r.debt,
                r.isPros, r.labValue, r.doctorShare, r.clinicShare],
          ],
        },
    ]);

/// م470 — جاسوسُ استعلامات: يمرّر إلى القاعدة الحقيقية ويسجّل كلَّ SQL
/// (لفحص خطّة الاستعلام على ما تنفّذه الدوالُّ نفسُها لا على نسخةٍ منه).
class _SpyDb implements LocalDb {
  _SpyDb(this.real);
  final LocalDb real;
  final log = <(String, List<Object?>)>[];

  @override
  OwnerClause ownerClause([String prefix = 'AND']) => real.ownerClause(prefix);

  @override
  List<Row> query(String sql, [List<Object?> params = const []]) {
    log.add((sql, params));
    return real.query(sql, params);
  }

  @override
  Row? getById(String table, String id) {
    log.add(('getById:$table', [id]));
    return real.getById(table, id);
  }

  @override
  dynamic noSuchMethod(Invocation i) =>
      throw UnsupportedError('_SpyDb: ${i.memberName}');
}

void main() {
  late Directory tmp;
  late LocalDb db;
  late Repositories repos;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('m470_profile_');
    db = LocalDb.open(p.join(tmp.path, 'dental_clinic_offline.db'),
        encryptionKey: 'b' * 64);
    db.setOwnerUid(_owner);
    repos = Repositories(db);
    _seed(db, repos);
  });
  tearDown(() {
    db.close();
    tmp.deleteSync(recursive: true);
  });

  // ════════════════════════════════════════════════════════════════════
  group('م470/١ — الحلّالُ الكسول = IdentityIndex(الجداول كاملة)', () {
    test('phoneOf لكلِّ صفٍّ في صنفَي المثيل (موحَّد عبر canon / طازج)', () {
      final full = _full(repos);
      final old = IdentityIndex(full.records, full.prosthetics, full.debts);
      final cache = ProfileRevCache(Object(), repos);
      var n = 0, inherited = 0;
      for (final t in _tables) {
        final oldRows = _of(full, t);
        // صفوفٌ كانت من moneyTables ⇒ تمرّ من canon (كـ_prosRaw وaggTables).
        final canonRows = [
          for (final r in _repo(repos, t).getAll()) cache.canon(t, r),
        ];
        // وصفوفٌ طازجة (getByExactPatientId/_recordsRaw) — بلا توحيد.
        final fresh = _repo(repos, t).getAll();
        expect(canonRows.length, oldRows.length);
        for (var i = 0; i < oldRows.length; i++) {
          final want = old.phoneOf(oldRows[i]);
          expect(cache.resolver.phoneOf(canonRows[i]), want,
              reason: '$t:${oldRows[i]['id']} (canon)');
          expect(cache.resolver.phoneOf(fresh[i]), old.phoneOf(fresh[i]),
              reason: '$t:${oldRows[i]['id']} (fresh)');
          n++;
          if (want.isNotEmpty && rowIdentityPhone(oldRows[i]).isEmpty) {
            inherited++;
          }
        }
      }
      expect(n, greaterThan(40));
      // الوراثةُ فعلاً مُختبَرة (لا تكافؤَ فارغٍ على صفوفٍ بهواتفها).
      expect(inherited, greaterThanOrEqualTo(8));
      // حالاتٌ بعينها — تثبت أنّ الروابطَ والأبعادَ العدائيةَ حيّة.
      JMap row(String t, String id) =>
          _of(full, t).firstWhere((r) => r['id'] == id);
      expect(old.phoneOf(row('records', 'r3')), normPhone('0911')); // debtId
      expect(old.phoneOf(row('records', 'r4')), normPhone('0922')); // analysisOf
      expect(old.phoneOf(row('debts', 'd2')), normPhone('0911')); // pros
      expect(old.phoneOf(row('debts', 'd3')), normPhone('0922')); // دورة
      expect(old.phoneOf(row('records', 'r16')), normPhone('0911')); // دورة
      expect(old.phoneOf(row('records', 'r5')), ''); // أبٌ محذوف
      expect(old.phoneOf(row('records', 'r6')), ''); // أبٌ من حسابٍ آخر
      expect(old.phoneOf(row('records', 'r18')), ''); // م410 جدولٌ آخر
      expect(old.phoneOf(row('debts', 'd5')), normPhone('0944')); // رابطٌ رقمي
      expect(old.phoneOf(row('records', 'r14')), normPhone('0933')); // مسكوك
      expect(old.phoneOf(row('debts', 'ds')), normPhone('0988'));
    });

    test('distinctIdentityPhones · rowMatchesIdentity لكلِّ مجموعةِ اسم', () {
      final full = _full(repos);
      final old = IdentityIndex(full.records, full.prosthetics, full.debts);
      final cache = ProfileRevCache(Object(), repos);
      final canon = {
        for (final t in _tables)
          t: [for (final r in _repo(repos, t).getAll()) cache.canon(t, r)],
      };
      final fresh = {for (final t in _tables) t: _repo(repos, t).getAll()};
      final groups = <String, List<int>>{};
      final allOld = [for (final t in _tables) ..._of(full, t)];
      final allCanon = [for (final t in _tables) ...canon[t]!];
      final allFresh = [for (final t in _tables) ...fresh[t]!];
      for (var i = 0; i < allOld.length; i++) {
        (groups['${allOld[i]['name'] ?? ''}'.trim()] ??= []).add(i);
      }
      final phones = distinctIdentityPhones(allOld, old);
      expect(phones.length, greaterThanOrEqualTo(5));
      final identities = ['', 'none', for (final ph in phones) 'p:$ph', 'p:1'];
      var split = 0;
      for (final e in groups.entries) {
        List<JMap> pick(List<JMap> all) => [for (final i in e.value) all[i]];
        final want = distinctIdentityPhones(pick(allOld), old);
        if (want.length >= 2) split++;
        expect(distinctIdentityPhones(pick(allCanon), cache.resolver), want,
            reason: e.key);
        expect(distinctIdentityPhones(pick(allFresh), cache.resolver),
            distinctIdentityPhones(pick(allFresh), old),
            reason: e.key);
      }
      expect(split, greaterThan(0), reason: 'مجموعةٌ منقسمةٌ حقيقية');
      for (var i = 0; i < allOld.length; i++) {
        for (final id in identities) {
          expect(rowMatchesIdentity(allCanon[i], id, cache.resolver),
              rowMatchesIdentity(allOld[i], id, old),
              reason: '${allOld[i]['id']} / $id');
          expect(rowMatchesIdentity(allFresh[i], id, cache.resolver),
              rowMatchesIdentity(allFresh[i], id, old));
        }
      }
    });

    test('🔴 شاهدٌ سالب: حلّالٌ كسولٌ بلا توحيد المثيل يفترق (identical)', () {
      final full = _full(repos);
      final old = IdentityIndex(full.records, full.prosthetics, full.debts);
      final ds = full.debts.firstWhere((d) => d['id'] == 'ds');
      final bare = LazyIdentityResolver(
        records: repos.records.getById,
        prosthetics: repos.prosthetics.getById,
        debts: repos.debts.getById,
      );
      // القديم: الرابطُ الذاتيُّ يُتخطّى بـidentical ⇒ rx ← ds ← pp.
      expect(old.phoneOf(ds), normPhone('0988'));
      // بلا توحيد: نسخةٌ ثانيةٌ من ds تُزار أوّلاً فتُغلق الطريق ⇒ pq.
      expect(bare.phoneOf(ds), normPhone('0977'));
      // والتوحيدُ يعيد التكافؤ.
      final cache = ProfileRevCache(Object(), repos);
      final c = cache.canon('debts', repos.debts.getById('ds')!);
      expect(cache.resolver.phoneOf(c), normPhone('0988'));
    });

    test('المسارُ الدقيق لا يقرأ جدولاً كاملاً: جلبٌ بالمعرّف وحده', () {
      final spy = _SpyDb(db);
      final sr = Repositories(spy);
      final cache = ProfileRevCache(Object(), sr);
      for (final r in repos.records.getByExactPatientId('p:0911:سالم')) {
        cache.resolver.phoneOf(r);
      }
      cache.resolver.phoneOf(repos.records.getById('r3')!);
      cache.resolver.phoneOf(repos.debts.getById('ds')!);
      expect(spy.log, isNotEmpty);
      for (final (sql, _) in spy.log) {
        expect(sql, startsWith('getById:'), reason: sql);
      }
    });
  });

  // ════════════════════════════════════════════════════════════════════
  group('م470/٢ — profileAggTables = الجداولُ الكاملة للتجميع والبطاقات', () {
    test('patientForClinic · treatmentCards لكلِّ (اسم × عيادة × هوية)', () {
      final full = _full(repos);
      final old = IdentityIndex(full.records, full.prosthetics, full.debts);
      final cache = ProfileRevCache(Object(), repos);
      final phones = distinctIdentityPhones(
          [...full.records, ...full.prosthetics, ...full.debts], old);
      final identities = ['', 'none', for (final ph in phones) 'p:$ph'];
      var nonEmptyAgg = 0, nonEmptyCards = 0, combos = 0;
      for (final name in _names) {
        final tb = cache.aggTables(name);
        for (final clinic in const ['', 'ع١', 'ع٢']) {
          for (final id in identities) {
            combos++;
            final aOld = patientForClinic(name, clinic,
                records: full.records,
                prosthetics: full.prosthetics,
                debts: full.debts,
                identity: id);
            final aNew = patientForClinic(name, clinic,
                records: tb.records,
                prosthetics: tb.prosthetics,
                debts: tb.debts,
                identity: id);
            final why = '«$name» / «$clinic» / $id';
            expect(_aggSig(aNew), _aggSig(aOld), reason: why);
            if (aOld != null && aOld.entries.isNotEmpty) nonEmptyAgg++;
            final cOld = treatmentCards(
                patient: aOld ?? PatientAgg(name),
                patientName: name,
                clinic: clinic,
                prosthetics: full.prosthetics,
                debts: full.debts,
                identity: id,
                idx: old);
            final cNew = treatmentCards(
                patient: aNew ?? PatientAgg(name),
                patientName: name,
                clinic: clinic,
                prosthetics: tb.prosthetics,
                debts: tb.debts,
                identity: id,
                idx: cache.resolver);
            expect(_cardsSig(cNew), _cardsSig(cOld), reason: why);
            if (cOld.isNotEmpty) nonEmptyCards++;
          }
        }
      }
      expect(combos, greaterThan(200));
      expect(nonEmptyAgg, greaterThan(20));
      expect(nonEmptyCards, greaterThan(20));
    });

    test('🔴 اسمٌ مقصوصُه فارغ: بطاقاتُ المساواة الخامّة لا تختفي', () {
      // شاهدُ الإصلاح: القديمُ يُظهر بطاقاتٍ لـ'' و'  ' (patientForClinic
      // يعيد null لكن treatmentCards تطابق الاسمَ خاماً).
      final full = _full(repos);
      final old = IdentityIndex(full.records, full.prosthetics, full.debts);
      final cache = ProfileRevCache(Object(), repos);
      for (final name in const ['', '  ']) {
        final cOld = treatmentCards(
            patient: PatientAgg(name),
            patientName: name,
            clinic: 'ع١',
            prosthetics: full.prosthetics,
            debts: full.debts,
            idx: old);
        expect(cOld, isNotEmpty, reason: '«$name»');
        final tb = cache.aggTables(name);
        expect(
          _cardsSig(treatmentCards(
              patient: PatientAgg(name),
              patientName: name,
              clinic: 'ع١',
              prosthetics: tb.prosthetics,
              debts: tb.debts,
              idx: cache.resolver)),
          _cardsSig(cOld),
        );
      }
    });

    test('الإغلاقُ يحمل الآباءَ المتعدّين وحدَهم — لا الجدولَ كلَّه', () {
      final cache = ProfileRevCache(Object(), repos);
      final tb = cache.aggTables('سالم');
      final ids = {
        for (final r in [...tb.records, ...tb.prosthetics, ...tb.debts])
          '${r['id']}',
      };
      // pp: أبُ ds (ليس من الاسم) — يجب أن يحضر ليرث ds هاتفَه.
      expect(ids, contains('pp'));
      // سميٌّ ببادئةٍ مشتركة/اسمٌ آخر لا صلةَ له ⇒ غائب.
      expect(ids, isNot(contains('r8')));
      expect(ids, isNot(contains('p9')));
      final all = repos.records.getAll().length +
          repos.prosthetics.getAll().length +
          repos.debts.getAll().length;
      expect(ids.length, lessThan(all));
    });
  });

  // ════════════════════════════════════════════════════════════════════
  group('م470/٣ — المجموعاتُ الأعمّ = المسحُ القديم بترتيب الجدول', () {
    List<String> ids(Iterable<JMap> rs) => [for (final r in rs) '${r['id']}'];

    test('prosByLegacyName = المسندُ القديم على getAll (patient_name ∨ name)',
        () {
      bool pred(JMap row, String name) =>
          '${row['patient_name'] ?? row['name'] ?? ''}' == name;
      var hits = 0;
      for (final name in _names) {
        final want = ids(repos.prosthetics.getAll().where((r) => pred(r, name)));
        final got = ids(prosByLegacyName(repos.prosthetics, name)
            .where((r) => pred(r, name)));
        expect(got, want, reason: '«$name»');
        hits += want.length;
      }
      expect(hits, greaterThanOrEqualTo(8));
      // عمودُ الكتلة الثنائية يطابق '${Uint8List}' — الشعبةُ غيرُ النصّية حيّة.
      expect(
          ids(prosByLegacyName(repos.prosthetics, '[91, 49]')
              .where((r) => pred(r, '[91, 49]'))),
          ['pb']);
    });

    test('rowsByExactBlobName = r[name] == name على getAll', () {
      for (final t in _tables) {
        for (final name in _names) {
          final want = ids(
              _repo(repos, t).getAll().where((r) => r['name'] == name));
          final got = ids(rowsByExactBlobName(_repo(repos, t), name)
              .where((r) => r['name'] == name));
          expect(got, want, reason: '$t «$name»');
        }
      }
    });

    test('🔴 شاهدٌ سالب: getByBlobNames (تقصّ الطلب) ليست أعمّ', () {
      const padded = ' سالم ';
      final want = ids(
          repos.debts.getAll().where((r) => r['name'] == padded));
      expect(want, ['d10']);
      expect(
          ids(repos.debts
              .getByBlobNames([padded]).where((r) => r['name'] == padded)),
          isEmpty);
    });

    test('rowsByTrimmedName = trim(name) == nm على getAll (كلُّ جدول)', () {
      var hits = 0;
      for (final t in _tables) {
        for (final raw in _names) {
          final nm = raw.trim();
          if (nm.isEmpty) continue;
          final want = ids(_repo(repos, t)
              .getAll()
              .where((r) => '${r['name'] ?? ''}'.trim() == nm));
          expect(ids(rowsByTrimmedName(_repo(repos, t), nm)), want,
              reason: '$t «$nm»');
          hits += want.length;
        }
      }
      expect(hits, greaterThan(30));
    });

    test('debtsLinkedSuperset: أوّلُ مطابقٍ و any = المسحُ القديم', () {
      final probes = <Object?>[
        for (final r in repos.records.getAll()) r['id'],
        for (final r in repos.prosthetics.getAll()) r['id'],
        'r7', 'd2', '5', 'غائب', null, '', 'null', 5,
      ];
      for (final id in probes) {
        // _linkedDebtOf القديم (مسحٌ طازج).
        JMap? firstOld;
        for (final d in repos.debts.getAll()) {
          if (d['recordId'] == id || d['prostheticId'] == id) {
            firstOld = d;
            break;
          }
        }
        final sup =
            debtsLinkedSuperset(repos.debts, id, const ['recordId', 'prostheticId']);
        if (id is! String || id.isEmpty || id == 'null') {
          expect(sup, isNull, reason: 'ارتدادٌ للمسح: $id');
        }
        JMap? firstNew;
        for (final d in sup ?? repos.debts.getAll()) {
          if (d['recordId'] == id || d['prostheticId'] == id) {
            firstNew = d;
            break;
          }
        }
        expect(firstNew?['id'], firstOld?['id'], reason: '$id');
        // hasLinkedDebt القديم (حقلٌ واحد).
        for (final isP in const [true, false]) {
          bool m(JMap d) =>
              isP ? d['prostheticId'] == id : d['recordId'] == id;
          final f = [isP ? 'prostheticId' : 'recordId'];
          expect(
              (debtsLinkedSuperset(repos.debts, id, f) ?? repos.debts.getAll())
                  .any(m),
              repos.debts.getAll().any(m),
              reason: '$id isP=$isP');
        }
      }
      // ترتيبُ الجدول لا المعرّف: dz قبل d1 وإن سبقها d1 أبجدياً.
      final sup =
          debtsLinkedSuperset(repos.debts, 'r1', const ['recordId'])!;
      expect(ids(sup), ['dz', 'd1', 'd10']);
      // 🔴 شاهدٌ سالب: الترتيبُ بالمعرّف يغيّر «أوّلَ مطابق».
      final byId = [...sup]
        ..sort((a, b) => '${a['id']}'.compareTo('${b['id']}'));
      expect(byId.first['id'], isNot(sup.first['id']));
      // وقيمةٌ غيرُ نصّية (5) لا تطابق '5' — في الطرفين.
      expect(ids(debtsLinkedSuperset(repos.debts, '5', const ['recordId'])!),
          isEmpty);
    });
  });

  // ════════════════════════════════════════════════════════════════════
  group('م470/٤ — القصُّ والفهارس', () {
    test('trim(X, kDartTrimChars) في SQLite = String.trim على كلِّ BMP', () {
      final dart = <int>{
        for (var c = 0; c <= 0xFFFF; c++)
          if ((c < 0xD800 || c > 0xDFFF) &&
              String.fromCharCode(c).trim().isEmpty)
            c,
      };
      expect(kDartTrimChars.codeUnits.toSet(), dart);
      final sql = {
        for (final r in db.query(
          'WITH RECURSIVE n(c) AS (SELECT 1 UNION ALL SELECT c + 1 FROM n '
          'WHERE c < 65535) SELECT c FROM n '
          "WHERE (c < 55296 OR c > 57343) AND trim(char(c), ?) = ''",
          [kDartTrimChars],
        ))
          r['c'] as int,
      };
      expect(sql, dart);
      // والقصُّ لا يأكل محرفاً يشارك مسافةً بايتاتِها (UTF-8 متعدّد البايت).
      final kept = db.query(
        "SELECT trim(?, ?) AS t",
        ['\u2000\u2080سالم\u180E\u200B\u3000', kDartTrimChars],
      ).single['t'];
      expect(kept, '\u2080سالم\u180E\u200B'.trim());
      expect(kept, '\u2080سالم\u180E\u200B');
    });

    test('nameMayMatchNonText يغطّي كلَّ نصٍّ لقيمةٍ غيرِ نصّية', () {
      for (final v in <Object>[5, -3, 5.0, 1e21, 0.1, true, false, [1, 2],
          <Object>[], {'a': 1}, <String, Object>{}]) {
        expect(nameMayMatchNonText('$v'), isTrue, reason: '$v');
      }
      expect(nameMayMatchNonText('سالم'), isFalse);
    });

    test('استعلاماتُ المسار الشائع كلُّها مفهرسة (لا SCAN)', () {
      final spy = _SpyDb(db);
      final sr = Repositories(spy);
      rowsByTrimmedName(sr.records, 'سالم');
      rowsByTrimmedName(sr.prosthetics, 'سالم');
      rowsByTrimmedName(sr.debts, 'سالم');
      prosByLegacyName(sr.prosthetics, 'سالم');
      rowsByExactBlobName(sr.prosthetics, 'سالم');
      debtsLinkedSuperset(sr.debts, 'r1', const ['recordId', 'prostheticId']);
      ProfileRevCache(Object(), sr).aggTables('سالم');
      expect(spy.log.length, greaterThan(10));
      for (final (sql, params) in spy.log) {
        final plan = db
            .query('EXPLAIN QUERY PLAN $sql', params)
            .map((r) => '${r['detail']}')
            .join(' | ');
        expect(plan, isNot(matches(RegExp(r'\bSCAN (records|prosthetics|debts)\b'))),
            reason: '$sql\n$plan');
      }
    });
  });

  // ════════════════════════════════════════════════════════════════════
  group('م470/٥ — حارسُ المصدر', () {
    test('لا moneyTablesProvider ولا IdentityIndex كامل في ملف المريض', () {
      final src = _live(_screen);
      expect(src, isNot(contains('moneyTablesProvider')));
      expect(src, isNot(contains('IdentityIndex(')));
      // المسحُ الكاملُ الوحيد: ارتدادُ _debtsLinkedTo لمعرّفٍ لا يصلح مفتاحاً.
      expect('.getAll()'.allMatches(src).length, 1);
      final fb = src.indexOf('List<JMap> _debtsLinkedTo(');
      expect(fb, greaterThan(0));
      expect(src.indexOf('.getAll()'), greaterThan(fb));
      expect(src.indexOf('.getAll()') - fb, lessThan(400));
    });

    test('إعادةُ البناء كما كانت: النبضاتُ الثلاث مراقَبةٌ ومفتاحُ الذاكرة', () {
      final src = _live(_screen);
      final build = src.substring(src.indexOf('Widget build(BuildContext'));
      final head = build.substring(0, 600);
      for (final prov in const [
        'patientsRevProvider',
        'financeRevProvider',
        'apptRevProvider',
      ]) {
        expect(head, contains('ref.watch($prov)'), reason: prov);
      }
      final c = src.substring(src.indexOf('ProfileRevCache _cache()'));
      final body = c.substring(0, c.indexOf('return _revCache'));
      for (final k in const [
        'reposProvider',
        'patientsRevProvider',
        'financeRevProvider',
        'apptRevProvider',
      ]) {
        expect(body, contains(k), reason: k);
      }
    });
  });
}
