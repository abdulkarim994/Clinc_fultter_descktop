import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../app/providers.dart';
import '../staff/staff_session.dart' show currentStaffProvider;
import 'visit_draft.dart';

/// Opt-in text fields only. Never bind passwords, keys or PINs. A field is
/// recovered only if its underlying value is unchanged from the first edit.
class FormDraft {
  FormDraft(this.ref, this.id, this.fields, {this.onError});
  final WidgetRef ref;
  final String id;
  final Map<String, TextEditingController> fields;
  final VoidCallback? onError;
  VisitDraft? _store;
  late final int _epoch;
  late final String _operator;
  final _base = <String, String>{};
  final _listeners = <TextEditingController, VoidCallback>{};
  bool _failed = false;
  String get _staff {
    final staff = ref.read(currentStaffProvider);
    return '${staff?['id'] ?? ''}/${staff?['username'] ?? ''}';
  }

  bool get _current =>
      ref.context.mounted &&
      _epoch == ref.read(accountEpochProvider) &&
      _staff == _operator;
  void attach() {
    final db = ref.read(localDbProvider);
    final auth = ref.read(authProvider);
    if (auth is! SignedIn && ref.read(cloudConfigProvider) != null) return;
    if (ref.read(dbEncryptionKeyProvider) == null &&
        db.db.select('pragma database_list').first['file'] != '')
      return;
    _epoch = ref.read(accountEpochProvider);
    _operator = _staff;
    _store = VisitDraft.form(
      db,
      auth is SignedIn ? auth.user.uid : 'local',
      _operator,
      id,
    );
    try {
      final data = _store!.load();
      for (final e in fields.entries) {
        _base[e.key] = e.value.text;
        final saved = data?[e.key];
        if (saved is Map &&
            saved['base'] == e.value.text &&
            saved['value'] is String) {
          e.value.text = saved['value'] as String;
        }
      }
      for (final c in fields.values) {
        void listener() => _flush();
        _listeners[c] = listener;
        c.addListener(listener);
      }
    } catch (_) {
      _error();
    }
  }

  void _error() {
    if (_failed) return;
    _failed = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_current) onError?.call();
    });
  }

  void _flush() {
    if (_store == null || !_current) return;
    final changed = {
      for (final e in fields.entries)
        if (e.value.text != _base[e.key])
          e.key: {'base': _base[e.key], 'value': e.value.text},
    };
    try {
      if (changed.isEmpty) {
        _store!.clearIfUnchanged();
        _store = _store!.fresh();
      } else {
        _store!.write(changed);
      }
    } catch (_) {
      _error();
    }
  }

  void saved(Iterable<String> names) {
    for (final k in names) {
      if (fields.containsKey(k)) _base[k] = fields[k]!.text;
    }
    _flush();
  }

  void consume() => _store?.consume();
  void dispose() {
    for (final e in _listeners.entries) {
      e.key.removeListener(e.value);
    }
    _listeners.clear();
  }
}
