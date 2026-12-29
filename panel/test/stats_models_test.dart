/// اختبارات نماذج العدّادات — التحويل من شكل النظام المعتمد على الخادم
/// (admin_monitor_snapshot + قسم r2 من دالة الحافة) والتنسيق العربي.
library;

import 'package:control_panel/stats_models.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('MonitorSnapshot.fromJson', () {
    test('يقرأ كل الأقسام من الشكل الحقيقي للخادم', () {
      final s = MonitorSnapshot.fromJson({
        'users': {
          'total': 4,
          'active_now': 2,
          'new_today': 1,
          'new_week': 4,
          'new_month': 4,
          'banned': 0,
          'frozen': 1,
          'expiring_soon': 2,
        },
        'subscriptions': {'active': 3, 'trial': 1, 'expired': 0},
        'db': {'size_bytes': 28314771, 'limit_bytes': 524288000},
        'supabase_storage': {
          'used_bytes': 0,
          'objects': 0,
          'limit_bytes': 5368709120,
        },
        'storage_totals': {'used_bytes': 1048576, 'file_count': 55},
        'r2': {
          'configured': true,
          'used_bytes': 2147483648,
          'objects': 120,
          'limit_bytes': 10737418240,
        },
        'generated_at': '2026-08-05T10:00:00Z',
      });
      expect(s.usersTotal, 4);
      expect(s.activeNow, 2);
      expect(s.newToday, 1);
      expect(s.frozen, 1);
      expect(s.expiringSoon, 2);
      expect(s.subsActive, 3);
      expect(s.subsTrial, 1);
      expect(s.dbBytes, 28314771);
      expect(s.dbRatio, closeTo(0.054, 0.001));
      expect(s.sbStorageLimitBytes, 5368709120);
      expect(s.r2Configured, isTrue);
      expect(s.r2Bytes, 2147483648);
      expect(s.r2Ratio, closeTo(0.2, 0.001));
      expect(s.r2TrackedFiles, 55);
      expect(s.r2FromFallback, isFalse);
    });

    test('غياب قسم r2 (مسار RPC الاحتياطي) لا يكسر شيئاً', () {
      final s = MonitorSnapshot.fromJson({
        'users': {'total': '9'},
        'db': {'size_bytes': 1},
      }, fromFallback: true);
      expect(s.usersTotal, 9);
      expect(s.r2Configured, isFalse);
      expect(s.r2FromFallback, isTrue);
      // الحدود الغائبة تعود لقيم الحصص المعروفة — لا قسمة على صفر.
      expect(s.dbLimitBytes, 524288000);
      expect(s.sbStorageLimitBytes, 5368709120);
      expect(s.r2LimitBytes, 10737418240);
      expect(s.dbRatio, greaterThanOrEqualTo(0));
    });

    test('يتسامح مع الأعداد نصوصاً (jsonb عبر REST)', () {
      final s = MonitorSnapshot.fromJson({
        'subscriptions': {'active': '7'},
      });
      expect(s.subsActive, 7);
      expect(s.usersTotal, 0);
    });
  });

  group('humanBytes', () {
    test('تدرّج الوحدات العربية', () {
      expect(humanBytes(512), '512 ب');
      expect(humanBytes(2048), '2.0 ك.ب');
      expect(humanBytes(28314771), '27.0 م.ب');
      expect(humanBytes(5368709120), '5.00 غ.ب');
    });
  });
}
