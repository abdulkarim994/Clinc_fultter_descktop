/// المرحلة 10 (عزل العيادات) — الجانب العميل: النموذج والنقل والمحلّل.
///
///   أ) تحليل ردّ my_membership/renew_membership (مالك · عضو · افتراضات · تالف
///      · ردّ الإيقاف).
///   ب) انتهاء عقد الإيجار بساعةٍ ثابتة (حدّ بالتمام + شاهدٌ سالب).
///   ج) محلّل pull_changes: `{"error":"membership_revoked"}` ⇒ استثناءٌ مطبوع
///      (شاهد: ردٌّ عاديّ يمرّ، وخطأ HTTP عاديّ يبقى TransportException).
///   د) ترشيح قوائم العيادات لحساب عيادة.
///   هـ) بادئة R2 للعضو والمالك + 403 بلا انهيار.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:dental_clinic_flutter/data/cloud/membership_transport.dart';
import 'package:dental_clinic_flutter/data/cloud/r2_client.dart';
import 'package:dental_clinic_flutter/data/cloud/supabase_transport.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

http.Response _json(Object body, [int status = 200]) => http.Response.bytes(
      utf8.encode(jsonEncode(body)),
      status,
      headers: {'content-type': 'application/json; charset=utf-8'},
    );

Map<String, Object?> _memberJson({
  String role = 'clinic',
  List<String> clinics = const ['عيادة 1'],
  Object? active = true,
  Object? lease = 7,
  String? last = '2026-01-01T00:00:00Z',
}) =>
    {
      'tenant_id': 'tenant-1',
      'role': role,
      'clinics': clinics,
      'active': active,
      'lease_days': lease,
      'last_renewed_at': last,
      'epoch': 3,
      'is_owner': false,
    };

Membership _member({int lease = 7, DateTime? last, String role = 'clinic',
    List<String> clinics = const ['عيادة 1']}) =>
    Membership(
      tenantId: 'tenant-1',
      role: role,
      clinics: clinics,
      active: true,
      leaseDays: lease,
      lastRenewedAt: last,
      epoch: 0,
      isOwner: false,
    );

const _owner = Membership(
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
  group('أ — تحليل العضوية', () {
    test('عضو clinic: كل الحقول', () {
      final m = Membership.parse(_memberJson(clinics: ['عيادة 1', ' عيادة 2 ']));
      expect(m.isMember, isTrue);
      expect(m.isOwner, isFalse);
      expect(m.isClinicScoped, isTrue);
      expect(m.tenantId, 'tenant-1');
      expect(m.clinics, ['عيادة 1', 'عيادة 2'], reason: 'تشذيب المسافات');
      expect(m.leaseDays, 7);
      expect(m.epoch, 3);
      expect(m.lastRenewedAt, DateTime.utc(2026, 1, 1));
      // دورةٌ كاملة toJson → parse تحفظ الشكل (تخبئة sync_meta).
      final again = Membership.parse(jsonDecode(jsonEncode(m.toJson())));
      expect(again.clinics, m.clinics);
      expect(again.lastRenewedAt, m.lastRenewedAt);
      expect(again.isOwner, isFalse);
    });

    test('مالك: is_owner بلا tenant_id مقبول ودوره owner وليس عضواً', () {
      final m = Membership.parse({'is_owner': true});
      expect(m.isOwner, isTrue);
      expect(m.isMember, isFalse);
      expect(m.role, 'owner');
      expect(m.isClinicScoped, isFalse);
    });

    test('عضو admin ليس مقيَّداً بعيادات', () {
      final m = Membership.parse(_memberJson(role: 'admin', clinics: []));
      expect(m.isMember, isTrue);
      expect(m.isClinicScoped, isFalse);
    });

    test('الافتراضات: lease 7، active=true عند الغياب، و active:false صريحة تُحترم',
        () {
      final m = Membership.parse({'tenant_id': 't', 'role': 'clinic'});
      expect(m.leaseDays, 7);
      expect(m.active, isTrue);
      expect(m.clinics, isEmpty);
      expect(Membership.parse(_memberJson(lease: 0)).leaseDays, 7);
      expect(Membership.parse(_memberJson(active: false)).active, isFalse);
    });

    test('ردٌّ تالف: ليس خريطة، أو عضوٌ بلا tenant_id ⇒ FormatException', () {
      expect(() => Membership.parse(null), throwsFormatException);
      expect(() => Membership.parse('x'), throwsFormatException);
      expect(() => Membership.parse({'role': 'clinic'}), throwsFormatException);
    });

    test('ردّ الإيقاف يُحلَّل إلى MembershipRevokedException', () {
      expect(() => Membership.parse({'error': 'membership_revoked'}),
          throwsA(isA<MembershipRevokedException>()));
    });

    test('النقل الحقيقي: RPC بالترويسات، تحليل، وإيقافٌ من جسم 200 وجسم 4xx',
        () async {
      final seen = <http.Request>[];
      var mode = 'ok';
      final t = SupabaseMembershipTransport(
        baseUrl: 'https://x.supabase.co',
        anonKey: 'anon',
        accessToken: () async => 'tok',
        httpClient: MockClient((req) async {
          seen.add(req);
          switch (mode) {
            case 'revoked200':
              return _json({'error': 'membership_revoked'});
            case 'revoked403':
              return _json({'message': 'membership_revoked', 'code': 'P0001'}, 403);
            case 'missing':
              return _json({'code': 'PGRST202', 'message': 'no function'}, 404);
            default:
              return _json(_memberJson());
          }
        }),
      );
      final m = await t.myMembership();
      expect(m.isMember, isTrue);
      expect(seen.single.url.path, '/rest/v1/rpc/my_membership');
      expect(seen.single.headers['apikey'], 'anon');
      expect(seen.single.headers['Authorization'], 'Bearer tok');
      await t.renewMembership();
      expect(seen.last.url.path, '/rest/v1/rpc/renew_membership');

      mode = 'revoked200';
      await expectLater(
          t.renewMembership(), throwsA(isA<MembershipRevokedException>()));
      mode = 'revoked403';
      await expectLater(
          t.myMembership(), throwsA(isA<MembershipRevokedException>()));
      mode = 'missing';
      await expectLater(
          t.renewMembership(),
          throwsA(isA<MembershipRpcException>()
              .having((e) => e.isMissingFunction, 'missing', isTrue)));
    });
  });

  group('ب — عقد الإيجار (ساعة ثابتة)', () {
    final t0 = DateTime.utc(2026, 3, 1, 8);

    test('الحدّ بالتمام: عند lease_days بالضبط لا قفل، وبعده بثانية قفل', () {
      final m = _member(lease: 7);
      expect(
          membershipLeaseExpired(
              membership: m,
              lastRenewed: t0,
              now: t0.add(const Duration(days: 7))),
          isFalse);
      expect(
          membershipLeaseExpired(
              membership: m,
              lastRenewed: t0,
              now: t0.add(const Duration(days: 7, seconds: 1))),
          isTrue);
    });

    test('شاهدٌ سالب: تجديدٌ حديث لا يقفل مهما بعُد الزمن الحائطي القديم', () {
      final m = _member(lease: 7);
      final now = t0.add(const Duration(days: 30));
      expect(
          membershipLeaseExpired(
              membership: m,
              lastRenewed: now.subtract(const Duration(hours: 1)),
              now: now),
          isFalse);
      // وبلا تجديدٍ حديث نفسُ الساعة تقفل — أي أن آخر تجديدٍ هو ما يحكم.
      expect(
          membershipLeaseExpired(membership: m, lastRenewed: t0, now: now),
          isTrue);
    });

    test('المالك لا يُقفل أبداً؛ ولا دليل تجديد ⇒ لا قفل؛ والخادم احتياطٌ', () {
      expect(
          membershipLeaseExpired(
              membership: _owner,
              lastRenewed: t0,
              now: t0.add(const Duration(days: 999))),
          isFalse);
      expect(
          membershipLeaseExpired(
              membership: _member(), lastRenewed: null, now: t0),
          isFalse);
      // محلي غائب ⇒ يُعتمد last_renewed_at من الخادم.
      expect(
          membershipLeaseExpired(
              membership: _member(last: t0),
              lastRenewed: null,
              now: t0.add(const Duration(days: 8))),
          isTrue);
    });
  });

  group('ج — محلّل pull_changes', () {
    SupabaseTransport make(MockClientHandler h) => SupabaseTransport(
          baseUrl: 'https://x.supabase.co',
          anonKey: 'anon',
          accessToken: () async => 'tok',
          httpClient: MockClient(h),
        );

    test('{"error":"membership_revoked"} ⇒ MembershipRevokedException', () async {
      final t = make((_) async => _json({'error': 'membership_revoked'}));
      await expectLater(
        t.pullChanges(lower: 0, pageSeq: 0, limit: 10),
        throwsA(isA<MembershipRevokedException>()),
      );
    });

    test('شاهدٌ سالب: ردٌّ عاديّ يُحلَّل صفحةً، وليس استثناءً', () async {
      final t = make((_) async => _json({'rows': [], 'safe': 5}));
      final page = await t.pullChanges(lower: 0, pageSeq: 0, limit: 10);
      expect(page.rows, isEmpty);
      expect(page.safe, 5);
    });

    test('خطأ HTTP عاديّ يبقى TransportException؛ وخطأ يحمل رمز الإيقاف يصير '
        'إيقافاً', () async {
      final t1 = make((_) async => _json({'message': 'boom'}, 500));
      await expectLater(
          t1.pullChanges(lower: 0, pageSeq: 0, limit: 10),
          throwsA(isA<TransportException>()));
      final t2 = make(
          (_) async => _json({'message': 'membership_revoked'}, 403));
      await expectLater(
          t2.applyChanges(const []), throwsA(isA<MembershipRevokedException>()));
    });
  });

  group('د — ترشيح قوائم العيادات', () {
    const all = ['عيادة 1', 'عيادة 2', 'عيادة 3'];

    test('حساب عيادة يرى عياداته فقط', () {
      expect(
          filterClinicsForMembership(all, _member(clinics: ['عيادة 2'])),
          ['عيادة 2']);
    });

    test('المالك والمدير وغير المعروف: القائمة كاملة (شاهدٌ سالب)', () {
      expect(filterClinicsForMembership(all, _owner), all);
      expect(filterClinicsForMembership(all, _member(role: 'admin', clinics: [])),
          all);
      expect(filterClinicsForMembership(all, null), all);
    });

    test('حساب عيادة بلا عيادات ⇒ لا شيء (فشلٌ مغلق)، والمقارنة بعد التشذيب', () {
      expect(filterClinicsForMembership(all, _member(clinics: [])), isEmpty);
      expect(
          filterClinicsForMembership(
              ['عيادة 1 '], _member(clinics: ['عيادة 1'])),
          ['عيادة 1 ']);
    });
  });

  group('هـ — R2: بادئة المستأجر و403', () {
    R2Client client(MockClient c,
            {String? tenant, void Function(String)? onForbidden}) =>
        R2Client(
          workerUrl: 'https://w.example',
          accessToken: () async => 'tok',
          httpClient: c,
          delay: (_) async {},
          memberTenantId: tenant == null ? null : () => tenant,
          onForbidden: onForbidden,
        );

    test('r2KeyPrefix: العضو tenant_id، المالك uid نفسه', () {
      expect(r2KeyPrefix(authUid: 'uid-member', memberTenantId: 'tenant-1'),
          'tenant-1');
      expect(r2KeyPrefix(authUid: 'uid-owner'), 'uid-owner');
      expect(r2KeyPrefix(authUid: 'uid-owner', memberTenantId: '  '),
          'uid-owner');
    });

    test('ترويسة X-Tenant-Id للعضو وحده (شاهدٌ سالب: المالك بلا ترويسة)',
        () async {
      final seen = <http.Request>[];
      final h = MockClient((req) async {
        seen.add(req);
        return http.Response('{"key":"tenant-1/ref/x.jpg"}', 200);
      });
      await client(h, tenant: 'tenant-1')
          .upload(Uint8List.fromList([1]), 'k', patientName: 'س', fileName: 'f');
      expect(seen.last.headers['X-Tenant-Id'], 'tenant-1');
      await client(h).upload(Uint8List.fromList([1]), 'k',
          patientName: 'س', fileName: 'f');
      expect(seen.last.headers.containsKey('X-Tenant-Id'), isFalse);
    });

    test('403 عند الرفع: استثناءٌ بالرسالة العربية، بلا إعادة محاولة، وإشعار',
        () async {
      var calls = 0;
      final ops = <String>[];
      final c = client(
        MockClient((_) async {
          calls++;
          return http.Response('forbidden', 403);
        }),
        tenant: 'tenant-1',
        onForbidden: ops.add,
      );
      await expectLater(
        c.upload(Uint8List.fromList([1]), 'k'),
        throwsA(isA<R2ForbiddenException>()
            .having((e) => e.message, 'msg', kXrayMemberForbiddenAr)),
      );
      expect(calls, 1, reason: '403 ليست عطلاً عابراً — لا إعادة محاولة');
      expect(ops, ['upload']);
      expect(kXrayMemberForbiddenAr,
          'صور الأشعة غير متاحة لحساب العيادة بعد — يلزم تحديث خادم الصور');
    });

    test('شاهدٌ سالب: خطأ 500 يُعاد ثلاث مرات (المسار القديم لم يتغيّر)',
        () async {
      var calls = 0;
      final c = client(MockClient((_) async {
        calls++;
        return http.Response('err', 500);
      }));
      await expectLater(
          c.upload(Uint8List.fromList([1]), 'k'), throwsException);
      expect(calls, r2UploadMaxRetries + 1);
    });

    test('403 عند الجلب/HEAD/الحذف: لا انهيار — null/غير موجود-مؤكَّد=لا', () async {
      final ops = <String>[];
      final c = client(MockClient((_) async => http.Response('no', 403)),
          tenant: 't', onForbidden: ops.add);
      expect(await c.fetchBytes('k'), isNull);
      final head = await c.headObject('k');
      expect(head.ok, isFalse);
      expect(head.notFound, isFalse, reason: '403 ليست غياباً مؤكَّداً');
      await expectLater(c.delete('k'), throwsA(isA<R2ForbiddenException>()));
      expect(ops, ['fetch', 'head', 'delete']);
    });
  });
}
