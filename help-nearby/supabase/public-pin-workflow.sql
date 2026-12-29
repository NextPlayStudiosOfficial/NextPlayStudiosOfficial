-- Help Nearby: public browsing, request form, donor PIN verification.
-- Run this entire migration once in Supabase SQL Editor.

create extension if not exists pgcrypto with schema extensions;

alter table public.hn_items
  alter column donor_id drop not null;
alter table public.hn_items
  add column if not exists donor_pin_hash text;

alter table public.hn_requests
  alter column requester_id drop not null;
alter table public.hn_requests
  add column if not exists requester_phone text;

create table if not exists public.hn_pin_attempts (
  item_id uuid primary key references public.hn_items(id) on delete cascade,
  failed_attempts integer not null default 0,
  locked_until timestamptz
);
alter table public.hn_pin_attempts enable row level security;
revoke all on public.hn_pin_attempts from anon, authenticated;

-- Public listing data includes the donor WhatsApp number so requesters can contact them.
drop function if exists public.hn_public_listings();
create function public.hn_public_listings()
returns table(
  id uuid, category text, title text, description text, donor_name text,
  location text, status text, created_at timestamptz, donor_phone text,
  has_pending_request boolean
)
language sql stable security definer set search_path=''
as $$
  select i.id, i.category, i.title, i.description, i.donor_name,
         i.location, i.status, i.created_at, i.phone,
         exists(select 1 from public.hn_requests r where r.item_id=i.id and r.status='pending')
  from public.hn_items i
  order by i.created_at desc
$$;

create or replace function public.hn_create_listing(
  p_category text, p_title text, p_description text, p_donor_name text,
  p_location text, p_phone text, p_contact_pref text, p_pin text
) returns uuid
language plpgsql security definer set search_path=''
as $$
declare new_id uuid;
begin
  if p_pin !~ '^[0-9]{4}$' then raise exception 'PIN must be exactly 4 digits'; end if;
  if p_phone !~ '^[0-9]{10,15}$' then raise exception 'Enter a valid phone number'; end if;
  insert into public.hn_items(
    donor_id, category, title, description, donor_name, location, phone,
    contact_pref, status, donor_pin_hash
  ) values (
    null, p_category, trim(p_title), trim(p_description), trim(p_donor_name),
    trim(p_location), p_phone, coalesce(p_contact_pref,'both'), 'available',
    extensions.crypt(p_pin, extensions.gen_salt('bf'))
  ) returning id into new_id;
  return new_id;
end;
$$;

create or replace function public.hn_create_request(
  p_item_id uuid, p_requester_name text, p_requester_phone text, p_message text
) returns uuid
language plpgsql security definer set search_path=''
as $$
declare new_id uuid;
begin
  if p_requester_name is null or length(trim(p_requester_name)) < 2 then
    raise exception 'Please enter your name';
  end if;
  if p_requester_phone !~ '^[0-9]{10,15}$' then
    raise exception 'Enter a valid phone number';
  end if;
  if not exists(select 1 from public.hn_items i where i.id=p_item_id and i.status='available') then
    raise exception 'This item is no longer available';
  end if;
  insert into public.hn_requests(item_id, requester_id, requester_name, requester_phone, message, status)
  values(p_item_id, null, trim(p_requester_name), p_requester_phone, left(coalesce(trim(p_message),''),300), 'pending')
  returning id into new_id;
  return new_id;
end;
$$;

create or replace function public.hn_mark_donated(p_item_id uuid, p_pin text)
returns boolean
language plpgsql security definer set search_path=''
as $$
declare saved_hash text; attempts integer; lock_time timestamptz;
begin
  select i.donor_pin_hash into saved_hash
  from public.hn_items i where i.id=p_item_id and i.status='available';
  if saved_hash is null then return false; end if;

  select a.failed_attempts, a.locked_until into attempts, lock_time
  from public.hn_pin_attempts a where a.item_id=p_item_id;
  if lock_time is not null and lock_time > now() then
    raise exception 'Too many wrong PIN attempts. Try again after 15 minutes.';
  end if;

  if p_pin !~ '^[0-9]{4}$' or extensions.crypt(p_pin, saved_hash) <> saved_hash then
    insert into public.hn_pin_attempts(item_id, failed_attempts, locked_until)
    values(p_item_id, 1, null)
    on conflict(item_id) do update set
      failed_attempts = case when public.hn_pin_attempts.locked_until is not null
        and public.hn_pin_attempts.locked_until <= now() then 1
        else public.hn_pin_attempts.failed_attempts + 1 end,
      locked_until = case when (case when public.hn_pin_attempts.locked_until is not null
        and public.hn_pin_attempts.locked_until <= now() then 1
        else public.hn_pin_attempts.failed_attempts + 1 end) >= 5
        then now() + interval '15 minutes' else null end;
    return false;
  end if;

  update public.hn_items set status='completed', updated_at=now()
  where id=p_item_id and status='available';
  delete from public.hn_pin_attempts where item_id=p_item_id;
  return found;
end;
$$;

-- All writes must go through the validated RPC functions above.
revoke insert, update, delete on public.hn_items from anon, authenticated;
revoke insert, update, delete on public.hn_requests from anon, authenticated;
grant select on public.hn_items to anon, authenticated;
grant select on public.hn_requests to anon, authenticated;

revoke all on function public.hn_public_listings() from public;
revoke all on function public.hn_create_listing(text,text,text,text,text,text,text,text) from public;
revoke all on function public.hn_create_request(uuid,text,text,text) from public;
revoke all on function public.hn_mark_donated(uuid,text) from public;
grant execute on function public.hn_public_listings() to anon, authenticated;
grant execute on function public.hn_create_listing(text,text,text,text,text,text,text,text) to anon, authenticated;
grant execute on function public.hn_create_request(uuid,text,text,text) to anon, authenticated;
grant execute on function public.hn_mark_donated(uuid,text) to anon, authenticated;
