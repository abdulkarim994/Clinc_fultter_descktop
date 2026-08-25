/// م209 — الربطُ الصريح بين «موظفِ الرواتب» و«حسابِ الدخول».
///
///  ## الجذرُ المقيس
///
///  النظامان منفصلان في البيانات منذ نشأتهما: موظفُ الرواتب صفٌّ في جدول
///  `employees` (اسمٌ وراتبٌ أساسي وسحوبات)، وحسابُ الدخول صفُّ إعداداتٍ
///  `staff:<id>` (اسمُ دخولٍ وهاشٌ وصلاحيات). ولم يكن بينهما حقلُ ربطٍ
///  إطلاقاً — والجسرُ الوحيد كان في م201 تساويَ الاسم الظاهر **حرفياً**:
///
///  ```dart
///  store.listActive().where((u) => '${u['name']}'.trim() == name)
///  ```
///
///  وقياسُ الإنتاج (م209) أثبت أن هذا الجسر يطابق **صفراً من اثنين**:
///  حسابٌ فيه موظفُ رواتب «محمد حسين» وحسابا دخولٍ «عبدالكريم» و«سالم»،
///  وحسابٌ فيه «محمد» بلا أي حساب دخول. فالمطابقةُ بالاسم لم تكن ناقصةً
///  بل **ميتة**: مفتاحُ «إيقاف حساب الدخول بالاسم نفسه» لا يظهر لأحد،
///  وكلُّ ربطٍ ذهنيٍّ بين النظامين يبقى في رأس المالك لا في البيانات.
///
///  ## القرار
///
///  حقلٌ صريحٌ واحد `employeeId` **داخل صفِّ حساب الدخول وحده**:
///
///   • جهةٌ واحدة ⇒ لا انحرافَ ممكن. لو كُتب الربطُ على الطرفين لصار لكل
///     صفٍّ ساعتُه، و«آخرُ ساعةٍ تفوز» على القيمة كاملةً (قاعدةُ صفوف
///     `cfg:*`) فيربح أحدُهما ويكذب الآخر بصمت.
///   • بلا هجرة: صفُّ الإعدادات خريطةُ JSON حرة، و[StaffStore.upsert]
///     يدمج فوق `existing` فيَصون الحقلَ الجديد بلا تعديلٍ فيه. ولا
///     يحتاج الخادمُ شيئاً: `sync_rows` يحمل الحمولة كما هي.
///   • والاتجاه (حساب ⇐ موظف) هو الطبيعي: الموظفُ قد يوجد بلا حسابٍ
///     أبداً (نظّفةٌ أو فنيٌّ لا يدخل التطبيق)، والحسابُ هو الطارئُ على
///     كشف الرواتب لا العكس.
///
///  والمطابقةُ بالاسم لم تُحذف بل **نزلت إلى رتبتها الصحيحة**: اقتراحٌ
///  يُعرض على المدير ([suggestForEmployee])، مُطبَّعٌ عربياً بـ[arNorm]
///  فلا تُفرّقه همزةٌ ولا تاءٌ مربوطة — ولا يُنفَّذ إلا بضغطةٍ صريحة.
///
///  هذا الملفُّ منطقٌ خالص (بلا واجهة) يقرؤه الهاتفُ والكمبيوتر معاً —
///  درسُ م205: حين يكون السلوك واحداً فالمفردةُ ملفٌّ واحد.
library;

import '../../core/utils/ar_normalize.dart';
import 'staff_store.dart';

/// اسمُ الحقل داخل خريطة صفِّ `staff:<id>`.
const String kStaffEmployeeField = 'employeeId';

/// نتيجةُ محاولة ربط.
enum StaffLinkStatus {
  /// تمّ الربط.
  ok,

  /// لا حسابَ بهذا المعرّف.
  staffNotFound,

  /// الحسابُ مرتبطٌ سلفاً بموظفٍ آخر (١:١).
  staffTaken,

  /// الموظفُ مرتبطٌ سلفاً بحسابٍ آخر (١:١).
  employeeTaken,
}

class StaffLinkResult {
  const StaffLinkResult(this.status, {this.conflictStaffId});

  final StaffLinkStatus status;

  /// معرّفُ الحساب المتعارض عند [StaffLinkStatus.employeeTaken] — لتقول
  /// الواجهةُ **مَن** يحجز الموظف بدل رسالةٍ عمياء.
  final String? conflictStaffId;

  bool get ok => status == StaffLinkStatus.ok;
}

/// الربطُ فوق [StaffStore] — قراءةً وكتابةً وحراسة.
class StaffEmployeeLink {
  const StaffEmployeeLink(this.store);

  final StaffStore store;

  /// معرّفُ موظف الرواتب المرتبط بصفِّ حسابٍ (أو null).
  ///
  /// يتسامح مع الحقل الغائب والفارغ معاً — الحساباتُ التي أُنشئت قبل م209
  /// لا تحمله، وفكُّ الربط يكتب سلسلةً فارغة لا يحذف المفتاح.
  static String? employeeIdOf(Map<Object?, Object?>? staffRow) {
    if (staffRow == null) return null;
    final v = '${staffRow[kStaffEmployeeField] ?? ''}'.trim();
    return v.isEmpty ? null : v;
  }

  /// هل هذا الحسابُ مرتبطٌ بموظف رواتب؟
  static bool isLinked(Map<Object?, Object?>? staffRow) =>
      employeeIdOf(staffRow) != null;

  /// حسابُ الدخول المرتبط بالموظف [employeeId] — أو null.
  ///
  /// يشمل الموقوفين عمداً: إعادةُ تفعيل موظفٍ تحتاج أن تجد حسابَه الموقوف.
  Map<String, Object?>? staffForEmployee(String employeeId) {
    final want = employeeId.trim();
    if (want.isEmpty) return null;
    for (final u in store.listAll()) {
      if (employeeIdOf(u) == want) return u;
    }
    return null;
  }

  /// كلُّ معرّفات الموظفين المحجوزة بحساباتٍ قائمة (لتصفية قائمة الاختيار).
  Set<String> linkedEmployeeIds() {
    final out = <String>{};
    for (final u in store.listAll()) {
      final e = employeeIdOf(u);
      if (e != null) out.add(e);
    }
    return out;
  }

  /// ربطُ حسابٍ بموظف — ١:١ محروسٌ من الطرفين.
  ///
  /// لا يكتب إلا [kStaffEmployeeField]: لا هاشَ يُمَس، ولا صلاحيةَ تتغير،
  /// ولا حالةَ نشاطٍ تنقلب. (الربطُ علاقةٌ لا قرارُ صلاحية.)
  StaffLinkResult link(String staffId, String employeeId) {
    final emp = employeeId.trim();
    final existing = store.settings.get(StaffStore.rowKey(staffId));
    if (existing is! Map) {
      return const StaffLinkResult(StaffLinkStatus.staffNotFound);
    }
    final current = employeeIdOf(existing);
    if (current != null && current != emp) {
      return const StaffLinkResult(StaffLinkStatus.staffTaken);
    }
    final holder = staffForEmployee(emp);
    if (holder != null && '${holder['id']}' != staffId) {
      return StaffLinkResult(StaffLinkStatus.employeeTaken,
          conflictStaffId: '${holder['id']}');
    }
    store.settings.set(StaffStore.rowKey(staffId), {
      ...Map<String, Object?>.from(existing),
      kStaffEmployeeField: emp,
    });
    return const StaffLinkResult(StaffLinkStatus.ok);
  }

  /// فكُّ الربط — يكتب فراغاً ولا يحذف الصفَّ ولا يمسّ حقلاً آخر.
  ///
  /// (قاعدةُ المالك: لا حذفَ تلقائياً. فكُّ الربط يفكُّ علاقةً فقط — لا
  /// الحسابُ يُوقَف ولا الموظفُ يُحذف ولا سحوباتُه تُمَس.)
  void unlink(String staffId) {
    final existing = store.settings.get(StaffStore.rowKey(staffId));
    if (existing is! Map) return;
    if (employeeIdOf(existing) == null) return;
    store.settings.set(StaffStore.rowKey(staffId), {
      ...Map<String, Object?>.from(existing),
      kStaffEmployeeField: '',
    });
  }

  /// اقتراحُ حساباتٍ لموظفٍ باسمه — **اقتراحٌ لا تنفيذ**.
  ///
  /// يطابق الاسمَ الظاهر أو اسمَ الدخول بعد التطبيع العربي، ويستبعد كلَّ
  /// حسابٍ مرتبطٍ بموظفٍ آخر. وترتيبُه: مطابقةُ الاسم الظاهر أولاً.
  List<Map<String, Object?>> suggestForEmployee(String employeeName,
      {bool includeInactive = false}) {
    final want = arNorm(employeeName);
    if (want.isEmpty) return const [];
    final byName = <Map<String, Object?>>[];
    final byUsername = <Map<String, Object?>>[];
    for (final u in includeInactive ? store.listAll() : store.listActive()) {
      final linked = employeeIdOf(u);
      if (linked != null) continue; // محجوزٌ لموظفٍ آخر
      if (arNorm('${u['name'] ?? ''}') == want) {
        byName.add(u);
      } else if (arNorm('${u['username'] ?? ''}') == want) {
        byUsername.add(u);
      }
    }
    return [...byName, ...byUsername];
  }

  /// الحساباتُ المرشَّحة للربط اليدوي: كلُّ حسابٍ غيرِ محجوزٍ لموظفٍ آخر
  /// (ومعه الحسابُ المرتبطُ بهذا الموظف نفسِه ليظهر مُعلَّماً في القائمة).
  List<Map<String, Object?>> selectableFor(String employeeId) {
    final want = employeeId.trim();
    return [
      for (final u in store.listAll())
        if (employeeIdOf(u) == null || employeeIdOf(u) == want) u,
    ];
  }

  /// حسابُ الدخول الذي يجب أن يتبع موظفاً في الإيقاف/التفعيل، مع بيان
  /// **مصدرِ** المعرفة: رابطٌ صريح أم مجرّدُ اقتراحٍ بالاسم.
  ///
  /// الفرقُ ليس تجميلياً: الصريحُ يُعلَّم مربّعُه سلفاً لأن المالك قرّره
  /// مرةً واحدة، والمقترَحُ يُترك فارغاً لأنه تخمينُ النظام.
  ({Map<String, Object?>? account, bool explicit}) followerFor(
    Map<String, Object?> employee, {
    bool wantActive = true,
  }) {
    final id = '${employee['id'] ?? ''}'.trim();
    final linked = id.isEmpty ? null : staffForEmployee(id);
    if (linked != null) {
      final isActive = linked['active'] != false;
      if (isActive == wantActive) return (account: linked, explicit: true);
      return (account: null, explicit: true); // مرتبطٌ وحالتُه مطلوبةٌ سلفاً
    }
    final name = '${employee['name'] ?? ''}';
    for (final u in suggestForEmployee(name, includeInactive: !wantActive)) {
      if ((u['active'] != false) == wantActive) {
        return (account: u, explicit: false);
      }
    }
    return (account: null, explicit: false);
  }
}
