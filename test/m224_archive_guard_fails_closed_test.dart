/// م224 — **حارسُ المؤشر يفشل مغلقاً**: حراسةُ القرار في المستودع.
///
///  الثغرةُ التي أُغلقت (كشفها م223/مرحلة صفر بالقياس الحيّ): الدالةُ
///  الخادميةُ `archive_rows` كانت تُعطي حارسَ المؤشر **أقصى قيمة bigint**
///  عند غياب كلِّ مؤشر (لا جهازَ نشطاً ولا `p_caller_txid`) — فيمرّ الشرطُ
///  دائماً ويسقط **حارسُ الجهاز الغائب** فتُحذف من الخادم صفوفٌ لم تبلغ
///  أيَّ جهاز، مع أن رأسَ `cold_archive.dart` ينصّ على «فشلٍ مغلقٍ في كل
///  خطوة». صار الحارسُ صفراً: لا أرشفةَ حتى يُعرَف تقدّمُ جهازٍ واحد.
///
///  **لماذا الحراسةُ هنا ملفّيةٌ وسلوكية معاً:** الإصلاحُ نفسُه SQL على
///  القاعدة ولا يُنفَّذ في Dart، فيُحرَس سجلُّه. أمّا الشرطُ الذي يجعل
///  الإصلاحَ غيرَ مؤثِّرٍ على المسار الشرعي — **أن العميلَ يمرّر مؤشرَه
///  دائماً** — فهو سلوكُ Dart، ويُحرَس سلوكياً: لو حُذف تمريرُ المؤشر يوماً
///  لصار كلُّ جهازٍ عاجزاً عن الأرشفة (فشلٌ مغلقٌ صامت)، وهذا الاختبارُ
///  يُسقط ذلك التغيير.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/data/sync/archive/cold_archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  group('م224/١ — سجلُّ هجرة 0083 وأدلّتُها', () {
    late String sql;

    setUpAll(() {
      final f = File(p.join('supabase', 'migrations',
          '0083_archive_rows_guard_fails_closed.sql'));
      expect(f.existsSync(), isTrue,
          reason: 'سجلُّ الهجرة جزءٌ من المستودع — حذفُه يفقد أثرَ التغيير');
      sql = f.readAsStringSync();
    });

    test('يوثّق الجذرَ برقمه لا بالوصف', () {
      // القيمةُ التي كانت تُعطى للحارس هي جوهرُ العطل.
      expect(sql, contains('9223372036854775807'),
          reason: 'أقصى قيمة bigint — هي ما كان يُبطل الحارس');
      expect(sql, contains('v_guard := 0'), reason: 'والبديلُ المغلق');
      expect(sql, contains('archive_rows'));
    });

    test('يوثّق التناقضَ مع فلسفةِ الملفِّ المعلنة', () {
      expect(sql, contains('cold_archive.dart'));
      expect(sql, contains('فشل مغلق'),
          reason: 'الحجّةُ ليست ذوقاً — الملفُّ ينصّ عليها حرفياً');
    });

    test('يوثّق برهانَ «لا يكسر شيئاً» مقيساً لا مدّعى', () {
      expect(sql, contains('cron'), reason: 'لا مهمةَ مجدولةً تنادي الدالة');
      expect(sql, contains('callerTxid'),
          reason: 'العميلُ يمرّر المؤشرَ دائماً — هذا سببُ الأمان');
      expect(sql, contains('service_role'), reason: 'قائمةُ الصلاحيات المقيسة');
    });

    test('يوثّق البرهانَ الحيَّ بحالتيه الحاسمتين', () {
      // T7: الثغرةُ أُغلقت. T9: المسارُ الشرعيُّ لم يُكسر. كلتاهما لازمة.
      expect(sql, contains('T7'));
      expect(sql, contains('T9'));
      expect(sql, contains('الصفُّ محفوظ'));
      // وبقيةُ الحرّاس أُثبتت سليمةً بعد الرقعة لا قبلها فقط.
      for (final t in ['T1', 'T2', 'T3', 'T4', 'T5', 'T6']) {
        expect(sql, contains(t), reason: 'الحارسُ $t مُثبتٌ بعد الاعتماد');
      }
    });

    test('التسلسلُ متّصلٌ ولا تكرارَ لرقم الهجرة', () {
      final names = Directory('supabase/migrations')
          .listSync()
          .map((e) => p.basename(e.path))
          .where((n) => n.endsWith('.sql'))
          .toList();
      expect(names.where((n) => n.startsWith('0083')).length, 1);
      expect(names.any((n) => n.startsWith('0082')), isTrue,
          reason: 'التسلسلُ متّصلٌ — 0082 سابقتُها');
    });
  });

  group('م224/٢ — الشرطُ الذي يجعل الإصلاحَ غيرَ مؤثِّرٍ على المسار الشرعي',
      () {
    late String src;

    setUpAll(() {
      src = File('lib/data/sync/archive/cold_archive.dart').readAsStringSync();
    });

    test('العميلُ يمرّر مؤشرَه إلى نداء الأرشفة — دائماً وبلا شرط', () {
      final i = src.indexOf('transport.archiveRows(');
      expect(i, greaterThan(0), reason: 'موضعُ النداء قائم');
      final call = src.substring(i, src.indexOf(');', i));
      expect(call.contains('callerTxid: _cursor'), isTrue,
          reason: 'بعد م224 صار هذا التمريرُ **شرطَ عملِ الأرشفة أصلاً**: '
              'حذفُه يجعل الحارسَ صفراً فلا يُؤرشف جهازٌ شيئاً أبداً');
      // ولا شرطيةَ تجعله عدماً في مسارٍ ما.
      expect(call.contains('callerTxid: null'), isFalse);
      expect(call.contains('?_cursor'), isFalse);
    });

    test('المؤشرُ عددٌ غيرُ قابلٍ للعدم ⇒ لا يصل الخادمَ فارغاً', () {
      final i = src.indexOf('int get _cursor');
      expect(i, greaterThan(0),
          reason: 'النوعُ `int` لا `int?` هو ما يمنع الفراغ');
      final body = src.substring(i, src.indexOf(';', i));
      // تراجعٌ إلى صفرٍ عند غياب القيمة — صفرٌ مغلقٌ لا فارغٌ مفتوح.
      expect(body.contains('?? 0') || body.contains('?? 0)'), isTrue,
          reason: 'الغيابُ يعطي صفراً (مغلقاً) لا null (مفتوحاً)');
    });

    test('أرضيةُ العمرِ تُرسَل من السياسة لا من رقمٍ سائب', () {
      final i = src.indexOf('transport.archiveRows(');
      final call = src.substring(i, src.indexOf(');', i));
      expect(call.contains('minAgeDays: policy.serverMinAgeDays'), isTrue);
      expect(const ArchivePolicy().serverMinAgeDays, greaterThanOrEqualTo(90),
          reason: 'والخادمُ يفرض GREATEST(القيمة, 90) بنفسه');
    });

    test('النافذةُ والتفعيلُ لم يتغيّرا بهذا الميلستون', () {
      expect(ColdArchive.kFixedWindowDays, 180);
      expect(const ArchivePolicy().maxRowsPerRun, 5000);
      expect(const ArchivePolicy().appointmentsDays, 120);
    });
  });
}
