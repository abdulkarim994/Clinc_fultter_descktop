/// م472/P4 — 🔴 **تذكّرُ «عرض الأشعة القديم»** (صفوفُ الإعدادات النائمة).
///
/// ## أين كان P4 أصلاً — وما بقي منه
///
/// P4 (البندُ ١٢) = «نقلُ `xrayMeta`/`patientXrays` إلى كيانٍ مستقلّ» منجَزٌ
/// سلفاً في **م355/أ+ب+ج**: المعرضُ في جدول `xrays`، والمفاتيحُ متقاعدةٌ
/// (لا تُكتب ولا تُقرأ في الإعدادات المركَّبة). والبندُ ١٣ (مراقبةُ حجم
/// القاعدة) قائمٌ في **م338** (`db-size-alert.yml`). فالكودُ والحرّاسُ
/// موجودون ([m355c_xray_config_retired_test]) — والحملُ الباقي من B5 هو
/// **الكلفةُ عند كل نداء**.
///
/// ## الجذرُ المقيس
/// `retiredXrayConfigView()` (عرضُ الصفوف النائمة للردم) كان **يُبنى من
/// الصفر في كلِّ نداء** — تركيبٌ كاملٌ فوق صفوفٍ تنمو لكلِّ صورة. ومناديه
/// (`runXrayBackfillIfNeeded`) يعمل في `applyAutoSync`، و`applyAutoSync`
/// يُستدعى في `app_shell` **في كلِّ بناءٍ للصدفة** (تنقّلُ تبويبٍ مثلاً).
/// ⇒ تكلفةٌ خطّيةٌ تتضاعف مع كلِّ صورة، في كلِّ تنقّل.
///
/// ## الإصلاح — تذكّرٌ ببصمةٍ من البيانات (نمطُ م268 نفسُه)
/// العرضُ يُخبَّأ على القاعدة ببصمةٍ مشتقّةٍ من جدول الإعدادات
/// (`total_changes()|COUNT(*)`) — فهي تلتقط أيَّ كتابةٍ **مهما كان بابُها**
/// (بما فيه SQL الخام لمسار دمج المزامنة)، وتُكلّف صفراً حين لا يتغيّر شيء.
///
/// ## ما يحرسه هذا الملف
/// §أ نداءان بلا تغيير ⇒ لا إعادةَ بناء · §ب نسخةٌ سطحيةٌ دفاعية ·
/// §ج البابان يُبطلان (`set` وSQL الخام) · §د الردمُ يُنشئ ثم صفرُ كلفة.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/data/settings/config_rows.dart'
    show encSeg, kCfgItemPrefix, kCfgLeafPrefix;
import 'package:dental_clinic_flutter/features/xrays/xray_rows_backfill.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';

import 'staff_test_session.dart' show staffAdminSession;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('m472_p4_'));
  tearDown(() => tmp.deleteSync(recursive: true));

  List<Override> ov() => [
        staffAdminSession(),
        dbDirProvider.overrideWithValue(tmp.path),
      ];

  Future<ProviderContainer> boot() async {
    final c = ProviderContainer(overrides: ov());
    final auth = c.read(authServiceProvider);
    await auth.register('p4@clinic.ly', 'secret12');
    await auth.login('p4@clinic.ly', 'secret12', remember: true);
    return c;
  }

  /// صفوفٌ نائمةٌ كما كتبتها النسخُ القديمة (v30): ورقةُ meta + عنصرُ قائمةٍ.
  void seedRetired(ProviderContainer c, String key,
      {String bucket = 'سالم|0911'}) {
    final s = c.read(reposProvider).settings;
    s.set('$kCfgLeafPrefix${'xrayMeta'}.${encSeg(key)}', {
      'v': {'name': 'قديمة', 'createdAt': 1, 'clinic': 'ع1'},
    });
    s.set('$kCfgItemPrefix${'patientXrays'}.${encSeg(bucket)}:${encSeg(key)}',
        {'v': key, 'o': 0});
  }

  group('م472/P4/أ+ب — التذكّرُ ونسختُه الدفاعية', () {
    test('✅ نداءان بلا تغيير ⇒ لا إعادةَ بناء (الكائنُ المتداخل نفسُه)', () async {
      final c = await boot();
      addTearDown(c.dispose);
      seedRetired(c, 'xray/u/سالم/1.jpg');
      final s = c.read(reposProvider).settings;
      final a = s.retiredXrayConfigView();
      final b = s.retiredXrayConfigView();
      expect(identical(a['patientXrays'], b['patientXrays']), isTrue,
          reason: 'أُعيد بناءُ العرض رغم أن الإعدادات لم تتغيّر — كلفةٌ '
              'خطّيةٌ في كلِّ تنقّلِ تبويب');
      expect(identical(a['xrayMeta'], b['xrayMeta']), isTrue);
    });

    test('🔴 النسخةُ العليا دفاعيةٌ: عبثُ المُستدعي لا يُفسد المخبوء', () async {
      final c = await boot();
      addTearDown(c.dispose);
      seedRetired(c, 'xray/u/سالم/1.jpg');
      final s = c.read(reposProvider).settings;
      s.retiredXrayConfigView(); // ملءُ المخبوء
      final a = s.retiredXrayConfigView(); // إصابة
      a.remove('patientXrays');
      expect(s.retiredXrayConfigView().containsKey('patientXrays'), isTrue,
          reason: 'تسرّب عبثُ المُستدعي إلى المخبوء — كلُّ الردم يقرأ عرضاً '
              'ممسوحاً');
    });
  });

  group('م472/P4/ج — كلُّ بابِ كتابةٍ يُبطل', () {
    test('بابُ `set` — صورةٌ نائمةٌ جديدة تظهر', () async {
      final c = await boot();
      addTearDown(c.dispose);
      seedRetired(c, 'xray/u/سالم/1.jpg');
      final s = c.read(reposProvider).settings;
      expect((s.retiredXrayConfigView()['patientXrays'] as Map).length, 1);
      seedRetired(c, 'xray/u/سالم/2.jpg');
      final after = s.retiredXrayConfigView();
      expect((after['patientXrays'] as Map)['سالم|0911'],
          ['xray/u/سالم/1.jpg', 'xray/u/سالم/2.jpg']);
    });

    test('🔴 بابُ SQL الخام (دمج المزامنة) يُبطل أيضاً', () async {
      final c = await boot();
      addTearDown(c.dispose);
      final s = c.read(reposProvider).settings;
      s.retiredXrayConfigView();
      // كتابةُ صفٍّ نائمٍ كمسار دمج المزامنة الخام (`_putSettingServer`).
      const rawKey = 'xray/u/سالم/raw.jpg';
      final id = '$kCfgLeafPrefix${'xrayMeta'}.${encSeg(rawKey)}';
      s.db.execute(
        "INSERT INTO settings (id, value, updated_at, _mod, _hlc, _dirty, _deleted) "
        "VALUES (?, ?, datetime('now'), ?, ?, 0, 0) "
        'ON CONFLICT(id) DO UPDATE SET value = ?, _mod = ?, _hlc = ?',
        [
          id, '{"v":{"name":"خام","createdAt":1}}', 9999999999999, '9:0:other',
          '{"v":{"name":"خام","createdAt":1}}', 9999999999999, '9:0:other',
        ],
      );
      final v = s.retiredXrayConfigView();
      expect((v['xrayMeta'] as Map).containsKey(rawKey), isTrue,
          reason: '🔴 كتابةُ المزامنة الخام لم تُبطل المخبوء ⇒ الردمُ يقرأ '
              'عرضاً قديماً فلا يُكمل صفوفَ صورةٍ وصلت للتوّ');
    });
  });

  group('م472/P4/د — الردمُ: يُنشئ ثم صفرُ كلفة', () {
    test('🔴 أوّلُ نداءٍ يُكمل الصف، والثاني بلا تغيّرٍ يعود null', () async {
      final c = await boot();
      addTearDown(c.dispose);
      seedRetired(c, 'xray/u/سالم/1.jpg');
      final repos = c.read(reposProvider);
      final db = c.read(localDbProvider);
      expect(repos.xrays.getById('xray/u/سالم/1.jpg'), isNull);
      expect(runXrayBackfillIfNeeded(db: db, repos: repos, uid: 'u1')?.created, 1,
          reason: 'من يقفز من نسخةٍ قديمةٍ يفقد صورَه بلا الردم');
      expect(runXrayBackfillIfNeeded(db: db, repos: repos, uid: 'u1'), isNull,
          reason: 'البصمةُ ثابتة ⇒ صفرُ كلفة');
      // وكتابةٌ جديدةٌ تُعيد الردم (لا تجمّد).
      seedRetired(c, 'xray/u/سالم/2.jpg');
      expect(runXrayBackfillIfNeeded(db: db, repos: repos, uid: 'u1')?.created, 1);
    });
  });

  group('م472/P4 — حارسٌ بنيويّ', () {
    test('المخبأُ على القاعدة لا على المستودع، وبنسخةٍ سطحية', () {
      final live = File('lib/data/repositories/settings_repository.dart')
          .readAsLinesSync()
          .where((l) => !l.trimLeft().startsWith('//'))
          .join('\n');
      expect(live.contains('db.retiredXrayCache'), isTrue);
      expect(live.contains('db.retiredXrayStamp'), isTrue);
      expect(
          live.contains('return Map<String, Object?>.from(hit);'), isTrue,
          reason: 'إعادةُ الكائن نفسِه تُعرّض المخبوءَ لعبث المُستدعي');
    });
  });
}
