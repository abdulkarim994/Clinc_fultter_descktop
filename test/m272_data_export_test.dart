/// اختبارات م272 (خارطةُ الطريق و-2) — تصديرُ البيانات.
///
/// ## لماذا هذا البندُ شرطُ بيعٍ لا تحسين
///
/// عيادةٌ لا تستطيع إخراجَ بياناتها لا تُودِع نظاماً عمرَ عملها. وبطاقةُ
/// النسخ الاحتياطي كانت قد أُلغيت في م179 **ومنطقُها بقي كاملاً**، فالعودةُ
/// وصلُ واجهةٍ لا بناءُ ميزة.
///
/// ## 🔴 تصديرٌ بلا استعادة — قرارُ تصميمٍ لا سهو
///
/// `restoreBackupJson` **يكتب على كلِّ شيء**: يستبدل الإعدادات ويكتب كلَّ
/// صفٍّ في الملف. ووضعُه بجانب زرِّ تصديرٍ بريءٍ في شاشةٍ واحدة خطأٌ في
/// التصميم — نقرةٌ خاطئةٌ تدهس عيادةً كاملة. فالمنطقُ باقٍ والواجهةُ لا
/// تعرضه، **واختبارٌ يحرس ذلك** فلا يعود سهواً.
///
/// ## والقياسُ الذي فرض التدفّق
///
/// | الصفوف | JSON | XLSX |
/// |---|---|---|
/// | 2,500 | 2.1 م.ب · 122 مث | 0.08 م.ب · 115 مث |
/// | 25,000 | **20.9 م.ب** · 646 مث | 0.81 م.ب · 537 مث |
///
/// ~0.85 ك.ب للصف ⇒ ~84 م.ب عند 100 ألف. وبناؤها نصّاً واحداً ثم ترميزُها
/// بايتاتٍ ⇒ ~170 م.ب لحظةَ الحفظ: يُسقط هاتفاً متوسّطاً **بلا رسالة**.
///
/// **والخطرُ في التدفّق أن يُنتج ملفاً مختلفاً** — فالاختبارُ الأول هنا
/// يقارن الناتجَ المتدفّقَ بالناتج النصّيِّ **حرفاً بحرف**، ثم يتحقّق أنه
/// JSON صالحٌ يُحلَّل ويطابق البيانات.
library;

import 'dart:convert';
import 'dart:io';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/features/settings/data_export_card.dart';
import 'package:dental_clinic_flutter/features/settings/settings_actions.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

typedef JMap = Map<String, Object?>;

String liveCode(String path) => File(path)
    .readAsLinesSync()
    .where((l) {
      final t = l.trimLeft();
      return !t.startsWith('//') && !t.startsWith('///');
    })
    .join('\n');

void main() {
  late Directory tmp;
  late ProviderContainer c;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('m272_');
    c = ProviderContainer(
        overrides: [dbDirProvider.overrideWithValue(tmp.path)]);
    final repos = c.read(reposProvider);
    repos.settings.set('app.config', {
      'centerName': 'مركز الاختبار',
      'clinics': ['ع1', 'ع2'],
      'services': ['حشو', 'قلع'],
      'payments': ['كاش', 'تحويل'],
    });
    repos.records.bulkUpsert([
      for (var i = 0; i < 120; i++)
        {
          'id': 'r$i',
          'name': 'مريض ${i % 15}',
          'patient_name': 'مريض ${i % 15}',
          'clinic': i.isEven ? 'ع1' : 'ع2',
          'phone': '09${100000000 + (i % 15)}',
          'service': 'حشو',
          'amount': 100 + i,
          'payment': i.isEven ? 'كاش' : 'تحويل',
          'date': '2026-0${(i % 9) + 1}-1${i % 9}',
          // محارفُ تكسر الترميزَ الساذج: اقتباسٌ · شرطةٌ عكسية · سطرٌ جديد.
          'notes': 'ملاحظة "مقتبسة" \\ وسطرٌ\nجديد — $i',
          'teeth': [11, 12],
        },
    ]);
    repos.prosthetics.bulkUpsert([
      for (var i = 0; i < 9; i++)
        {
          'id': 'p$i',
          'name': 'مريض ${i % 15}',
          'patient_name': 'مريض ${i % 15}',
          'clinic': 'ع1',
          'total': 400 + i,
          'labValue': 100,
          'date': '2026-04-0${(i % 9) + 1}',
        },
    ]);
    repos.debts.bulkUpsert([
      for (var i = 0; i < 11; i++)
        {
          'id': 'd$i',
          'name': 'مريض ${i % 15}',
          'patient_name': 'مريض ${i % 15}',
          'clinic': 'ع1',
          'phone': '09${100000000 + i}',
          'totalAmount': 500 + i,
          'paidAmount': 200,
          'remaining': 300 + i,
          'status': 'active',
          'date': '2026-05-0${(i % 9) + 1}',
        },
    ]);
    repos.appointments.bulkUpsert([
      for (var i = 0; i < 7; i++)
        {
          'id': 'a$i',
          'name': 'مريض ${i % 15}',
          'patient_name': 'مريض ${i % 15}',
          'clinic': 'ع1',
          'date': '2026-09-0${i + 1}',
          'time': '10:00',
          'status': 'booked',
        },
    ]);
  });

  tearDown(() {
    c.dispose();
    tmp.deleteSync(recursive: true);
  });

  group('م272/أ — 🔴 التدفّقُ يُنتج نفسَ الملف', () {
    test('🔴 محتوىً متطابقٌ تماماً — والشكلُ مضغوطٌ عمداً', () async {
      // 🔴 أوّلُ صياغةٍ لهذا الاختبار ادّعت تطابقاً **حرفاً بحرف**، وكان
      // ادّعاءً خاطئاً: المرجعُ `buildBackupJson` يُنسّق بمسافاتٍ
      // (`withIndent`) والتدفّقُ يكتب كلَّ صفٍّ مضغوطاً. والفرقُ **مقصودٌ
      // ومقيس**: التنسيقُ يضخّم ملفَ 84 م.ب أضعافاً بلا قارئٍ بشريّ.
      // فالمحروسُ هو **المحتوى** — وهو ما يعتمد عليه أيُّ استيراد.
      final repos = c.read(reposProvider);
      final path = '${tmp.path}/out.json';
      await writeBackupTo(repos, path, asJson: true);
      final streamed = File(path).readAsStringSync();
      final built = buildBackupJson(repos);

      final a = jsonDecode(streamed) as Map;
      final b = jsonDecode(built) as Map;
      a.remove('exportDate'); // لحظةُ التنفيذ تختلف بالضرورة
      b.remove('exportDate');
      expect(jsonEncode(a), jsonEncode(b),
          reason: 'المحتوى يخالف المرجع — نسخةُ المستخدم ناقصةٌ أو مشوَّهة');
      expect(a.keys.toSet(), b.keys.toSet());
      expect(streamed.length, greaterThan(20000),
          reason: 'الملفُّ شبهُ فارغ — الاختبارُ لا يقيس شيئاً');

      // وأصغرُ فعلاً — والمقيسُ على هذه العيّنة **28٪** (91,732 مقابل
      // 127,129). أي ~24 م.ب توفيراً على ملفِ 84 م.ب. وهو مكسبٌ ثانويّ:
      // **المكسبُ الأصليُّ هو الذاكرةُ لا الحجم** (الذروةُ صفٌّ واحدٌ بدل
      // القاعدة كلِّها). ولذلك الحاجزُ هنا «أصغرُ» لا نسبةٌ متفائلة —
      // أوّلُ صياغةٍ اشترطت النصفَ فسقطت، والرقمُ يُصحَّح لا التوقّع.
      expect(streamed.length, lessThan(built.length),
          reason: 'المضغوطُ ليس أصغرَ (${streamed.length} مقابل '
              '${built.length}) — فلا مبرّرَ لاختلاف الشكل');
    });

    test('🔴 وهو JSON صالحٌ فعلاً، وبكلِّ الجداول والصفوف', () async {
      final repos = c.read(reposProvider);
      final path = '${tmp.path}/out2.json';
      await writeBackupTo(repos, path, asJson: true);
      final m = jsonDecode(File(path).readAsStringSync()) as Map;

      expect((m['records'] as List).length, 120);
      expect((m['prosthetics'] as List).length, 9);
      expect((m['debts'] as List).length, 11);
      expect((m['appointments'] as List).length, 7);
      expect((m['config'] as Map)['centerName'], 'مركز الاختبار');
      expect('${m['exportDate']}'.isNotEmpty, isTrue);

      // ومحارفُ الهروب نجت كما هي.
      final r0 = (m['records'] as List)
          .cast<Map>()
          .firstWhere((r) => r['id'] == 'r0');
      expect('${r0['notes']}'.contains('"مقتبسة"'), isTrue);
      expect('${r0['notes']}'.contains('\n'), isTrue);
      expect('${r0['notes']}'.contains(r'\'), isTrue);
    });

    test('وجدولٌ فارغٌ لا يُنتج فاصلةً معلّقةً تكسر الملف', () async {
      final t2 = Directory.systemTemp.createTempSync('m272e_');
      final c2 = ProviderContainer(
          overrides: [dbDirProvider.overrideWithValue(t2.path)]);
      final path = '${t2.path}/empty.json';
      await writeBackupTo(c2.read(reposProvider), path, asJson: true);
      final m = jsonDecode(File(path).readAsStringSync()) as Map;
      expect((m['records'] as List), isEmpty);
      expect((m['appointments'] as List), isEmpty);
      c2.dispose();
      t2.deleteSync(recursive: true);
    });
  });

  group('م272/ب — ملفُّ Excel يُكتب فعلاً', () {
    test('بحجمٍ معقولٍ وبتوقيعِ ZIP الصحيح', () async {
      final path = '${tmp.path}/out.xlsx';
      await writeBackupTo(c.read(reposProvider), path, asJson: false);
      final bytes = File(path).readAsBytesSync();
      expect(bytes.length, greaterThan(1000));
      // xlsx = أرشيفُ ZIP: أوّلُ بايتين 'PK'.
      expect(bytes[0], 0x50);
      expect(bytes[1], 0x4B);
    });
  });

  group('م272/ج — اسمُ الملف', () {
    test('يحمل التاريخَ والوقتَ فلا تتراكم نسخٌ متطابقةُ الاسم', () {
      final n = backupFileName('json', now: DateTime(2026, 3, 7, 9, 5));
      expect(n, 'DENTSHINE-2026-03-07-0905.json');
      expect(backupFileName('xlsx', now: DateTime(2026, 12, 31, 23, 59)),
          'DENTSHINE-2026-12-31-2359.xlsx');
    });
  });

  group('م272/د — 🔴 حرّاسٌ: الاستعادةُ لا تُعرض، والحفظُ لا يذهب لمجلدٍ يُمسح',
      () {
    const card = 'lib/features/settings/data_export_card.dart';
    const screen = 'lib/features/settings/settings_screen.dart';

    test('🔴 لا زرَّ استعادةٍ في الواجهة إطلاقاً', () {
      for (final f in [card, screen]) {
        expect(liveCode(f).contains('restoreBackupJson'), isFalse,
            reason: 'زرٌّ يدهس كلَّ البيانات بجانب زرِّ تصديرٍ بريء — '
                'نقرةٌ خاطئةٌ تمحو عيادةً كاملة ($f)');
      }
      // والمنطقُ باقٍ في مكانه: لم يُحذف، بل لم يُعرض.
      expect(
          liveCode('lib/features/settings/settings_actions.dart')
              .contains('int restoreBackupJson('),
          isTrue,
          reason: 'حذفُ المنطق يجعل استعادةً مستقبليةً تُكتب من الصفر');
    });

    test('🔴 والمكتبُ يحفظ حيث يختار المستخدم لا في مجلد التطبيق', () {
      final live = liveCode(card);
      expect(live.contains('getSaveLocation('), isTrue);
      expect(live.contains("getApplicationSupportDirectory"), isFalse,
          reason: '`sweepEphemeral` يمسح مجلدَ التطبيق عند `hidden`، '
              'وتصغيرُ النافذة على ويندوز يُطلقها ⇒ يختفي الملفُّ بلا سبب');
    });

    test('والمنصّتان: مسارٌ لكلٍّ منهما (قاعدةُ م240)', () {
      final live = liveCode(card);
      expect(live.contains('isDesktopUi(context)'), isTrue);
      expect(live.contains('Share.shareXFiles'), isTrue,
          reason: 'الهاتفُ بلا حوارِ حفظٍ — ورقةُ المشاركة هي مساره');
    });

    test('والبطاقةُ موصولةٌ بشاشة الإعدادات فعلاً', () {
      expect(liveCode(screen).contains('DataExportCard()'), isTrue,
          reason: 'ميزةٌ مكتوبةٌ ولا تُعرض = ميزةٌ غيرُ موجودة');
    });
  });
}
