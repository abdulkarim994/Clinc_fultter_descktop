import '../db/local_db.dart';
import 'pull.dart' show cursorKey, pullResumeKey;

const hotReplayKey = 'sync.recovery.hot_replay.v1';

/// يعيد مواضع القراءة فقط؛ كل صفوف الجهاز وأدلة التغطية تبقى كما هي.
/// الأخطاء تنتشر للبوابة، فلا نعلن إصلاحاً جزئياً نجح بصمت.
void resetSyncReadPositions(LocalDb db) {
  db.transaction(() {
    db.execute('DELETE FROM sync_meta WHERE key IN (?, ?)', [
      cursorKey,
      pullResumeKey,
    ]);
    db.execute('INSERT OR REPLACE INTO sync_meta(key, value) VALUES (?, ?)', [
      hotReplayKey,
      '1',
    ]);
  });
}

bool isHotReplayPending(LocalDb db) =>
    db.queryFirst('SELECT value FROM sync_meta WHERE key = ?', [
      hotReplayKey,
    ])?['value'] ==
    '1';
