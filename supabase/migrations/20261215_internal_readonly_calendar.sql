-- Read-only shared-code calendar, separate from management access.
-- Set the real code privately in Supabase SQL Editor (never commit plaintext).
create table if not exists private.vc_calendar_access (
  name text primary key,
  code_hash text not null
);
revoke all on private.vc_calendar_access from public,anon,authenticated;
insert into private.vc_calendar_access(name,code_hash)
values('internal',extensions.crypt(gen_random_uuid()::text,extensions.gen_salt('bf')))
on conflict(name) do nothing;

create or replace function private.vc_calendar_authorized(p_code text)
returns boolean language sql stable security definer set search_path=''
as $$
  select exists(
    select 1 from private.vc_calendar_access c
    where c.name='internal'
      and length(coalesce(p_code,'')) between 8 and 128
      and extensions.crypt(p_code,c.code_hash)=c.code_hash
  )
$$;
revoke all on function private.vc_calendar_authorized(text) from public,anon,authenticated;

create or replace function public.vc_internal_calendar(
  p_code text,p_from date,p_to date
)
returns jsonb language plpgsql stable security definer set search_path=''
as $$
begin
  if not private.vc_calendar_authorized(p_code) then return null; end if;
  if p_from is null or p_to is null or p_to<p_from or p_to>p_from+interval '62 days' then
    raise exception 'Invalid calendar date range';
  end if;
  return coalesce((
    select jsonb_agg(e order by (e->>'event_date'),(e->>'start_time'),(e->>'event_name'))
    from (
      select jsonb_build_object(
        'id',r.id,'event_name',r.event_name,'event_date',r.event_date,
        'start_time',r.start_time,'end_time',r.end_time,
        'space_ids',r.space_ids,'status',r.request_status,
        'source','request','setup_date',r.setup_date,'teardown_date',r.teardown_date
      ) as e
      from public.event_requests r
      where r.request_status in ('Tentatively scheduled','Confirmed')
        and (r.event_date between p_from and p_to
          or r.setup_date between p_from and p_to
          or r.teardown_date between p_from and p_to)
      union all
      select jsonb_build_object(
        'id',b.id,'event_name',b.event_name,'event_date',b.event_date,
        'start_time',b.start_time,'end_time',b.end_time,
        'space_ids',b.space_ids,
        'status',case when b.status='Tentative' then 'Tentatively scheduled' else 'Confirmed' end,
        'source','internal','setup_date',b.setup_date,'teardown_date',b.teardown_date
      ) as e
      from public.vc_internal_bookings b
      where b.status in ('Tentative','Confirmed')
        and (b.event_date between p_from and p_to
          or b.setup_date between p_from and p_to
          or b.teardown_date between p_from and p_to)
    ) q
  ),'[]'::jsonb);
end;
$$;
revoke all on function public.vc_internal_calendar(text,date,date) from public,anon,authenticated;
grant execute on function public.vc_internal_calendar(text,date,date) to anon,authenticated;
-- Only event metadata is returned. Never return requester/owner email or phone to internal viewers.
