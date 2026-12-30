import 'dart:convert';

import '../../data/db/local_db.dart';
import '../../data/sync/db_sync.dart';

/// Local-only metadata. Every key includes both the login and local staff
/// identity. It is never exported through the clinic synchronization queue.
class VisitDraft {
  VisitDraft(this.db, String login, String staff, {String sourcePatient = ''})
    : owner = db.getOwnerUid(),
      key =
          'local.visit.v1.${jsonEncode([db.getOwnerUid(), login, staff, if (sourcePatient.isNotEmpty) sourcePatient])}';

  VisitDraft.edit(this.db, String login, String staff, String kind, String id)
    : owner = db.getOwnerUid(),
      key =
          'local.visit.edit.v1.${jsonEncode([db.getOwnerUid(), login, staff, kind, id])}';

  VisitDraft.revenue(this.db, String login, String staff, String? receiptId)
    : owner = db.getOwnerUid(),
      key =
          'local.revenue.v1.${jsonEncode([db.getOwnerUid(), login, staff, receiptId])}';

  VisitDraft.form(this.db, String login, String staff, String form)
    : owner = db.getOwnerUid(),
      key =
          'local.form.v1.${jsonEncode([db.getOwnerUid(), login, staff, form])}';

  VisitDraft._(this.db, this.owner, this.key);
  VisitDraft fresh() => VisitDraft._(db, owner, key);
  final LocalDb db;
  final String? owner;
  final String key;
  String? _version;

  bool get _active => db.getOwnerUid() == owner;
  Map<String, Object?>? load() {
    if (!_active) return null;
    final raw = getMetaValue(db, key);
    if (raw is! String) return null;
    _version = raw;
    final saved = jsonDecode(raw);
    if (saved is! Map<String, dynamic> || saved['fields'] is! Map) return null;
    return Map<String, Object?>.from(saved['fields'] as Map);
  }

  void write(Map<String, Object?> fields) {
    if (!_active) return;
    final encoded = jsonEncode({'fields': fields});
    if (encoded == _version) return;
    db.transaction(() {
      // A second window cannot overwrite a draft written since it opened.
      if (getMetaValue(db, key) != _version) throw StateError('draft changed');
      writeMetaValue(db, key, encoded, owner ?? '');
    });
    _version = encoded;
  }

  /// A second editor must not submit the same resumed visit twice. Run
  /// under the same transaction as the clinical and financial writes.
  void consume() {
    if (!_active || getMetaValue(db, key) != _version) {
      throw ArgumentError(
        'تغيّرت المسودة في نافذة أخرى. راجع الزيارة قبل إعادة الحفظ.',
      );
    }
    clearIfUnchanged();
  }

  /// Never discard a newer window's work.
  void clearIfUnchanged() {
    if (!_active || _version == null) return;
    db.execute('DELETE FROM sync_meta WHERE key=? AND value=?', [
      key,
      _version,
    ]);
  }
}
