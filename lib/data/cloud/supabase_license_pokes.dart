/// م347 — تنفيذُ قناة «تغيّر الاشتراك» فوق Realtime في حزمة Supabase.
///
/// قناةٌ واحدةٌ لكلِّ حساب (`license:<uid>`) تستمع لتغيّرات صفِّ المستخدم في
/// `subscriptions` (الخطة/الحالة/الحدود/الانتهاء) و`storage_usage` (الحصة)
/// — إدراجاً وتحديثاً — وتُصدر نبضةً بلا حمولة. الحسمُ كلُّه عند المستمع عبر
/// `verify_license` الرسمي، فلا يُبنى قرارٌ على محتوى حدثٍ قد يكون جزئياً.
///
/// الإلغاءُ يُزيل القناةَ من العميل (لا تسريبَ اشتراكات عند الخروج/التبديل).
library;

import 'dart:async';

import 'package:supabase_flutter/supabase_flutter.dart';

import '../license/license_pokes.dart';

class SupabaseLicensePokes implements LicensePokeSource {
  SupabaseLicensePokes({SupabaseClient Function()? client})
    : _client = client ?? (() => Supabase.instance.client);

  final SupabaseClient Function() _client;

  @override
  Stream<void> pokes(String uid) {
    late final StreamController<void> ctl;
    late final SupabaseClient client;
    RealtimeChannel? ch;
    ctl = StreamController<void>(
      onListen: () {
        client = _client();
        ch = client.channel('license:$uid');
        for (final table in const ['subscriptions', 'storage_usage']) {
          ch!.onPostgresChanges(
            event: PostgresChangeEvent.all,
            schema: 'public',
            table: table,
            filter: PostgresChangeFilter(
              type: PostgresChangeFilterType.eq,
              column: 'user_id',
              value: uid,
            ),
            callback: (_) {
              if (ch != null && !ctl.isClosed) ctl.add(null);
            },
          );
        }
        ch!.subscribe();
      },
      onCancel: () async {
        final c = ch;
        ch = null;
        if (c != null) {
          try {
            await client.removeChannel(c);
          } catch (_) {
            /* أفضل جهد — العميلُ قد يكون مغلقاً أصلاً */
          }
        }
        await ctl.close();
      },
    );
    return ctl.stream;
  }
}
