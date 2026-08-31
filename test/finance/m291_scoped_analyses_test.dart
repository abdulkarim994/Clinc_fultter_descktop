/// م291/ي-8 — حارسُ **سجلِّ التحاليل المرشَّح في القاعدة**.
///
/// بلاغُ المالك (2026-08-31، بعد م288): «السجلاتُ والتحاليلُ عندما أفتحهم
/// لحدِّ الآن فيها بطء». والمقيسُ على قاعدته: **1,010 صفَّ تحليلٍ من 8,693**
/// = 11.6% — أي تُقرأ وتُفكُّ كتلةُ JSON لثمانيةِ أضعافِ ما يُعرض.
///
/// وهذا الحارسُ يُثبت أنّ تضييقَ القراءة **لا يغيّر مخرَجاً واحداً**، وأنّ
/// الحالاتَ التي تكسر التضييقَ الساذجَ ممسوكةٌ بشاهدٍ سالبٍ يسقط فعلاً.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/features/finance/analyses_registry.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

typedef JMap = Map<String, Object?>;

const _ownerUid = 'm291-owner';

LocalDb _open(Directory tmp) {
  final db = LocalDb.open(p.join(tmp.path, 'dental_clinic_offline.db'),
      encryptionKey: 'a' * 64);
  db.setOwnerUid(_ownerUid);
  return db;
}

void main() {
  group('م291 — سجلُّ التحاليل مرشَّحاً في القاعدة', () {
    late Directory tmp;
    late LocalDb db;
    late Repositories repos;

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('m291_');
      db = _open(tmp);
      repos = Repositories(db);
    });

    tearDown(() {
      db.close();
      tmp.deleteSync(recursive: true);
    });

    /// يكتب صفَّ سجلٍّ بحمولةٍ خام — فتُختبر القراءةُ كما تراها القاعدة.
    void write(String id, JMap payload) {
      repos.records.upsert({'id': id, ...payload});
    }

    test('١ — المفتاحُ مُشغَّلٌ افتراضياً، ومخرجُ الطوارئ مسموع', () {
      expect(scopedAnalysesReadsEnabled(const {}), isTrue,
          reason: 'غائبٌ ⇒ يتبع الافتراضَ الجديد، وإلا لم يصل أحداً '
              '(أجهزةُ المالك لا تحمل المفتاح — درسُ م288)');
      expect(scopedAnalysesReadsEnabled(const {'scopedAnalysesReads': true}),
          isTrue);
      expect(scopedAnalysesReadsEnabled(const {'scopedAnalysesReads': false}),
          isFalse,
          reason: 'صريحُ false يُطفئ لحظياً بلا تحديثِ نسخة');
      // 🔴 درسُ م288 حرفياً: النوعُ الغريبُ يسقط إلى **السلوك القديم**،
      // فمحاولةُ إطفاءٍ بقيمةٍ خاطئةِ النوع لا تفعل عكسَ مقصودها.
      for (final bad in <Object>['false', 'true', 0, 1, '']) {
        expect(scopedAnalysesReadsEnabled({'scopedAnalysesReads': bad}), isFalse,
            reason: 'نوعٌ لا نثق به («$bad») ⇒ مطفأٌ لا مُشغَّل');
      }
    });

    test('٢ — 🔴 الترشيحُ على الوجود: القيمةُ `true` أو `1` أو نصّاً كلُّها تُقرأ',
        () {
      // هذا **الشاهدُ السالبُ الأهمّ**. أوّلُ صياغةٍ للاستعلام كانت
      // `json_extract(...) = 1`، وهي تعمل على بياناتٍ حديثةٍ وتفقد صفوفاً
      // كُتبت بصيغةٍ أخرى — عطلٌ لا يظهر إلا على قاعدةٍ مختلطةِ العمر،
      // **وحين يظهر يكون رقماً ماليّاً ناقصاً في السجل**.
      write('a-bool', {
        'name': 'أ',
        'date': '2026-08-01',
        'isAnalysis': true,
        'amount': 100,
      });
      write('a-num', {
        'name': 'ب',
        'date': '2026-08-02',
        'isAnalysis': 1,
        'amount': 200,
      });
      write('a-str', {
        'name': 'ج',
        'date': '2026-08-03',
        'isAnalysis': 'true',
        'amount': 300,
      });
      // وصفٌّ عاديٌّ بلا علمٍ إطلاقاً — لا يُقرأ ولا يُعرض.
      write('plain', {'name': 'د', 'date': '2026-08-04', 'amount': 400});

      final scoped = repos.records.getWhereJsonFlagPresent('isAnalysis');
      expect(scoped.map((r) => '${r['id']}').toSet(),
          {'a-bool', 'a-num', 'a-str'},
          reason: '🔴 الترشيحُ على الوجود يجب أن يمسك الأنواعَ الثلاثة');

      // والمخرجُ النهائيُّ مطابقٌ للمسار الكامل حرفياً.
      final fromFull = analysesRegistryRows(repos.records.getAll());
      final fromScoped = analysesRegistryRows(scoped);
      expect(fromScoped.map((r) => '${r['id']}').toList(),
          fromFull.map((r) => '${r['id']}').toList(),
          reason: 'نفسُ الصفوف بنفسِ الترتيب');
    });

    test('٣ — 🔴 القيمةُ الكاذبةُ تُقرأ ثم يرفضها `jsTruthy` — لا تُحكم في SQL',
        () {
      // فرقٌ دقيقٌ يفصل «ما يُقرأ» عن «كيف يُحكم». صفٌّ فيه
      // `isAnalysis: false` **يُقرأ** (المفتاحُ موجود) ثم يرفضه `jsTruthy`
      // في Dart. ولو نُقل الحكمُ إلى SQL لتغيّر السلوكُ في حالاتٍ حدّية.
      // والمهمُّ: **النتيجةُ النهائيةُ واحدةٌ في المسارين**.
      write('f-false', {'name': 'هـ', 'date': '2026-08-05', 'isAnalysis': false});
      write('t-true', {
        'name': 'و',
        'date': '2026-08-06',
        'isAnalysis': true,
        'amount': 500,
      });

      final scoped = repos.records.getWhereJsonFlagPresent('isAnalysis');
      expect(scoped.length, 2, reason: 'الاثنان يُقرآن — الترشيحُ على الوجود');

      final out = analysesRegistryRows(scoped);
      expect(out.map((r) => '${r['id']}').toList(), ['t-true'],
          reason: '`jsTruthy` هو الحكم — والكاذبُ يُستبعد في Dart');
      expect(analysesRegistryRows(repos.records.getAll())
              .map((r) => '${r['id']}')
              .toList(),
          ['t-true'],
          reason: '🔴 المسارُ الكاملُ يعطي النتيجةَ نفسَها');
    });

    test('٤ — المحذوفُ لا يُقرأ في المسارين', () {
      write('keep', {
        'name': 'ز',
        'date': '2026-08-07',
        'isAnalysis': true,
        'amount': 600,
      });
      write('gone', {
        'name': 'ح',
        'date': '2026-08-08',
        'isAnalysis': true,
        'amount': 700,
      });
      repos.records.delete('gone');

      expect(
          repos.records
              .getWhereJsonFlagPresent('isAnalysis')
              .map((r) => '${r['id']}')
              .toSet(),
          {'keep'});
      expect(
          analysesRegistryRows(repos.records.getAll())
              .map((r) => '${r['id']}')
              .toSet(),
          {'keep'},
          reason: 'المسارُ الكاملُ يوافق');
    });

    test('٥ — 🔴 لا يُبنى استعلامٌ من اسمِ حقلٍ غيرِ موثوق', () {
      // حراسةُ حقنٍ: الاسمُ ثابتٌ في الكود، والتحققُ هنا يمنع أن يصير
      // غداً مأخوذاً من مُدخلٍ بلا أن يلاحظ أحد.
      for (final bad in [
        "isAnalysis') IS NOT NULL OR 1=1 --",
        'is Analysis',
        '',
        '1abc',
        'a.b',
      ]) {
        expect(() => repos.records.getWhereJsonFlagPresent(bad),
            throwsA(isA<ArgumentError>()),
            reason: 'اسمٌ غيرُ مقبولٍ («$bad») يجب أن يُرفض لا أن يُنفَّذ');
      }
      // والاسمُ السليمُ يعمل.
      expect(() => repos.records.getWhereJsonFlagPresent('isAnalysis'),
          returnsNormally);
    });

    test('٦ — الترشيحُ يقرأ **كلَّ** حقولِ الصف لا مشروعاً منها', () {
      // درسُ م283/م284: القراءةُ «النحيفة» كسرت أنواعاً وأفقدت حقولاً.
      // فهذا الترشيحُ `SELECT *` بقصد — ويُحرس أنّ الصفَّ مطابقٌ حقلاً بحقل.
      write('rich', {
        'name': 'ط',
        'date': '2026-08-09',
        'isAnalysis': true,
        'amount': 800,
        'payment': 'cash',
        'clinic': 'ع١',
        'analysisName': 'صورة',
        'notes': 'ملاحظة',
      });
      final full = analysesRegistryRows(repos.records.getAll()).single;
      final scoped =
          analysesRegistryRows(repos.records.getWhereJsonFlagPresent('isAnalysis'))
              .single;
      final missing = <String>[];
      for (final k in full.keys) {
        if (!scoped.containsKey(k)) {
          missing.add('مفقودٌ: $k');
        } else if ('${full[k]}' != '${scoped[k]}') {
          missing.add('مختلفٌ: $k («${full[k]}» ≠ «${scoped[k]}»)');
        }
      }
      expect(missing, isEmpty,
          reason: '🔴 حقلٌ مفقودٌ أو مختلفٌ ⇒ لا يُشحن');
    });
  });
}
