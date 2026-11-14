/// م470 — اقتراحاتُ «زيارة جديدة» وحارسُ السميّين بلا الجداول الكاملة.
///
/// الادّعاءُ واحد: **الناتجُ نفسُه حرفياً** (اسماً وهاتفاً وهاتفاً ثانياً
/// وعيادةً وترتيباً) كالمسار القديم على `getAll()`:
///
/// ١) [EntrySuggestIndex.names] == [localNameSearch] على الجداول الكاملة ·
///    و[EntrySuggestIndex.phones] == [phoneFirstSearch] — على قاعدةٍ مشفّرةٍ
///    حقيقية ببياناتٍ عشوائيةٍ عدائية (صيغُ الهمزة/التاء/الألف المقصورة،
///    تطويل، تشكيل، مسافات، أسماءٌ في جدولٍ واحد، عياداتٌ، محذوف، حسابٌ آخر،
///    أسماءٌ غيرُ نصّية، هواتفُ منسَّقة) — **وبلا سقوطٍ إلى المسار القديم**.
/// ٢) التذكيرُ بـ`revKey`: المفتاحُ نفسُه ⇒ لا إعادةَ بناء، وجديدُه ⇒ يظهر
///    الصفُّ الجديد.
/// ٣) [twinIdentityIndex] == [IdentityIndex] على الجداول الكاملة لكلِّ صفٍّ
///    في حارس السميّين، عبر سلاسل debtId/recordId/prostheticId/analysisOf.
/// ٤) حارسُ مصدر: `moneyTablesProvider` في الشاشتين داخل
///    `dayTablesFromFull(...)` وحدَه (مسارُ الطوارئ).
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:dental_clinic_flutter/core/search/suggest_limit.dart';
import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/features/patients/patients_logic.dart'
    show IdentityIndex, distinctIdentityPhones;
import 'package:dental_clinic_flutter/features/records/add_record_screen.dart'
    show twinIdentityIndex, twinProstheticsSuperset;
import 'package:dental_clinic_flutter/features/records/home_logic.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

const _owner = 'm470-owner';
const _clinics = ['ع١', 'ع٢', 'ع٣'];

String _live(String path) => File(path).readAsLinesSync().where((l) {
      final t = l.trimLeft();
      return !t.startsWith('//') && !t.startsWith('///');
    }).join('\n');

List<String> _fmt(List<PatientSuggestion> xs) => [
      for (final s in xs) '${s.name}|${s.phone}|${s.phone2}|${s.clinic}',
    ];

// ── مولّدُ البيانات العدائية ─────────────────────────────────────────────────

const _bases = [
  'أحمد محمد', 'إيمان علي', 'فاطمة الزهراء', 'مصطفى', 'هدى', 'سلمى',
  'عبدالله', 'محمود', 'آمنة', 'أسامة', 'ليلى', 'يحيى', 'مريم', 'علي',
  'عائشة', 'زينب', 'سعاد', 'رؤى', 'خديجة', 'حمزة', 'نور الهدى', 'موسى',
  'إسراء', 'أمل', 'مروة', 'منى', 'محمد', 'أحمد',
];
const _extras = ['', '', ' الطرابلسي', ' بن علي', ' سالم', ' ١', ' 2'];
const _proOnly = ['تركيبة وحيدة', 'رامي التركيب'];
const _debtOnly = ['دائن وحيد', 'زكية الدين', 'ديما'];

String _variant(Random rnd, String s) {
  var out = s;
  if (rnd.nextInt(3) == 0) out = out.replaceFirst('أ', rnd.nextBool() ? 'ا' : 'إ');
  if (rnd.nextInt(3) == 0) out = out.replaceAll('ة', 'ه');
  if (rnd.nextInt(3) == 0) out = out.replaceAll('ى', 'ي');
  if (rnd.nextInt(5) == 0 && out.length > 2) {
    final i = 1 + rnd.nextInt(out.length - 1);
    out = '${out.substring(0, i)}ـ${out.substring(i)}';
  }
  if (rnd.nextInt(5) == 0 && out.length > 1) {
    final i = 1 + rnd.nextInt(out.length - 1);
    out = '${out.substring(0, i)}${rnd.nextBool() ? 'َ' : 'ُّ'}${out.substring(i)}';
  }
  if (rnd.nextInt(8) == 0) out = out.replaceFirst(' ', '  ');
  if (rnd.nextInt(10) == 0) out = '$out ';
  if (rnd.nextInt(12) == 0) out = ' $out';
  return out + _extras[rnd.nextInt(_extras.length)];
}

/// قيمةُ `name` في الكتلة: غالباً نصّ، وأحياناً ما لا يُتوقَّع.
/// `#absent` = لا مفتاح.
Object? _nameValue(Random rnd, List<String> pool) {
  switch (rnd.nextInt(40)) {
    case 0:
      return 123;
    case 1:
      return '123';
    case 2:
      return 12.5;
    case 3:
      return true;
    case 4:
      return null;
    case 5:
      return '';
    case 6:
      return {'a': 1};
    case 7:
      return '#absent';
    case 8:
      return 0;
    case 9:
      return '{قوس';
    case 10:
      return [1, 2];
    default:
      return _variant(rnd, pool[rnd.nextInt(pool.length)]);
  }
}

const _phones = [
  '0912345678', '+218 91-234-5678', '00218912345678', '٠٩١٢٣٤٥٦٧٨',
  '0923456789', '092 345 6789', '۰۹۲۳۴۵۶۷۸۹', '0934567890', '218934567890',
  '0911111111', '12', '', '555', '0555', 'غير رقم',
];

Object? _phoneValue(Random rnd) {
  switch (rnd.nextInt(20)) {
    case 0:
      return 912345678;
    case 1:
      return 91.5;
    case 2:
      return true;
    case 3:
      return null;
    case 4:
      return {'n': '0912345678'};
    case 5:
      return '#absent';
    default:
      return _phones[rnd.nextInt(_phones.length)];
  }
}

Object? _clinicValue(Random rnd) {
  switch (rnd.nextInt(12)) {
    case 0:
      return '';
    case 1:
      return null;
    case 2:
      return '#absent';
    case 3:
      return 5;
    default:
      return _clinics[rnd.nextInt(_clinics.length)];
  }
}

void _put(Map<String, Object?> m, String k, Object? v) {
  if (v != '#absent') m[k] = v;
}

String? _ownerFor(Random rnd) {
  final x = rnd.nextInt(10);
  return x < 8 ? _owner : (x == 8 ? null : 'other-account');
}

int _seq = 0;

/// يُدرج صفّاً خاماً (بلا prepareForStorage — لتغطية صفوف Vue/المزامنة).
void _insert(
  LocalDb db,
  String table, {
  required Map<String, Object?> blob,
  Object? clinicCol,
  bool deleted = false,
  String? owner = _owner,
  String? patientName,
  String? id,
}) {
  final rid = id ?? '${table[0]}${_seq++}';
  if (table == 'records') {
    db.execute(
        'INSERT INTO records (id, patient_name, clinic, _deleted, owner_uid, '
        'data) VALUES (?, ?, ?, ?, ?, ?)',
        [rid, patientName, clinicCol, deleted ? 1 : 0, owner, jsonEncode(blob)]);
  } else {
    db.execute(
        'INSERT INTO $table (id, patient_name, _deleted, owner_uid, data) '
        'VALUES (?, ?, ?, ?, ?)',
        [rid, patientName, deleted ? 1 : 0, owner, jsonEncode(blob)]);
  }
}

void _seedRandom(LocalDb db, Random rnd, int n) {
  for (var i = 0; i < n; i++) {
    final t = rnd.nextInt(3);
    final table = const ['records', 'prosthetics', 'debts'][t];
    final pool = [
      ..._bases,
      if (t == 1) ..._proOnly,
      if (t == 2) ..._debtOnly,
    ];
    final blob = <String, Object?>{};
    final name = _nameValue(rnd, pool);
    _put(blob, 'name', name);
    _put(blob, 'phone', _phoneValue(rnd));
    if (rnd.nextInt(3) == 0) blob['phone2'] = _phones[rnd.nextInt(_phones.length)];
    Object? clinicCol;
    if (t == 0) {
      // السجلات: العيادةُ عمود (كما يكتبها prepareForStorage)، وأحياناً في
      // الكتلة أيضاً (صفوف Vue) فتفوز الكتلة في الصفّ المدموج.
      final c = _clinicValue(rnd);
      clinicCol = c == '#absent' ? null : c;
      if (rnd.nextInt(6) == 0) _put(blob, 'clinic', _clinicValue(rnd));
    } else {
      _put(blob, 'clinic', _clinicValue(rnd));
    }
    _insert(db, table,
        blob: blob,
        clinicCol: clinicCol,
        deleted: rnd.nextInt(10) == 0,
        owner: _ownerFor(rnd),
        patientName: name is String ? name : null);
  }
}

// ── توليدُ الاستعلامات ───────────────────────────────────────────────────────

List<String> _queries(Random rnd, List<String> names) {
  final out = <String>{
    'ا', 'م', 'ه', 'ي', 'ز', 'مح', 'اح', 'أح', 'إي', 'محمد', 'احمد', 'أحمد',
    'هدي', 'هدى', 'فاطمه', 'فاطمة', 'ـ', 'َ', '12', '123', '1', '2', 'true',
    '{', 'قوس', '  ', ' م', 'دائن', 'ديما', 'تركيبة', 'رامي', 'زكيه',
    'مصطفي', 'مصطفا', 'عبد الله', 'عبدالل', 'نورالهدى', 'سلمي', 'مرووة',
    'محمود سالم', 'محمد علي', 'أسامه', 'ليلي', 'يحيي', 'xyz', 'ابن',
  };
  final alpha = 'ابتثجحخدذرزسشصضطظعغفقكلمنهوية'.split('');
  for (var i = 0; i < 260; i++) {
    final s = names[rnd.nextInt(names.length)];
    if (s.isEmpty) continue;
    switch (rnd.nextInt(5)) {
      case 0: // بادئة
        out.add(s.substring(0, min(s.length, 1 + rnd.nextInt(6))));
      case 1: // وسطُ الكلمة
        final a = rnd.nextInt(s.length);
        out.add(s.substring(a, min(s.length, a + 1 + rnd.nextInt(6))));
      case 2: // خطأٌ إملائيٌّ بالإبدال في الاسم كاملاً
        final cs = s.split('');
        for (var k = 0; k < 1 + rnd.nextInt(2); k++) {
          cs[rnd.nextInt(cs.length)] = alpha[rnd.nextInt(alpha.length)];
        }
        out.add(cs.join());
      case 3: // حذفُ حرفٍ وإضافةُ آخر
        final cs = s.split('');
        cs.removeAt(rnd.nextInt(cs.length));
        cs.insert(rnd.nextInt(cs.length + 1), alpha[rnd.nextInt(alpha.length)]);
        out.add(cs.join());
      default: // الاسمُ كما هو أو بذيلٍ زائد
        out.add(rnd.nextBool() ? s : '$s${alpha[rnd.nextInt(alpha.length)]}');
    }
  }
  return out.where((q) => q.isNotEmpty).toList();
}

void main() {
  late Directory tmp;
  late LocalDb db;
  late Repositories repos;

  setUp(() {
    _seq = 0;
    tmp = Directory.systemTemp.createTempSync('m470_sugg_');
    db = LocalDb.open(p.join(tmp.path, 'dental_clinic_offline.db'),
        encryptionKey: 'b' * 64);
    db.setOwnerUid(_owner);
    repos = Repositories(db);
  });
  tearDown(() {
    db.close();
    tmp.deleteSync(recursive: true);
  });

  ({List<JMap> r, List<JMap> p, List<JMap> d}) full() => (
        r: repos.records.getAll().cast<JMap>(),
        p: repos.prosthetics.getAll().cast<JMap>(),
        d: repos.debts.getAll().cast<JMap>(),
      );

  List<String> distinctNames() => [
        for (final t in const ['records', 'prosthetics', 'debts'])
          for (final r in db.query(
              "SELECT DISTINCT json_extract(data, '\$.name') AS v FROM $t"))
            if (r['v'] is String) '${r['v']}',
      ];

  // ══════════════════════════════════════════════════════════════════════
  group('م470/١ — الاسم: الفهرسُ == localNameSearch على getAll', () {
    for (final seed in [1, 2, 3]) {
      test('بذرة $seed — كلُّ استعلامٍ × كلُّ عيادة، القائمةُ المرتّبةُ كاملة',
          () {
        final rnd = Random(470 + seed);
        _seedRandom(db, rnd, 700);
        final tb = full();
        final ix = EntrySuggestIndex(repos);
        final qs = _queries(rnd, distinctNames());
        var compared = 0, nonEmpty = 0, fullCap = 0;
        for (final q in qs) {
          for (final c in ['', ..._clinics]) {
            final want = localNameSearch(q,
                selectedClinic: c,
                records: tb.r,
                prosthetics: tb.p,
                debts: tb.d);
            final got = ix.names(q, selectedClinic: c, revKey: 1);
            expect(_fmt(got), _fmt(want), reason: 'q=«$q» clinic=«$c»');
            compared++;
            if (want.isNotEmpty) nonEmpty++;
            if (want.length == kSearchSuggestLimit) fullCap++;
          }
        }
        expect(ix.fallbacks, 0,
            reason: '🔴 السقوطُ إلى getAll يجعل التطابقَ تافهاً');
        // الاختبارُ يمارس الحالاتِ فعلاً: نتائجُ غيرُ فارغة وقصٌّ بعشرين.
        expect(compared, greaterThan(800));
        expect(nonEmpty, greaterThan(compared ~/ 4));
        expect(fullCap, greaterThan(20));
      });
    }

    test('الإيقافُ المبكر يعمل: استعلامٌ عامٌّ لا يجلب كلَّ المرشَّحين', () {
      _seedRandom(db, Random(9), 900);
      final tb = full();
      final ix = EntrySuggestIndex(repos);
      final got = ix.names('ا', selectedClinic: '', revKey: 1);
      expect(_fmt(got),
          _fmt(localNameSearch('ا',
              selectedClinic: '', records: tb.r, prosthetics: tb.p, debts: tb.d)));
      final allMatching = distinctNames().toSet().where((n) => n.contains('ا'));
      expect(ix.lastExamined, lessThan(allMatching.length),
          reason: 'فُحص ${ix.lastExamined} من ${allMatching.length}');
    });

    test('شاهدٌ سالب: إسقاطُ الديون من المرشَّحين يغيّر ناتجاً (الاختبارُ يميّز)',
        () {
      _seedRandom(db, Random(4), 700);
      _insert(db, 'debts', blob: {'name': 'دائن وحيد', 'phone': '0977777777'});
      final tb = full();
      final ix = EntrySuggestIndex(repos);
      var differs = 0;
      for (final q in ['دائن', 'ديما', 'زكية', 'دائن وحيد']) {
        final got = _fmt(ix.names(q, selectedClinic: '', revKey: 1));
        final noDebts = _fmt(localNameSearch(q,
            selectedClinic: '', records: tb.r, prosthetics: tb.p, debts: []));
        expect(got, _fmt(localNameSearch(q,
            selectedClinic: '', records: tb.r, prosthetics: tb.p, debts: tb.d)));
        if (got.join() != noDebts.join()) differs++;
      }
      expect(differs, greaterThan(0));
      // وترتيبُ الجداول مهمّ: التركيباتُ قبل السجلات يغيّر ترتيباً ما.
      var reordered = 0;
      for (final q in ['ا', 'م', 'ي', 'ه']) {
        final a = _fmt(localNameSearch(q,
            selectedClinic: '', records: tb.r, prosthetics: tb.p, debts: tb.d));
        final b = _fmt(localNameSearch(q,
            selectedClinic: '', records: tb.p, prosthetics: tb.r, debts: tb.d));
        if (a.join() != b.join()) reordered++;
      }
      expect(reordered, greaterThan(0));
    });

    test('دليلُ الأسماء مسحُ فهرسٍ مُغطٍّ (لا كتلةَ تُقرأ)', () {
      // نصُّ الاستعلام يُقرأ من المصدر نفسِه — فتعديلُه يمرّ من هنا.
      final src = File('lib/features/records/home_logic.dart').readAsStringSync();
      expect(src, contains("'SELECT v, MIN(rid) AS m FROM ('"));
      expect(src, contains('ORDER BY 1) GROUP BY v'));
      String dirSql(String t) => 'SELECT v, MIN(rid) AS m FROM ('
          "SELECT json_extract(data, '\$.name') AS v, rowid AS rid "
          'FROM $t ORDER BY 1) GROUP BY v';
      int tableColumnOps(String sql) => db
          .query('EXPLAIN $sql')
          .where((r) => r['opcode'] == 'Column' && r['p1'] == 0)
          .length;
      for (final (t, ix) in const [
        ('records', 'idx_records_jname'),
        ('prosthetics', 'idx_pros_jname'),
        ('debts', 'idx_debts_jname'),
      ]) {
        final plan = db
            .query('EXPLAIN QUERY PLAN ${dirSql(t)}')
            .map((r) => '${r['detail']}')
            .join(' | ');
        expect(plan, contains('COVERING INDEX $ix'), reason: plan);
        expect(tableColumnOps(dirSql(t)), 0, reason: 'لا قراءةَ لعمود الجدول');
        // شاهدٌ سالب: الصيغةُ المسطَّحة تقرأ عمودَ الجدول (الكتلة) لكلِّ مجموعة.
        final flat = "SELECT json_extract(data, '\$.name') AS v, "
            'MIN(rowid) AS m FROM $t GROUP BY 1';
        final flatPlan = db
            .query('EXPLAIN QUERY PLAN $flat')
            .map((r) => '${r['detail']}')
            .join(' | ');
        expect(flatPlan, isNot(contains('COVERING')), reason: flatPlan);
        expect(tableColumnOps(flat), greaterThan(0));
      }
    });
  });

  // ══════════════════════════════════════════════════════════════════════
  group('م470/٢ — الهاتف: الفهرسُ == phoneFirstSearch على getAll', () {
    test('كلُّ صيغةِ هاتف × كلُّ عيادة (مع حارس الأرقام الثلاثة)', () {
      final rnd = Random(4700);
      _seedRandom(db, rnd, 900);
      final tb = full();
      final ix = EntrySuggestIndex(repos);
      final qs = <String>{
        ..._phones,
        '912345678', '91 234 5678', '+218912345678', '٩١٢٣٤٥٦٧٨',
        '923456789', '934567890', '911111111', '555', '٥٥٥', '5', '55',
        '91', '912', '1', '000', '00218', '218', '999999999', '91.5', '915',
        'true', '1234',
      };
      var nonEmpty = 0;
      for (final q in qs) {
        for (final c in ['', ..._clinics]) {
          final want = phoneFirstSearch(q,
              selectedClinic: c, records: tb.r, prosthetics: tb.p, debts: tb.d);
          final got = ix.phones(q, selectedClinic: c, revKey: 1);
          expect(_fmt(got), _fmt(want), reason: 'q=«$q» clinic=«$c»');
          if (want.isNotEmpty) nonEmpty++;
        }
      }
      expect(ix.fallbacks, 0);
      expect(nonEmpty, greaterThan(20));
    });

    test('هواتفُ متفرّقة (نتائجُ غيرُ مشبعة) بكلِّ الصيغ والأنواع', () {
      // المجموعةُ الأولى تتشبّع بعشرين بسرعة فتُخفي صفّاً مفقوداً؛ هنا لكلِّ
      // رقمٍ قلّةٌ من الصفوف، بصيغٍ نصّيةٍ وعددٍ صحيحٍ وعشريٍّ وكائن.
      final rnd = Random(4702);
      final bases = [for (var i = 0; i < 40; i++) '9${1 + i % 4}${1000000 + i * 7919}'];
      String arabic(String s, int zero) => String.fromCharCodes(
          s.codeUnits.map((c) => c >= 48 && c <= 57 ? zero + c - 48 : c));
      Object? render(String b) => switch (rnd.nextInt(9)) {
            0 => '0$b',
            1 => '+218 ${b.substring(0, 2)}-${b.substring(2, 5)}-${b.substring(5)}',
            2 => '00218$b',
            3 => arabic('0$b', 0x0660),
            4 => arabic('0$b', 0x06F0),
            5 => int.parse(b),
            6 => '218$b',
            7 => {'n': '0$b'},
            _ => ' 0$b ',
          };
      for (var i = 0; i < 500; i++) {
        final t = rnd.nextInt(3);
        final table = const ['records', 'prosthetics', 'debts'][t];
        final blob = <String, Object?>{
          'name': _nameValue(rnd, _bases),
          'phone': render(bases[rnd.nextInt(bases.length)]),
        };
        if (rnd.nextBool()) blob['phone2'] = '0${bases[rnd.nextInt(40)]}';
        final c = _clinicValue(rnd);
        if (t != 0) _put(blob, 'clinic', c);
        _insert(db, table,
            blob: blob,
            clinicCol: t == 0 && c != '#absent' ? c : null,
            deleted: rnd.nextInt(10) == 0,
            owner: _ownerFor(rnd));
      }
      final tb = full();
      final ix = EntrySuggestIndex(repos);
      var nonEmpty = 0, unsaturated = 0, intHits = 0;
      for (final b in bases) {
        for (final q in ['0$b', b, '+218 $b', arabic('0$b', 0x0660)]) {
          for (final c in ['', ..._clinics]) {
            final want = phoneFirstSearch(q,
                selectedClinic: c,
                records: tb.r,
                prosthetics: tb.p,
                debts: tb.d);
            final got = ix.phones(q, selectedClinic: c, revKey: 1);
            expect(_fmt(got), _fmt(want), reason: 'q=«$q» clinic=«$c»');
            if (want.isNotEmpty) nonEmpty++;
            if (want.isNotEmpty && want.length < 8) unsaturated++;
            if (want.any((s) => s.phone == b)) intHits++;
          }
        }
      }
      expect(ix.fallbacks, 0);
      expect(nonEmpty, greaterThan(200));
      expect(unsaturated, greaterThan(100));
      expect(intHits, greaterThan(10), reason: 'مسارُ الهاتف العدديّ ممارَس');
    });

    test('شاهدٌ سالب: الصفوفُ المحذوفة/حسابٌ آخر كانت ستغيّر الناتج', () {
      _insert(db, 'records',
          blob: {'name': 'محذوف', 'phone': '0988888888'}, deleted: true);
      _insert(db, 'debts',
          blob: {'name': 'غريب', 'phone': '0988888888'},
          owner: 'other-account');
      _insert(db, 'prosthetics', blob: {'name': 'حيّ', 'phone': '988888888'});
      final ix = EntrySuggestIndex(repos);
      expect(_fmt(ix.phones('0988888888', selectedClinic: '', revKey: 1)),
          ['حيّ|988888888||']);
      final raw = [
        for (final t in const ['records', 'prosthetics', 'debts'])
          for (final r in db.query('SELECT * FROM $t'))
            parseRowDataInPlace(Map.of(r)),
      ];
      expect(
          phoneFirstSearch('0988888888',
                  selectedClinic: '', records: raw, prosthetics: [], debts: [])
              .length,
          3);
    });
  });

  // ══════════════════════════════════════════════════════════════════════
  group('م470/٣ — التذكير بـrevKey', () {
    test('المفتاحُ نفسُه ⇒ لا إعادةَ بناء · جديدُه ⇒ يظهر الجديد', () {
      _seedRandom(db, Random(11), 300);
      final ix = EntrySuggestIndex(repos);
      expect(ix.names('زكريا', selectedClinic: '', revKey: (1, 1, 1)), isEmpty);
      expect(ix.phones('0966666666', selectedClinic: '', revKey: (1, 1, 1)),
          isEmpty);
      _insert(db, 'prosthetics',
          blob: {'name': 'زكريا الجديد', 'phone': '0966666666', 'clinic': 'ع١'});
      // الدليلُ مذكَّرٌ: الاسمُ الجديد لم يدخله بعد (برهانُ عدم إعادة البناء).
      expect(ix.names('زكريا', selectedClinic: '', revKey: (1, 1, 1)), isEmpty);
      expect(ix.phones('0966666666', selectedClinic: '', revKey: (1, 1, 1)),
          isEmpty);
      // نبضةٌ جديدة (سجلٌّ يساوي قيمةً لا هويةً) ⇒ يُعاد البناء.
      final tb = full();
      final got = ix.names('زكريا', selectedClinic: '', revKey: (1, 2, 1));
      expect(_fmt(got), ['زكريا الجديد|0966666666||ع١']);
      expect(_fmt(got), _fmt(localNameSearch('زكريا',
          selectedClinic: '', records: tb.r, prosthetics: tb.p, debts: tb.d)));
      expect(_fmt(ix.phones('0966666666', selectedClinic: 'ع١', revKey: (1, 2, 1))),
          ['زكريا الجديد|0966666666||ع١']);
      expect(ix.fallbacks, 0);
    });

    test('تغيّرُ الحساب وحدَه يُبطل الدليل', () {
      _insert(db, 'records',
          blob: {'name': 'حساب ثان', 'phone': '0944444444'},
          owner: 'acc-2');
      final ix = EntrySuggestIndex(repos);
      expect(ix.names('حساب', selectedClinic: '', revKey: 7), isEmpty);
      db.setOwnerUid('acc-2');
      expect(_fmt(ix.names('حساب', selectedClinic: '', revKey: 7)),
          ['حساب ثان|0944444444||']);
    });
  });

  // ══════════════════════════════════════════════════════════════════════
  group('م470/٤ — twinIdentityIndex == IdentityIndex(الجداول الكاملة)', () {
    test('سلاسلُ روابطٍ عشوائية + حالاتٌ مصنوعة', () {
      final rnd = Random(4471);
      const names = ['توأم أ', 'توأم ب', 'توأم ج', '7'];
      final ids = <String, List<String>>{
        'records': [],
        'prosthetics': [],
        'debts': [],
      };
      const tables = ['records', 'prosthetics', 'debts'];
      // مرحلتان: معرّفاتٌ أولاً ثم صفوفٌ تشير إلى معرّفاتٍ عشوائية (منها
      // ما لم يُكتب، والمحذوف، وحسابٌ آخر، والدورات والإشارة إلى الذات).
      final plan = <(String, String)>[];
      for (var i = 0; i < 260; i++) {
        final t = tables[rnd.nextInt(3)];
        final id = '${t[0]}w$i';
        ids[t]!.add(id);
        plan.add((t, id));
      }
      String pick(String t) => rnd.nextInt(12) == 0
          ? 'missing-$t'
          : ids[t]![rnd.nextInt(ids[t]!.length)];
      for (final (t, id) in plan) {
        final nm = names[rnd.nextInt(names.length)];
        final blob = <String, Object?>{
          'name': nm == '7' && rnd.nextBool() ? 7 : nm,
          'clinic': _clinics[rnd.nextInt(2)],
        };
        if (rnd.nextInt(5) == 0) {
          blob['phone'] = _phones[rnd.nextInt(10)];
        }
        if (rnd.nextInt(6) == 0) {
          blob['patient_id'] = 'p:0915${rnd.nextInt(9)}00000:$nm';
        }
        if (rnd.nextInt(3) == 0) blob['debtId'] = pick('debts');
        if (rnd.nextInt(3) == 0) blob['recordId'] = pick('records');
        if (rnd.nextInt(3) == 0) blob['prostheticId'] = pick('prosthetics');
        if (rnd.nextInt(4) == 0) blob['analysisOf'] = pick('records');
        if (rnd.nextInt(15) == 0) blob['debtId'] = id; // إلى الذات
        final clinic = blob.remove('clinic');
        if (t != 'records') blob['clinic'] = clinic;
        _insert(db, t,
            id: id,
            blob: blob,
            clinicCol: t == 'records' ? clinic : null,
            deleted: rnd.nextInt(12) == 0,
            owner: rnd.nextInt(12) == 0 ? 'other-account' : _owner,
            patientName: '${blob['name']}');
      }
      // حالةٌ مصنوعة: الوارثُ الوحيدُ للهاتف أبٌ محذوفٌ ثم أبٌ حيّ أبعد.
      _insert(db, 'records',
          id: 'r-chain-1',
          blob: {'name': 'توأم أ', 'debtId': 'd-chain-del', 'recordId': 'r-chain-2'},
          clinicCol: 'ع١',
          patientName: 'توأم أ');
      _insert(db, 'debts',
          id: 'd-chain-del',
          blob: {'name': 'x', 'phone': '0900000001'},
          deleted: true);
      _insert(db, 'records',
          id: 'r-chain-2',
          blob: {'name': 'y', 'analysisOf': 'r-chain-3'},
          clinicCol: 'ع٢');
      _insert(db, 'records',
          id: 'r-chain-3',
          blob: {'name': 'z', 'patient_id': 'p:0900000003:z'},
          clinicCol: 'ع٢');

      final tb = full();
      final fullIx = IdentityIndex(tb.r, tb.p, tb.d);
      var rowsSeen = 0, inherited = 0;
      for (final nm in names) {
        for (final clinic in ['', ..._clinics.take(2)]) {
          // المسارُ القديم حرفياً (تركيباتُ الجدول الكامل بكائناتها).
          final oldRows = <JMap>[
            for (final r in repos.records.getByPatient(nm))
              if ('${r['clinic'] ?? ''}' == clinic) r,
            for (final p in tb.p)
              if ('${p['patient_name'] ?? p['name'] ?? ''}' == nm &&
                  '${p['clinic'] ?? ''}' == clinic)
                p,
            for (final d in repos.debts.getDebtsByPatient(nm))
              if ('${d['clinic'] ?? ''}' == clinic) d,
          ];
          // المسارُ الجديد كما في add_record_screen.
          final twinPros = twinProstheticsSuperset(repos, nm);
          final newRows = <JMap>[
            for (final r in repos.records.getByPatient(nm))
              if ('${r['clinic'] ?? ''}' == clinic) r,
            for (final p in twinPros)
              if ('${p['patient_name'] ?? p['name'] ?? ''}' == nm &&
                  '${p['clinic'] ?? ''}' == clinic)
                p,
            for (final d in repos.debts.getDebtsByPatient(nm))
              if ('${d['clinic'] ?? ''}' == clinic) d,
          ];
          expect([for (final r in newRows) r['id']],
              [for (final r in oldRows) r['id']],
              reason: 'nm=$nm clinic=$clinic');
          final twinIx = twinIdentityIndex(repos, newRows, twinPros);
          for (var i = 0; i < oldRows.length; i++) {
            final want = fullIx.phoneOf(oldRows[i]);
            expect(twinIx.phoneOf(newRows[i]), want,
                reason: 'row ${oldRows[i]['id']}');
            rowsSeen++;
            if (want.isNotEmpty && '${oldRows[i]['phone'] ?? ''}'.isEmpty) {
              inherited++;
            }
          }
          expect(distinctIdentityPhones(newRows, twinIx),
              distinctIdentityPhones(oldRows, fullIx));
        }
      }
      expect(rowsSeen, greaterThan(100));
      expect(inherited, greaterThan(10),
          reason: 'الاختبارُ يمارس الوراثةَ عبر الروابط فعلاً');
      // الحالةُ المصنوعة: المحذوفُ لا يورِّث، والأبعدُ الحيُّ يورِّث.
      final r1 = repos.records.getByPatient('توأم أ')
          .firstWhere((r) => r['id'] == 'r-chain-1');
      expect(twinIdentityIndex(repos, [r1], const []).phoneOf(r1),
          fullIx.phoneOf(r1));
      expect(fullIx.phoneOf(r1), isNotEmpty);
      // شاهدٌ سالب: فهرسٌ بلا إغلاقٍ (الصفوفُ وحدَها) يفقد الوراثة.
      expect(IdentityIndex([r1], const [], const []).phoneOf(r1), isEmpty);
    });

    test('تركيباتُ الحارس الأعمّ تشمل الاسمَ غيرَ النصّي ونصَّه', () {
      _insert(db, 'prosthetics', blob: {'name': 7, 'clinic': 'ع١'});
      _insert(db, 'prosthetics', blob: {'name': '7', 'clinic': 'ع١'});
      _insert(db, 'prosthetics',
          blob: {'name': 'غيره', 'clinic': 'ع١'}, patientName: '7');
      _insert(db, 'prosthetics', blob: {'name': 8, 'clinic': 'ع١'});
      final tb = full();
      bool keep(JMap p) => '${p['patient_name'] ?? p['name'] ?? ''}' == '7';
      expect([for (final p in twinProstheticsSuperset(repos, '7')) if (keep(p)) p['id']],
          [for (final p in tb.p) if (keep(p)) p['id']]);
      expect([for (final p in tb.p) if (keep(p)) p['id']], hasLength(3));
    });
  });

  // ══════════════════════════════════════════════════════════════════════
  group('م470/٥ — حارسُ المصدر', () {
    /// كلُّ ذكرٍ لـ`moneyTablesProvider` في الكود الحيّ إمّا في قائمة
    /// الاستيراد أو داخل `dayTablesFromFull(ref.watch|read(...))`.
    List<String> offenders(String src) {
      final out = <String>[];
      for (final m in RegExp('moneyTablesProvider').allMatches(src)) {
        final lineStart = src.lastIndexOf('\n', m.start) + 1;
        final lineEnd = src.indexOf('\n', m.end);
        final line = src.substring(lineStart, lineEnd < 0 ? src.length : lineEnd);
        final t = line.trim();
        if (t == 'moneyTablesProvider,' || t == 'moneyTablesProvider;') continue;
        if (line.contains('dayTablesFromFull(ref.watch(moneyTablesProvider))') ||
            line.contains('dayTablesFromFull(ref.read(moneyTablesProvider))')) {
          continue;
        }
        out.add(t);
      }
      return out;
    }

    test('الشاشتان: moneyTablesProvider في مسار الطوارئ وحدَه', () {
      for (final f in const [
        'lib/features/records/add_record_screen.dart',
        'lib/features/desktop/screens/home_desktop.dart',
      ]) {
        final src = _live(f);
        expect(offenders(src), isEmpty, reason: f);
        expect(src, contains('dayTablesFromFull('), reason: f);
      }
    });

    test('شاهدٌ سالب: القراءةُ القديمة تُكشف', () {
      expect(offenders('final tb = ref.read(moneyTablesProvider);'),
          isNotEmpty);
      expect(
          offenders('    final twinTb = ref.read(moneyTablesProvider);\n'),
          isNotEmpty);
    });
  });
}
