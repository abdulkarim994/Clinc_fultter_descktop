/// Read-only source history, deliberately separate from registered profiles.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../data/repositories/legacy_history_search_repository.dart';
import '../staff/staff_clinics.dart' show staffClinicsOf;
import '../staff/staff_session.dart' show currentStaffProvider;
import 'patient_search_scope.dart';

/// Uses the established scope builder for both render and fresh tap/read checks.
/// No config-clinic grant, cached-clock capability, or broad retry on denial.
PatientSearchScopeSnapshot legacyHistoryScope(WidgetRef ref, {
  String? clinic, required String query, bool watch = false,
}) {
  final repos = watch ? ref.watch(reposProvider) : ref.read(reposProvider);
  final db = watch ? ref.watch(localDbProvider) : ref.read(localDbProvider);
  final sync = watch ? ref.watch(syncContextProvider) : ref.read(syncContextProvider);
  final auth = watch ? ref.watch(authProvider) : ref.read(authProvider);
  final epoch = watch ? ref.watch(accountEpochProvider) : ref.read(accountEpochProvider);
  final member = watch ? ref.watch(membershipProvider) : ref.read(membershipProvider);
  final staff = watch ? ref.watch(currentStaffProvider) : ref.read(currentStaffProvider);
  final clock = watch ? ref.watch(membershipClockProvider) : ref.read(membershipClockProvider);
  return readPatientSearchScope(repos,
    contextIdentity: sync, accountEpoch: epoch, authIdentity: auth,
    staffIdentity: staff == null ? null : jsonEncode(staff),
    staffClinics: staffClinicsOf(staff), membership: member.membership,
    membershipRevoked: member.revoked, lastRenewedAt: member.lastRenewedAt,
    now: clock(), selectedClinic: clinic, filterKey: query, localOnly: true,
    transportIdentity: sync.transport,
    contextValid: !sync.isStaleEpoch && identical(sync.repos, repos) &&
      identical(sync.db, db) && identical(repos.db, db),
  );
}

class LegacyHistoryTarget {
  const LegacyHistoryTarget({required this.card, required this.scope, required this.query, this.clinic});
  final LegacyHistoryCard card;
  final PatientSearchScopeSnapshot scope;
  final String query;
  final String? clinic;
}

class LegacyHistoryScreen extends ConsumerStatefulWidget {
  const LegacyHistoryScreen({super.key, required this.target, required this.isCurrent});
  final LegacyHistoryTarget target;
  /// Intent-only callback, never reads the originating WidgetRef.
  final bool Function() isCurrent;

  @override
  ConsumerState<LegacyHistoryScreen> createState() => _LegacyHistoryScreenState();
}

class _LegacyHistoryScreenState extends ConsumerState<LegacyHistoryScreen> {
  Timer? _poll, _lease;
  bool _retired = false;

  @override
  void initState() {
    super.initState();
    // Recheck external/direct DB edits even if no Riverpod revision was emitted.
    _poll = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
    final expiry = widget.target.scope.leaseExpiresAt;
    if (expiry != null) {
      final remaining = expiry.add(const Duration(milliseconds: 1))
        .difference(ref.read(membershipClockProvider)());
      _lease = Timer(remaining.isNegative ? Duration.zero : remaining, () {
        if (mounted) setState(() {});
      });
    }
  }

  @override
  void dispose() {
    _poll?.cancel();
    _lease?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final target = widget.target;
    final scope = legacyHistoryScope(ref, clinic: target.clinic, query: target.query, watch: true);
    LegacyHistorySource? source;
    if (!_retired && widget.isCurrent() && scope.isValid && scope == target.scope) {
      source = LegacyHistorySearchRepository(ref.read(reposProvider)).readSelected(
        target.card, allowedClinics: scope.allowedClinics, clinic: scope.selectedClinic,
      );
    }
    if (source == null) _retired = true;
    return Scaffold(
      key: const Key('legacy-history-screen'),
      appBar: AppBar(title: const Text('سجل تاريخي محلي — للقراءة فقط')),
      body: source == null
        ? const Center(child: Text('لم يعد هذا السجل متاحاً. أعد البحث.',
            key: Key('legacy-history-unavailable')))
        : ListView(padding: const EdgeInsets.all(16), children: [
            Text(target.card.name, style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: 8),
            const Text('هوية المريض غير مثبتة — هذا المصدر فقط، دون دمج أو تعديل.'),
            const SizedBox(height: 16),
            Text(target.card.clinic.trim().isEmpty ? 'العيادة غير محددة' : target.card.clinic),
            if (target.card.phone.isNotEmpty) Text(target.card.phone),
            Text('${target.card.table == 'records' ? 'سجل' : 'تركيبة'}: ${target.card.storageId}'),
            if (source.date.isNotEmpty) Text(source.date),
            if (source.service.isNotEmpty) Text(source.service),
            if (source.notes.isNotEmpty) Text(source.notes),
          ]),
    );
  }
}
