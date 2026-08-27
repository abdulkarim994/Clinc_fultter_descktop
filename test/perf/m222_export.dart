/// م222 — تصديرُ الـ20 ألف صفٍّ بشكلِ `sync_rows` للرفع على الإنتاج.
///
///  `payload` يُبنى **كما يبنيه `buildOp` حرفياً**: الصفُّ مسطَّحٌ (الأعمدةُ
///  والمدوّنةُ مدموجتان) بلا `data` ولا `_dirty` ولا `server_seq` ولا
///  `owner_uid`، وكلُّ الأعلام أعدادٌ 0/1. فالعميلُ يسحبها ويقرؤها كصفوفٍ
///  حقيقيةٍ تماماً.
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'm222_data.dart';

const _uid = '0bb0732b-7101-4175-933b-ebc6cac0c539';

/// مفاتيحُ محليةٌ لا تُرفع أبداً (نفسُ قائمةِ `buildOp`).
const _strip = {'data', '_dirty', 'server_seq', 'owner_uid', '_deleted'};

void main() {
  test('م222 — تصديرُ 20 ألف صفٍّ إلى NDJSON', () {
    final gen = M222Generator(total: 20000).build();
    final out = File('/agent/workspace/m222_export.ndjson');
    final buf = StringBuffer();
    var n = 0;
    final byEntity = <String, int>{};
    final clinics = <String>{};

    for (final e in gen.rows.entries) {
      for (final row in e.value) {
        // تسطيحٌ: المدوّنةُ تعلو الأعمدةَ عند التصادم (كما في القراءة).
        final flat = <String, Object?>{};
        for (final kv in row.entries) {
          if (_strip.contains(kv.key)) continue;
          flat[kv.key] = kv.value;
        }
        final blobStr = row['data'];
        if (blobStr is String && blobStr.isNotEmpty) {
          final blob = jsonDecode(blobStr) as Map<String, Object?>;
          flat.addAll(blob);
        }
        // حارسٌ: لا قيمةَ منطقيةً في الحمولة (تُفسد تقاريرَ الخادم).
        for (final kv in flat.entries) {
          if (kv.value is bool) {
            throw StateError('قيمةٌ منطقية في ${e.key}/${kv.key}');
          }
        }
        final clinic = '${flat['clinic'] ?? flat['clinic_id'] ?? ''}';
        if (clinic.isNotEmpty) clinics.add(clinic);
        buf.writeln(jsonEncode({
          'user_id': _uid,
          'entity': e.key,
          'id': row['id'],
          'payload': flat,
          'clinic_id': row['clinic_id'],
          'hlc': row['_hlc'],
          'deleted': false,
          'origin': row['_origin'],
        }));
        n++;
      }
      byEntity[e.key] = e.value.length;
    }
    out.writeAsStringSync(buf.toString());

    // حرّاسٌ قبل أن يُرفع شيء.
    expect(n, 20000);
    expect(byEntity.values.fold<int>(0, (a, b) => a + b), 20000);
    expect(clinics.difference(kM222Clinics.toSet()), isEmpty,
        reason: 'عيادةٌ خارج الثلاثِ القائمة — ممنوع');
    stdout.writeln('\n✅ صُدِّر $n صفاً · $byEntity · عيادات: $clinics');
    stdout.writeln('📄 ${out.path} — ${out.lengthSync()} بايت\n');
  });
}
