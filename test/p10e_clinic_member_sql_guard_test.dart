import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
void main() {
  final sql = File('supabase/migrations/0143_enforce_clinic_member_permissions.sql').readAsStringSync();
  test('identity based permission gate', () { expect(sql, contains('member_has_permission')); expect(sql, contains('auth.uid()')); expect(sql, contains('permissions')); expect(sql, contains("p_entity not in ('appointments','queue_patients')")); expect(sql, contains("raise exception 'clinic_forbidden'")); });
  test('raw rows revoked and projected view exposed', () { expect(sql, contains('create or replace view public.member_sync_rows')); expect(sql, contains('revoke all on public.sync_rows from public,anon,authenticated')); expect(sql, contains('project_member_payload')); expect(sql, contains('security_barrier=true')); });
  test('finance and xray paths fail closed', () { expect(sql, contains("p_section in ('xrays','inventory') then return false")); expect(sql, contains("p_entity in ('expenses','debts')")); expect(sql, contains('without_finance')); expect(sql, contains("p_entity in ('xrays','inventory','inventory_movements','stock') then return false")); });
  test('permission and clinic changes advance epoch', () { expect(sql, contains('bump_permission_epoch')); expect(sql, contains('bump_assignment_epoch')); expect(sql, contains('permission_epoch')); });
}

