/// م336 — 🔴 **قرارا المالك 2026-09-03: سنةٌ للتدقيق، والموعدُ المشطوبُ يُفرَّغ**
///
/// ## القرار الأول — سجلُّ التدقيق سنةٌ لا سنتان
///
/// «سجل التدقيق نزّله وحتى عام واحد عادي». فالرقمُ يتحرّك في **الموضعين
/// معاً**: الجهاز (`RetentionPolicy`) والخادم (هجرة 0089). ورقمان يفترقان
/// يعنيان ذاكرتين مختلفتين لسجلٍّ واحد — وشاهدٌ يقرأ الملفّين يمنع ذلك.
///
/// ## القرار الثاني — «الموعدُ القديم ما الها داعي»
///
/// ### القياسُ الذي سبق القرار
///
/// الشطبُ بعد أسبوع **موجودٌ منذ م71 وصامتٌ فعلاً** (لا إشعارَ في أيِّ
/// مسار). لكنّ `delete()` يكتب `{...existing, _deleted: 1}` — **يُبقي الصفَّ
/// كلَّه** بما فيه اسمُ المريض. والشاهدُ يعيش 30 يوماً على الخادم قبل
/// `purge_expired` ⇒ **اسمُ المريض يبقى 37 يوماً لا 7**.
///
/// ### ولماذا التفريغُ لا تقصيرُ نافذة الشاهد (الخيار ج)
///
/// شاهدُ القبر **هو ما يُخبر الأجهزةَ الأخرى أن تحذف**. تقصيرُه إلى أسبوع
/// يجعل جهازاً مطفأً ثمانيةَ أيامٍ يحتفظ بالموعد **إلى الأبد**. فالتفريغُ
/// يعطي المطلوبَ بلا هذا الثمن: المحتوى يغادر خلال أسبوع، والإشارةُ تبقى
/// كاملةَ المفعول ثلاثين يوماً.
///
/// ### 🔴 وحدودُ التفريغ
///
/// * **الكنسةُ التلقائيةُ وحدَها** — حذفُ المستخدم اليدويُّ لا يتغيّر
///   (مسارٌ قد يُتراجَع عنه، وتغييرُه خارجَ ما طُلب).
/// * ويُفرَّغ **ما يحمل شخصاً**: الاسمُ · الملاحظاتُ · الخدمةُ · `data` ·
///   `patient_id`. ويبقى **ما لا يدلّ على أحد**: التاريخُ والوقتُ والعيادة
///   — فلا نكسر منطقَ مزامنةٍ أو تطهيرٍ لا يلزم كسرُه.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/data/sync/context.dart';
import 'package:dental_clinic_flutter/data/sync/retention.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'helpers/fake_sync_server.dart';

void main() {
  late Directory tmp;
  late LocalDb db;
  late Repositories repos;
  late SyncContext ctx;
  var now = DateTime(2026, 9, 3, 12);

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('m336_');
    db = LocalDb.open(p.join(tmp.path, 'dental_clinic_offline.db'));
    repos = Repositories(db);
    ctx = SyncContext(db: db, repos: repos, transport: FakeSyncServer());
    now = DateTime(2026, 9, 3, 12);
  });
  tearDown(() {
    db.close();
    tmp.deleteSync(recursive: true);
  });

  RetentionSweeper sweeper() => RetentionSweeper(ctx: ctx, now: () => now);

  String d(DateTime x) => '${x.year}-'
      '${x.month.toString().padLeft(2, '0')}-'
      '${x.day.toString().padLeft(2, '0')}';

  void addAudit(String id, DateTime at) => db.execute(
        'INSERT INTO audit_events(id, at, actor_uid, device_id, action, '
        'entity, entity_id, detail, pushed) VALUES (?,?,?,?,?,?,?,?,1)',
        [id, at.millisecondsSinceEpoch, 'u1', 'd1', 'view', 'patients', 'p1',
         null],
      );

  bool hasAudit(String id) =>
      db.queryFirst('SELECT 1 FROM audit_events WHERE id = ?', [id]) != null;

  /// موعدٌ قديمٌ بكلِّ حقوله — كما يكتبه المستخدم.
  void addAppt(String id, DateTime when) => repos.appointments.upsertLocal({
        'id': id,
        'patient_name': 'محمد الفلاني',
        'date': d(when),
        'time': '10:30',
        'service': 'حشوة',
        'clinic': 'العيادة الأولى',
        'notes': 'المريضُ يشكو من ألمٍ ليليّ',
        'status': 'done',
        'patient_id': 'pat-1',
      });

  Map<String, Object?> raw(String id) => db.queryFirst(
        'SELECT * FROM appointments WHERE id = ?',
        [id],
      )!;

  // ══════════════════════════════════════════════════════════════════════
  //  §أ — سجلُّ التدقيق: سنةٌ واحدة
  // ══════════════════════════════════════════════════════════════════════
  group('م336/أ — 🔴 سقفُ التدقيق 12 شهراً (قرارُ المالك)', () {
    test('🔴 قيدٌ عمرُه 18 شهراً يُحذف الآن (كان يبقى تحت سقف 24)', () async {
      addAudit('m18', DateTime(2025, 3, 1));
      await sweeper().sweep(force: true);
      expect(
        hasAudit('m18'),
        isFalse,
        reason: '🔴 السقفُ ما زال 24 شهراً — القرارُ لم يُنفَّذ',
      );
    });

    test('وقيدٌ عمرُه 10 أشهرٍ يبقى (السنةُ سقفٌ لا مسح)', () async {
      addAudit('m10', DateTime(2025, 11, 1));
      await sweeper().sweep(force: true);
      expect(hasAudit('m10'), isTrue);
    });

    test('🔴 والرقمان — الجهازُ والخادمُ — واحدٌ نصّاً', () {
      final policy = const RetentionPolicy();
      expect(
        policy.auditRetainMonths,
        12,
        reason: '🔴 قرارُ المالك: سنةٌ واحدة',
      );
      final mig = File('supabase/migrations/0089_audit_log_ttl_12_months.sql');
      expect(
        mig.existsSync(),
        isTrue,
        reason: '🔴 الجهازُ وحدَه لا يكفي — الخادمُ يقلّم بجدولِه هو',
      );
      expect(
        mig.readAsStringSync().contains("interval '12 months'"),
        isTrue,
        reason: '🔴 رقمان مختلفان = ذاكرتان مختلفتان لسجلٍّ واحد',
      );
    });
  });

  // ══════════════════════════════════════════════════════════════════════
  //  §ب — الموعدُ المشطوبُ يُفرَّغ من كلِّ ما يدلّ على شخص
  // ══════════════════════════════════════════════════════════════════════
  group('م336/ب — 🔴 تفريغُ الموعد المشطوب تلقائياً', () {
    test('فحصٌ مضادّ: الشطبُ بعد أسبوعٍ يقع أصلاً (م71) وبصمت', () async {
      addAppt('a1', DateTime(2026, 8, 1));
      final r = await sweeper().sweep(force: true);
      expect(r.swept, 1, reason: 'الكنسةُ نفسُها لم تعمل');
      expect(raw('a1')['_deleted'], 1);
    });

    test('🔴 ولا يبقى اسمٌ ولا ملاحظةٌ ولا معرّفُ مريضٍ في الشاهد', () async {
      addAppt('a2', DateTime(2026, 8, 1));
      await sweeper().sweep(force: true);
      final t = raw('a2');
      for (final k in const [
        'patient_name',
        'notes',
        'service',
        'data',
        'patient_id',
      ]) {
        expect(
          '${t[k] ?? ''}',
          isEmpty,
          reason:
              '🔴 «$k» ما زال محفوظاً في الشاهد ⇒ يعيش على الخادم 30 يوماً '
              'بعد الشطب. المجموعُ 37 يوماً لا 7 — وهو ما طلب المالكُ إنهاءه.',
        );
      }
    });

    test('ويبقى ما لا يدلّ على أحد: التاريخُ والوقتُ والعيادة', () async {
      addAppt('a3', DateTime(2026, 8, 1));
      await sweeper().sweep(force: true);
      final t = raw('a3');
      expect(t['date'], '2026-08-01');
      expect(t['time'], '10:30');
      expect(t['clinic'], 'العيادة الأولى');
    });

    test('🔴 والشاهدُ ما زال ينتشر: _deleted و_dirty وساعةٌ جديدة', () async {
      addAppt('a4', DateTime(2026, 8, 1));
      await sweeper().sweep(force: true);
      final t = raw('a4');
      expect(t['_deleted'], 1);
      expect(
        t['_dirty'],
        1,
        reason:
            '🔴 شاهدٌ غيرُ قذرٍ لا يُدفع ⇒ الموعدُ يبقى حيّاً على بقية '
            'الأجهزة، والتفريغُ صار خسارةً صافية',
      );
      expect('${t['_hlc'] ?? ''}', isNotEmpty);
    });

    test('🔴🔴 فحصٌ مضادّ: حذفُ المستخدم اليدويُّ **لا يُفرّغ**', () async {
      addAppt('a5', DateTime(2026, 9, 2)); // حديثٌ — لا تمسّه الكنسة
      repos.appointments.delete('a5');
      final t = raw('a5');
      expect(t['_deleted'], 1);
      expect(
        t['patient_name'],
        'محمد الفلاني',
        reason:
            '🔴 التفريغُ للكنسة التلقائية وحدَها. مسارُ الحذف اليدويِّ قد '
            'يُتراجَع عنه، وتغييرُه خارجَ ما طلبه المالك.',
      );
    });

    test('وموعدٌ مستقبليٌّ لا يُمسّ مهما قَدُم إنشاؤه (حارسُ م71)', () async {
      addAppt('a6', DateTime(2026, 12, 1));
      await sweeper().sweep(force: true);
      final t = raw('a6');
      expect(t['_deleted'], 0);
      expect(t['patient_name'], 'محمد الفلاني');
    });
  });
}
