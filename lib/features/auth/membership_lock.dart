/// م-عزل (المرحلة 10) — شاشتا القفل لحساب العيادة (عضو):
///
///  ① **انتهت صلاحية الجهاز** (عقد الإيجار): آخر تجديدٍ ناجح أقدمُ من
///     `lease_days` ⇒ «انتهت صلاحية هذا الجهاز — اتصل بالإنترنت لتجديدها».
///     تحجب الاستعمال، **لا تمسح شيئاً أبداً**، وتُجدَّد تلقائياً (محاولةٌ
///     كل نصف دقيقة) فتنفتح فور نجاح التجديد.
///  ② **أُوقف الحساب**: الخادم أعاد `membership_revoked` ⇒ «تم إيقاف حساب هذه
///     العيادة — راجع المالك». المزامنة متوقفة، والتعديلات المحلية محفوظة.
///     زرُّ الخروج يمرّ ببوابة المرحلة 2 (`logoutAndWipe`): **ممنوعٌ ما دام
///     ثمّة تعديلٌ لم يُرفع**، والرسالةُ تشرح لماذا وما المخرج.
///
/// الشاشة نفسُها للهاتف وسطح المكتب (تُلفّ بها صدفةُ التطبيق في
/// `PostLoginGate`). الشجرةُ تحتها تبقى حيّةً ([Offstage]) فلا يضيع عملٌ
/// غير محفوظ، ولا يُمسّ أيّ جدول.
library;

import 'dart:async' show Timer, unawaited;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../core/widgets/app_toast.dart' show showAppToast;
import '../../data/cloud/r2_client.dart' show kXrayMemberForbiddenAr;
import 'account_cleaner.dart' show PendingCounts, countAccountPending;

const String kLeaseExpiredTitleAr =
    'انتهت صلاحية هذا الجهاز — اتصل بالإنترنت لتجديدها';
const String kRevokedTitleAr = 'تم إيقاف حساب هذه العيادة — راجع المالك';

/// رسالةُ منع الخروج من شاشة الإيقاف. تشرح: (١) ما المعلّق، (٢) أنه لا يمكن
/// رفعه بعد الإيقاف، (٣) أنه لم يُحذف شيء، (٤) المخرج: المالك يعيد تفعيل
/// الحساب ثم «إعادة المحاولة» فيُكمل الجهاز الرفع، (٥) أن دخول المالك على
/// هذا الجهاز يخضع لبوابة تبديل الحساب نفسها فيُرفض ما دام المعلّق باقياً.
String revokedLogoutBlockedMessageAr(PendingCounts p) =>
    'لا يمكن تسجيل الخروج: لديك تغييرات لم تُرفع (${p.describeAr()}) '
    'ولا يمكن رفعها بعد إيقاف الحساب. بياناتك محفوظة على هذا الجهاز ولم يُحذف '
    'شيء. اطلب من المالك إعادة تفعيل حساب هذه العيادة ثم اضغط «إعادة '
    'المحاولة» ليُكمل الجهاز رفعها. (دخولُ المالك بحسابه على هذا الجهاز يمرّ '
    'ببوابة تبديل الحساب نفسها ويُرفض ما دامت هذه التغييرات معلّقة.)';

/// يلفّ الصدفة: يحجبها عند القفل ويُبقي حالتها حيّة.
class MembershipLockGate extends ConsumerStatefulWidget {
  const MembershipLockGate({super.key, required this.child});

  final Widget child;

  @override
  ConsumerState<MembershipLockGate> createState() => _MembershipLockGateState();
}

class _MembershipLockGateState extends ConsumerState<MembershipLockGate>
    with WidgetsBindingObserver {
  Timer? _tick;
  bool _xrayNoticeShown = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // إعادةُ حساب انتهاء العقد بالساعة الحالية كل 15 ثانية (تطبيقٌ مفتوحٌ
    // لأيام لا يُعيد بناء المزوّد وحدَه).
    _tick = Timer.periodic(const Duration(seconds: 15), (_) {
      if (!mounted) return;
      try {
        ref.read(membershipProvider.notifier).recompute();
        unawaited(ref.read(membershipProvider.notifier).renewIfDue());
      } catch (_) {
        /* مزوّدٌ أُبطل أثناء الخروج */
      }
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _tick?.cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      ref.read(membershipProvider.notifier).recompute();
      unawaited(ref.read(membershipProvider.notifier).renewIfDue(force: true));
    }
  }

  @override
  Widget build(BuildContext context) {
    final st = ref.watch(membershipProvider);

    // عند القفل: أغلق أيَّ شاشةٍ مدفوعة فوق الصدفة (الإعدادات مثلاً) وإلا
    // بقيت القفلُ مخفيةً تحتها.
    ref.listen<bool>(membershipProvider.select((s) => s.locked), (prev, now) {
      if (now && prev != true) {
        Navigator.of(context, rootNavigator: true).popUntil((r) => r.isFirst);
      }
    });
    ref.listen<bool>(
      membershipProvider.select((s) => s.permissionLeaseExpired),
      (prev, now) {
        if (now && prev != true) {
          Navigator.of(context, rootNavigator: true).popUntil((r) => r.isFirst);
        }
      },
    );
    ref.listen(
      membershipProvider.select(
        (s) => (
          s.membership?.tenantId,
          s.membership?.epoch,
          s.membership?.permissionEpoch,
          s.membership?.role,
          s.membership?.clinics.join('\u0000'),
          s.membership?.permissions.finance,
          s.membership?.permissions.patientsRecords,
        ),
      ),
      (previous, current) {
        if (previous != null && previous != current) {
          // An open booking sheet can hold data for a clinic removed in the
          // new membership. Close routes before a freshly authorized read.
          Navigator.of(context, rootNavigator: true).popUntil((r) => r.isFirst);
        }
      },
    );
    ref.listen<AuthState>(authProvider, (previous, current) {
      if (previous is SignedIn &&
          (current is! SignedIn || previous.user.uid != current.user.uid)) {
        Navigator.of(context, rootNavigator: true).popUntil((r) => r.isFirst);
      }
    });

    // 403 من عامل الصور لحساب عيادة: رسالةٌ واحدة، بلا انهيار.
    ref.listen<bool>(xrayForbiddenProvider, (prev, now) {
      if (now && !_xrayNoticeShown) {
        _xrayNoticeShown = true;
        showAppToast(context, kXrayMemberForbiddenAr);
      }
    });

    return Stack(
      fit: StackFit.expand,
      children: [
        ExcludeFocus(
          excluding: st.locked,
          child: Offstage(offstage: st.locked, child: widget.child),
        ),
        if (st.locked)
          Positioned.fill(
            child: st.revoked || st.scopeHeld
                ? const MembershipRevokedScreen()
                : const MembershipLeaseScreen(),
          ),
      ],
    );
  }
}

Widget _lockScaffold({
  required IconData icon,
  required String title,
  String? body,
  required List<Widget> actions,
  Key? key,
}) {
  return Directionality(
    key: key,
    textDirection: TextDirection.rtl,
    child: Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(28),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 460),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(icon, size: 56, color: const Color(0xFFB3261E)),
                  const SizedBox(height: 18),
                  Text(
                    title,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w800,
                      height: 1.5,
                    ),
                  ),
                  if (body != null) ...[
                    const SizedBox(height: 14),
                    Text(
                      body,
                      textAlign: TextAlign.center,
                      style: const TextStyle(fontSize: 13, height: 1.7),
                    ),
                  ],
                  const SizedBox(height: 22),
                  ...actions,
                ],
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

/// ① انتهاء عقد الإيجار.
class MembershipLeaseScreen extends ConsumerStatefulWidget {
  const MembershipLeaseScreen({super.key});

  @override
  ConsumerState<MembershipLeaseScreen> createState() =>
      _MembershipLeaseScreenState();
}

class _MembershipLeaseScreenState extends ConsumerState<MembershipLeaseScreen> {
  Timer? _auto;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    // تجديدٌ تلقائيٌّ كل 30 ثانية ما دامت الشاشة ظاهرة (فور عودة الإنترنت).
    _auto = Timer.periodic(const Duration(seconds: 30), (_) => _renew());
    WidgetsBinding.instance.addPostFrameCallback((_) => unawaited(_renew()));
  }

  @override
  void dispose() {
    _auto?.cancel();
    super.dispose();
  }

  Future<void> _renew() async {
    if (_busy || !mounted) return;
    setState(() => _busy = true);
    try {
      await ref.read(membershipProvider.notifier).retry();
    } catch (_) {
      /* أوفلاين — تبقى الشاشة */
    }
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    return _lockScaffold(
      key: const Key('membership-lease-lock'),
      icon: Icons.lock_clock_rounded,
      title: kLeaseExpiredTitleAr,
      body:
          'بياناتك محفوظة على الجهاز ولن تُمسح. ستُفتح الشاشة تلقائياً فور '
          'نجاح التجديد.',
      actions: [
        FilledButton.icon(
          key: const Key('membership-lease-retry'),
          onPressed: _busy ? null : _renew,
          icon: _busy
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.refresh_rounded),
          label: const Text('تجديد الآن'),
        ),
      ],
    );
  }
}

/// ② إيقاف الحساب.
class MembershipRevokedScreen extends ConsumerStatefulWidget {
  const MembershipRevokedScreen({super.key});

  @override
  ConsumerState<MembershipRevokedScreen> createState() =>
      _MembershipRevokedScreenState();
}

class _MembershipRevokedScreenState
    extends ConsumerState<MembershipRevokedScreen> {
  String? _msg;
  bool _busy = false;

  Future<void> _logout() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _msg = null;
    });
    PendingCounts? left;
    try {
      left = await ref
          .read(membershipProvider.notifier)
          .logoutAfterRevocation();
    } catch (_) {
      left = null;
    }
    if (!mounted) return; // خرج فعلاً: الشاشةُ فُكَّت
    setState(() {
      _busy = false;
      if (left != null && !left.isClean) {
        _msg = revokedLogoutBlockedMessageAr(left);
      } else if (left == null) {
        _msg = 'تعذّر تسجيل الخروج — بياناتك محفوظة ولم يُحذف شيء.';
      }
    });
  }

  Future<void> _retry() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _msg = null;
    });
    var ok = false;
    try {
      ok = await ref.read(membershipProvider.notifier).retry();
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      _busy = false;
      if (!ok) _msg = 'الحساب ما زال موقوفاً — راجع المالك لإعادة تفعيله.';
    });
  }

  @override
  Widget build(BuildContext context) {
    PendingCounts? pending;
    try {
      pending = countAccountPending(ref.read(localDbProvider));
    } catch (_) {
      pending = null;
    }
    final hasPending = pending != null && !pending.isClean;
    final held = ref.watch(membershipProvider.select((s) => s.scopeHeld));
    return _lockScaffold(
      key: const Key('membership-revoked-lock'),
      icon: Icons.block_rounded,
      title: held ? 'تغيّرت صلاحيات الحساب' : kRevokedTitleAr,
      body: held
          ? 'توقف عرض البيانات والمزامنة لحماية العمل المحفوظ. راجع صلاحياتك مع مدير المركز ثم أعد المحاولة.'
          : hasPending
          ? 'لديك تغييرات لم تُرفع (${pending.describeAr()}) ولا يمكن رفعها بعد '
                'إيقاف الحساب. بياناتك محفوظة على الجهاز.'
          : 'المزامنة متوقفة على هذا الجهاز.',
      actions: [
        if (_msg != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 14),
            child: Text(
              _msg!,
              key: const Key('membership-revoked-msg'),
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontSize: 12.5,
                height: 1.7,
                color: Color(0xFFB3261E),
              ),
            ),
          ),
        FilledButton.icon(
          key: const Key('membership-revoked-retry'),
          onPressed: _busy ? null : _retry,
          icon: const Icon(Icons.refresh_rounded),
          label: const Text('إعادة المحاولة'),
        ),
        const SizedBox(height: 10),
        OutlinedButton.icon(
          key: const Key('membership-revoked-logout'),
          onPressed: _busy ? null : _logout,
          icon: const Icon(Icons.logout_rounded),
          label: const Text('تسجيل الخروج'),
        ),
      ],
    );
  }
}
