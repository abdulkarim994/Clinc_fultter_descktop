/// م470 — شاشاتُ الحجز بلا `moneyTablesProvider`: تكافؤٌ حرفيٌّ على قاعدةٍ
/// مشفّرةٍ حقيقية.
///
/// القاعدةُ الحاكمة: **SQL يُحضر مجموعةً أوسعَ مضمونة، والمرشِّحُ الأصليُّ
/// يُطبَّق عليها بلا تغيير**. فكلُّ اختبارٍ هنا يحسب الناتجَ القديمَ من
/// `getAll()` الكامل والجديدَ من القراءة المقصورة **بالدالّة نفسِها**، ثم
/// يقارن **بالترتيب** (نصَّ JSON لا مجموعات) — فلا يمرّ «متساوٍ تقريباً».
///
/// والبياناتُ عدائيةٌ عمداً: موعدٌ فارغٌ/`null`/رقميٌّ/منطقيّ، صفوفٌ محذوفةٌ
/// ولحسابٍ آخر ولحسابٍ فارغ (إرث)، ديونٌ مسدَّدة، سميّان بهاتفين، اسمٌ
/// بمسافةٍ زائدة، اسمٌ مهرَّبٌ في الكتلة (`ع…`)، نصفُ بديلٍ يتيم،
/// ومبالغُ كسريةٌ يتغيّر مجموعُها بتغيّر ترتيب الجمع.
library;

import 'dart:convert';
import 'dart:io';

import 'package:dental_clinic_flutter/app/providers.dart' show reposProvider, localDbProvider, cloudConfigProvider;
import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/features/appointments/appointments_logic.dart';
import 'package:dental_clinic_flutter/features/appointments/appointments_tab.dart'
    show
        ApptNameRows,
        apptDebtsForNamesProvider,
        apptFlaggedRows,
        apptFlaggedTablesProvider,
        apptNameSeedRows,
        apptNamesKey,
        apptPatientDebt,
        apptRevProvider,
        apptRowsForNames;
import 'package:dental_clinic_flutter/core/utils/js_compat.dart' show jsTruthy;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

/// أسطرُ الكودِ الحيِّ فقط — تعليقاتُ المشروع تحوي النصوصَ حرفياً.
String _live(String path) => File(path).readAsLinesSync().where((l) {
      final t = l.trimLeft();
      return !t.startsWith('//') && !t.startsWith('///');
    }).join('\n');

const _owner = 'm470-owner';

/// الأسماءُ العدائية: مسافةٌ زائدة/بادئة، نصفُ بديلٍ يتيم، رمزٌ تعبيريّ،
/// علاماتُ تنصيصٍ وشرطةٌ مائلة، فارغ.
const _names = <String>[
  'علي',
  'علي ',
  ' علي',
  'سارة',
  'سارة محمد',
  'خالد',
  'a\uD800b',
  '😀 م',
  'q"x\\',
  '',
];

void main() {
  late Directory tmp;
  late LocalDb db;
  late Repositories repos;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('m470_appt_');
    db = LocalDb.open(p.join(tmp.path, 'dental_clinic_offline.db'),
        encryptionKey: 'b' * 64);
    db.setOwnerUid(_owner);
    repos = Repositories(db);
  });
  tearDown(() {
    db.close();
    tmp.deleteSync(recursive: true);
  });

  /// صفٌّ خامٌ بـSQL: كتلةٌ مكتوبةٌ باليد (تهريبٌ لا يولّده `jsonEncode`)
  /// ومالكٌ اختياريٌّ (`null` = صفُّ إرثٍ بلا ختم).
  void raw(String table, String id, String data,
      {String? owner = _owner, int deleted = 0, String? date}) {
    db.execute(
      'INSERT INTO $table(id, data, _deleted, owner_uid'
      '${date == null ? '' : ', date'}) VALUES (?,?,?,?'
      '${date == null ? '' : ',?'})',
      [id, data, deleted, owner, ?date],
    );
  }

  /// بذرٌ حتميٌّ واسع: 420 سجلاً و160 تركيبةً و260 ديناً.
  void seed() {
    // قيمُ موعدٍ صادقةٌ وكاذبة — `buildApptMap` يحكم بـ`jsTruthy`.
    final appts = <Object?>[
      '2026-10-01', '2026-10-02', '', null, 0, 1, false, true, '0',
      20261003, '2026-10-01', {'x': 1}, '2026-10-05',
    ];
    const absent = Object();
    for (var i = 0; i < 420; i++) {
      final a = i % 7 == 0 ? absent : appts[i % appts.length];
      final nm = _names[i % _names.length];
      repos.records.upsert({
        'id': 'r$i',
        'name': i % 53 == 0 ? 5 : nm, // اسمٌ رقميٌّ أحياناً
        'patient_name': 'عمود-متخلّف', // م382 — العمودُ لا يُعتمد
        'date': '2026-0${1 + i % 9}-1${i % 10}',
        'amount': 100,
        'service': i % 5 == 0 ? '' : 'خدمة ${i % 4}',
        'phone': i % 3 == 0 ? '' : '09${i % 4}-123',
        'clinic': i % 2 == 0 ? 'ع1' : 'ع2',
        if (!identical(a, absent)) 'appointment': a,
        '_deleted': i % 41 == 0 ? 1 : 0,
        if (i % 37 == 0) 'owner_uid': 'other-account',
      });
    }
    for (var i = 0; i < 160; i++) {
      final a = i % 5 == 0 ? absent : appts[(i * 3) % appts.length];
      repos.prosthetics.upsert({
        'id': 'p$i',
        'name': _names[(i * 7) % _names.length],
        'date': '2026-0${1 + i % 9}-2${i % 8}',
        'clinic_id': i % 2 == 0 ? 'ع1' : '',
        'clinic': i % 3 == 0 ? 'ع2' : null,
        'phone': i % 4 == 0 ? '' : '0955-${i % 3}',
        if (!identical(a, absent)) 'appointment': a,
        '_deleted': i % 29 == 0 ? 1 : 0,
        if (i % 31 == 0) 'owner_uid': 'other-account',
      });
    }
    // ديون: مسدَّدةٌ وغيرُ مسدَّدة، هواتفُ متعارضةٌ لنفس الاسم، ومبالغُ كسرية
    // (0.1+0.2 ≠ 0.2+0.1 بتّياً في بعض الترتيبات) ونصّية.
    final remaining = <Object?>[0.1, 0.2, 0.3, 15, '7.5', null, 1e-3, 33.33];
    for (var i = 0; i < 260; i++) {
      repos.debts.upsert({
        'id': 'd$i',
        'name': _names[(i * 3) % _names.length],
        'phone': switch (i % 4) {
          0 => '',
          1 => '091-111-1111',
          2 => '0922222222',
          _ => '+218 91 111 1111',
        },
        'remaining': remaining[i % remaining.length],
        'status': i % 6 == 0 ? 'paid' : (i % 6 == 1 ? 'partial' : 'unpaid'),
        'date': '2026-0${1 + i % 9}-05',
        '_deleted': i % 43 == 0 ? 1 : 0,
        if (i % 47 == 0) 'owner_uid': 'other-account',
      });
    }
    // صفوفُ إرثٍ بلا مالك (مقبولةٌ في الحساب) وصفوفٌ مهرَّبةُ الاسم.
    raw('records', 'rx1',
        r'{"name":"علي","appointment":"2026-10-01","service":"ح"}',
        owner: null, date: '2026-10-01');
    raw('records', 'rx2',
        r'{"name":"😀 م","appointment":"2026-10-02","phone":"0999"}');
    raw('records', 'rx3', r'{"name":"سارة","appointment":null,"phone":"0911"}');
    raw('records', 'rx4', r'[1,2,3]'); // كتلةٌ ليست كائناً
    // «علي» مهرَّباً (كاتبٌ غيرُ Dart): القيمةُ نفسُها بنصٍّ خامٍ مختلف.
    raw('records', 'rx6',
        r'{"name":"\u0639\u0644\u064a","appointment":"2026-10-03"}');
    raw('debts', 'dx3',
        r'{"name":"\u0639\u0644\u064a","remaining":2.5,"status":"unpaid"}');
    raw('records', 'rx5', r'{"name":"علي","appointment":"2026-10-09"}',
        deleted: 1);
    raw('prosthetics', 'px1',
        r'{"name":"سارة","appointment":"2026-10-01"}',
        owner: null);
    raw('debts', 'dx1',
        r'{"name":"علي","remaining":0.7,"status":"unpaid"}',
        owner: null);
    raw('debts', 'dx2', r'{"name":"علي ","remaining":4,"status":"unpaid"}');
    // سميٌّ واحدٌ بأربعين صفّاً بتاريخٍ واحدٍ وهواتفَ مختلفة: فرزُ
    // `phoneForName` (أكثر من 32 ⇒ غيرُ مستقرٍّ) يتبع ترتيبَ المدخل حرفياً.
    for (var i = 0; i < 40; i++) {
      repos.records.upsert({
        'id': 'same$i',
        'name': 'مكرر',
        'date': '2026-05-05',
        'phone': '0910000${i.toString().padLeft(3, '0')}',
        'service': 'خ$i',
      });
    }
  }

  List<JMap> all(dynamic repo) =>
      (repo.getAll() as List).cast<Map<String, Object?>>();

  final appointments = <JMap>[
    {'id': 'a1', 'name': 'علي ', 'date': '2026-10-01', 'phone': '0911111111'},
    {'id': 'a2', 'name': 'سارة', 'date': '2026-10-02', 'time': '10:00'},
  ];

  // ══════════════════════════════════════════════════════════════════════
  group('م470/١ — خريطةُ المواعيد: الصفوفُ الحاملةُ موعداً وحدَها', () {
    test('buildApptMap على المقصور == على الكامل (نصُّ JSON بالترتيب)', () {
      seed();
      final oldMap = buildApptMap(
          appointments: appointments,
          records: all(repos.records),
          prosthetics: all(repos.prosthetics));
      final newMap = buildApptMap(
          appointments: appointments,
          records: apptFlaggedRows(repos.records),
          prosthetics: apptFlaggedRows(repos.prosthetics));
      expect(jsonEncode(newMap), jsonEncode(oldMap));
      expect(oldMap.values.expand((l) => l).length, greaterThan(150),
          reason: 'البذرُ يغذّي الخريطةَ فعلاً — لا تكافؤَ على فراغ');
      // والصفوفُ المقبولةُ نفسُها كاملةً (لا الحقولُ المنقولة فقط).
      for (final t in [repos.records, repos.prosthetics]) {
        final a = [for (final r in all(t)) if (jsTruthy(r['appointment'])) r];
        final b = [
          for (final r in apptFlaggedRows(t))
            if (jsTruthy(r['appointment'])) r
        ];
        expect(jsonEncode(b), jsonEncode(a));
      }
    });

    test('المقصورُ أصغرُ فعلاً وبالفهرس الجزئيّ — لا مسحَ متنكّر', () {
      seed();
      expect(apptFlaggedRows(repos.records).length,
          lessThan(all(repos.records).length));
      final oc = db.ownerClause();
      String plan(String sql) => db
          .query('EXPLAIN QUERY PLAN $sql', oc.params)
          .map((r) => '${r['detail']}')
          .join(' | ');
      const where = "json_extract(data, '\$.appointment') IS NOT NULL";
      expect(
          plan('SELECT rowid AS _m470_rid, * FROM records '
              'WHERE _deleted = 0 AND $where${oc.sql}'),
          contains('idx_records_jappt'));
      expect(
          plan('SELECT rowid AS _m470_rid, * FROM prosthetics '
              'WHERE _deleted = 0 AND $where${oc.sql}'),
          contains('idx_pros_jappt'));
      // شاهدٌ سالب: `ORDER BY rowid` يُسقط الفهرسَ إلى مسحٍ كامل — ولذلك
      // يُفرز الناتجُ في Dart.
      expect(
          plan('SELECT * FROM records WHERE _deleted = 0 AND $where'
              '${oc.sql} ORDER BY rowid'),
          isNot(contains('idx_records_jappt')));
      // والشرطُ نفسُه في الكود الحيّ.
      expect(_live('lib/features/appointments/appointments_tab.dart'),
          contains('"json_extract(data, \'\\\$.appointment\') IS NOT NULL"'));
    });
  });

  // ══════════════════════════════════════════════════════════════════════
  group('م470/٢ — دينُ صاحب الموعد: ديونُ أسمائه وحدَها', () {
    test('getPatientDebt متطابقٌ بتّياً لكلِّ اسمٍ وهاتف', () {
      seed();
      final full = all(repos.debts);
      final phones = <Object?>[
        null, '', '0911111111', '091-111-1111', '0922222222', 'x',
      ];
      final names = <String>{..._names, 'مكرر', 'غير موجود', '5'};
      final scoped = apptRowsForNames(repos.debts, names);
      var nonZero = 0;
      for (final n in names) {
        for (final ph in phones) {
          final a = getPatientDebt(full, n, phone: ph);
          final b = getPatientDebt(scoped, n, phone: ph);
          final c = apptPatientDebt(repos, n, phone: ph);
          expect(b, a, reason: 'اسم «$n» هاتف «$ph»');
          expect(c, a, reason: 'اسم «$n» هاتف «$ph» (لحظيّ)');
          expect(b.runtimeType, a.runtimeType);
          if (a != 0) nonZero++;
        }
      }
      expect(nonZero, greaterThan(20), reason: 'ديونٌ حقيقيةٌ تُقارَن');
    });

    test('الصفوفُ نفسُها وبترتيب getAll (الجمعُ الكسريُّ حسّاسٌ للترتيب)', () {
      seed();
      final names = _names.toSet();
      final a = [for (final d in all(repos.debts)) if (names.contains(d['name'])) d];
      final b = [
        for (final d in apptRowsForNames(repos.debts, names))
          if (names.contains(d['name'])) d
      ];
      expect(jsonEncode(b), jsonEncode(a));
    });

    test('شاهدٌ سالب: getByBlobNames يقصّ المسافةَ فيُسقط دينَ «علي »', () {
      seed();
      final full = all(repos.debts);
      final trimmed = repos.debts
          .getByBlobNames(['علي ']).cast<Map<String, Object?>>();
      expect(getPatientDebt(trimmed, 'علي '),
          isNot(getPatientDebt(full, 'علي ')),
          reason: 'لو استُعمل لتغيّر المبلغ — ولذلك دالّةٌ بلا قصّ');
      expect(getPatientDebt(apptRowsForNames(repos.debts, ['علي ']), 'علي '),
          getPatientDebt(full, 'علي '));
    });

    test('نصفُ البديل اليتيم يسقط إلى الجدول الكامل (SQL لا يطابقه)', () {
      seed();
      const bad = 'a\uD800b';
      final full = all(repos.debts);
      expect(getPatientDebt(full, bad), isNot(0), reason: 'دينٌ موجود فعلاً');
      final viaSql = db.query(
          "SELECT id FROM debts WHERE json_extract(data, '\$.name') IN (?)",
          [bad]);
      expect(viaSql, isEmpty, reason: 'مقيس: SQL لا يرى هذا الاسم');
      expect(apptRowsForNames(repos.debts, [bad]).length, full.length);
      expect(getPatientDebt(apptRowsForNames(repos.debts, [bad]), bad),
          getPatientDebt(full, bad));
    });

    test('مفتاحُ العائلة يُرجع الأسماءَ حرفياً أيّاً كانت محارفُها', () {
      final k = apptNamesKey(_names.reversed);
      expect((jsonDecode(k) as List).cast<String>().toSet(), _names.toSet());
      expect(apptNamesKey(_names), k, reason: 'الترتيبُ لا يغيّر المفتاح');
    });
  });

  // ══════════════════════════════════════════════════════════════════════
  group('م470/٣ — نموذجا الحجز: الهاتفُ وآخرُ خدمةٍ واقتراحُ الأسماء', () {
    test('phoneForName وآخرُ خدمة متطابقان لكلِّ اسم', () {
      seed();
      final recs = all(repos.records);
      final pros = all(repos.prosthetics);
      final debts = all(repos.debts);
      final src = ApptNameRows(repos);
      for (final n in <String>{..._names, 'مكرر', 'غير موجود'}) {
        expect(
            src.phoneFor(n, appointments),
            phoneForName(n,
                records: recs,
                prosthetics: pros,
                debts: debts,
                appointments: appointments),
            reason: 'هاتف «$n»');
        String lastService(List<JMap> rows) {
          final l = [
            for (final r in rows)
              if (r['name'] == n && jsTruthy(r['service'])) r,
          ]..sort((a, b) =>
              '${b['date'] ?? ''}'.compareTo('${a['date'] ?? ''}'));
          return l.isEmpty ? '' : '${l.first['service']}';
        }

        expect(lastService(src.forName(n).records), lastService(recs),
            reason: 'خدمة «$n»');
      }
      expect(src.phoneFor('مكرر', appointments), isNotEmpty);
    });

    test('apptNameSuggestions على البذور == على الكامل (والمجموعةُ كلُّها)', () {
      seed();
      final recs = all(repos.records);
      final pros = all(repos.prosthetics);
      final seedRows = ApptNameRows(repos).nameSeed;
      List<String> nameSet(List<JMap> r, List<JMap> p) => <String>{
            for (final x in r) if (jsTruthy(x['name'])) '${x['name']}',
            for (final x in p) if (jsTruthy(x['name'])) '${x['name']}',
          }.toList();
      expect(nameSet(seedRows.records, seedRows.prosthetics),
          nameSet(recs, pros));
      for (final q in ['عل', 'علي', 'سا', 'سارة', 'خا', '5', 'q"', '😀', 'مك']) {
        expect(apptNameSuggestions(q, seedRows.records, seedRows.prosthetics),
            apptNameSuggestions(q, recs, pros),
            reason: 'اقتراح «$q»');
      }
      // والبذورُ أقلُّ بكثيرٍ من الصفوف (لا خرائطَ لكلِّ صف).
      expect(seedRows.records.length, lessThan(recs.length ~/ 5));
    });

    test('`->` يُرجع النصَّ الخامَ للقيمة (أساسُ برهان البذور)', () {
      raw('records', 'e1', r'{"name":"علي"}');
      raw('records', 'e2', r'{"name":"a\ud800b"}');
      final toks = {
        for (final r in db.query(
            "SELECT id, data -> '\$.name' AS t FROM records ORDER BY id"))
          r['id']: r['t'],
      };
      expect(toks['e1'], r'"علي"');
      expect(toks['e2'], r'"a\ud800b"');
      expect(apptNameSeedRows(repos.records).map((r) => r['name']).toList(),
          ['علي', 'a\uD800b']);
    });
  });

  // ══════════════════════════════════════════════════════════════════════
  group('م470/٤ — الكتلةُ التالفةُ تُسقط إلى الجدول الكامل لا إلى نقص', () {
    test('بلا فهارس التعبير وبكتلةٍ ليست JSON: نفسُ النتائج', () {
      seed();
      // الهجرةُ تبتلع فشلَ بناءِ الفهرس (كتلةٌ تالفة) — فنحاكي ذلك.
      // (كلُّ فهارسِ التعبير على الكتلة، وإلا رُفض إدخالُ الكتلة التالفة.)
      final exprIdx = db.query(
          "SELECT name FROM sqlite_master WHERE type = 'index' "
          "AND tbl_name IN ('records', 'prosthetics', 'debts') "
          "AND sql LIKE '%json_extract%'");
      expect(exprIdx.map((r) => r['name']), contains('idx_records_jappt'));
      for (final r in exprIdx) {
        db.execute('DROP INDEX IF EXISTS ${r['name']}');
      }
      raw('records', 'bad1', 'not json {');
      raw('debts', 'bad2', 'not json {');
      raw('prosthetics', 'bad3', 'not json {');
      expect(apptFlaggedRows(repos.records).length, all(repos.records).length,
          reason: 'سقوطٌ إلى الكامل');
      expect(
          jsonEncode(buildApptMap(
              appointments: appointments,
              records: apptFlaggedRows(repos.records),
              prosthetics: apptFlaggedRows(repos.prosthetics))),
          jsonEncode(buildApptMap(
              appointments: appointments,
              records: all(repos.records),
              prosthetics: all(repos.prosthetics))));
      for (final n in _names) {
        expect(apptPatientDebt(repos, n, phone: '0922222222'),
            getPatientDebt(all(repos.debts), n, phone: '0922222222'));
      }
      final s = ApptNameRows(repos).nameSeed;
      expect(apptNameSuggestions('عل', s.records, s.prosthetics),
          apptNameSuggestions('عل', all(repos.records), all(repos.prosthetics)));
    });
  });

  // ══════════════════════════════════════════════════════════════════════
  group('م470/٥ — المزوّدان يُبطَلان بنبضات moneyTablesProvider نفسِها', () {
    test('نبضةُ الموعد وحدَها تُظهر سجلَّ الموعد الجديد ودينَه', () {
      seed();
      final c = ProviderContainer(
          overrides: [
localDbProvider.overrideWithValue(db), cloudConfigProvider.overrideWithValue(null),reposProvider.overrideWithValue(repos)]);
      addTearDown(c.dispose);
      final key = apptNamesKey(['جديد']);
      final subA = c.listen(apptFlaggedTablesProvider, (a, b) {});
      final subD = c.listen(apptDebtsForNamesProvider(key), (a, b) {});
      final before = subA.read().records.length;
      expect(subD.read(), isEmpty);
      repos.records.upsert({
        'id': 'new1', 'name': 'جديد', 'appointment': '2026-11-01',
        'date': '2026-11-01',
      });
      repos.debts.upsert({
        'id': 'newd', 'name': 'جديد', 'remaining': 9, 'status': 'unpaid',
      });
      c.read(apptRevProvider.notifier).state++; // م231 — وحدَها تكفي
      expect(subA.read().records.length, before + 1);
      expect(getPatientDebt(subD.read(), 'جديد'), 9);
    });

    test('يراقبان النبضاتِ الثلاث (حارسُ مصدر)', () {
      final src = _live('lib/features/appointments/appointments_tab.dart');
      for (final prov in [
        'final apptFlaggedTablesProvider',
        'final apptDebtsForNamesProvider',
      ]) {
        final i = src.indexOf(prov);
        expect(i, greaterThan(0), reason: prov);
        final body = src.substring(i, src.indexOf('});', i));
        if (prov.contains('Flagged')) {
          final revisions = _live('lib/app/payment_revision.dart')
              .split('final appointmentSourceRevision =').last;
          expect(revisions, contains('_revision(ref, patientsRevProvider,'));
          expect(revisions, contains('_revision(ref, financeRevProvider,'));
        }
        for (final rev in [
          if (prov.contains('Flagged'))
            'ref.watch(appointmentSourceRevision)'
          else ...[
            'ref.watch(patientsRevProvider)',
            'ref.watch(financeRevProvider)',
          ],
          'ref.watch(apptRevProvider)',
        ]) {
          expect(body.contains(rev), isTrue, reason: '$prov ← $rev');
        }
        expect(body.contains('.autoDispose'), isTrue,
            reason: 'لا يبقى في الذاكرة بلا شاشة');
      }
    });
  });

  // ══════════════════════════════════════════════════════════════════════
  group('م470/٧ — كتلٌ يكتبها غيرُ Dart: NUL وبديلٌ مزدوجٌ مهرَّب وJSON5', () {
    // SQLite ≥3.42 يقبل JSON5 في `->`/`json_extract` بينما `jsonDecode`
    // يرفضه ⇒ Dart لا يرى في الصفِّ اسماً. فالبذورُ يلزمها `json_valid`.
    void extra() {
      raw('records', 'j5a', "{name:'زززز',appointment:'2026-10-01'}");
      raw('prosthetics', 'j5b', "{name:'زززز',}");
      raw('debts', 'j5c', "{name:'زززز',remaining:5}");
      // اسمٌ حقيقيٌّ («سارة») في صفِّ JSON5 أصغرَ rowid — لو دخل لقلب ترتيبَ أوّلِ ظهور.
      raw('records', 'j5d', "{name:'سارة'}");
      raw('records', 'nul1', jsonEncode({'name': 'a\u0000b', 'phone': '0901'}));
      raw('debts', 'nul2', r'{"name":"a\u0000b","remaining":3,"phone":""}');
      raw('records', 'sp1',
          r'{"name":"\ud83d\ude00 م","phone":"0902","date":"2027-01-01",'
          r'"appointment":"2026-10-07"}');
      raw('debts', 'sp2', r'{"name":"\ud83d\ude00 م","remaining":11}');
    }

    test('البذورُ تتجاهل JSON5 كما يتجاهله Dart (وشاهدٌ سالب)', () {
      extra();
      seed();
      final recs = all(repos.records);
      final pros = all(repos.prosthetics);
      expect([for (final r in recs) r['name']], isNot(contains('زززز')),
          reason: 'Dart لا يفكّ JSON5 ⇒ لا اسمَ في الكامل');
      final s = ApptNameRows(repos).nameSeed;
      for (final q in ['زز', 'زززز', 'سا', 'عل', '😀']) {
        expect(apptNameSuggestions(q, s.records, s.prosthetics),
            apptNameSuggestions(q, recs, pros),
            reason: 'اقتراح «$q»');
      }
      // شاهدٌ سالب: الاستعلامُ بلا `json_valid` يُدخل الاسمَ الشبح.
      final oc = db.ownerClause();
      final naive = db.query(
          "SELECT data -> '\$.name' AS tok FROM records "
          "WHERE _deleted = 0 AND typeof(data) = 'text' "
          "AND data -> '\$.name' IS NOT NULL${oc.sql} GROUP BY tok",
          oc.params);
      expect(naive.map((r) => jsonDecode(r['tok'] as String)),
          contains('زززز'));
      expect(_live('lib/features/appointments/appointments_tab.dart'),
          contains('CASE WHEN json_valid(data) THEN'));
    });

    test('NUL والبديلُ المزدوجُ المهرَّب: الهاتفُ والدينُ والخريطةُ متطابقة', () {
      extra();
      seed();
      final recs = all(repos.records);
      final pros = all(repos.prosthetics);
      final debts = all(repos.debts);
      for (final n in ['a\u0000b', '😀 م', 'زززز']) {
        expect(
            ApptNameRows(repos).phoneFor(n, appointments),
            phoneForName(n,
                records: recs,
                prosthetics: pros,
                debts: debts,
                appointments: appointments),
            reason: 'هاتف ${jsonEncode(n)}');
        expect(apptPatientDebt(repos, n), getPatientDebt(debts, n),
            reason: 'دين ${jsonEncode(n)}');
      }
      expect(getPatientDebt(debts, '😀 م'), greaterThanOrEqualTo(11));
      expect(apptPatientDebt(repos, 'a\u0000b'), getPatientDebt(debts, 'a\u0000b'));
      expect(
          jsonEncode(buildApptMap(
              appointments: appointments,
              records: apptFlaggedRows(repos.records),
              prosthetics: apptFlaggedRows(repos.prosthetics))),
          jsonEncode(buildApptMap(
              appointments: appointments, records: recs, prosthetics: pros)));
    });
  });

  // ══════════════════════════════════════════════════════════════════════
  group('م470/٦ — حارس: شاشاتُ الحجز لا تمسّ moneyTablesProvider', () {
    // لا موضعَ مُستبقى عمداً: كلُّ المواضع السبعة استُبدلت.
    const files = [
      'lib/features/appointments/appointments_tab.dart',
      'lib/features/appointments/appointments_logic.dart',
      'lib/features/desktop/screens/appointments_desktop.dart',
      'lib/features/desktop/screens/appointments_week_view.dart',
    ];
    for (final f in files) {
      test(f.split('/').last, () {
        final live = _live(f);
        expect(live.contains('moneyTablesProvider'), isFalse);
        expect(live.contains('records.getAll()'), isFalse);
        expect(live.contains('prosthetics.getAll()'), isFalse);
        expect(live.contains('debts.getAll()'), isFalse);
      });
    }
  });
}
