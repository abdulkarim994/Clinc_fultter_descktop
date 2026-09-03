/// م335 — 🔴 **ثلاثةُ مسارِ نموٍّ على جهاز الصديق، بلا سقفٍ ولا مكنسة**
///
/// ## القياسُ الذي سبق هذا الملفّ (على الشجرة عند `df17aef`)
///
/// * `audit_events`: في المشروع كلِّه `INSERT` و`SELECT` و`UPDATE pushed=1`
///   — و**لا `DELETE` واحد**. فكلُّ فتحةِ ملفِّ مريضٍ تُضيف قيداً يبقى على
///   الجهاز إلى الأبد. ووضعنا سقفَ 24 شهراً **على الخادم** (0086) وتركنا
///   الجهازَ بلا سقف.
/// * `VACUUM` و`auto_vacuum`: **صفرُ مواضع** في `lib/`. فحين تُحذف الشواهدُ
///   والمواعيدُ القديمة تُفرَّغ الصفحاتُ **ولا يصغر الملفُّ أبداً**. قاعدةُ
///   الجهاز تكبر في اتجاهٍ واحدٍ فقط.
/// * `_loadOrCreateDeviceId` يولّد بـ`Random()` شبهِ العشوائيّ. م330 أصلحت
///   `genId` وفاتها توأمُه — **تناقضُ معيارٍ**، ومعرّفُ الجهاز يسافر الآن
///   مع كلِّ تقرير خطأ (م331) ومع كلِّ قيد تدقيق.
///
/// ## ولماذا `RetentionSweeper` هو البيت
///
/// فيه البوّاباتُ أصلاً (يوميةٌ وأسبوعية) وهو معلَّقٌ على **اكتمال دورة
/// مزامنة** لا على فتح شاشة — فيعمل ولو بقي التطبيقُ على تبويبٍ واحد.
/// إضافةُ مؤقّتٍ ثانٍ اختراعُ نمطٍ حيث يوجد مسارٌ مُجرَّب.
///
/// ## 🔴 والحدُّ الذي لا يُتجاوز
///
/// **لا يُحذف قيدٌ لم يُدفع** مهما قَدُم. سجلُّ التدقيق مِلكُ الخادم، والقيدُ
/// غيرُ المدفوع هو **النسخةُ الوحيدة** — حذفُه ثقبٌ في سجلٍّ طبّيٍّ قانونيّ.
/// والجهازُ قد يبقى بلا إنترنتَ شهوراً.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/data/sync/context.dart';
import 'package:dental_clinic_flutter/data/sync/retention.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'helpers/fake_sync_server.dart';

/// أسطرُ الكودِ الحيِّ فقط — تعليقاتُ المشروع تحوي الأسماءَ حرفياً.
String _live(String path) => File(path).readAsLinesSync().where((l) {
  final t = l.trimLeft();
  return !t.startsWith('//') && !t.startsWith('///');
}).join('\n');

void main() {
  late Directory tmp;
  late LocalDb db;
  late Repositories repos;
  late SyncContext ctx;
  var now = DateTime(2026, 9, 3, 12);

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('m335_');
    db = LocalDb.open(p.join(tmp.path, 'dental_clinic_offline.db'));
    repos = Repositories(db);
    ctx = SyncContext(db: db, repos: repos, transport: FakeSyncServer());
    now = DateTime(2026, 9, 3, 12);
  });
  tearDown(() {
    db.close();
    tmp.deleteSync(recursive: true);
  });

  RetentionSweeper sweeper({RetentionPolicy? policy}) => RetentionSweeper(
        ctx: ctx,
        now: () => now,
        policy: policy ?? const RetentionPolicy(),
      );

  void addAudit(String id, DateTime at, {required bool pushed}) {
    db.execute(
      'INSERT INTO audit_events(id, at, actor_uid, device_id, action, '
      'entity, entity_id, detail, pushed) VALUES (?,?,?,?,?,?,?,?,?)',
      [id, at.millisecondsSinceEpoch, 'u1', 'd1', 'view',
       'patients', 'p1', null, pushed ? 1 : 0],
    );
  }

  int auditCount() =>
      (db.queryFirst('SELECT COUNT(*) AS n FROM audit_events')!['n'] as int);

  bool has(String id) =>
      db.queryFirst('SELECT 1 FROM audit_events WHERE id = ?', [id]) != null;

  // ══════════════════════════════════════════════════════════════════════
  //  §أ — سقفُ سجلِّ التدقيق على الجهاز
  // ══════════════════════════════════════════════════════════════════════
  group('م335/أ — 🔴 سقفُ audit_events محلياً', () {
    test('🔴 قيدٌ مدفوعٌ أقدمُ من 24 شهراً يُحذف', () async {
      addAudit('old', DateTime(2024, 1, 1), pushed: true);
      expect(auditCount(), 1);
      await sweeper().sweep(force: true);
      expect(
        has('old'),
        isFalse,
        reason:
            '🔴 لا DELETE في المشروع كلِّه ⇒ كلُّ فتحةِ ملفِّ مريضٍ تُضيف '
            'قيداً يبقى على جهاز الصديق إلى الأبد',
      );
    });

    test('🔴🔴 وقيدٌ **غيرُ مدفوعٍ** بالعمر نفسِه لا يُمسّ أبداً', () async {
      addAudit('unpushed-old', DateTime(2024, 1, 1), pushed: false);
      await sweeper().sweep(force: true);
      expect(
        has('unpushed-old'),
        isTrue,
        reason:
            '🔴 القيدُ غيرُ المدفوع هو **النسخةُ الوحيدة** — حذفُه ثقبٌ في '
            'سجلٍّ طبّيٍّ قانونيّ. وجهازٌ بلا إنترنتَ شهوراً حالةٌ واقعية.',
      );
    });

    test('وقيدٌ مدفوعٌ حديثٌ يبقى (السقفُ سقفٌ لا مسح)', () async {
      // م336 — كان الحدُّ 24 شهراً فكانت الحافّةُ 2024-10؛ ونزّله المالكُ
      // إلى 12، فالحافّةُ تتحرّك معه. **حركةُ سياسةٍ بقرارِ مالكٍ لا
      // إضعافُ حارس** — والشاهدُ التالي صار يقرأ الرقمَ الفعليَّ من
      // الهجرة ويقارنه عدداً، وهو أقوى من صياغته الأولى.
      addAudit('recent', DateTime(2026, 6, 1), pushed: true);
      addAudit('edge', DateTime(2025, 12, 1), pushed: true); // ~9 أشهر
      await sweeper().sweep(force: true);
      expect(has('recent'), isTrue);
      expect(has('edge'), isTrue, reason: 'دون الحدِّ ⇒ يبقى');
    });

    test('🔴 والسقفُ المحلّيُّ = رقمُ الخادم **عدداً** لا مجرَّدَ وجودِ اسم',
        () {
      // 🔴 صياغتي الأولى فحصت أنّ 0086 يحوي نصَّ «24 months» وأنّ
      //    `retention.dart` يحوي **اسمَ** `auditRetainMonths` — فمرّت وهي
      //    عمياءُ عن القيمة. وحين نزّل المالكُ السقفَ إلى 12 بقيت خضراءَ
      //    والرقمان مفترقان. حاجزٌ يُطمئن كذباً.
      //
      //    الآن: أحدثُ هجرةِ سقفٍ تُقرأ، ورقمُها يُستخرج، ويُقارَن
      //    **عدداً** بسياسة الجهاز.
      final migs = Directory('supabase/migrations')
          .listSync()
          .whereType<File>()
          .where((f) => f.path.contains('audit_log_ttl'))
          .toList()
        ..sort((a, b) => a.path.compareTo(b.path));
      expect(migs, isNotEmpty, reason: '🔴 لا هجرةَ سقفٍ للتدقيق إطلاقاً');

      final latest = migs.last.readAsStringSync();
      final m = RegExp(r"interval '(\d+) months'").firstMatch(latest);
      expect(m, isNotNull, reason: '🔴 أحدثُ هجرةٍ بلا مدّةٍ مفهومة');
      expect(
        int.parse(m!.group(1)!),
        const RetentionPolicy().auditRetainMonths,
        reason:
            '🔴 رقمُ الخادم (${migs.last.path.split('/').last}) لا يساوي '
            'رقمَ الجهاز ⇒ ذاكرتان مختلفتان لسجلٍّ واحد',
      );
    });
  });

  // ══════════════════════════════════════════════════════════════════════
  //  §ب — الملفُّ يصغر بعد الحذف
  // ══════════════════════════════════════════════════════════════════════
  group('م335/ب — 🔴 VACUUM: الحذفُ بلا كنسٍ لا يحرّر بايتاً', () {
    test('🔴 الملفُّ يصغر فعلاً بعد حذفٍ كبير (قياسٌ لا ادّعاء)', () async {
      final path = p.join(tmp.path, 'dental_clinic_offline.db');
      for (var i = 0; i < 6000; i++) {
        addAudit('a$i', DateTime(2024, 1, 1), pushed: true);
      }
      final grown = File(path).lengthSync();
      expect(grown, greaterThan(200 * 1024), reason: 'لم تكبر القاعدةُ أصلاً');

      // 🔴 عتبةٌ صغيرةٌ **للآلة لا للسياسة**: العتبةُ الإنتاجية 2000 صفحةً
      //    (~8 م.ب) وعيّنةُ الشاهد تُحرّر نحو 260. فأوّلُ صياغةٍ سقطت هنا
      //    والملفُّ لم يصغر — **والعيبُ في الشاهد لا في العتبة**. تصغيرُ
      //    عتبةِ الإنتاج ليُخضِرَّ اختبارٌ هو إضعافُ الحارس؛ فالسياسةُ
      //    الحقيقيةُ يحرسها الشاهدُ التالي، وهذا يحرس **الآلة**.
      final r = await sweeper(
        policy: const RetentionPolicy(vacuumMinFreePages: 10),
      ).sweep(force: true);
      expect(auditCount(), 0, reason: 'الحذفُ نفسُه لم يقع');
      expect(r.auditPruned, 6000);
      expect(r.vacuumed, isTrue, reason: 'الكنسُ لم يُنفَّذ أصلاً');

      final after = File(path).lengthSync();
      expect(
        after,
        lessThan(grown),
        reason:
            '🔴 بلا VACUUM تُفرَّغ الصفحاتُ ويبقى الحجمُ كما هو — '
            'قاعدةُ الجهاز تكبر في اتجاهٍ واحدٍ فقط (كان: $grown، صار: $after)',
      );
    });

    test('🔴 والعتبةُ الإنتاجيةُ تمنع كنساً لا يستحقّ (نفسُ العيّنة)', () async {
      for (var i = 0; i < 6000; i++) {
        addAudit('b$i', DateTime(2024, 1, 1), pushed: true);
      }
      final r = await sweeper().sweep(force: true);   // العتبةُ الافتراضية
      expect(r.auditPruned, 6000, reason: 'الحذفُ يقع دائماً');
      expect(
        r.vacuumed,
        isFalse,
        reason:
            '🔴 نحو 260 صفحةً حرّةً دون عتبةِ 2000 ⇒ لا كنس. '
            'وإلّا لأعاد التطبيقُ كتابةَ القاعدة كلَّها بعد كلِّ حذفٍ صغير.',
      );
    });

    test('فحصٌ مضادّ: لا كنسَ حين لا شيءَ يُحرَّر (الكنسُ ثمنُه وقت)', () async {
      addAudit('one', DateTime(2026, 9, 1), pushed: true);
      final r = await sweeper().sweep(force: true);
      expect(
        r.vacuumed,
        isFalse,
        reason:
            '🔴 VACUUM يُعيد كتابةَ الملفِّ كلِّه — تشغيلُه بلا صفحاتٍ حرّةٍ '
            'تجميدٌ بلا مقابلٍ عند كلِّ دورة مزامنة',
      );
    });

    test('🔴 والكنسُ خارجَ أيِّ معاملة (SQLite يرفضه داخلَها)', () {
      final live = _live('lib/data/sync/retention.dart');
      expect(live.contains('VACUUM'), isTrue);
      expect(
        RegExp(r'transaction\s*\(\s*\(\s*\)\s*\{[^}]*VACUUM').hasMatch(live),
        isFalse,
        reason: '🔴 «cannot VACUUM from within a transaction» — يرمي وقتَ التشغيل',
      );
    });
  });

  // ══════════════════════════════════════════════════════════════════════
  //  §ج — معرّفُ الجهاز بمولّدٍ آمن
  // ══════════════════════════════════════════════════════════════════════
  group('م335/ج — 🔴 معرّفُ الجهاز', () {
    test('🔴 لا `Random()` عارياً في local_db — م330 أصلحت توأمَه وفاتها هو',
        () {
      final live = _live('lib/data/db/local_db.dart');
      expect(
        RegExp(r'Random\(\s*\)').hasMatch(live),
        isFalse,
        reason:
            '🔴 تناقضُ معيار: genId بـRandom.secure منذ م330، ومعرّفُ الجهاز '
            'ببذرةٍ زمنيةٍ متوقَّعة — وهو يسافر مع كلِّ تقرير خطأ وكلِّ قيد تدقيق',
      );
    });

    test('ومن المصدر المشترك لا نسخةٍ ثانية', () {
      final live = _live('lib/data/db/local_db.dart');
      expect(
        live.contains('secureSuffix') || live.contains('utils/uid.dart'),
        isTrue,
        reason: 'مولّدان في ملفّين يتباعدان — المصدرُ واحد',
      );
    });

    test('ومعرّفان من قاعدتين مختلفان (فحصٌ سلوكيٌّ لا نصّيّ)', () {
      final a = LocalDb.open(p.join(tmp.path, 'a.db'));
      final b = LocalDb.open(p.join(tmp.path, 'b.db'));
      final ida = a.deviceId, idb = b.deviceId;
      a.close();
      b.close();
      expect(ida, isNotEmpty);
      expect(ida, isNot(idb));
      expect(ida.startsWith('d'), isTrue, reason: 'الشكلُ لم يتغيّر');
    });
  });
}
