/// م301/ي-10 — **المرحلةُ ٥**: حارسُ **«أوّلُ دخولٍ يتقدّم ولا يدور»**.
///
/// ## العطلُ — منحدرٌ بنيويٌّ لا بطءٌ، وأُكِّد بقراءةِ الكود
///
/// مؤشّرُ السحب (`cursorKey`) يُكتب في **موضعٍ واحدٍ فقط**: داخلَ فرعِ
/// «الصفحةُ قصيرةٌ ⇒ النافذةُ استُنزفت كاملةً» (`pull.dart`). وكلُّ `pullOnce`
/// مسقوفٌ بـ`cycleTimeoutMs` = **20 ثانية** (`engine.dart:31,244`).
///
/// ⇒ فحسابٌ لا يكتمل استنزافُه في عشرين ثانية **لا يتقدّم مؤشرُه أبداً**:
/// الصفوفُ تصل محلياً (الالتزامُ لكلِّ صفحة) لكنّ الدورةَ التالية — كلَّ 30
/// ثانية — **تعيد سحبَ كلِّ شيءٍ من حيث بدأ**. إلى الأبد.
///
/// وهو **ليس فقدَ بيانات** بل **حرقُ نطاقٍ وبطاريةٍ بلا نهاية** + بقاءُ
/// بوابةِ الدخول في «يرجى الانتظار» — وهو حرفياً بلاغُ المالك: «أوّل ما سجّل
/// أوّل مرة دخول يطوّل كتير».
///
/// ## والحارسُ يُثبت ثلاثةَ أشياءَ لا شيئاً واحداً
///
///   ١) **العطلُ حقيقيّ**: بلا العلامة، دورتان متقطّعتان تُعيدان الطلبَ من
///      **نفسِ الموضع** ⇒ صفرُ تقدُّم.
///   ٢) **والإصلاحُ يعمل**: مع العلامة، كلُّ دورةٍ تُكمل من حيث توقّفت.
///   ٣) 🔴 **والمؤشرُ لا يكذب**: لا يتقدّم إلا عند الاستنزاف الكامل — فلو
///      تقدّم مبكّراً **لَفُقدت صفوفٌ إلى الأبد**، وذاك أسوأُ من الدوران.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/data/sync/context.dart';
import 'package:dental_clinic_flutter/data/sync/db_sync.dart';
import 'package:dental_clinic_flutter/data/sync/pull.dart';
import 'package:dental_clinic_flutter/data/sync/transport.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

/// ناقلٌ مزيَّفٌ يخدم نافذةً واحدةً بصفحاتٍ، **ويسجّل كلَّ طلب**.
///
/// و[failAfterPages] يحاكي سقفَ العشرين ثانية: يرمي بعد عددٍ من الصفحات —
/// فتنقطع الدورةُ بعد أن التزمت صفحاتُها فعلاً، كما يحدث في الإنتاج.
class _PagingTransport implements SyncTransport {
  _PagingTransport({
    required this.total,
    required this.safe,
    this.failAfterPages,
  });

  final int total;
  final int safe;
  final int? failAfterPages;

  /// سجلُّ الطلبات: (pageTxid, pageSeq) لكلِّ نداء.
  final requests = <({int? txid, int seq})>[];
  int _pagesThisRun = 0;

  void newRun() => _pagesThisRun = 0;

  @override
  Future<PullPage> pullChanges({
    required int lower,
    int? pageTxid,
    required int pageSeq,
    int? upto,
    required int limit,
  }) async {
    requests.add((txid: pageTxid, seq: pageSeq));
    if (failAfterPages != null && _pagesThisRun >= failAfterPages!) {
      throw Exception('انقطاعٌ محاكٍ لسقفِ العشرين ثانية');
    }
    _pagesThisRun++;

    // مواضعُ الصفوف: txid = 1..total، وseq = txid.
    final from = (pageTxid ?? 0) + 1;
    final rows = <PullRow>[];
    for (var t = from; t < from + limit && t <= total; t++) {
      rows.add(PullRow(
        entity: 'patients',
        id: 'p$t',
        payload: {'id': 'p$t', 'name': 'مريض$t'},
        hlc: '2026-08-31T00:00:00.000Z-0000-dev',
        deleted: false,
        origin: 'other',
        serverSeq: t,
        txid: t,
        clinicId: null,
      ));
    }
    return PullPage(rows: rows, safe: safe);
  }

  @override
  Future<List<ApplyAck>> applyChanges(List<WireOp> ops) async => const [];
}

void main() {
  group('م301 — أوّلُ دخولٍ يتقدّم ولا يدور', () {
    late Directory tmp;
    late LocalDb db;

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('m301_');
      db = LocalDb.open(p.join(tmp.path, 'dental_clinic_offline.db'),
          encryptionKey: 'a' * 64);
      db.setOwnerUid('m301-owner');
    });

    tearDown(() {
      db.close();
      tmp.deleteSync(recursive: true);
    });

    SyncContext ctxWith(SyncTransport t) =>
        SyncContext(db: db, repos: Repositories(db), transport: t);

    int cursor() =>
        (num.tryParse('${getMetaValue(db, cursorKey) ?? ''}') ?? 0).toInt();

    int patientCount() => db
        .query('SELECT COUNT(*) c FROM patients WHERE _deleted = 0')
        .first['c'] as int;

    test('١ — استنزافٌ كاملٌ: المؤشرُ يتقدّم والعلامةُ تُمسح', () {
      // pageSize = 500، فـ700 صفّاً = صفحتان (الثانيةُ قصيرة).
      final t = _PagingTransport(total: 700, safe: 900);
      return pullOnce(ctxWith(t)).then((r) {
        expect(r.merged, 700);
        expect(cursor(), 900, reason: 'استُنزفت النافذةُ ⇒ المؤشرُ = safe');
        expect('${getMetaValue(db, pullResumeKey) ?? ''}', isEmpty,
            reason: '🔴 العلامةُ باقيةٌ بعد الاستنزاف ⇒ دورةٌ لاحقةٌ '
                'تستأنف في نافذةٍ منتهية');
      });
    });

    test('٢ — 🔴🔴 انقطاعٌ ثم دورةٌ ثانية: **تُكمل ولا تُعيد**', () async {
      // هذا **جوهرُ المرحلة ٥**. صفحةٌ واحدةٌ ثم انقطاع.
      final t = _PagingTransport(total: 2000, safe: 3000, failAfterPages: 1);

      // الدورةُ الأولى: صفحةٌ تُلتزم ثم ينقطع.
      await expectLater(pullOnce(ctxWith(t)), throwsA(isA<Exception>()));
      expect(patientCount(), 500, reason: 'الصفحةُ الأولى التُزمت فعلاً');
      expect(cursor(), 0,
          reason: '🔴 المؤشرُ **لا يتقدّم** — النافذةُ لم تُستنزف. '
              'وتقدّمُه هنا يعني فقدَ 1500 صفٍّ إلى الأبد');
      final mark = PullResume.decode('${getMetaValue(db, pullResumeKey) ?? ''}');
      expect(mark, isNotNull, reason: '🔴 لا علامةَ ⇒ الدورةُ التاليةُ تدور');
      expect(mark!.pageTxid, 500, reason: 'موضعُ التوقّف = آخرُ صفٍّ التُزم');
      expect(mark.lower, 0);
      expect(mark.upto, 3000, reason: 'النافذةُ المثبَّتةُ محفوظةٌ معه');

      // والدورةُ الثانية: يجب أن **تبدأ من 500 لا من الصفر**.
      t.requests.clear();
      t.newRun();
      await expectLater(pullOnce(ctxWith(t)), throwsA(isA<Exception>()));
      expect(t.requests.first.txid, 500,
          reason: '🔴 الدورةُ الثانيةُ طلبت من ${t.requests.first.txid} '
              'بدل 500 ⇒ **دوران**: تُعيد سحبَ ما وصل سلفاً');
      expect(patientCount(), 1000, reason: 'تقدّمَ العملُ 500 صفّاً أخرى');
    });

    test('٣ — وثلاثُ دوراتٍ متقطّعةٍ تُكمل الحسابَ كلَّه', () async {
      final t = _PagingTransport(total: 2000, safe: 3000, failAfterPages: 1);
      for (var i = 0; i < 4; i++) {
        t.newRun();
        try {
          await pullOnce(ctxWith(t));
        } catch (_) {/* الانقطاعُ متوقَّع */}
      }
      expect(patientCount(), 2000,
          reason: 'أربعُ دوراتٍ × 500 ⇒ الحسابُ كلُّه وصل');

      // والدورةُ الخامسةُ تُنجز الاستنزافَ (صفحةٌ قصيرة) فيتقدّم المؤشر.
      final done = _PagingTransport(total: 2000, safe: 3000);
      final r = await pullOnce(ctxWith(done));
      expect(cursor(), 3000, reason: 'استُنزفت ⇒ المؤشرُ تقدّم');
      expect('${getMetaValue(db, pullResumeKey) ?? ''}', isEmpty);
      // 🔴 ولا صفَّ مكرَّرٌ: الدمجُ عاجزٌ عن التكرار (HLC) والعددُ ثابت.
      expect(patientCount(), 2000);
      expect(r.merged, lessThanOrEqualTo(2000));
    });

    test('٤ — 🔴 علامةٌ من نافذةٍ **أخرى** تُهمَل ولا تُصدَّق', () async {
      // مصيدةٌ حقيقية: لو تقدّم المؤشرُ من مسارٍ آخر فالعلامةُ صارت تصف
      // نافذةً منتهية. تصديقُها يعني **تخطّي صفوفٍ لم تُطبَّق**.
      setMetaValue(db, cursorKey, '5000');
      setMetaValue(
          db,
          pullResumeKey,
          const PullResume(lower: 0, upto: 3000, pageTxid: 500, pageSeq: 500)
              .encode());

      final t = _PagingTransport(total: 100, safe: 5200);
      await pullOnce(ctxWith(t));
      expect(t.requests.first.txid, isNull,
          reason: '🔴 استُؤنف بعلامةِ نافذةٍ قديمة ⇒ تخطّي صفوفٍ لم تُطبَّق');
    });

    test('٥ — وعلامةٌ فاسدةُ الشكل تُهمَل ولا تُفسَّر', () async {
      for (final bad in ['', 'x', '1|2', '1|2|3', 'a|b|c|d', '0|0|0|0']) {
        setMetaValue(db, cursorKey, '0');
        setMetaValue(db, pullResumeKey, bad);
        final t = _PagingTransport(total: 10, safe: 20);
        await pullOnce(ctxWith(t));
        expect(t.requests.first.txid, isNull,
            reason: '🔴 علامةٌ فاسدةٌ («$bad») فُسِّرت ⇒ '
                'قيمةٌ نصفُ مقروءةٍ أخطرُ من غائبة');
        db.execute('DELETE FROM patients');
      }
    });

    test('٦ — 🔴 والعلامةُ تُحفظ **بعد** الدمج لا قبله', () async {
      // فرقٌ يقرّر الصحّة: حفظُها قبل الدمج يعني أنّ انقطاعاً بينهما يُنتج
      // علامةً تصف صفوفاً **لم تُطبَّق** ⇒ تُتخطّى إلى الأبد (فقدٌ صامت).
      // والشاهد: بعد انقطاعٍ، عددُ الصفوف المطبَّقة يساوي موضعَ العلامة.
      final t = _PagingTransport(total: 2000, safe: 3000, failAfterPages: 2);
      try {
        await pullOnce(ctxWith(t));
      } catch (_) {/* متوقَّع */}
      final mark = PullResume.decode('${getMetaValue(db, pullResumeKey) ?? ''}');
      expect(mark, isNotNull);
      expect(patientCount(), mark!.pageTxid,
          reason: '🔴 العلامةُ (${mark.pageTxid}) تسبق المطبَّقَ '
              '(${patientCount()}) ⇒ الفرقُ صفوفٌ ستُتخطّى بلا تطبيق');
    });
  });
}
