/// م320/أ — 🔴 **شاهدٌ سالب: `setupStep` حقلٌ تصاعديٌّ يُدمج بـLWW**
///
/// ## البلاغُ الذي يُعيد إنتاجَه
///
/// «بعد تسجيلِ الخروج والدخول تظهر أحياناً شاشةُ *حسابك موجود وإعداداته لم
/// تُكتمل تحميلاً بعد*، و**إعادةُ المحاولة لا تُخرج منها**، ولم يَحُلَّها إلا
/// **مسحُ بيانات التطبيق**.»
///
/// ## الآليةُ التي يثبتها هذا الملف
///
/// `onboarding_service.dart` يعلن عقدَ الحقل صراحةً: «القيمةُ **تتصاعد ولا
/// تعود**: ١ بعد المركز · ٢ بعد المعالجات · ٣ = مكتمل».
/// لكنّ `conflict.dart` يدمجه **بـlast-writer-wins**:
///
/// ```dart
/// if (local['_dirty'] == 1 && !isNewer(remote['_hlc'], local['_hlc']))
///   return 'kept-local';
/// ```
///
/// ⇒ فصفٌّ محليٌّ قذرٌ من **معالجٍ مهجور** (`setupStep = 1`) بساعةٍ أحدثَ من
/// ساعةِ الخادم (`3`) **يردُّ قيمةَ الخادم إلى الأبد**:
///
///   • البوابةُ تسأل الخادمَ فيقول «مهيَّأ» (`account_config_probe` يرى 3).
///   • ثلاثُ `syncNow()` تسحب الصفَّ الصحيح فعلاً — و`_mergeSetting` يردُّه.
///   • `isSetupComplete` يبقى `false` لأنّ `setupInProgress` يرى ١ محلياً.
///   • ⇒ الشاشةُ أبديّة، و«إعادةُ المحاولة» عاجزةٌ **بحكم البنية** لا بحظّ.
///   • ولا يُزيلها إلا ما يُفني الصفَّ القذر: **مسحُ بيانات التطبيق**.
///
/// 🔴 **ولهذا لا يُصلحها زرُّ «إصلاح واستعادة من الخادم»**: هو يمسح
/// `sync.cursor.txid` و`sync.pull.resume` — أي يعالج **مؤشّراً عالقاً**،
/// والعطلُ **صفٌّ قذرٌ عالق**. إعادةُ السحب من الصفر تُعيد الصفَّ نفسَه
/// ليُرفَض بالقاعدةِ نفسِها.
///
/// ## الحكم
///
/// **هذا الاختبارُ يجب أن يسقط اليوم.** فإن مرّ بلا إصلاح فالفرضيةُ خاطئةٌ
/// ويجب تصحيحُ الادّعاء لا إضعافُ الشاهد (درسُ م310).
///
/// والإصلاحاتُ الثلاثةُ الممكنة: دمجٌ بـ`max()` لمفتاح `cfg:s:setupStep` ·
/// أو إخراجُه من المزامنة إلى `metadata` per-uid (فالمعالجُ حالةُ **جهاز**
/// لا حالةُ **حساب**) · أو طرحُ الخطوةِ المحليةِ القذرة في
/// `_resolveNewAccount` حين يقول المسبارُ «مكتمل».
library;

import 'dart:io';

import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/data/sync/context.dart';
import 'package:dental_clinic_flutter/data/sync/engine.dart';
import 'package:dental_clinic_flutter/data/sync/fake_server.dart';
import 'package:dental_clinic_flutter/data/sync/hlc.dart' show isNewer;
import 'package:dental_clinic_flutter/data/sync/pull.dart' show pullOnce;
import 'package:dental_clinic_flutter/features/auth/onboarding_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

const _uid = 'uid-owner-1';

/// حسابٌ مهيَّأٌ بالكامل — ومعالجُه **مختوم** (٣).
const _completeConfig = <String, Object?>{
  'centerName': 'مركزُ الابتسامة',
  'clinics': ['العيادة الأولى', 'العيادة الثانية'],
  'services': ['حشو', 'تنظيف'],
  'payments': ['كاش', 'تحويل'],
  kSetupStepKey: 3,
};

class _Device {
  _Device(String tag, FakeSyncServer server)
      : tmp = Directory.systemTemp.createTempSync('m320_$tag') {
    db = LocalDb.open(p.join(tmp.path, 'dental_clinic_offline.db'));
    repos = Repositories(db);
    ctx = SyncContext(db: db, repos: repos, transport: server);
    engine = SyncEngine(ctx);
  }

  final Directory tmp;
  late final LocalDb db;
  late final Repositories repos;
  late final SyncContext ctx;
  late final SyncEngine engine;

  Map<String, Object?>? config() {
    final v = repos.settings.get('app.config');
    return v is Map ? Map<String, Object?>.from(v) : null;
  }

  void dispose() {
    db.close();
    tmp.deleteSync(recursive: true);
  }
}

void main() {
  late FakeSyncServer server;
  late _Device origin; // الهاتف — أتمّ الإعداد وختم الخطوة ٣
  late _Device second; // الكمبيوتر — فتح معالجاً ثم هجره

  setUp(() {
    server = FakeSyncServer();
    origin = _Device('origin_', server);
    second = _Device('second_', server);
  });

  tearDown(() {
    origin.dispose();
    second.dispose();
  });

  test('🔴 معالجٌ مهجورٌ على جهازٍ ثانٍ يُجمّد البوابةَ إلى الأبد', () async {
    // ── ١) الهاتف: حسابٌ مكتملٌ ومختوم، ويُدفع إلى الخادم ────────────────
    origin.repos.settings.set('app.config', _completeConfig);
    await origin.engine.syncNow();

    expect(
      '${origin.config()?[kSetupStepKey]}',
      '3',
      reason: 'حالةُ الأصل السليمة: المعالجُ مختوم',
    );

    // ── ٢) الكمبيوتر: يُعرض عليه المعالجُ خطأً (نسخةٌ قبل م199، أو مسبارٌ
    //      تعذّر) فيكتب الخطوةَ الأولى ثم **يُهجَر** — والجهازُ أوفلاين
    //      فلا يُدفع شيء. الصفُّ يبقى `_dirty = 1` بساعةٍ **أحدث**.
    second.repos.settings.set('app.config', <String, Object?>{
      'centerName': 'مركزُ الابتسامة',
      'clinics': ['العيادة الأولى'],
      kSetupStepKey: 1, // ← الخطوةُ الأولى، ثم أُغلق التطبيق
    });

    expect(setupInProgress(second.config()), isTrue,
        reason: 'الحالةُ التي تُنتج الشاشة: معالجٌ جارٍ محلياً');
    expect(isSetupFlagSet(second.db, _uid), isFalse,
        reason: 'لا عَلَمَ إكمالٍ على هذا الجهاز — وإلا لما ظهرت الشاشة');

    // 🔴 **شرطٌ مسبقٌ يُصرَّح به** — فشاهدٌ قد يمرّ لسببٍ خاطئٍ لا يُثبت شيئاً
    // (وهو عينُ العيب الذي أُنشئ هذا الملفُّ لكشفِ نظائره).
    //
    // الفرضيةُ كلُّها معلّقةٌ على أنّ الصفَّ المحليَّ **قذرٌ وساعتُه أحدث**؛
    // فإن اختلّ ذلك فالاختبارُ لا يمرّ بفرع `kept-local` أصلاً، ويجب أن
    // يُخبرك **بذلك** لا أن يُخضِرّ صامتاً.
    final localLeaf = second.db.queryFirst(
      "SELECT _hlc, _dirty FROM settings WHERE id = 'cfg:s:setupStep'",
    );
    expect(localLeaf, isNotNull,
        reason: 'v30: الخطوةُ تعيش صفَّ ورقةٍ مستقلاً — فإن غاب فقد '
            'تغيّرت بنيةُ التفكيك وهذا الشاهدُ يحتاج تحديثاً');
    expect('${localLeaf?['_dirty']}', '1',
        reason: 'الصفُّ المحليُّ يجب أن يكون غيرَ مدفوعٍ — وإلا فالسيناريو '
            'المُختبَرُ ليس سيناريو المعالج المهجور');

    final serverLeaf = server.rows['settings']?['cfg:s:setupStep'];
    expect(serverLeaf, isNotNull,
        reason: 'الأصلُ دفع خطوتَه الثالثة — وإلا فلا تعارضَ نختبره');
    expect(
      isNewer('${serverLeaf?.hlc}', '${localLeaf?['_hlc']}'),
      isFalse,
      reason: '🔴 شرطُ الفرضية: ساعةُ الصفِّ المحليِّ (المعالجُ المهجور) '
          '**ليست أقدمَ** من ساعة الخادم ⇒ فرعُ `kept-local` هو الذي '
          'سيُنفَّذ. لو سقط هذا السطرُ فالسيناريو لم يُبنَ كما وُصف، '
          'والنتيجةُ أدناه بلا قيمة.',
    );

    // ── ٣) الكمبيوتر يعود أونلاين ويسحب — ثلاثَ مرّاتٍ كما تفعل البوابة ──
    for (var attempt = 1; attempt <= 3; attempt++) {
      await pullOnce(second.ctx);
    }

    // ── ٤) الحكم ────────────────────────────────────────────────────────
    //
    // الصفُّ الصحيح (٣) **وصل الجهازَ فعلاً** في السحب أعلاه. والسؤال:
    // هل استوعبه الدمج، أم ردَّه `kept-local`؟

    expect(
      '${second.config()?[kSetupStepKey]}',
      '3',
      reason: '🔴 حقلٌ عقدُه «يتصاعد ولا يعود» يجب ألّا تُرَدَّ فيه القيمةُ '
          'الأعلى بقيمةٍ أدنى مهما كانت الساعة. الدمجُ اليوم LWW فيبقى ١.',
    );

    expect(
      isSetupComplete(second.db, _uid, second.config()),
      isTrue,
      reason: '🔴 هذه هي الشاشةُ الأبدية بعينها: الخادمُ يقول «مهيَّأ» '
          'والمحليُّ يقول «معالجٌ جارٍ» ⇒ «حسابك موجود وإعداداته لم تُكتمل '
          'تحميلاً بعد»، و«إعادةُ المحاولة» تُعيد السحبَ نفسَه فيُرفَض '
          'بالقاعدةِ نفسِها. ولا مخرجَ إلا مسحُ بيانات التطبيق.',
    );
  });

  test('🔴 والشفاءُ يقع في الدمج لا في المؤشّر', () async {
    origin.repos.settings.set('app.config', _completeConfig);
    await origin.engine.syncNow();

    second.repos.settings.set('app.config', <String, Object?>{
      'centerName': 'مركزُ الابتسامة',
      'clinics': ['العيادة الأولى'],
      kSetupStepKey: 1,
    });
    await pullOnce(second.ctx);

    // ما يفعله زرُّ «إصلاح واستعادة من الخادم» حرفياً: مسحُ المؤشّرين
    // ثم إعادةُ الحسم. (المسحُ هنا مباشرٌ على المفتاحين نفسِهما.)
    second.db.execute(
        "DELETE FROM metadata WHERE key IN ('sync.cursor.txid', "
        "'sync.pull.resume')");
    await pullOnce(second.ctx);

    expect(
      '${second.config()?[kSetupStepKey]}',
      '3',
      reason: '🔴 زرُّ «إصلاح واستعادة» يداوي **مؤشّراً عالقاً**، والعطلُ '
          '**صفٌّ قذرٌ عالق** — فإعادةُ السحب من الصفر تُعيد الصفَّ نفسَه '
          'وتُنتج النتيجةَ نفسَها. ⇒ الشفاءُ يجب أن يقع في **قرار الدمج** '
          'لا في المؤشّر؛ ومتى وقع هناك استوى المسارانِ وصار الزرُّ '
          'غيرَ لازمٍ لهذا السبب أصلاً.',
    );
  });
}
