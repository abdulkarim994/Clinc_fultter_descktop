/// ============================================================================
///  Employees Repository — موظفو العيادة (تمريض/إداريون) ورواتبهم.
/// ============================================================================
///
///  كيان متزامن جديد (دفعة المصروفات). لا جدول جديد على الخادم: يتدفّق عبر
///  `sync_rows` العام كبقية الكيانات (تحقّقنا أن `apply_changes` بلا قائمة
///  كيانات مسموحة، والمفتاح (user_id, entity, id) نصّي حر).
///
///  لكل موظف راتبٌ أساسي شهري (`base_salary`) قابل للتخصيص فردياً. المتبقّي
///  في شهرٍ ما يُحسب من سحوباته في جدول `expenses` (category =
///  `salary_withdrawal`) — لا يُخزَّن عمودُ متبقٍّ حتى لا ينحرف.
library;

import '../db/local_db.dart';
import 'base_repository.dart';

const _columns = [
  'id', 'clinic_id', 'name', 'role', 'base_salary', 'active', 'sort', 'note',
  'created_at', 'updated_at',
  '_mod', '_hlc', '_deleted', '_dirty', '_origin', 'server_seq', 'owner_uid',
  'data',
];

class EmployeesRepository extends BaseRepository {
  EmployeesRepository(LocalDb db) : super(db, 'employees', _columns);

  /// كل الموظفين غير المحذوفين، مرتّبين حسب الترتيب اليدوي ثم الاسم.
  ///
  /// م201 — **العمود `active` صار يُقرأ.** كان موجوداً في المخطط
  /// (`active INTEGER DEFAULT 1`) وفي الأعمدة المسجَّلة، لكنه يُكتب ثابتاً
  /// `1` ولا يُفحَص في أي استعلام — فالإيقافُ لم يكن ممكناً أصلاً وإن بدا
  /// مهيَّأً. والقاعدة تُنسَخ عن نظام حسابات الدخول الذي حسم فيه المالك
  /// «الإيقاف بدل الحذف» قبلاً: [getAllSorted] للعمل اليومي،
  /// و`includeInactive: true` لشاشة الإدارة وحدها.
  List<Row> getAllSorted({bool includeInactive = false}) {
    final oc = db.ownerClause();
    final rows = db.query(
      'SELECT * FROM employees WHERE _deleted = 0'
      '${includeInactive ? '' : ' AND IFNULL(active, 1) <> 0'}${oc.sql} '
      'ORDER BY sort ASC, name ASC',
      oc.params,
    );
    return [for (final r in rows) parseRowDataInPlace(r)];
  }

  /// م201 — الموظفون الموقوفون وحدهم (لقائمة «الموقوفون» في الإدارة).
  List<Row> getSuspended() {
    final oc = db.ownerClause();
    final rows = db.query(
      'SELECT * FROM employees WHERE _deleted = 0 AND IFNULL(active, 1) = 0'
      '${oc.sql} ORDER BY sort ASC, name ASC',
      oc.params,
    );
    return [for (final r in rows) parseRowDataInPlace(r)];
  }

  /// م201 — إيقافٌ أو إعادةُ تفعيل. الكيان مُزامَن فيسري على كل الأجهزة،
  /// ولا يُحذف صفٌّ ولا سجلٌّ مالي — البيانات التاريخية تبقى كما هي.
  void setActive(String id, bool active) {
    final existing = getById(id);
    if (existing == null) return;
    upsertLocal({'id': id, 'active': active ? 1 : 0}, base: existing);
  }

  /// هل الموظف موقوف؟
  bool isSuspended(Map<String, Object?>? row) {
    if (row == null) return false;
    final v = row['active'];
    if (v == null) return false; // الغياب = نشط (توافقٌ للصفوف القديمة)
    if (v is bool) return !v;
    return '$v' == '0' || '$v' == 'false';
  }
}
