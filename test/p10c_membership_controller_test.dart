/// المرحلة 10 — متحكّم العضوية (membershipProvider) على حاوية Riverpod حقيقية.
///
///   أ) التجديد: عند الدخول، وبحدّ 12 ساعة (ساعة ثابتة)، وتهدئة المحاولات.
///   ب) عقد الإيجار: انتهاؤه يقفل (بلا مسح)، والتجديد يفتح.
///   ج) الإيقاف: يُحفظ ويبقى بعد «إعادة التشغيل»، والخروج من شاشته ببوابة
///      المرحلة 2 (ممنوعٌ بالمعلّق)، ودخول المالك فوق معلّق العضو مرفوض.
///   د) إعادة التصفير عند تبديل الحساب تشمل membershipProvider.
///   هـ) ترشيح قوائم العيادات + ظهور قسم «حسابات العيادات» للمالك وحده.
library;

import 'dart:convert';
import 'dart:io';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/data/cloud/cloud_config.dart';
import 'package:dental_clinic_flutter/data/cloud/membership_transport.dart';
import 'package:dental_clinic_flutter/data/db/local_db.dart' show LocalDb;
import 'package:dental_clinic_flutter/data/sync/db_sync.dart' show getMetaValue;
import 'package:dental_clinic_flutter/data/sync/entities.dart' show syncEntities;
import 'package:dental_clinic_flutter/features/auth/account_cleaner.dart';
import 'package:dental_clinic_flutter/features/auth/membership_lock.dart';
import 'package:dental_clinic_flutter/features/auth/onboarding_service.dart'
    show setLastUid;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

const _hlc = '1700000000000:0:dtest';

int _count(LocalDb db, String table) =>
    ((db.queryFirst('SELECT COUNT(*) AS n FROM "$table"')?['n'] as num?) ?? 0)
        .toInt();

void _dirtyRecord(LocalDb db, String id, {String? owner}) => db.execute(
      'INSERT INTO records(id, patient_name, amount, date, data, _dirty, _hlc, '
      '_mod, owner_uid) VALUES (?, ?, 250, ?, ?, 1, ?, 1, ?)',
      [id, 'سالم', '2026-01-10', '{}', _hlc, owner],
    );

void _markAllClean(LocalDb db) {
  for (final t in syncEntities) {
    try {
      db.execute('UPDATE "$t" SET _dirty = 0');
    } catch (_) {/* جدولٌ بلا العمود */}
  }
}

Membership _clinicMember({List<String> clinics = const ['عيادة 2'], int lease = 7}) =>
    Membership(
      tenantId: 'tenant-1',
      role: 'clinic',
      clinics: clinics,
      active: true,
      leaseDays: lease,
      lastRenewedAt: null,
      epoch: 0,
      isOwner: false,
    );

const _ownerM = Membership(
  tenantId: '',
  role: 'owner',
  clinics: [],
  active: true,
  leaseDays: 7,
  lastRenewedAt: null,
  epoch: 0,
  isOwner: true,
);

void main() {
  late Directory tmp;
  late DateTime now;
  late FakeMembershipTransport fake;
  late ProviderContainer c;

  ProviderContainer make({bool gate = false, bool cloud = false}) =>
      ProviderContainer(overrides: [
        dbDirProvider.overrideWithValue(tmp.path),
        accountPendingGateProvider.overrideWithValue(gate),
        membershipClockProvider.overrideWithValue(() => now),
        membershipTransportProvider.overrideWithValue(fake),
        if (cloud)
          cloudConfigProvider.overrideWithValue(const CloudConfig(
              supabaseUrl: 'https://x.supabase.co', anonKey: 'anon')),
      ]);

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('p10c_mem_');
    now = DateTime.utc(2026, 3, 1, 8);
    fake = FakeMembershipTransport(_clinicMember())..clock = () => now;
    c = make();
  });
  tearDown(() {
    c.dispose();
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  MembershipController ctl() => c.read(membershipProvider.notifier);

  group('أ — التجديد', () {
    test('عند الدخول يُجدَّد قسرياً ويُخزَّن في sync_meta', () async {
      await c.read(authServiceProvider).register('m@clinic.ly', 'secret12');
      await c.read(authProvider.notifier).login('m@clinic.ly', 'secret12', true);
      await Future<void>.delayed(Duration.zero); // unawaited renew
      expect(fake.renewCalls, 1, reason: 'نداءٌ واحد عند الدخول');
      final st = c.read(membershipProvider);
      expect(st.isMember, isTrue);
      expect(st.membership!.clinics, ['عيادة 2']);
      final db = c.read(localDbProvider);
      expect(getMetaValue(db, kMembershipRenewedKey),
          '${now.millisecondsSinceEpoch}');
      final cached = jsonDecode('${getMetaValue(db, kMembershipCacheKey)}');
      expect((cached as Map)['tenant_id'], 'tenant-1');
    });

    test('بحدّ 12 ساعة: لا نداء قبلها، ونداءٌ بعدها (وforce يتجاوز)', () async {
      expect(await ctl().renewIfDue(force: true), isTrue);
      expect(fake.renewCalls, 1);

      now = now.add(const Duration(hours: 11, minutes: 59));
      expect(await ctl().renewIfDue(), isFalse);
      expect(fake.renewCalls, 1, reason: 'قبل 12 ساعة لا نداء');

      now = now.add(const Duration(minutes: 2)); // 12h01m
      expect(await ctl().renewIfDue(), isTrue);
      expect(fake.renewCalls, 2);

      // شاهدٌ سالب: force يتجاوز الحدّ.
      expect(await ctl().renewIfDue(force: true), isTrue);
      expect(fake.renewCalls, 3);
    });

    test('فشلُ المحاولة يُهدَّأ 15 دقيقة (لا إغراقَ لخادمٍ بلا الدالة)', () async {
      fake.offline = true;
      expect(await ctl().renewIfDue(), isFalse);
      expect(await ctl().renewIfDue(), isFalse);
      expect(fake.renewCalls, 1, reason: 'المحاولة الثانية ضمن التهدئة');
      now = now.add(const Duration(minutes: 16));
      expect(await ctl().renewIfDue(), isFalse);
      expect(fake.renewCalls, 2);
    });

    test('بلا نقل (وضع محلي): لا شيء يحدث ولا عضوية', () async {
      final local = ProviderContainer(overrides: [
        dbDirProvider.overrideWithValue(Directory.systemTemp
            .createTempSync('p10c_local_')
            .path),
        membershipTransportProvider.overrideWithValue(null),
      ]);
      addTearDown(local.dispose);
      expect(
          await local.read(membershipProvider.notifier).renewIfDue(force: true),
          isFalse);
      expect(local.read(membershipProvider).membership, isNull);
      expect(local.read(membershipProvider).locked, isFalse);
    });
  });

  group('ب — عقد الإيجار', () {
    test('انتهاؤه يقفل بلا مسح، والتجديد يفتح', () async {
      expect(await ctl().renewIfDue(force: true), isTrue);
      final db = c.read(localDbProvider);
      _dirtyRecord(db, 'r1', owner: 'm');

      // اليوم السابع بالتمام: مفتوح.
      fake.offline = true;
      now = now.add(const Duration(days: 7));
      ctl().recompute();
      expect(c.read(membershipProvider).leaseExpired, isFalse);

      // بعده بثانية، وبلا إنترنت (محاولة التجديد تفشل): مقفول.
      now = now.add(const Duration(seconds: 1));
      await ctl().renewIfDue(); // يفشل أوفلاين ثم يعيد الحساب
      expect(c.read(membershipProvider).leaseExpired, isTrue);
      expect(c.read(membershipProvider).locked, isTrue);
      expect(_count(db, 'records'), 1, reason: 'القفل لا يمسح شيئاً');

      // الاتصال عاد ⇒ التجديد (زرّ الشاشة/المؤقّت) يفتح.
      fake.offline = false;
      expect(await ctl().retry(), isTrue);
      expect(c.read(membershipProvider).locked, isFalse);
      expect(_count(db, 'records'), 1);
    });

    test('شاهدٌ سالب: المالك لا يُقفل مهما مضى من الوقت', () async {
      fake.current = _ownerM;
      expect(await ctl().renewIfDue(force: true), isTrue);
      now = now.add(const Duration(days: 400));
      ctl().recompute();
      expect(c.read(membershipProvider).isOwner, isTrue);
      expect(c.read(membershipProvider).locked, isFalse);
    });

    test('الحالةُ تُستعاد من التخبئة عند إعادة البناء (إقلاعٌ بلا إنترنت)',
        () async {
      await ctl().renewIfDue(force: true);
      fake.offline = true;
      now = now.add(const Duration(days: 9));
      c.invalidate(membershipProvider); // «إعادة تشغيل»: يُقرأ من sync_meta
      final st = c.read(membershipProvider);
      expect(st.isMember, isTrue);
      expect(st.leaseExpired, isTrue,
          reason: 'القفل يُحسب من التخبئة دون أي اتصال');
    });
  });

  group('ج — الإيقاف', () {
    test('يُحفظ ويبقى بعد إعادة البناء؛ وإعادة التفعيل تفتحه', () async {
      expect(await ctl().renewIfDue(force: true), isTrue);
      fake.revoked = true;
      now = now.add(const Duration(hours: 13));
      expect(await ctl().renewIfDue(), isFalse);
      expect(c.read(membershipProvider).revoked, isTrue);
      expect(c.read(membershipProvider).locked, isTrue);

      c.invalidate(membershipProvider);
      expect(c.read(membershipProvider).revoked, isTrue,
          reason: 'العلامة محفوظة — القفل يبقى بعد إعادة التشغيل');

      // المالك أعاد التفعيل ⇒ إعادة المحاولة تفتح.
      fake.revoked = false;
      expect(await ctl().retry(), isTrue);
      expect(c.read(membershipProvider).revoked, isFalse);
      c.invalidate(membershipProvider);
      expect(c.read(membershipProvider).revoked, isFalse,
          reason: 'والعلامة أُزيلت من التخزين');
    });

    test('active:false في الردّ يُعامَل إيقافاً', () async {
      fake.current = Membership(
        tenantId: 'tenant-1',
        role: 'clinic',
        clinics: const ['عيادة 2'],
        active: false,
        leaseDays: 7,
        lastRenewedAt: null,
        epoch: 1,
        isOwner: false,
      );
      expect(await ctl().renewIfDue(force: true), isFalse);
      expect(c.read(membershipProvider).revoked, isTrue);
    });

    test('الخروج من شاشة الإيقاف ممنوعٌ بالمعلّق (بوابة المرحلة 2) ولا يُحذف '
        'شيء؛ ونظيفاً يخرج ويمسح ويُصفّر العضوية', () async {
      c.dispose();
      c = make(gate: true);
      await c.read(authServiceProvider).register('m@clinic.ly', 'secret12');
      await c.read(authProvider.notifier).login('m@clinic.ly', 'secret12', true);
      final uid = (c.read(authProvider) as SignedIn).user.uid;
      await Future<void>.delayed(Duration.zero);
      final db = c.read(localDbProvider);
      _markAllClean(db);
      ctl().markRevoked();
      _dirtyRecord(db, 'r_pending', owner: uid);

      final left = await ctl().logoutAfterRevocation();
      expect(left.dirty, 1);
      expect(c.read(authProvider), isA<SignedIn>(), reason: 'لم يُخرَج');
      expect(_count(db, 'records'), 1, reason: 'لم يُحذف شيء');
      final msg = revokedLogoutBlockedMessageAr(left);
      expect(msg, contains('لا يمكن رفعها بعد إيقاف الحساب'));
      expect(msg, contains('إعادة تفعيل'));
      expect(msg, contains('بوابة تبديل الحساب'));
      expect(msg, contains('لم يُحذف'));
      expect(c.read(membershipProvider).revoked, isTrue,
          reason: 'القفل باقٍ بعد محاولة خروجٍ مرفوضة');

      // شاهد: المعلّق وحده ما يمنع — بعد «رفعه» يمرّ الخروج.
      _markAllClean(db);
      final done = await ctl().logoutAfterRevocation();
      expect(done.isClean, isTrue);
      expect(c.read(authProvider), isA<SignedOut>());
      expect(_count(db, 'records'), 0);
      expect(c.read(membershipProvider).revoked, isFalse,
          reason: 'المسح أبطل العضوية (لا قفلَ يتسرّب إلى حسابٍ تالٍ)');
    });

    test('دخول المالك فوق تعديلاتٍ معلّقة لعضوٍ موقوف: يمرّ ببوابة تبديل الحساب '
        'نفسها ⇒ مرفوضٌ بلا مسح (يُوثَّق في CHANGES)', () {
      c.dispose();
      c = make(gate: true);
      final db = c.read(localDbProvider);
      setLastUid(db, 'member-uid');
      _dirtyRecord(db, 'r_member', owner: 'member-uid');
      expect(
        () => c
            .read(authProvider.notifier)
            .handleAccountSwitchForTest('owner-uid'),
        throwsA(isA<AccountSwitchBlocked>()
            .having((e) => e.pending.dirty, 'dirty', 1)),
      );
      expect(_count(db, 'records'), 1, reason: 'لم يُمسح شيء');
      // شاهد: بعد أن لا يبقى معلّق (أعاد المالك التفعيل فرُفع) يمرّ التبديل.
      _markAllClean(db);
      c.read(authProvider.notifier).handleAccountSwitchForTest('owner-uid');
      expect(_count(db, 'records'), 0);
    });
  });

  group('د — إعادة التصفير عند تبديل الحساب', () {
    test('membershipProvider ضمن _resetAccountScopedState: العضوية تُمحى '
        'ولا تتسرّب لحسابٍ تالٍ', () async {
      c.dispose();
      c = make(gate: true);
      final db = c.read(localDbProvider);
      setLastUid(db, 'acc-A');
      expect(await ctl().renewIfDue(force: true), isTrue);
      ctl().markRevoked();
      expect(c.read(membershipProvider).isMember, isTrue);
      expect(c.read(membershipProvider).revoked, isTrue);
      expect(getMetaValue(db, kMembershipCacheKey), isNotNull);

      // لا معلّق ⇒ التبديل يمسح ويُعيد تصفير حالة الذاكرة.
      _markAllClean(db);
      c.read(authProvider.notifier).handleAccountSwitchForTest('acc-B');

      final st = c.read(membershipProvider);
      expect(st.membership, isNull, reason: 'الدور والعيادات لم تبقَ في الذاكرة');
      expect(st.revoked, isFalse);
      expect(st.locked, isFalse);
      expect(getMetaValue(db, kMembershipCacheKey), isNull);
      // وقوائم العيادات عادت بلا ترشيح (لا ترشيحَ حسابٍ سابق).
      c.read(reposProvider).settings.set('app.config', {
        'clinics': ['عيادة 1', 'عيادة 2'],
      });
      c.read(configRevProvider.notifier).state++;
      expect(c.read(clinicsProvider), ['عيادة 1', 'عيادة 2']);
    });
  });

  group('د-2 — حارسٌ مصدريّ', () {
    test('_resetAccountScopedState يُبطل membershipProvider و xrayForbiddenProvider',
        () {
      final src =
          File('lib/app/providers.dart').readAsStringSync().replaceAll('\r\n', '\n');
      final start = src.indexOf('void _resetAccountScopedState()');
      expect(start, greaterThan(0));
      final end = src.indexOf('\n  }\n', start);
      final body = src.substring(start, end);
      expect(body, contains('ref.invalidate(membershipProvider)'));
      expect(body, contains('ref.invalidate(xrayForbiddenProvider)'));
    });
  });

  group('هـ — قوائم العيادات وظهور القسم', () {
    void seedClinics() {
      c.read(reposProvider).settings.set('app.config', {
        'clinics': ['عيادة 1', 'عيادة 2', 'عيادة 3'],
      });
      // This fixture represents downloaded settings, not unsent edits.
      _markAllClean(c.read(localDbProvider));
      c.read(configRevProvider.notifier).state++;
    }

    test('حساب عيادة: clinicsProvider و writableClinicsProvider بعياداته فقط',
        () async {
      seedClinics();
      expect(c.read(clinicsProvider), hasLength(3),
          reason: 'قبل معرفة العضوية: القائمة كاملة');
      await ctl().renewIfDue(force: true);
      expect(c.read(clinicsProvider), ['عيادة 2']);
      expect(c.read(writableClinicsProvider), ['عيادة 2']);
    });

    test('شاهدٌ سالب: المالك والمدير يريان الثلاث', () async {
      seedClinics();
      fake.current = _ownerM;
      await ctl().renewIfDue(force: true);
      expect(c.read(clinicsProvider), hasLength(3));
      expect(c.read(writableClinicsProvider), hasLength(3));

      fake.current = Membership(
        tenantId: 'tenant-1',
        role: 'admin',
        clinics: const [],
        active: true,
        leaseDays: 7,
        lastRenewedAt: null,
        epoch: 0,
        isOwner: false,
      );
      await ctl().renewIfDue(force: true);
      expect(c.read(clinicsProvider), hasLength(3));
    });

    test('حساب عيادة بلا عيادات ⇒ قوائم فارغة', () async {
      seedClinics();
      fake.current = _clinicMember(clinics: const []);
      await ctl().renewIfDue(force: true);
      expect(c.read(clinicsProvider), isEmpty);
    });

    test('«حسابات العيادات» للمالك المؤكَّد وحده', () async {
      c.dispose();
      c = make(cloud: true);
      // غير معروف بعد ⇒ مخفي (فشلٌ آمن).
      expect(c.read(clinicAccountsVisibleProvider), isFalse);
      // عضو clinic ⇒ مخفي.
      await ctl().renewIfDue(force: true);
      expect(c.read(membershipProvider).isMember, isTrue);
      expect(c.read(clinicAccountsVisibleProvider), isFalse);
      // مالك ⇒ ظاهر.
      fake.current = _ownerM;
      await ctl().renewIfDue(force: true);
      expect(c.read(clinicAccountsVisibleProvider), isTrue);
    });

    test('شاهدٌ سالب: بلا إعداد سحابي (وضع محلي) يُخفى القسم حتى لمالك', () async {
      fake.current = _ownerM;
      await ctl().renewIfDue(force: true);
      expect(c.read(membershipProvider).isOwner, isTrue);
      expect(c.read(clinicAccountsVisibleProvider), isFalse);
    });
  });
}
