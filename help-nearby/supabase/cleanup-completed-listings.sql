
 
-- ===== AUTOMATIC CLEANUP: DELETE COMPLETED LISTINGS AFTER FIVE DAYS =====
-- Requires Supabase pg_cron. The scheduled job runs every 15 minutes.
create extension if not exists pg_cron with schema pg_catalog;

alter table public.hn_items
  add column if not exists completed_at timestamptz;

update public.hn_items
set completed_at = coalesce(completed_at, updated_at, created_at)
where status = 'completed' and completed_at is null;

create or replace function public.hn_mark_donated(p_item_id uuid, p_pin text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_hash text;
begin
  if p_pin !~ '^[0-9]{4}$' then return false; end if;

  select donor_pin_hash into v_hash
  from public.hn_items
  where id = p_item_id and status <> 'completed';

  if v_hash is null or extensions.crypt(p_pin, v_hash) <> v_hash then
    return false;
  end if;

  update public.hn_items
  set status = 'completed',
      completed_at = now(),
      updated_at = now()
  where id = p_item_id and status <> 'completed';

  return found;
end;
$$;

do $$
declare v_job_id bigint;
begin
  select jobid into v_job_id
  from cron.job
  where jobname = 'hn-delete-completed-listings-after-five-days';
  if v_job_id is not null then perform cron.unschedule(v_job_id); end if;

  perform cron.schedule(
    'hn-delete-completed-listings-after-five-days',
    '*/15 * * * *',
    $job$
      delete from public.hn_items
      where status = 'completed'
        and completed_at is not null
        and completed_at <= now() - interval '5 days';
    $job$
  );
end;
$$;
