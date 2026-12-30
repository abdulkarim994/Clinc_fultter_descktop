/// م355/ج — 🔴 **تقاعدُ معرض الأشعة من الإعدادات**
///
/// موافقةُ المالك (2026-09-04): «جميع الأجهزة محدَّثة — طبّق ج على الكمبيوتر
/// والهاتف».
///
/// ## القياسُ قبل التغيير (2297)
/// * كلُّ صورةٍ تكتب ~2.7 صفِّ إعداداتٍ (`cfg:l:patientXrays…` + `cfg:s:xrayMeta…`)
///   تُجمَّع في **كلِّ** قراءةِ إعدادات في التطبيق كلِّه.
///
/// ## ما يحرسه هذا الملف
/// §أ لا كتابةَ جديدة: `set('app.config')` بخريطتَي المعرض لا يُنتج صفوفاً،
///    والالتقاطُ وإعادةُ التسمية والحذفُ لا يمسّون جدولَ الإعدادات.
/// §ب لا قراءةَ: صفوفٌ قديمةٌ نائمةٌ لا تظهر في الإعدادات المركَّبة (ولا تُحمَّل
///    من SQL) — لكنّ `retiredXrayConfigView` يراها للردم.
/// §ج الردمُ عند الدخول يقرأ العرضَ القديمَ فيُكمل صفوفَ من يقفز من نسخةٍ قديمة.
/// §د حرّاسُ مصدر: لا `addXrayKeyToConfig`/`removeXrayKeyFromConfig`/
///    `remapXrayKeyInConfig` في مسارات الكتابة.
library;

import 'dart:typed_data';
import 'dart:io';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/data/repositories/patients_repository.dart'
    show patientKeyFor;
import 'package:dental_clinic_flutter/data/settings/config_rows.dart'
    show encSeg, kCfgItemPrefix, kCfgLeafPrefix;
import 'package:dental_clinic_flutter/features/xrays/xray_delete.dart' show applyXrayDeletes;
import 'package:dental_clinic_flutter/features/xrays/xray_rows_backfill.dart';
import 'package:dental_clinic_flutter/features/xrays/xray_store.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';

import 'staff_test_session.dart' show staffAdminSession;

String _live(String path) => File(path)
    .readAsLinesSync()
    .where((l) => !l.trimLeft().startsWith('//'))
    .join('\n');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('m355c_'));
  tearDown(() => tmp.deleteSync(recursive: true));

  List<Override> ov() => [
    staffAdminSession(),
    dbDirProvider.overrideWithValue(tmp.path),
  ];

  Future<ProviderContainer> boot() async {
    final c = ProviderContainer(overrides: ov());
    final auth = c.read(authServiceProvider);
    await auth.register('doc@clinic.ly', 'secret12');
    await auth.login('doc@clinic.ly', 'secret12', remember: true);
    return c;
  }

  int galleryRows(ProviderContainer c) {
    final r = c.read(localDbProvider).queryFirst(
          "SELECT COUNT(*) n FROM settings WHERE id LIKE 'cfg:l:patientXrays%' "
          "OR id LIKE 'cfg:s:xrayMeta%' OR id LIKE 'cfg:l:xrays.%'",
        );
    return (r?['n'] as num?)?.toInt() ?? 0;
  }

  int settingsRows(ProviderContainer c) =>
      ((c.read(localDbProvider).queryFirst('SELECT COUNT(*) n FROM settings')?['n']) as num?)
          ?.toInt() ??
      0;

  group('م355/ج/أ — لا كتابةَ جديدة', () {
    test('🔴 set(app.config) بخريطتَي المعرض لا يُنتج صفوفاً، ولا تظهر في المركَّب', () async {
      final c = await boot();
      addTearDown(c.dispose);
      final repos = c.read(reposProvider);
      repos.settings.set('app.config', {
        'centerName': 'م',
        'clinics': ['ع1'],
        'patientXrays': {'سالم|0911': ['k1']},
        'xrayMeta': {'k1': {'name': 'x', 'createdAt': 1, 'clinic': 'ع1'}},
      });
      expect(galleryRows(c), 0, reason: '🔴 كانت كلُّ صورةٍ تكتب ~2.7 صفٍّ');
      final cfg = repos.settings.get('app.config') as Map;
      expect(cfg['centerName'], 'م', reason: 'بقيةُ الإعدادات كما هي');
      expect(cfg.containsKey('patientXrays'), isFalse);
      expect(cfg.containsKey('xrayMeta'), isFalse);
    });

    test('إعادةُ التسمية والحذفُ لا يمسّان جدولَ الإعدادات', () async {
      final c = await boot();
      addTearDown(c.dispose);
      final repos = c.read(reposProvider);
      repos.settings.set('app.config', {'centerName': 'م', 'clinics': ['ع1']});
      repos.xrays.addXray('سالم', 'k1', clinic: 'ع1', phone: '0911', name: 'قديم');
      final before = settingsRows(c);
      applyXrayRename(repos.xrays, {}, 'k1', 'جديد');
      expect(repos.xrays.getById('k1')!['name'], 'جديد');
      expect(settingsRows(c), before, reason: 'التسميةُ في الصف وحدَه');
      c.read(xrayStoreProvider).writeFileBytes('k1', Uint8List.fromList([1,2,3]));
      applyXrayDeletes(
        repos: repos,
        store: c.read(xrayStoreProvider),
        db: c.read(localDbProvider),
        meter: c.read(storageMeterProvider),
        syncCtx: c.read(syncContextProvider),
        queue: c.read(xrayUploadQueueProvider),
        targets: [(key: 'k1', patient: 'سالم', phone: '0911')],
      );
      expect(repos.xrays.getById('k1'), isNull, reason: 'شاهدةٌ على الصف');
      expect(settingsRows(c), before, reason: '🔴 الحذفُ كان يكتب الإعدادات');
    });
  });

  group('م355/ج/ب+ج — الصفوفُ النائمة: لا تُقرأ في المركَّب، ويراها الردم', () {
    test('🔴 صفوفٌ قديمةٌ لا تظهر في الإعدادات، وretiredXrayConfigView يعيدها، والردمُ يُكمل منها', () async {
      final c = await boot();
      addTearDown(c.dispose);
      final repos = c.read(reposProvider);
      final db = c.read(localDbProvider);
      const key = 'xray/u/سالم/1_old.jpg';
      // صفوفٌ كما كتبتها النسخُ القديمة (v30): ورقةُ meta + عنصرُ قائمةٍ في السطل.
      repos.settings.set('$kCfgLeafPrefix${'xrayMeta'}.${encSeg(key)}', {
        'v': {'name': 'قديمة', 'createdAt': 1_700_000_000_000, 'clinic': 'ع1'},
      });
      repos.settings.set('$kCfgItemPrefix${'patientXrays'}.${encSeg('سالم|0911')}:${encSeg(key)}', {
        'v': key,
        'o': 0,
      });
      expect(galleryRows(c), 2, reason: 'الصفوفُ النائمةُ موجودةٌ فعلاً');

      final cfg = repos.settings.get('app.config');
      expect(cfg is Map && cfg.containsKey('xrayMeta'), isFalse, reason: '🔴 كانت تُجمَّع في كل قراءة');
      expect(cfg is Map && cfg.containsKey('patientXrays'), isFalse);

      final view = repos.settings.retiredXrayConfigView();
      expect((view['patientXrays'] as Map)['سالم|0911'], [key]);
      expect(((view['xrayMeta'] as Map)[key] as Map)['name'], 'قديمة');

      expect(repos.xrays.getById(key), isNull);
      final r = runXrayBackfillIfNeeded(db: db, repos: repos, uid: 'u1');
      expect(r?.created, 1, reason: '🔴 من يقفز من نسخةٍ قديمةٍ يفقد صورَه بلا هذا');
      final row = repos.xrays.getById(key)!;
      expect(row['name'], 'قديمة');
      expect(row['patient_id'], patientKeyFor(name: 'سالم', phone: '0911'));
      expect(row['clinic_id'], 'ع1');
      expect(runXrayBackfillIfNeeded(db: db, repos: repos, uid: 'u1'), isNull,
          reason: 'البصمةُ ثابتة ⇒ صفرُ كلفة');
    });
  });

  group('م355/ج/د — حرّاسُ مصدر', () {
    test('لا كتابةَ إعداداتٍ للمعرض في الالتقاط والحذف وإعادة التخطيط', () {
      expect(_live('lib/features/xrays/xray_ingest.dart').contains('addXrayKeyToConfig('), isFalse);
      expect(_live('lib/features/xrays/xray_delete.dart').contains('removeXrayKeyFromConfig('), isFalse);
      expect(_live('lib/app/providers.dart').contains('remapXrayKeyInConfig('), isFalse);
      final store = _live('lib/features/xrays/xray_store.dart');
      expect(store.contains('return renameXrayInConfig('), isFalse);
      final settings = _live('lib/data/repositories/settings_repository.dart');
      expect(settings, contains('excludePrefixes: kRetiredConfigRowPrefixes'));
      expect(_live('lib/app/providers.dart'), contains('..appVersion = appVersion;'),
          reason: 'م355/ج-2 — النسخةُ الحقيقيةُ تُرسَل للخادم (كانت v78 مجمَّدة)');
    });
  });
}
