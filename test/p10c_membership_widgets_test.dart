/// المرحلة 10 — واجهة العضوية: شاشتا القفل (هاتف/سطح مكتب: الودجة نفسها) وقسم
/// «حسابات العيادات» (تحميل · خطأ · إنشاء · إيقاف).
library;

import 'dart:io';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/data/cloud/clinic_accounts_client.dart';
import 'package:dental_clinic_flutter/data/cloud/clinic_permissions.dart';
import 'package:dental_clinic_flutter/features/auth/membership_lock.dart';
import 'package:dental_clinic_flutter/features/settings/clinic_accounts_section.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// متحكّم بحالةٍ ثابتة (لا قراءة قاعدة ولا نقل).
class _Fixed extends MembershipController {
  _Fixed(this.s);
  final MembershipState s;
  @override
  MembershipState build() => s;
}

class _FakeApi implements ClinicAccountsApi {
  List<ClinicAccount> members = const [
    ClinicAccount(
      userId: 'u1',
      email: 'a@clinic.ly',
      label: 'استقبال 1',
      role: 'clinic',
      active: true,
      clinics: ['عيادة 1'],
    ),
    ClinicAccount(
      userId: 'u2',
      email: 'b@clinic.ly',
      label: 'مدير',
      role: 'admin',
      active: false,
      clinics: [],
    ),
  ];
  Object? listError;
  final revoked = <String>[];
  final created = <Map<String, Object?>>[];
  final updatedPermissions = <String, ClinicPermissions>{};

  @override
  Future<List<ClinicAccount>> list() async {
    final e = listError;
    if (e != null) throw e;
    return members;
  }

  @override
  Future<ClinicAccount?> create({
    required String email,
    required String password,
    required String label,
    required String role,
    required List<String> clinics,
  }) async {
    created.add({
      'email': email,
      'label': label,
      'role': role,
      'clinics': clinics,
    });
    return null;
  }

  @override
  Future<void> updateClinics(String userId, List<String> clinics) async {}
  @override
  Future<void> updatePermissions(
    String userId,
    ClinicPermissions permissions,
  ) async {
    updatedPermissions[userId] = permissions;
  }

  @override
  Future<void> revoke(String userId) async => revoked.add(userId);
  @override
  Future<void> reactivate(String userId) async {}
  @override
  Future<void> resetPassword(String userId, String password) async {}
}

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('p10c_w_'));
  tearDown(() {
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  Widget gate(MembershipState st) => ProviderScope(
    overrides: [
      dbDirProvider.overrideWithValue(tmp.path),
      membershipTransportProvider.overrideWithValue(null),
      membershipProvider.overrideWith(() => _Fixed(st)),
    ],
    child: const MaterialApp(
      home: MembershipLockGate(child: Text('APP', key: Key('app'))),
    ),
  );

  group('شاشات القفل', () {
    testWidgets('شاهدٌ سالب: غير مقفول ⇒ التطبيق ظاهر ولا شاشة قفل', (
      tester,
    ) async {
      await tester.pumpWidget(gate(const MembershipState()));
      await tester.pump();
      expect(find.byKey(const Key('app')), findsOneWidget);
      expect(find.text(kLeaseExpiredTitleAr), findsNothing);
      expect(find.text(kRevokedTitleAr), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('انتهاء العقد: الرسالة الحرفية، والتطبيق مخفيٌّ حيّ (لا مسح)', (
      tester,
    ) async {
      await tester.pumpWidget(gate(const MembershipState(leaseExpired: true)));
      await tester.pump();
      expect(
        find.text('انتهت صلاحية هذا الجهاز — اتصل بالإنترنت لتجديدها'),
        findsOneWidget,
      );
      expect(find.byKey(const Key('membership-lease-lock')), findsOneWidget);
      expect(
        find.byKey(const Key('app')),
        findsNothing,
        reason: 'محجوب عن العرض والنقر',
      );
      expect(
        find.byKey(const Key('app'), skipOffstage: false),
        findsOneWidget,
        reason: 'لكن شجرته حيّة — لا يضيع عملٌ غير محفوظ',
      );
      await tester.pumpWidget(const SizedBox()); // يُلغي المؤقّتات
    });

    testWidgets('الإيقاف: الرسالة الحرفية + زرّا الخروج وإعادة المحاولة', (
      tester,
    ) async {
      await tester.pumpWidget(gate(const MembershipState(revoked: true)));
      await tester.pump();
      expect(
        find.text('تم إيقاف حساب هذه العيادة — راجع المالك'),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('membership-revoked-logout')),
        findsOneWidget,
      );
      expect(find.byKey(const Key('membership-revoked-retry')), findsOneWidget);
      expect(find.byKey(const Key('app')), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });
  });

  group('قسم «حسابات العيادات»', () {
    Widget section(_FakeApi api, {bool readOnly=false, bool owner=true}) => ProviderScope(
      overrides: [
        clinicAccountsApiProvider.overrideWithValue(api),
        clinicAccountsVisibleProvider.overrideWithValue(owner),
        subscriptionReadOnlyProvider.overrideWithValue(readOnly),
        clinicsProvider.overrideWithValue(const ['عيادة 1', 'عيادة 2']),
      ],
      child: const MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(child: ClinicAccountsSection()),
        ),
      ),
    );

    testWidgets('انتهاء الاشتراك يبقي قائمة الحسابات ويعطّل الإنشاء والتعديل', (t) async {
      await t.pumpWidget(section(_FakeApi(),readOnly:true));
      await t.pumpAndSettle();
      expect(find.byKey(const Key('ca-row-u1')), findsOneWidget);
      expect(t.widget<FilledButton>(find.byKey(const Key('ca-add'))).onPressed,isNull);
      expect(t.widget<PopupMenuButton<String>>(find.byKey(const Key('ca-menu-u1'))).enabled,isFalse);
    });

    testWidgets('لا تظهر قائمة الحسابات لغير المالك حتى عند فتح الوجهة مباشرة', (t) async {
      await t.pumpWidget(section(_FakeApi(), owner:false));
      await t.pumpAndSettle();
      expect(find.byKey(const Key('ca-row-u1')), findsNothing);
      expect(find.byKey(const Key('ca-add')), findsNothing);
    });

    testWidgets('تحميلٌ ثم قائمة الأعضاء بحالتهم', (tester) async {
      await tester.pumpWidget(section(_FakeApi()));
      expect(find.byKey(const Key('ca-loading')), findsOneWidget);
      await tester.pump();
      await tester.pump();
      expect(find.byKey(const Key('ca-loading')), findsNothing);
      expect(find.byKey(const Key('ca-row-u1')), findsOneWidget);
      expect(find.byKey(const Key('ca-row-u2')), findsOneWidget);
      expect(find.textContaining('موقوف'), findsOneWidget);
    });

    testWidgets('خطأٌ ظاهر مع إعادة المحاولة (لا انهيار)', (tester) async {
      final api = _FakeApi()
        ..listError = const ClinicAccountsException('network', 'تعذّر الاتصال');
      await tester.pumpWidget(section(api));
      await tester.pump();
      await tester.pump();
      expect(find.byKey(const Key('ca-error')), findsOneWidget);
      expect(find.text('تعذّر الاتصال'), findsOneWidget);
      api.listError = null;
      await tester.tap(find.byKey(const Key('ca-retry')));
      await tester.pump();
      await tester.pump();
      expect(find.byKey(const Key('ca-error')), findsNothing);
      expect(find.byKey(const Key('ca-row-u1')), findsOneWidget);
    });

    testWidgets('إيقاف حساب: تأكيدٌ ثم نداء revoke', (tester) async {
      final api = _FakeApi();
      await tester.pumpWidget(section(api));
      await tester.pump();
      await tester.pump();
      await tester.tap(find.byKey(const Key('ca-menu-u1')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('إيقاف الحساب'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('إيقاف'));
      await tester.pumpAndSettle();
      expect(api.revoked, ['u1']);
    });

    testWidgets('الأشعة غير متاحة والحفظ يبقي الصلاحية مغلقة', (tester) async {
      final api = _FakeApi();
      api.members = [
        ClinicAccount(
          userId: 'u1',
          email: 'a@clinic.ly',
          label: 'استقبال 1',
          role: 'clinic',
          active: true,
          clinics: const ['عيادة 1'],
          permissions: const ClinicPermissions(xrays: true),
        ),
      ];
      await tester.pumpWidget(section(api));
      await tester.pump();
      await tester.pump();
      await tester.tap(find.byKey(const Key('ca-menu-u1')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('صلاحيات القراءة'));
      await tester.pumpAndSettle();

      final xrays = tester.widget<CheckboxListTile>(
        find.byKey(const Key('ca-permission-xrays')),
      );
      expect(xrays.value, isFalse);
      expect(xrays.onChanged, isNull);
      expect(find.text('غير متاح حتى تأمين خدمة الصور'), findsOneWidget);

      await tester.tap(find.byKey(const Key('ca-permissions-save')));
      await tester.pumpAndSettle();
      expect(api.updatedPermissions['u1']?.xrays, isFalse);
    });

    testWidgets('إنشاء حساب: تحقّقٌ محلي ثم إرسال البريد والدور والعيادات', (
      tester,
    ) async {
      final api = _FakeApi();
      await tester.pumpWidget(section(api));
      await tester.pump();
      await tester.pump();
      await tester.tap(find.byKey(const Key('ca-add')));
      await tester.pumpAndSettle();

      // فارغ ⇒ خطأ البريد، ولا نداء.
      await tester.tap(find.byKey(const Key('ca-new-submit')));
      await tester.pump();
      expect(find.byKey(const Key('ca-new-err')), findsOneWidget);
      expect(api.created, isEmpty);

      await tester.enterText(
        find.byKey(const Key('ca-new-label')),
        'استقبال 2',
      );
      await tester.enterText(
        find.byKey(const Key('ca-new-email')),
        'x@clinic.ly',
      );
      await tester.enterText(find.byKey(const Key('ca-new-pass')), 'secret123');
      // دور clinic بلا عيادة ⇒ مرفوض محلياً (شاهدٌ سالب).
      await tester.tap(find.byKey(const Key('ca-new-submit')));
      await tester.pump();
      expect(
        find.text(clinicAccountsErrorAr('clinics_required')),
        findsOneWidget,
      );
      expect(api.created, isEmpty);

      await tester.tap(find.byKey(const Key('ca-clinic-عيادة 2')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('ca-new-submit')));
      await tester.pumpAndSettle();
      expect(api.created, [
        {
          'email': 'x@clinic.ly',
          'label': 'استقبال 2',
          'role': 'clinic',
          'clinics': ['عيادة 2'],
        },
      ]);
    });
  });
}
