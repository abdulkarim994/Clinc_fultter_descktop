/// م479 — اختبارُ التطابقِ الذهبيِّ للكشفِ المحصور.
///
/// يُثبت أنَّ `statementTotalsSql` (مجاميعُ SQL بالقروش) تطابق
/// مجاميعَ المسارِ الحاليِّ (`financialStatement` + `statementTotals`)
/// **بالقرشِ** لكلِّ تركيبةِ فلاتر — قبل تفعيلِ علَمِ `statementPagedEnabled`.
///
/// **الشواهدُ السالبة** (تُجرَّب يدوياً عند المراجعة):
/// (أ) غيّر شرطَ التاريخِ في نسخةِ SQL فقط (`<` بدل `<=`) فيسقط اختبارُ 1
///     على مدىً ينتهي بيومٍ فيه دفعةٌ.
/// (ب) احذف `id` من ترتيبِ keyset فيسقط اختبارُ 2.
/// (ج) أعِد `debts.getAll()` فيسقط اختبارُ 3 والحارسُ الدائمُ.
/// (د) أضِف `LIMIT kStatementDetailCap` إلى استعلامِ المجاميعِ، أو احسب
///     الإجماليَّ من الصفوفِ المحمَّلةِ، فيسقط اختبارُ 7.
/// (هـ) اجعَل PDF فوقَ السقفِ يطبع أوَّلَ 20,000 صفٍّ فيسقط اختبارُ 8.
library;

import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:dental_clinic_flutter/app/providers.dart'
    show dbDirProvider, reposProvider;
import 'package:dental_clinic_flutter/core/money.dart';
import 'package:dental_clinic_flutter/core/utils/js_compat.dart'
    show getCurrentDate;
import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/data/sync/auto_evictor.dart'
    show resetAutoEvictForTest;
import 'package:dental_clinic_flutter/features/finance/scoped_money_reads.dart';
import 'package:dental_clinic_flutter/features/finance/statement_logic.dart';
import 'package:dental_clinic_flutter/features/finance/statement_section.dart'
    show StatementSection;
import 'package:dental_clinic_flutter/features/print/reports.dart'
    show PdfFonts, statementSummaryPdf;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'money_db_fixture.dart' show seedRawRows;

typedef JMap = Map<String, Object?>;

// ─── مولّدٌ حتميٌّ لبياناتِ الكشف ─────────────────────────────────────────

const _seed = 479;
const _owner = 'stmt-479-owner';

/// يولّد بياناتٍ تغطي كلَّ أنواعِ الكشفِ:
/// علاجات، تحاليل، دفعاتِ ديونٍ عاديةٍ، دفعاتِ ديونِ تركيباتٍ (`_fullAmount`)،
/// تركيباتٍ غيرَ دَّينيةٍ، تركيباتٍ دَّينيةً (تُستبعد — مالُها عبر دفعاتِها)،
/// سجلاتِ توثيقٍ (`مراجعة` — تُستبعد)، سجلاتِ `isDebt`/`isPros` (تُستبعد)،
/// و`payment = 'دين'` (يُستبعد).
class _StmtGen {
  _StmtGen() : _r = Random(_seed);
  final Random _r;
  var _n = 0;

  String _id(String k) => 'stmt479-$k-${_n++}';
  String _day(int y, int m, int d) =>
      '${y.toString().padLeft(4, '0')}-${m.toString().padLeft(2, '0')}-${d.toString().padLeft(2, '0')}';

  JMap _sync(JMap row, String table) {
    // seedRawRows تُسقط المفاتيحَ التي لا أعمدةَ لها — فنضع الأعلامَ
    // في الأعمدةِ (phase2a) أو في الكتلةِ حسبَ الجدولِ.
    return {
      ...row,
      'owner_uid': _owner,
      '_mod': 1700000000000 + _n * 991,
      '_deleted': 0,
      '_dirty': 0,
    };
  }

  /// صفُّ سجلٍّ.
  JMap rec({
    required String date,
    required num amount,
    String clinic = 'عيادة المركز',
    String payment = 'كاش',
    String service = 'حشو',
    String name = 'مريض اختبار',
    int isDebt = 0,
    int isPros = 0,
    int isDebtPayment = 0,
    String? debtId,
    Map<String, Object?> blobExtra = const {},
  }) {
    final id = _id('rec');
    final blob = <String, Object?>{
      'name': name,
      'clinic': clinic,
      '_t': 'r',
      ...blobExtra,
    };
    // isAnalysis في الكتلةِ فقط (لا عمودَ).
    return _sync({
      'id': id,
      'patient_name': name,
      'date': date,
      'service': service,
      'amount': amount,
      'clinic': clinic,
      'payment': payment,
      'isDebt': isDebt,
      'isPros': isPros,
      'isDebtPayment': isDebtPayment,
      if (debtId != null) 'debtId': debtId,
      'created_at': '${date}T10:00:00.000Z',
      'updated_at': '${date}T10:00:00.000Z',
      'data': _encodeBlob(blob),
    }, 'records');
  }

  /// صفُّ تركيبةٍ.
  JMap pros({
    required String date,
    required num total,
    String clinic = 'عيادة المركز',
    String payment = 'كاش',
    String name = 'مريض تركيبة',
    int isDebt = 0,
  }) {
    final id = _id('pros');
    final blob = <String, Object?>{
      'name': name,
      'clinic': clinic,
      'total': total,
      'payment': payment,
      'isDebt': isDebt,
      'prosType': 'زيركون',
      '_t': 'p',
    };
    return _sync({
      'id': id,
      'patient_name': name,
      'date': date,
      'clinic_id': clinic,
      'amount': 0,
      'created_at': '${date}T09:00:00.000Z',
      'updated_at': '${date}T09:00:00.000Z',
      'data': _encodeBlob(blob),
    }, 'prosthetics');
  }

  /// صفُّ دينٍ (لاختبارِ `isProsDebtPay`).
  JMap debt({
    required String id,
    required String type,
  }) {
    final blob = <String, Object?>{
      'type': type,
      '_t': 'd',
    };
    return _sync({
      'id': id,
      'patient_name': 'مدين',
      'created_at': '2025-01-15T10:00:00.000Z',
      'updated_at': '2025-01-15T10:00:00.000Z',
      'data': _encodeBlob(blob),
    }, 'debts');
  }

  String _encodeBlob(Map<String, Object?> blob) {
    // ترميزٌ بسيطٌ لـ JSON (تُستعمل في الاختبارِ فقط).
    final sb = StringBuffer('{');
    var first = true;
    for (final e in blob.entries) {
      if (!first) sb.write(',');
      first = false;
      sb.write('"${e.key}":');
      final v = e.value;
      if (v is String) {
        sb.write('"${v.replaceAll('"', '\\"')}"');
      } else if (v is num || v is bool) {
        sb.write('$v');
      } else if (v == null) {
        sb.write('null');
      } else {
        sb.write('"$v"');
      }
    }
    sb.write('}');
    return sb.toString();
  }

  /// يبني مجموعةَ بياناتٍ شاملةً.
  Map<String, List<JMap>> build() {
    final records = <JMap>[];
    final prosthetics = <JMap>[];
    final debts = <JMap>[];

    // دينُ تركيبةٍ ودينٌ عاديٌّ.
    const prosDebtId = 'stmt479-debt-pros';
    const regDebtId = 'stmt479-debt-reg';
    debts.add(debt(id: prosDebtId, type: 'prosthetic'));
    debts.add(debt(id: regDebtId, type: 'regular'));

    // 1. علاجاتٌ عاديةٌ (كاش وتحويل).
    for (var i = 0; i < 20; i++) {
      records.add(rec(
        date: _day(2025, 1 + (i % 12), 1 + (i % 28)),
        amount: 100 + i * 10.5,
        payment: i % 2 == 0 ? 'كاش' : 'تحويل',
        clinic: i % 3 == 0 ? 'عيادة الفرع' : 'عيادة المركز',
        name: 'مريض ${i % 5}',
      ));
    }

    // 1ب. تواريخُ مكرّرةٌ عمداً (لاختبارِ keyset مع `id` ككاسرِ تعادلٍ).
    for (var i = 0; i < 10; i++) {
      records.add(rec(
        date: '2025-05-15', // نفسُ التاريخِ لعشرةِ صفوفٍ
        amount: 50 + i,
        name: 'مكرر $i',
      ));
    }

    // 2. تحاليلُ (`isAnalysis` في الكتلةِ).
    for (var i = 0; i < 8; i++) {
      records.add(rec(
        date: _day(2025, 3, 5 + i),
        amount: 50 + i * 5,
        service: 'تحليل دم',
        blobExtra: {'isAnalysis': 1, 'analysisName': 'تحليل دم'},
      ));
    }

    // 3. دفعاتُ ديونٍ عاديةٍ.
    for (var i = 0; i < 6; i++) {
      records.add(rec(
        date: _day(2025, 6, 10 + i),
        amount: 200 + i * 25,
        isDebtPayment: 1,
        debtId: regDebtId,
        service: 'دفعة دين',
      ));
    }

    // 4. دفعاتُ ديونِ تركيباتٍ (`_fullAmount` في الكتلةِ).
    for (var i = 0; i < 5; i++) {
      final full = 1000 + i * 100;
      records.add(rec(
        date: _day(2025, 7, 12 + i),
        amount: 300 + i * 50, // المبلغُ الجزئيُّ المدفوعُ
        isDebtPayment: 1,
        debtId: prosDebtId,
        service: 'دفعة دين تركيبة',
        blobExtra: {'_fullAmount': full}, // الكاملُ يُحتسب في الكشفِ
      ));
    }

    // 5. تركيباتٌ غيرُ دَّينيةٍ (بكاملِ `total`).
    for (var i = 0; i < 7; i++) {
      prosthetics.add(pros(
        date: _day(2025, 8, 3 + i * 2),
        total: 1500 + i * 200,
        payment: i % 2 == 0 ? 'كاش' : 'تحويل',
      ));
    }

    // 6. تركيباتٌ دَّينيةٌ (تُستبعد — مالُها عبر دفعاتِها).
    for (var i = 0; i < 3; i++) {
      prosthetics.add(pros(
        date: _day(2025, 9, 8 + i),
        total: 2000 + i * 300,
        isDebt: 1,
      ));
    }

    // 7. توثيقٌ (`مراجعة` — يُستبعد).
    for (var i = 0; i < 4; i++) {
      records.add(rec(
        date: _day(2025, 10, 2 + i),
        amount: 0,
        service: 'مراجعة',
      ));
    }

    // 8. سجلاتُ `isDebt`/`isPros` (تُستبعد).
    records.add(rec(date: '2025-11-05', amount: 500, isDebt: 1));
    records.add(rec(date: '2025-11-06', amount: 600, isPros: 1));

    // 9. `payment = 'دين'` (يُستبعد).
    records.add(rec(date: '2025-11-07', amount: 700, payment: 'دين'));

    // 10. مبالغُ صفريةٌ وسالبةٌ (تُستبعد — م23).
    records.add(rec(date: '2025-11-08', amount: 0));
    records.add(rec(date: '2025-11-09', amount: -100));

    // 11. مبالغُ بكسرِ قرشٍ (تختبر التقريبَ).
    records.add(rec(date: '2025-12-01', amount: 100.005)); // ⇒ 10001 قرشاً
    records.add(rec(date: '2025-12-02', amount: 100.004)); // ⇒ 10000 قرشاً

    return {'records': records, 'prosthetics': prosthetics, 'debts': debts};
  }
}

// ─── المساعدات ──────────────────────────────────────────────────────────

/// مجاميعُ المسارِ الحاليِّ بالقروشِ (للمقارنةِ).
({int grandC, int cashC, int xferC, int analysesC}) _currentTotals(
  Repositories repos, {
  required String from,
  required String to,
  Set<String>? clinics,
  Set<String>? categories,
  String nameQuery = '',
}) {
  final tables = statementTables(
    repos,
    from: from,
    to: to,
    scopedDebts: true,
  );
  final groups = financialStatement(
    tables.records,
    tables.prosthetics,
    tables.debts,
    from: from,
    to: to,
    clinics: clinics,
    categories: categories,
    nameQuery: nameQuery,
  );
  final tot = statementTotals(groups);
  return (
    grandC: toCents(tot.grand),
    cashC: toCents(tot.cash),
    xferC: toCents(tot.xfer),
    analysesC: toCents(tot.analyses),
  );
}

/// خطوطُ الطباعة الحقيقية من الأصول (لا شبكة) — كاختبار م200.
Future<PdfFonts> _statementFonts() async {
  final dir = Directory.current.path;
  ByteData load(String rel) {
    final b = File('$dir/$rel').readAsBytesSync();
    return ByteData.view(Uint8List.fromList(b).buffer);
  }

  return PdfFonts(
    regular: load('assets/fonts/Cairo-Regular.ttf'),
    bold: load('assets/fonts/Cairo-Bold.ttf'),
    fallback: load('assets/fonts/Amiri-Regular.ttf'),
  );
}

/// بحثٌ عن نصٍّ عربيٍّ في بايتات PDF.
///
/// حزمة `pdf` تكتب سلاسلَ Unicode في `/Title` بترميزِ UTF-16BE مع BOM
/// (`FE FF`)، **غيرَ مضغوطةٍ** — فهذا ما يُفحص. (النصُّ المرسومُ داخل
/// الخطوط مُرمَّزٌ بمحارفِ الخط، فلا يُطابق UTF-8 ولا يُمكن البحثُ عنه.)
bool _pdfHasUtf16(String text, Uint8List bytes) {
  final needle = <int>[
    0xFE,
    0xFF,
    for (final u in text.codeUnits) ...[(u >> 8) & 0xFF, u & 0xFF],
  ];
  for (var i = 0; i + needle.length <= bytes.length; i++) {
    var ok = true;
    for (var j = 0; j < needle.length; j++) {
      if (bytes[i + j] != needle[j]) {
        ok = false;
        break;
      }
    }
    if (ok) return true;
  }
  return false;
}

/// تاريخٌ ISO بإزاحةِ [days] يوماً عن 2020-01-01 (لترتيبِ صفوفٍ حتميٍّ).
String _dayAt(int days) {
  final d = DateTime(2020, 1, 1).add(Duration(days: days));
  return '${d.year.toString().padLeft(4, '0')}-'
      '${d.month.toString().padLeft(2, '0')}-'
      '${d.day.toString().padLeft(2, '0')}';
}

void main() {
  test('م479-1 — تطابقٌ بالقرشِ لكلِّ تركيبةِ فلاتر', () async {
    final tmp = Directory.systemTemp.createTempSync('stmt479_');
    try {
      final db = LocalDb.open(p.join(tmp.path, 'stmt.db'),
          encryptionKey: 'b' * 64);
      db.setOwnerUid(_owner);
      final repos = Repositories(db);
      try {
        final gen = _StmtGen().build();
        for (final e in gen.entries) {
          seedRawRows(db, e.key, e.value);
        }
        db.db.execute('ANALYZE');

        // تركيباتُ الفلاترِ للاختبارِ.
        final filterCombos = <({
          Set<String>? clinics,
          Set<String>? categories,
          String nameQuery,
          String label,
        })>[
          (clinics: null, categories: null, nameQuery: '', label: 'بلا فلاتر'),
          (
            clinics: {'عيادة المركز'},
            categories: null,
            nameQuery: '',
            label: 'عيادة واحدة'
          ),
          (
            clinics: null,
            categories: {'كاش'},
            nameQuery: '',
            label: 'طريقة دفع (كاش)'
          ),
          (
            clinics: null,
            categories: {'تركيبات'},
            nameQuery: '',
            label: 'نوع (تركيبات)'
          ),
          (
            clinics: null,
            categories: {'دفعات ديون'},
            nameQuery: '',
            label: 'نوع (دفعات ديون)'
          ),
          (
            clinics: null,
            categories: {'تحاليل'},
            nameQuery: '',
            label: 'نوع (تحاليل)'
          ),
          (
            clinics: null,
            categories: {'كاش', 'تركيبات'},
            nameQuery: '',
            label: 'كاش + تركيبات'
          ),
          (
            clinics: null,
            categories: {'دين'},
            nameQuery: '',
            label: 'مرادف دين القديم'
          ),
          (
            clinics: null,
            categories: null,
            nameQuery: 'مريض 1',
            label: 'بحث بالاسم'
          ),
          (
            clinics: {'عيادة الفرع'},
            categories: {'تحويل'},
            nameQuery: '',
            label: 'عيادة + تحويل'
          ),
        ];

        // مدىً يقطع شهراً، ومدى يومٍ واحدٍ، ومدى 6 سنواتٍ.
        final ranges = [
          ('2025-01-01', '2025-12-31', 'سنة كاملة'),
          ('2025-06-15', '2025-08-20', 'يقطع أشهراً'),
          ('2025-07-12', '2025-07-12', 'يوم واحد'),
          ('2020-01-01', '2026-12-31', '6 سنوات'),
        ];

        for (final (from, to, rangeLabel) in ranges) {
          for (final f in filterCombos) {
            final expected = _currentTotals(
              repos,
              from: from,
              to: to,
              clinics: f.clinics,
              categories: f.categories,
              nameQuery: f.nameQuery,
            );
            final actual = statementTotalsSql(
              repos,
              from: from,
              to: to,
              clinics: f.clinics,
              categories: f.categories,
              nameQuery: f.nameQuery,
            );
            expect(
              actual.grandC,
              expected.grandC,
              reason: 'الإجمالي ($rangeLabel / ${f.label})',
            );
            expect(
              actual.cashC,
              expected.cashC,
              reason: 'الكاش ($rangeLabel / ${f.label})',
            );
            expect(
              actual.xferC,
              expected.xferC,
              reason: 'التحويل ($rangeLabel / ${f.label})',
            );
            expect(
              actual.analysesC,
              expected.analysesC,
              reason: 'التحاليل ($rangeLabel / ${f.label})',
            );
          }
        }
      } finally {
        db.close();
      }
    } finally {
      tmp.deleteSync(recursive: true);
    }
  });

  test('م479-2 — الصفحاتُ بلا تكرارٍ ولا نقصٍ (keyset)', () async {
    final tmp = Directory.systemTemp.createTempSync('stmt479p_');
    try {
      final db = LocalDb.open(p.join(tmp.path, 'stmt.db'),
          encryptionKey: 'c' * 64);
      db.setOwnerUid(_owner);
      final repos = Repositories(db);
      try {
        final gen = _StmtGen().build();
        for (final e in gen.entries) {
          seedRawRows(db, e.key, e.value);
        }
        db.db.execute('ANALYZE');

        const from = '2025-01-01';
        const to = '2025-12-31';

        // المرجعُ: كلُّ الصفوفِ بترتيبِ `(date, id)`.
        final allRecs = <String>[];
        final allPros = <String>[];
        String? afterDate;
        String? afterId;
        // نجمع الصفحاتِ.
        final pagedRecs = <String>[];
        afterDate = null;
        afterId = null;
        while (true) {
          final page = statementPage(
            repos,
            from: from,
            to: to,
            table: repos.records.tableName,
            afterDate: afterDate,
            afterId: afterId,
            limit: 7, // حجمٌ صغيرٌ عمداً لاختبارِ الحدودِ
          );
          if (page.isEmpty) break;
          for (final r in page) {
            pagedRecs.add('${r['date']}|${r['id']}');
          }
          afterDate = '${page.last['date']}';
          afterId = '${page.last['id']}';
          if (page.length < 7) break;
        }

        final pagedPros = <String>[];
        afterDate = null;
        afterId = null;
        while (true) {
          final page = statementPage(
            repos,
            from: from,
            to: to,
            table: repos.prosthetics.tableName,
            afterDate: afterDate,
            afterId: afterId,
            limit: 7,
          );
          if (page.isEmpty) break;
          for (final r in page) {
            pagedPros.add('${r['date']}|${r['id']}');
          }
          afterDate = '${page.last['date']}';
          afterId = '${page.last['id']}';
          if (page.length < 7) break;
        }

        // المرجعُ المباشرُ من قاعدةِ البياناتِ.
        for (final t in [repos.records.tableName, repos.prosthetics.tableName]) {
          final rows = db.query(
            "SELECT date, id FROM $t WHERE _deleted = 0 "
            "AND date >= ? AND date <= ? AND owner_uid = ? "
            "ORDER BY date ASC, id ASC",
            [from, to, _owner],
          );
          final list = t == repos.records.tableName ? allRecs : allPros;
          for (final r in rows) {
            list.add('${r['date']}|${r['id']}');
          }
        }

        // بلا تكرارٍ ولا نقصٍ، وبالترتيبِ نفسِه.
        expect(pagedRecs, allRecs, reason: 'صفحاتُ السجلاتِ');
        expect(pagedPros, allPros, reason: 'صفحاتُ التركيباتِ');
        // بلا تكرارٍ داخلَ الصفحاتِ.
        expect(pagedRecs.toSet().length, pagedRecs.length);
        expect(pagedPros.toSet().length, pagedPros.length);
      } finally {
        db.close();
      }
    } finally {
      tmp.deleteSync(recursive: true);
    }
  });

  testWidgets('م479-8 — فوق السقف: عنوانٌ شهريٌّ صريحٌ وبلا قائمةٍ تفصيلية',
      (t) async {
    final tmp = Directory.systemTemp.createTempSync('stmt479ui_');
    final c = ProviderContainer(
        overrides: [dbDirProvider.overrideWithValue(tmp.path)]);
    addTearDown(() {
      c.dispose();
      if (tmp.existsSync()) tmp.deleteSync(recursive: true);
    });

    final repos = c.read(reposProvider);
    final today = getCurrentDate();
    final gen = _StmtGen();
    final rows = <JMap>[
      for (var i = 0; i < kStatementDetailCap + 1; i++)
        gen.rec(date: today, amount: 100 + (i % 9)),
    ];
    seedRawRows(repos.records.db, 'records', rows);

    t.view.physicalSize = const Size(420, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(UncontrolledProviderScope(
      container: c,
      child: const MaterialApp(home: Scaffold(body: StatementSection())),
    ));
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));

    // العنوانُ الصريحُ والتجميعُ الشهريُّ ظاهران.
    expect(find.byKey(const Key('st-over-cap-note')), findsOneWidget);
    expect(find.byKey(const Key('st-monthly-list')), findsOneWidget);
    expect(find.textContaining('فوق حد العرض'), findsWidgets);
    expect(find.textContaining('التجميع الشهري'), findsWidgets);
    // 🔴 ولا صفَّ تفصيلياً واحداً (لا قائمةَ مقطوعةً تُعرض كأنها كاملة).
    expect(
      find.byWidgetPredicate(
          (w) => w.key?.toString().contains('st-row-') ?? false),
      findsNothing,
      reason: '🔴 فوق السقف يجب ألّا تُعرض قائمةٌ تفصيليةٌ مسطّحة',
    );

    // م486/م487 — `LocalDb.open` يُجدولُ المُرحِّلَ التلقائيَّ (مؤقّتَاً ٦٠ث)؛
    // نُلغيه قبل انتهاء جسمِ الاختبارِ وإلا بقي متنظِّرَاً.
    resetAutoEvictForTest();
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('م479-8ب — PDF الملخص يحوي «ملخص» ولا صفوفاً تفصيلية', () async {
    final fonts = await _statementFonts();
    final bytes = await statementSummaryPdf(
      fonts,
      title: 'ملخص كشف مالي من 2020-01-01 إلى 2026-12-31',
      subtitle: 'ملخص شهري  •  كل العيادات والأنواع وطرق الدفع',
      operationCountLine: 'عدد العمليات: 12,345',
      totalsHeaders: const ['البند', 'المبلغ'],
      totalsRows: const [
        ['الإجمالي', '1,000,000'],
        ['كاش', '600,000'],
        ['تحويل', '400,000'],
        ['منها تحاليل', '50,000'],
      ],
      monthHeaders: const ['الشهر', 'الإجمالي'],
      monthRows: [
        for (var m = 1; m <= 14; m++)
          ['2026-${m.toString().padLeft(2, '0')}', '${m * 1000}'],
      ],
    );
    expect(String.fromCharCodes(bytes.take(5)), '%PDF-');
    expect(_pdfHasUtf16('ملخص', bytes), isTrue,
        reason: '🔴 بايتات PDF الملخص لا تحوي كلمة «ملخص»');
    // متعددُ الصفحات: الترويسةُ «ملخص» تُرسم على كلِّ صفحة (MultiPage.header).
    expect(String.fromCharCodes(bytes).contains('/Page'), isTrue);
  });

  test('م479-9 — المجاميع لا تتغير عبر cap-1/cap/cap+1', () async {
    final tmp = Directory.systemTemp.createTempSync('stmt479cap_');
    try {
      final db = LocalDb.open(p.join(tmp.path, 'stmt.db'),
          encryptionKey: 'd' * 64);
      db.setOwnerUid(_owner);
      final repos = Repositories(db);
      try {
        final gen = _StmtGen();
        final n = kStatementDetailCap + 1;
        final rows = <JMap>[
          for (var i = 0; i < n; i++) gen.rec(date: _dayAt(i), amount: 10),
        ];
        seedRawRows(db, 'records', rows);
        db.db.execute('ANALYZE');

        for (final k in [
          kStatementDetailCap - 1,
          kStatementDetailCap,
          kStatementDetailCap + 1,
        ]) {
          final from = _dayAt(0);
          final to = _dayAt(k - 1);
          expect(statementCount(repos, from: from, to: to), k,
              reason: 'العدد عند $k');
          final sql = statementTotalsSql(repos, from: from, to: to);
          final cur = _currentTotals(repos, from: from, to: to);
          expect(sql.grandC, cur.grandC,
              reason: 'الإجمالي SQL/الحالي عند $k');
          expect(sql.grandC, 1000 * k, reason: 'الإجمالي المتوقع عند $k');
        }

        // مجموعُ التجميع الشهريّ = الإجمالي الكامل بالقرش (مدى داخل 120 شهراً).
        const horizonDays = 3600; // ≈ 118 شهراً
        final from = _dayAt(0);
        final to = _dayAt(horizonDays);
        final monthly =
            statementMonthlyTotals(repos, from: from, to: to);
        final monthlySum =
            monthly.fold<int>(0, (s, m) => s + m.grandC);
        expect(monthlySum, statementTotalsSql(repos, from: from, to: to).grandC,
            reason: '🔴 مجموع التجميع الشهري ≠ الإجمالي الكامل');

        // قرارُ الـ PDF: فوق الحدّ الصلبِ ⇒ ملخّص.
        expect(statementPdfShouldSummarize(kStatementDetailCap + 1), isTrue);
        expect(statementPdfShouldSummarize(1), isFalse);
      } finally {
        db.close();
      }
    } finally {
      tmp.deleteSync(recursive: true);
    }
  }, timeout: const Timeout(Duration(minutes: 3)));
}
