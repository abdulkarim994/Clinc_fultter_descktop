/// م331 — 🔴 **الأخطاءُ تصل إلى المالك. اليومَ تموت على جهاز الصديق.**
///
/// ## السياق (قرارُ المالك 2026-09-03)
///
/// «حالياً بس نوصل التطبيق لمرحلة مستقرة، بدي أعطي التطبيق لأصدقائي نجرّبه
/// سوا بعيادات صغيرة» ⇒ **مرضى حقيقيون من أوّل يوم**، والمدفوعُ بعد أشهر.
/// وتجربةٌ لا تُبلّغ صاحبَها بما انكسر **ليست تجربة**.
///
/// ## الجذرُ المقيس في الكود (لا المفترَض)
///
/// * الالتقاطُ العامُّ **موجودٌ** منذ م77: `runZonedGuarded` +
///   `FlutterError.onError` في `main.dart` ⇒ لا انهيارَ يفلت.
/// * `redactPhi` يُنقّي **عند الكتابة**: البريدُ ← `<email>` · كلُّ تتابعٍ
///   عربيٍّ ← `<text>` (فأسماءُ المرضى تختفي) · أربعةُ أرقامٍ فأكثر ←
///   `<num>` (فالهواتفُ والمبالغُ تختفي).
/// * `recordError` يكتب في `errors.log` بسقف 64 ك.ب يُقصّ إلى النصف الأحدث.
/// * **الثغرةُ الوحيدة**: لا شيءَ يرفع الملف. الخطأُ يموت على الجهاز.
///
/// ## التصميم — محاكاةُ مسارٍ مُجرَّبٍ لا اختراعُ نمط
///
/// `error_push.dart` نظيرُ `audit_push.dart` حرفاً: صنفٌ يُركَّب على
/// `engine.statusListeners`، يرفع دفعةً بعد كلِّ مزامنةٍ ناجحة.
///
/// 🔴 **ولماذا لا صفوفٌ محلّيةٌ جديدة**: `recordError` يعمل **قبل أن تُفتح
/// القاعدة** (فشلُ الإقلاع نفسُه)، فالملفُّ هو الملتقِطُ الوحيدُ الصالحُ
/// دائماً. فالملفُّ **هو الطابور**: يُقرأ (≤64 ك.ب) ويُحلَّل، وتُرسَل
/// المُدخلاتُ الأحدثُ من علامةٍ في `sync_meta`. والخادمُ يتجاهل المكرّرَ
/// بالمعرّف — فقصُّ الملفِّ أو ضياعُ العلامة **لا يُكرّران شيئاً**.
///
/// 🔴 **ولماذا جدولٌ خادميٌّ منفصلٌ لا `audit_log`**: الأخيرُ سجلٌّ **طبّيٌّ
/// قانونيٌّ** لمن اطّلع على أيِّ مريض. وانهيارٌ متكرّرٌ يُغرقه فيُفسد
/// قيمتَه، واستخراجُ «من رأى هذا المريض» يصير أصعبَ دفاعاً.
///
/// ## والحواجز
///
/// * لا يُرفع إلا ما مرّ بـ`redactPhi` — §ج يُثبتها على نصٍّ عربيٍّ وهاتف.
/// * سقفٌ يوميٌّ لكلِّ جهاز: انهيارٌ متكرّرٌ لا يُغرق القاعدة.
/// * مفتاحُ `errorReporting`: **الغيابُ تشغيل** (تجربةٌ بلا إبلاغٍ عمياء)،
///   و`false` **مخرجُ طوارئٍ فوريّ** — نظيرُ صيغة م288.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/core/error_log.dart' show redactPhi;
import 'package:dental_clinic_flutter/data/sync/error_push.dart'
    show
        ErrorPusher,
        errorReportingEnabled,
        kErrorDailyCap,
        parseErrorLog,
        uploadPayload;
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

/// أسطرُ الكودِ الحيِّ فقط — التعليقاتُ تحوي الأسماءَ حرفياً (درسُ `liveCode`).
List<String> _live(String path) => File(path).readAsLinesSync().where((l) {
  final t = l.trimLeft();
  return !t.startsWith('//') && !t.startsWith('///');
}).toList();

String _sqlLive(String path) => File(
  path,
).readAsLinesSync().where((l) => !l.trimLeft().startsWith('--')).join('\n');

/// نصٌّ بصيغة `errors.log` كما يكتبها `recordError` حرفاً.
const _sample = '''
── 2026-09-03T01:10:00.000 ──
type   : StateError
context: <text>
message: Bad state: <text> — <num>
  #0      saveRecord (package:dental/record_saver.dart:120:7)
  #1      _onTap (package:dental/add_record.dart:44:3)

── 2026-09-03T01:12:30.500 ──
type   : FormatException
context: sync/pull
message: unexpected token
  #0      pull (package:dental/pull.dart:9:1)

''';

void main() {
  // ══════════════════════════════════════════════════════════════════════
  //  §أ — تحليلُ الملفّ: الملفُّ هو الطابور
  // ══════════════════════════════════════════════════════════════════════
  group('م331/أ — تحليلُ errors.log إلى مُدخلاتٍ مُرسَلة', () {
    test('🔴 مُدخلتان بحقولهما وأثرِ المكدّس', () {
      final e = parseErrorLog(_sample);
      expect(e, hasLength(2), reason: '🔴 الفاصلُ «── … ──» يحدّ المُدخلة');
      expect(e.first.type, 'StateError');
      expect(e.first.at, DateTime.parse('2026-09-03T01:10:00.000'));
      expect(e.first.stack, contains('saveRecord'));
      expect(e.last.context, 'sync/pull');
      expect(e.last.type, 'FormatException');
    });

    test('🔴 والمعرّفُ ثابتٌ لنفس المُدخلة ومختلفٌ بين مُدخلتين', () {
      final a = parseErrorLog(_sample);
      final b = parseErrorLog(_sample);
      expect(
        a.first.id,
        b.first.id,
        reason:
            '🔴 معرّفٌ غيرُ ثابتٍ ⇒ الخادمُ لا يستطيع تجاهلَ المكرّر '
            '⇒ كلُّ دورةِ مزامنةٍ تُعيد رفعَ ما رُفع',
      );
      expect(a.first.id, isNot(a.last.id));
      expect(a.first.id, isNotEmpty);
    });

    test(
      'ونصٌّ فارغٌ أو مشوّهٌ لا يرمي (الملفُّ قد يُقصّ في منتصف مُدخلة)',
      () {
        expect(parseErrorLog(''), isEmpty);
        expect(parseErrorLog('سطرٌ يتيمٌ بلا فاصل'), isEmpty);
        expect(
          parseErrorLog('── ليس تاريخاً ──\ntype   : X\n'),
          isEmpty,
          reason: 'مُدخلةٌ بتاريخٍ غيرِ مفهومٍ تُهمَل بصمت',
        );
      },
    );
  });

  // ══════════════════════════════════════════════════════════════════════
  //  §ب — الحمولةُ المرفوعة وحدودُها
  // ══════════════════════════════════════════════════════════════════════
  group('م331/ب — الحمولة', () {
    test('🔴 تحمل ما يلزم للتشخيص: النوعُ والسياقُ والنسخةُ والجهاز', () {
      final e = parseErrorLog(_sample).first;
      final j = uploadPayload(
        e,
        deviceId: 'dev-1',
        version: '1.0.2291',
        platform: 'android',
      );
      for (final k in const [
        'id',
        'at',
        'type',
        'context',
        'message',
        'stack',
        'device_id',
        'app_version',
        'platform',
      ]) {
        expect(j.containsKey(k), isTrue, reason: '🔴 الحقلُ «$k» مفقود');
      }
      expect(j['device_id'], 'dev-1');
      expect(j['app_version'], '1.0.2291');
    });

    test('🔴 والسقفُ اليوميُّ موجودٌ ومعقول', () {
      expect(kErrorDailyCap, greaterThan(0));
      expect(
        kErrorDailyCap,
        lessThanOrEqualTo(50),
        reason: '🔴 بلا سقفٍ يُغرق انهيارٌ متكرّرٌ القاعدةَ في ساعة',
      );
    });
  });

  // ══════════════════════════════════════════════════════════════════════
  //  §ج — 🔴 لا بياناتِ مريضٍ تغادر الجهاز أبداً
  // ══════════════════════════════════════════════════════════════════════
  group('م331/ج — 🔴 التنقية', () {
    test('فحصٌ مضادّ: redactPhi تُنقّي فعلاً (وإلا فالحارسُ يحرس فراغاً)', () {
      final out = redactPhi('المريض محمد الفلاني هاتفه 0912345678 و a@b.co');
      expect(out.contains('محمد'), isFalse);
      expect(out.contains('0912345678'), isFalse);
      expect(out.contains('a@b.co'), isFalse);
    });

    test('🔴 حمولةٌ من خطأٍ يحمل اسماً عربياً وهاتفاً — لا يخرج منهما شيء', () {
      // كما يكتبها `recordError` فعلاً: نُنقّي ثم نكتب.
      final line = redactPhi('حفظُ سجلِّ المريض محمد الفلاني 0912345678 فشل');
      final log =
          '── 2026-09-03T02:00:00.000 ──\n'
          'type   : StateError\n'
          'context: ${redactPhi('عيادةُ د.ملاذ رجب')}\n'
          'message: $line\n'
          '  #0      saveRecord (package:dental/record_saver.dart:120:7)\n\n';
      final j = uploadPayload(
        parseErrorLog(log).single,
        deviceId: 'd',
        version: 'v',
        platform: 'android',
      );
      // 🔴 تُفحص **الحقولُ النصّيةُ المشتقّةُ من الخطأ** وحدَها. أوّلُ صياغةٍ
      // لهذا الشاهد فحصت `j.values` كلَّها فسقطت على `at` و`id` — وفيهما
      // طابعُ الوقت `1788393600000` (١٣ رقماً) وليس فيهما بياناتُ مريض.
      // شاهدٌ يسقط لسببٍ خاطئ لا يُثبت شيئاً — وهذا موضعُ سقوطه.
      final blob = [
        j['type'],
        j['context'],
        j['message'],
        j['stack'],
      ].join(' ');
      expect(
        RegExp(r'[؀-ۿ]').hasMatch(blob),
        isFalse,
        reason: '🔴 حرفٌ عربيٌّ واحدٌ في الحمولة = اسمُ مريضٍ قد يغادر الجهاز',
      );
      expect(
        RegExp(r'\d{4,}').hasMatch(blob),
        isFalse,
        reason: '🔴 أربعةُ أرقامٍ متتاليةٍ في نصِّ الخطأ = هاتفٌ أو مبلغ',
      );
      // والحقولُ الآليةُ تبقى كما هي: الزمنُ رقمٌ بطبيعته.
      expect(j['at'], isA<int>());
    });
  });

  // ══════════════════════════════════════════════════════════════════════
  //  §د — المفتاح: الغيابُ تشغيلٌ و false مخرجُ طوارئ
  // ══════════════════════════════════════════════════════════════════════
  group('م331/د — مفتاحُ errorReporting', () {
    test('🔴 غائبٌ ⇒ مُشغَّل · false ⇒ مطفأ · نوعٌ غريبٌ ⇒ مطفأ', () {
      expect(
        errorReportingEnabled(const {}),
        isTrue,
        reason: '🔴 تجربةٌ بلا إبلاغٍ عمياء — الغيابُ تشغيل',
      );
      expect(
        errorReportingEnabled(const {'errorReporting': false}),
        isFalse,
        reason: 'مخرجُ الطوارئ يعمل لحظياً بلا تحديثِ نسخة',
      );
      expect(
        errorReportingEnabled(const {'errorReporting': 'on'}),
        isFalse,
        reason: 'نوعٌ لا نثق به ⇒ السلوكُ المحافظ',
      );
    });
  });

  // ══════════════════════════════════════════════════════════════════════
  //  §هـ — التركيبُ والخادم
  // ══════════════════════════════════════════════════════════════════════
  group('م331/هـ — التركيبُ في المحرّك وهجرةُ الخادم', () {
    test('🔴 ErrorPusher مُركَّبٌ على نبضة المحرّك كنظيره AuditPusher', () {
      final src = _live('lib/app/providers.dart').join('\n');
      expect(
        src.contains('ErrorPusher('),
        isTrue,
        reason: '🔴 وحدةٌ غيرُ مُركَّبةٍ لا ترفع شيئاً',
      );
      expect(
        src.contains('errorPusher.onEngineStatus'),
        isTrue,
        reason: 'ترفع بعد كلِّ مزامنةٍ ناجحة — نفسُ نبضة AuditPusher',
      );
      expect(ErrorPusher, isNotNull);
    });

    test('🔴 هجرةُ 0088: جدولٌ منفصلٌ ودالّةُ دفعٍ بصلاحية المستدعي', () {
      final files = Directory('supabase/migrations')
          .listSync()
          .whereType<File>()
          .where((f) => p.basename(f.path).startsWith('0088_'))
          .toList();
      expect(files, hasLength(1), reason: '🔴 هجرةُ 0088 غائبة');
      final sql = _sqlLive(files.single.path).toLowerCase();
      expect(sql.contains('create table'), isTrue);
      expect(sql.contains('client_errors'), isTrue);
      expect(sql.contains('push_client_errors'), isTrue);
      expect(
        sql.contains('security invoker'),
        isTrue,
        reason: '🔴 RLS هو الحاكم — نفسُ نمط push_audit',
      );
      expect(sql.contains('enable row level security'), isTrue);
      expect(
        sql.contains('audit_log'),
        isFalse,
        reason: '🔴 لا تلمس السجلَّ الطبّيَّ القانونيّ',
      );
    });
  });

  // ══════════════════════════════════════════════════════════════════════
  //  §و — الملخّصُ اليوميّ: يُبلّغ ولا يَنشر
  // ══════════════════════════════════════════════════════════════════════
  group('م331/و — workflow الملخّص اليومي', () {
    test('🔴 موجودٌ ويقرأ التجميعَ لا الصفوفَ الخام', () {
      final f = File('.github/workflows/error-digest.yml');
      expect(
        f.existsSync(),
        isTrue,
        reason: '🔴 جدولٌ لا يُقرأ لا يُنبّه أحداً',
      );
      final y = f.readAsStringSync();
      expect(y.contains('schedule:'), isTrue);
      expect(
        y.contains('admin_errors_digest'),
        isTrue,
        reason: 'التجميعُ بالنوع — لا `select * from client_errors`',
      );
      expect(
        RegExp(r'from\s+public\.client_errors').hasMatch(y),
        isFalse,
        reason: '🔴 قراءةُ الصفوف الخام تُخرج نصَّ الأخطاء إلى تشغيلٍ عامّ',
      );
    });

    test('🔴 ولا يَنشر نصَّ رسالةٍ ولا أثرَ مكدّسٍ في مسألةٍ عامّة', () {
      final y = File('.github/workflows/error-digest.yml').readAsStringSync();
      final issueAt = y.indexOf('issues.create');
      expect(issueAt, greaterThan(0), reason: 'المسألةُ هي قناةُ التنبيه');
      final body = y.substring(issueAt);
      for (final leak in const ["r.get('message'", "r.get('stack'", 'sample']) {
        expect(
          body.contains(leak),
          isFalse,
          reason: '🔴 «$leak» في جسم مسألةٍ بمستودعٍ عامّ',
        );
      }
    });
  });
}
