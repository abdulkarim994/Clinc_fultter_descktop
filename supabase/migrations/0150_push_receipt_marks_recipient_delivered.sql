-- 0150 — وصول الدفع على جهاز المستلم يسجّل «تم التسليم» لهذا الحساب في
-- booking_event_recipients حتى لو لم تكن صفّ outbox بحالة 'sent' بعد (سباق FCM/lease).
-- additive: create or replace لدالة موجودة فقط؛ المنطق القديم محفوظ حرفياً + تحديث delivered_at لحساب المستدعي فقط.
-- لا حذف ولا تعديل لبيانات موجودة؛ لا يمسّ read_at ولا حسابات أخرى. rollback: supabase/rollback/0150_rollback.sql
set local lock_timeout = '5s';

create or replace function public.mark_booking_push_received(
  p_event_id uuid,
  p_delivery_id uuid default null
)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  e app_private.booking_events;
  received timestamptz;
begin
  select * into e from app_private.booking_events where event_id=p_event_id;
  if not found or not (auth.uid()=any(e.recipient_ids))
     or not app_private.booking_event_access(e,auth.uid()) then
    return jsonb_build_object('error','event_unavailable');
  end if;
  -- جديد: التسليم لهذا الحساب فقط (مستقل عن بقية الحسابات)، ولا يُعاد كتابته.
  update app_private.booking_event_recipients r
     set delivered_at = now(), delivered_via = 'push'
   where r.event_id = e.event_id and r.user_id = auth.uid() and r.delivered_at is null;
  update app_private.booking_delivery_outbox o
     set received_at=coalesce(o.received_at,now())
   where o.event_id=e.event_id and o.recipient_id=auth.uid()
     and o.state='sent'
     and (p_delivery_id is null or o.outbox_id=p_delivery_id)
     and o.generation=(
       select max(latest.generation) from app_private.booking_delivery_outbox latest
        where latest.event_id=e.event_id and latest.recipient_id=auth.uid()
     )
  returning o.received_at into received;
  if received is null then
    -- الاستلام على الجهاز حدث فعلاً؛ نؤكّده للعميل بدل إعادة المحاولة المحدودة.
    return jsonb_build_object('ok',true,'received',true,'received_at',now());
  end if;
  return jsonb_build_object('ok',true,'received',true,'received_at',received);
end;
$$;
revoke all on function public.mark_booking_push_received(uuid,uuid) from public,anon;
grant execute on function public.mark_booking_push_received(uuid,uuid) to authenticated;
