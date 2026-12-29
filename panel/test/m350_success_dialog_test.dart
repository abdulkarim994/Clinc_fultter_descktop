/// م350 — 🔴 **نافذةُ نجاحٍ وسطَ الشاشة بعد نجاح الخادم فقط — والحقيقةُ منه**
///
/// بلاغُ المالك: «عند تطبيقها تطلع نافذة منبثقة وسط الشاشة بدل الإشعار …
/// ما بتطلع لحتى تطلع بشكل حقيقي، وبمجرد إغلاق النافذة بتحدّث المعلومات
/// أعلى الشاشة بشكل فعلي … وبمجرد ما أرجع أدخل لخيارَي الحدود والتخزين
/// لاقي القيم الجديدة».
///
/// الجذر: الرأسُ كان يُحدَّث من قيمٍ محليةٍ مؤقّتة، وحوارُ الحدود يقرأ صفَّ
/// المستخدم الذي فُتحت به الورقة — لا الصفَّ بعد الحفظ.
///
/// ما يحرسه:
/// §أ الحدود: النافذةُ تذكر «2 → 3»، وبعد إغلاقها يُجلَب الصفُّ من الخادم
///    (`userRow`) وحوارُ الحدود يفتح على القيمة الجديدة.
/// §ب فشلُ الخادم ⇒ لا نافذةَ نجاح (بل إشعارُ خطأ).
/// §ج التجديد: النافذةُ بالانتهاء الجديد، والرأسُ يقرأ الخادمَ بعدها.
/// §د تغييرُ الخطة: «basic → pro» ثم الرأسُ يعرض pro من الخادم.
library;

import 'package:control_panel/admin_api.dart';
import 'package:control_panel/user_models.dart';
import 'package:control_panel/users_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'op_tap.dart';
import 'screens_test.dart' show FakeApi;

Widget _app(Widget home) => MaterialApp(
  builder: (context, child) => Directionality(
    textDirection: TextDirection.rtl,
    child: child ?? const SizedBox.shrink(),
  ),
  home: home,
);

Future<void> _settle(WidgetTester t) async {
  await t.pump();
  await t.pump(const Duration(milliseconds: 250));
}

Future<void> _openSheet(WidgetTester t, FakeApi api) async {
  await t.pumpWidget(_app(UsersScreen(api: api)));
  await _settle(t);
  await t.tap(find.byKey(const Key('user-card-u1')));
  await _settle(t);
  expect(find.byKey(const Key('user-sheet')), findsOneWidget);
}

/// صفُّ خادمٍ «بعد العملية» — ما سيعيده userRow.
UserRow _serverRow({
  int maxDevices = 2,
  String plan = 'basic',
  String expires = '2099-12-31T00:00:00Z',
}) => UserRow.fromJson({
  'user_id': 'u1',
  'email': 'u1@clinic.ly',
  'full_name': 'مستخدم u1',
  'created_at': '2026-07-31T10:00:00Z',
  'presence': {'last_login': '2026-08-05T08:00:00Z', 'platform': 'android'},
  'subscription': {
    'status': 'active',
    'plan_code': plan,
    'expires_at': expires,
    'trial': false,
    'features': {
      'max_clinics': 1,
      'max_devices': maxDevices,
      'storage_mb': 1024,
      'allow_xray': true,
    },
    'session_epoch': 0,
  },
  'storage': {'used_bytes': 1048576, 'quota_bytes': null, 'file_count': 5},
  'device_count': 1,
  'counts': {'clinics': 2, 'patients': 40, 'xrays': 5},
});

String _textIn(WidgetTester t, Key k) => find
    .descendant(of: find.byKey(k), matching: find.byType(Text))
    .evaluate()
    .map((e) => (e.widget as Text).data ?? '')
    .join(' | ');

/// الرأسُ في أعلى قائمةٍ كسولة: بعد النزول إلى بندٍ سفليٍّ لا يُبنى — فنعود
/// إليه قبل القراءة (لا نقرأ فراغاً ونظنّه غياباً).
Future<void> _toHeader(WidgetTester t, Key k) async {
  await t.dragUntilVisible(
    find.byKey(k),
    find.byKey(const Key('user-sheet')),
    const Offset(0, 220),
  );
  await _settle(t);
}

class _FailingFeatures extends FakeApi {
  @override
  Future<void> setFeatures(String userId, Map<String, dynamic> features) async {
    throw const AdminApiException('رفض الخادم التعديل');
  }
}

void main() {
  testWidgets(
    '🔴 §أ الحدود: نافذةٌ بـ«2 → 3» ثم الحقيقةُ من الخادم في الرأس والحوار',
    (t) async {
      final api = FakeApi()..refreshed = _serverRow(maxDevices: 3);
      await _openSheet(t, api);
      await tapOp(t, 'op-features');
      await t.enterText(find.byKey(const Key('feat-devices')), '3');
      await t.tap(find.byKey(const Key('feat-save')));
      await _settle(t);

      expect(
        find.byKey(const Key('op-success')),
        findsOneWidget,
        reason: '🔴 لا نافذةَ نجاحٍ وسطَ الشاشة — كان شريطاً يختفي',
      );
      final dlg = _textIn(t, const Key('op-success'));
      expect(dlg, contains('مستخدم u1'), reason: 'تذكر اسمَ المستخدم');
      expect(dlg, contains('2 → 3'), reason: 'تذكر ما تغيّر قبل → بعد');
      expect(api.calls.any((c) => c.startsWith('setFeatures:u1')), isTrue);
      expect(
        api.calls.contains('userRow:u1'),
        isFalse,
        reason: 'الجلبُ بعد الإغلاق لا قبله',
      );

      await t.tap(find.byKey(const Key('op-success-ok')));
      await _settle(t);
      expect(
        api.calls.contains('userRow:u1'),
        isTrue,
        reason: '🔴 الرأسُ لم يُجلَب من الخادم بعد الإغلاق',
      );
      await _toHeader(t, const Key('usage-devices'));
      expect(
        _textIn(t, const Key('usage-devices')),
        contains('1 من 3'),
        reason: 'الرأسُ يعرض الحدَّ الجديد من الخادم',
      );

      // إعادةُ فتح الحوار ⇒ القيمةُ الجديدة (كان يفتح على القديمة).
      await tapOp(t, 'op-features');
      final field = t.widget<TextField>(find.byKey(const Key('feat-devices')));
      expect(
        field.controller?.text,
        '3',
        reason: '🔴 حوارُ الحدود فتح على القيمة القديمة رغم الحفظ',
      );
    },
  );

  testWidgets('§ب فشلُ الخادم ⇒ لا نافذةَ نجاح، وإشعارُ خطأ', (t) async {
    final api = _FailingFeatures();
    await _openSheet(t, api);
    await tapOp(t, 'op-features');
    await t.tap(find.byKey(const Key('feat-save')));
    await _settle(t);
    expect(
      find.byKey(const Key('op-success')),
      findsNothing,
      reason: 'لا احتفالَ بعمليةٍ لم تقع',
    );
    expect(find.text('رفض الخادم التعديل'), findsOneWidget);
    expect(api.calls.contains('userRow:u1'), isFalse);
  });

  testWidgets('🔴 §ج التجديد: نافذةٌ بالانتهاء الجديد، ثم الرأسُ من الخادم', (
    t,
  ) async {
    final api = FakeApi()
      ..refreshed = _serverRow(expires: '2027-03-02T00:00:00Z');
    await _openSheet(t, api);
    await tapOp(t, 'renew-submit');
    // حوارُ التأكيد ثم «تجديد».
    await t.tap(find.widgetWithText(FilledButton, 'تجديد'));
    await _settle(t);
    expect(find.byKey(const Key('op-success')), findsOneWidget);
    final dlg = _textIn(t, const Key('op-success'));
    expect(dlg, contains('تمّ التجديد بنجاح'));
    expect(dlg, contains('الانتهاء الجديد'));
    expect(dlg, contains('u1@clinic.ly'));
    await t.tap(find.byKey(const Key('op-success-ok')));
    await _settle(t);
    expect(api.calls.contains('userRow:u1'), isTrue);
    await _toHeader(t, const Key('info-expiry'));
    expect(
      _textIn(t, const Key('info-expiry')),
      contains('2027-03-02'),
      reason: '🔴 الرأسُ لا يعرض ما عند الخادم بعد التجديد',
    );
  });

  testWidgets('§د تغييرُ الخطة: «basic → pro» ثم الرأسُ يعرض pro من الخادم', (
    t,
  ) async {
    final api = FakeApi()..refreshed = _serverRow(plan: 'pro');
    await _openSheet(t, api);
    await tapOp(t, 'op-plan');
    await t.tap(find.byKey(const Key('plan-opt-pro')));
    await _settle(t);
    expect(find.byKey(const Key('op-success')), findsOneWidget);
    expect(_textIn(t, const Key('op-success')), contains('basic → pro'));
    expect(api.calls.contains('setPlan:u1:pro'), isTrue);
    await t.tap(find.byKey(const Key('op-success-ok')));
    await _settle(t);
    await _toHeader(t, const Key('info-plan'));
    expect(_textIn(t, const Key('info-plan')), contains('pro'));
  });
}
