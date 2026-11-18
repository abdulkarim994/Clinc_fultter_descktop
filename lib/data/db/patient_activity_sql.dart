/// S2-B — جدولُ **نشاط المرضى** `patient_activity` المُصان بمشغِّلات SQLite.
///
/// ## لماذا
/// `PatientsRepository.clinicOrderedNames` كان يمسح كلَّ سجلات/تركيبات/ديون
/// العيادة في **كلِّ** نبضة ويُرجع كلَّ الأسماء. هنا صفٌّ واحدٌ لكلِّ
/// (عيادة، اسم) يحمل: أقصى نشاط، وعدّادَ «المُنشِئين» (سجلٌّ ليس دفعةَ دَين +
/// تركيبة) وعدّادَ الديون الحيّة. قراءةُ الصفحة = مسحُ فهرسٍ مرتَّبٍ بـLIMIT.
///
/// ## الصيانة (مصدرُ حقيقةٍ واحد: الجداول الثلاثة)
/// المشغِّلاتُ تعمل على كلِّ كتابةٍ **أياً كان مصدرُها** (حفظٌ محليٌّ، دمجُ
/// مزامنة، دمجُ مرضى، حذفٌ ناعم/صلب) لأنها على الجداول نفسِها:
///  * INSERT حيٌّ ⇒ upsert تزايديّ (أقصى نشاط، +العدّادات).
///  * UPDATE بنفس المفتاح والحيّة وصفةِ المُنشِئ ونشاطٍ لا ينقص ⇒ `MAX`.
///  * أيُّ تحوّلٍ آخر (حذف · إعادة تسمية · نقل عيادة · نقصُ نشاط) وكذلك
///    DELETE ⇒ يُعلَّم المفتاحُ القديمُ والجديدُ `stale=1` ويُعاد حسابُه
///    **كسولاً** قبل القراءة من الجداول بالفهارس القائمة
///    (`idx_*_jname`) — [refreshStaleSql].
///  * [rebuildSql] يعيد البناءَ من الصفر (الترقيةُ مرّةً واحدة + الإصلاح).
///
/// ⚠️ لا عمودَ مالك: قاعدةُ الجهاز لحسابٍ واحد (م469)؛ والجداولُ المصدرُ تُقرأ
/// بلا شرط حساب هنا.
/// ⚠️ الاسمُ مشذَّبٌ `TRIM(json name)` كما في `clinicOrderedNames`؛ وإعادةُ
/// الحساب الكسولة تطابقه بالتساوي على `json name` (فهرسُ التعبير) فاسمٌ
/// بمسافاتٍ طرفيةٍ في الحمولة الخام لا يُعاد حسابُه إلا بـ[rebuildSql].
library;

const String patientActivityFlag = 'patient_activity_v1_built';

/// استخراجٌ آمن: كتلةٌ تالفةٌ (ليست JSON) تعطي NULL بدل أن تُفشل الإدراج
/// كلَّه في المشغِّل (فيسقط الصفُّ من الدمج). الصفُّ التالف = لا نشاط.
String _jx(String r, String key) =>
    "CASE WHEN json_valid($r.data) THEN json_extract($r.data, '\$.$key') END";

const String _nameX = "TRIM(CASE WHEN json_valid(%s.data) THEN "
    "json_extract(%s.data, '\$.name') END)";

/// تعبيرُ النشاط — حرفياً مفتاحُ `clinicOrderedNames` القديم.
String _act(String r) => "COALESCE(NULLIF(CAST(${_jx(r, '_activityAt')} "
    "AS INTEGER), 0), CAST((julianday($r.date) - "
    '2440587.5) * 86400000 AS INTEGER), 0)';

String _name(String r) => _nameX.replaceAll('%s', r);

/// لكلِّ جدولٍ: تعبيرُ العيادة، وشرطُ «المُنشِئ»، وإسهامُ الدَّين.
class _Src {
  const _Src(this.table, this.clinicX, this.creatorX, this.debtX, this.actOn,
      this.updateOf);
  final String table;

  /// أعمدةُ `UPDATE OF` (الأعمدةُ الموجودةُ فعلاً في الجدول).
  final String updateOf;
  final String Function(String r) clinicX;
  final String Function(String r) creatorX;
  final String Function(String r) debtX;
  final bool actOn;
}

final List<_Src> _srcs = [
  _Src('records', (r) => '$r.clinic',
      (r) => 'CASE WHEN COALESCE($r.isDebtPayment, 0) = 0 THEN 1 ELSE 0 END',
      (r) => '0', true, 'data, date, clinic, _deleted, isDebtPayment'),
  _Src('prosthetics', (r) => _jx(r, 'clinic'),
      (r) => '1', (r) => '0', true, 'data, date, clinic_id, _deleted'),
  _Src('debts', (r) => _jx(r, 'clinic'), (r) => '0',
      (r) => '1', false, 'data, _deleted'),
];

String _live(_Src s, String r) => '$r._deleted IS 0 AND ${s.clinicX(r)} IS NOT NULL '
    "AND COALESCE(${_name(r)}, '') <> ''";

String _actOf(_Src s, String r) => s.actOn ? _act(r) : '0';

/// الجدولُ والفهارس.
const List<String> patientActivityDdl = [
  '''CREATE TABLE IF NOT EXISTS patient_activity (
  clinic TEXT NOT NULL,
  name TEXT NOT NULL,
  act INTEGER NOT NULL DEFAULT 0,
  creators INTEGER NOT NULL DEFAULT 0,
  debts INTEGER NOT NULL DEFAULT 0,
  stale INTEGER NOT NULL DEFAULT 0,
  PRIMARY KEY (clinic, name)
) WITHOUT ROWID;''',
  // مسحُ الصفحة الأولى + العدّ بفهرسٍ مغطٍّ (بلا رجوعٍ للجدول).
  'CREATE INDEX IF NOT EXISTS idx_patient_activity_order '
      'ON patient_activity(clinic, act DESC, name, creators, debts);',
  'CREATE INDEX IF NOT EXISTS idx_patient_activity_stale '
      'ON patient_activity(stale) WHERE stale = 1;',
];

String _upsertNew(_Src s) =>
    'INSERT INTO patient_activity(clinic, name, act, creators, debts, stale) '
    'VALUES (${s.clinicX('NEW')}, ${_name('NEW')}, ${_actOf(s, 'NEW')}, '
    '${s.creatorX('NEW')}, ${s.debtX('NEW')}, 0) '
    'ON CONFLICT(clinic, name) DO UPDATE SET '
    'act = MAX(act, excluded.act), '
    'creators = creators + excluded.creators, '
    'debts = debts + excluded.debts;';

String _markStale(_Src s, String r) =>
    'INSERT INTO patient_activity(clinic, name, act, creators, debts, stale) '
    'VALUES (${s.clinicX(r)}, ${_name(r)}, 0, 0, 0, 1) '
    'ON CONFLICT(clinic, name) DO UPDATE SET stale = 1;';

/// علمُ توقيف الإخلاء (نفسُ علم لقطات المال): أثناء الإخلاء لا تُحذف الأسماء
/// من قائمة المرضى. يلزم وجودُ `money_snapshot_ctl` قبل إنشاء المشغِّلات.
const String _notSuspended =
    "(SELECT v FROM money_snapshot_ctl WHERE k='suspend') IS NOT 1";

/// مشغِّلاتُ الجداول الثلاثة.
List<String> patientActivityTriggers() {
  final out = <String>[];
  for (final s in _srcs) {
    final t = s.table;
    final same = '${_live(s, 'OLD')} AND ${_live(s, 'NEW')} '
        'AND ${s.clinicX('OLD')} = ${s.clinicX('NEW')} '
        'AND ${_name('OLD')} = ${_name('NEW')} '
        'AND ${s.creatorX('OLD')} = ${s.creatorX('NEW')} '
        'AND ${_actOf(s, 'NEW')} >= ${_actOf(s, 'OLD')}';
    out.addAll([
      'DROP TRIGGER IF EXISTS pa_${t}_ai;',
      'DROP TRIGGER IF EXISTS pa_${t}_au_fast;',
      'DROP TRIGGER IF EXISTS pa_${t}_au_old_stale;',
      'DROP TRIGGER IF EXISTS pa_${t}_au_new_stale;',
      'DROP TRIGGER IF EXISTS pa_${t}_ad;',
      'CREATE TRIGGER IF NOT EXISTS pa_${t}_ai AFTER INSERT ON $t '
          'WHEN $_notSuspended AND ${_live(s, 'NEW')} BEGIN ${_upsertNew(s)} END;',
      // تحويلٌ لا ينقص: أقصى نشاطٍ فقط.
      'CREATE TRIGGER IF NOT EXISTS pa_${t}_au_fast '
          'AFTER UPDATE OF ${s.updateOf} ON $t '
          'WHEN $_notSuspended AND $same BEGIN '
          'UPDATE patient_activity SET act = MAX(act, ${_actOf(s, 'NEW')}) '
          'WHERE clinic = ${s.clinicX('NEW')} AND name = ${_name('NEW')}; END;',
      'CREATE TRIGGER IF NOT EXISTS pa_${t}_au_old_stale '
          'AFTER UPDATE OF ${s.updateOf} ON $t '
          'WHEN $_notSuspended AND ${_live(s, 'OLD')} AND NOT ($same) BEGIN '
          '${_markStale(s, 'OLD')} END;',
      'CREATE TRIGGER IF NOT EXISTS pa_${t}_au_new_stale '
          'AFTER UPDATE OF ${s.updateOf} ON $t '
          'WHEN $_notSuspended AND ${_live(s, 'NEW')} AND NOT ($same) BEGIN '
          '${_markStale(s, 'NEW')} END;',
      'CREATE TRIGGER IF NOT EXISTS pa_${t}_ad AFTER DELETE ON $t '
          'WHEN $_notSuspended AND ${_live(s, 'OLD')} BEGIN ${_markStale(s, 'OLD')} END;',
    ]);
  }
  return out;
}

/// إعادةُ حسابِ المفاتيح `stale=1` من الجداول (كلُّها، أو [limit] منها
/// للتقطيع) ثم حذفُ المجموعات الفارغة. جملتان تُنفَّذان معاً.
List<String> refreshStaleSql({int? limit}) {
  String rowsOf(String table) => switch (table) {
        'records' => 'FROM records x WHERE x._deleted = 0 '
            'AND json_valid(x.data) '
            'AND ${_name('x')} = pa.name '
            'AND x.clinic = pa.clinic',
        'prosthetics' => 'FROM prosthetics x WHERE x._deleted = 0 '
            'AND json_valid(x.data) '
            'AND ${_name('x')} = pa.name '
            'AND ${_jx('x', 'clinic')} = pa.clinic',
        _ => 'FROM debts x WHERE x._deleted = 0 '
            'AND json_valid(x.data) '
            'AND ${_name('x')} = pa.name '
            'AND ${_jx('x', 'clinic')} = pa.clinic',
      };
  final scope = limit == null
      ? 'pa.stale = 1'
      : 'pa.stale = 1 AND (pa.clinic, pa.name) IN (SELECT clinic, name FROM '
          'patient_activity WHERE stale = 1 LIMIT $limit)';
  final upd = 'UPDATE patient_activity AS pa SET '
      'act = MAX(COALESCE((SELECT MAX(${_act('x')}) ${rowsOf('records')}), 0), '
      'COALESCE((SELECT MAX(${_act('x')}) ${rowsOf('prosthetics')}), 0)), '
      'creators = (SELECT COUNT(*) ${rowsOf('records')} '
      'AND COALESCE(x.isDebtPayment, 0) = 0) '
      '+ (SELECT COUNT(*) ${rowsOf('prosthetics')}), '
      'debts = (SELECT COUNT(*) ${rowsOf('debts')}), '
      'stale = 0 WHERE $scope;';
  return [
    upd,
    'DELETE FROM patient_activity WHERE stale = 0 AND creators = 0 '
        'AND debts = 0;',
  ];
}

/// البناءُ من الصفر (يُفرغ الجدول أولاً).
List<String> rebuildSql() => [
      'DELETE FROM patient_activity;',
      for (final s in _srcs)
        'INSERT INTO patient_activity(clinic, name, act, creators, debts, stale) '
            'SELECT ${s.clinicX('r')}, ${_name('r')}, MAX(${_actOf(s, 'r')}), '
            'SUM(${s.creatorX('r')}), SUM(${s.debtX('r')}), 0 '
            'FROM ${s.table} r WHERE ${_live(s, 'r')} '
            'GROUP BY 1, 2 '
            'ON CONFLICT(clinic, name) DO UPDATE SET '
            'act = MAX(act, excluded.act), '
            'creators = creators + excluded.creators, '
            'debts = debts + excluded.debts;',
    ];
