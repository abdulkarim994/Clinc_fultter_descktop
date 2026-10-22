/// المرحلة 10 (د) — ربط الموظف بعياداته (قرار المالك ج).
///
///   أ) الحقل `clinics` في صف `staff:<id>`: ذهابٌ وإياب، وصفٌّ قديم بلا الحقل = الكل،
///      وupsert لاحقٌ لا يُسقطه، والقائمة الفارغة تُزيل الحقل.
///   ب) الترشيح: عيادات الموظف، وتقاطعها مع عيادات العضوية (membership ∩ staff)،
///      وعلى مزوّدَي القوائم المشتركَين (clinicsProvider / writableClinicsProvider).
library;

import 'dart:io';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/data/cloud/membership_transport.dart';
import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/features/staff/staff_clinics.dart';
import 'package:dental_clinic_flutter/features/staff/staff_session.dart'
    show currentStaffProvider;
import 'package:dental_clinic_flutter/features/staff/staff_store.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

Membership _clinicMember(List<String> clinics) => Membership(
      tenantId: 'tenant-1',
      role: 'clinic',
      clinics: clinics,
      active: true,
      leaseDays: 7,
      lastRenewedAt: null,
      epoch: 0,
      isOwner: false,
    );

void main() {
  group('أ — حقل clinics في StaffStore', () {
    late Directory tmp;
    late LocalDb db;
    late Repositories repos;
    late StaffStore store;

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('p10d_staff_');
      db = LocalDb.open(p.join(tmp.path, 'dental_clinic_offline.db'));
      db.setOwnerUid('u1');
      repos = Repositories(db);
      store = StaffStore(repos.settings);
    });
    tearDown(() {
      db.close();
      tmp.deleteSync(recursive: true);
    });

    test('ذهابٌ وإياب: الحفظ ثم القراءة عبر listAll/clinicsOf (الترتيب مرتَّب، بلا تكرار)', () {
      final id = store.upsert(username: 'sara', name: 'سارة', role: 'staff');
      store.setClinics(id, ['عيادة 2', ' عيادة 1 ', 'عيادة 2', '']);
      expect(store.clinicsOf(id), ['عيادة 1', 'عيادة 2']);
      final row = store.listAll().singleWhere((u) => u['id'] == id);
      expect(staffClinicsOf(row), ['عيادة 1', 'عيادة 2']);
      // الحقل داخل القيمة نفسها (value.clinics على الخادم) لا صفٍّ منفصل.
      final raw = repos.settings.get(StaffStore.rowKey(id)) as Map;
      expect(raw['clinics'], ['عيادة 1', 'عيادة 2']);
      expect(raw['username'], 'sara', reason: 'بقية الحقول لم تُمَس');
    });

    test('صفٌّ قديم بلا الحقل = كل العيادات (لا ترحيل)', () {
      repos.settings.set(StaffStore.rowKey('legacy'), {
        'username': 'old',
        'name': 'قديم',
        'role': 'staff',
        'perms': <String, Object?>{},
        'active': true,
      });
      final row = store.listAll().singleWhere((u) => u['id'] == 'legacy');
      expect(row.containsKey('clinics'), isFalse);
      expect(staffClinicsOf(row), isEmpty);
      final all = ['عيادة 1', 'عيادة 2'];
      expect(filterClinicsForStaff(all, row), all);
    });

    test('upsert اللاحق لا يُسقط clinics (…base) وsetPassword كذلك', () {
      final id = store.upsert(username: 'sara', name: 'سارة', role: 'staff');
      store.setClinics(id, ['عيادة 1']);
      store.upsert(id: id, username: 'sara', name: 'سارة م', role: 'staff');
      store.setPassword(id, 'pw1234');
      expect(store.clinicsOf(id), ['عيادة 1']);
    });

    test('القائمة الفارغة تُزيل الحقل (= الكل)، وعدمُ التغيير لا يكتب', () {
      final id = store.upsert(username: 'sara', name: 'سارة', role: 'staff');
      store.setClinics(id, ['عيادة 1']);
      store.setClinics(id, const []);
      final raw = repos.settings.get(StaffStore.rowKey(id)) as Map;
      expect(raw.containsKey('clinics'), isFalse);
      // لا حقل ولا اختيار ⇒ لا كتابة (لا صفَّ متسخاً)؛ ولا استثناء لمعرّفٍ مجهول.
      store.setClinics(id, const []);
      store.setClinics('missing', ['عيادة 1']);
      expect(store.clinicsOf('missing'), isEmpty);
    });

    test('شاهدٌ سالب: صفٌّ بقيمةٍ تالفة (ليست قائمة) لا يُقيِّد أحداً', () {
      expect(staffClinicsOf({'clinics': 'عيادة 1'}), isEmpty);
      expect(staffClinicsOf({'clinics': 5}), isEmpty);
      expect(staffClinicsOf(null), isEmpty);
    });
  });

  group('ب — الترشيح والتقاطع (دوالّ نقية)', () {
    final all = ['عيادة 1', 'عيادة 2', 'عيادة 3'];

    test('موظف بعيادات ⇒ عياداته فقط؛ بلا عيادات ⇒ الكل', () {
      expect(
        filterClinicsForStaff(all, {'clinics': ['عيادة 3', 'عيادة 1']}),
        ['عيادة 1', 'عيادة 3'],
      );
      expect(filterClinicsForStaff(all, {'clinics': <String>[]}), all);
      expect(filterClinicsForStaff(all, null), all);
    });

    test('التقاطع: عضوية {1,2} ∩ موظف {2,3} = {2}', () {
      expect(
        filterClinicsForSession(
          all,
          membership: _clinicMember(['عيادة 1', 'عيادة 2']),
          staff: {'clinics': ['عيادة 2', 'عيادة 3']},
        ),
        ['عيادة 2'],
      );
    });

    test('تقاطعٌ فارغ ⇒ لا شيء (فشلٌ مغلق) — وعضوية بلا عيادات ⇒ لا شيء', () {
      expect(
        filterClinicsForSession(
          all,
          membership: _clinicMember(['عيادة 1']),
          staff: {'clinics': ['عيادة 3']},
        ),
        isEmpty,
      );
      expect(
        filterClinicsForSession(all,
            membership: _clinicMember(const []), staff: null),
        isEmpty,
      );
    });

    test('شواهد سالبة: مالك + موظف بلا عيادات ⇒ الكل؛ مالك + موظف مقيَّد ⇒ عياداته '
        '(الترشيح من الموظف وحده)', () {
      expect(filterClinicsForSession(all, membership: null, staff: null), all);
      expect(
        filterClinicsForSession(all,
            membership: null, staff: {'clinics': ['عيادة 2']}),
        ['عيادة 2'],
      );
    });
  });

  group('ب-2 — مزوّدا القوائم المشتركان (clinicsProvider / writableClinicsProvider)', () {
    late Directory tmp;
    late ProviderContainer c;

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('p10d_prov_');
      c = ProviderContainer(overrides: [
        dbDirProvider.overrideWithValue(tmp.path),
      ]);
      c.read(reposProvider).settings.set('app.config', {
        'clinics': ['عيادة 1', 'عيادة 2', 'عيادة 3'],
      });
      c.read(configRevProvider.notifier).state++;
    });
    tearDown(() {
      c.dispose();
      if (tmp.existsSync()) tmp.deleteSync(recursive: true);
    });

    test('شاهدٌ سالب: بلا موظف مسجَّل ⇒ الثلاث (سلوك اليوم)', () {
      expect(c.read(clinicsProvider), hasLength(3));
      expect(c.read(writableClinicsProvider), hasLength(3));
    });

    test('موظفٌ مسجَّل بعيادتين ⇒ القائمتان تُرشَّحان؛ ويتغيّر الترشيح بتبديل الموظف', () {
      c.read(currentStaffProvider.notifier).state = {
        'id': 's1',
        'username': 'sara',
        'role': 'staff',
        'clinics': ['عيادة 1', 'عيادة 3'],
      };
      expect(c.read(clinicsProvider), ['عيادة 1', 'عيادة 3']);
      expect(c.read(writableClinicsProvider), ['عيادة 1', 'عيادة 3']);
      // موظف آخر بلا عيادات ⇒ الكل.
      c.read(currentStaffProvider.notifier).state = {
        'id': 's2',
        'username': 'omar',
        'role': 'staff',
      };
      expect(c.read(clinicsProvider), hasLength(3));
      expect(c.read(writableClinicsProvider), hasLength(3));
    });
  });

  group('ج — حارسٌ مصدريّ: واجهة الإدارة', () {
    test('محرّر الموظف يحوي «العيادات» والتلميح ويحفظ عبر setClinics', () {
      final src =
          File('lib/features/staff/staff_users_screen.dart').readAsStringSync();
      expect(src, contains("Key('staff-clinics')"));
      expect(src, contains('kStaffClinicsHintAr'));
      expect(src, contains('store.setClinics(id, clinicSel)'));
      expect(kStaffClinicsHintAr, contains('بلا اختيار = كل العيادات'));
      expect(kStaffClinicsHintAr, contains('حساب عيادة'));
    });
  });
}
