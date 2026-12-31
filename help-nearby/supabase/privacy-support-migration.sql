-- Help Nearby privacy + supporter contribution migration.
-- Run once in the Supabase SQL Editor for the existing Help Nearby project.
-- No email/password authentication is introduced.

create extension if not exists pgcrypto with schema extensions;

alter table public.hn_requests
  add column if not exists requester_contact_type text not null default 'phone';

create table if not exists public.hn_pin_attempts (
  item_id uuid primary key references public.hn_items(id) on delete cascade,
  failed_attempts integer not null default 0,
  locked_until timestamptz
);
alter table public.hn_pin_attempts enable row level security;
revoke all on public.hn_pin_attempts from anon, authenticated;

-- Public listing RPC deliberately omits phone, contact preference and PIN hash.
drop function if exists public.hn_public_listings();
create function public.hn_public_listings()
returns table(
  id uuid, category text, title text, description text, donor_name text,
  location text, status text, created_at timestamptz, has_pending_request boolean
)
language sql stable security definer set search_path=''
as $$
  select i.id,i.category,i.title,i.description,i.donor_name,i.location,i.status,i.created_at,
    exists(select 1 from public.hn_requests r where r.item_id=i.id and r.status='pending')
  from public.hn_items i order by i.created_at desc
$$;
revoke all on function public.hn_public_listings() from public;
grant execute on function public.hn_public_listings() to anon, authenticated;

-- A request stores the requester's selected contact method and value.
-- It never returns the donor phone number.
drop function if exists public.hn_create_request(uuid,text,text,text);
create or replace function public.hn_create_request(
  p_item_id uuid,p_requester_name text,p_requester_contact text,
  p_contact_type text,p_message text
) returns uuid
language plpgsql security definer set search_path=''
as $$
declare v_id uuid;
begin
  if length(trim(coalesce(p_requester_name,''))) < 2 then
    raise exception 'Please enter your name';
  end if;
  if length(trim(coalesce(p_requester_contact,''))) < 3 then
    raise exception 'Please enter a valid contact';
  end if;
  if p_contact_type not in ('phone','telegram','email') then
    raise exception 'Invalid contact type';
  end if;
  if p_contact_type='email' and p_requester_contact !~* '^[^[:space:]@]+@[^[:space:]@]+\.[^[:space:]@]+$' then
    raise exception 'Enter a valid email address';
  end if;
  if not exists(select 1 from public.hn_items i where i.id=p_item_id and i.status='available') then
    raise exception 'This item is no longer available';
  end if;
  insert into public.hn_requests(item_id,requester_id,requester_name,requester_phone,requester_contact_type,message,status)
  values(p_item_id,null,trim(p_requester_name),trim(p_requester_contact),p_contact_type,left(coalesce(trim(p_message),''),300),'pending')
  returning id into v_id;
  return v_id;
end;
$$;
revoke all on function public.hn_create_request(uuid,text,text,text,text) from public;
grant execute on function public.hn_create_request(uuid,text,text,text,text) to anon, authenticated;

-- PIN validation with a temporary lock after repeated failed attempts.
create or replace function public.hn_check_donor_pin(p_item_id uuid,p_pin text)
returns boolean
language plpgsql security definer set search_path=''
as $$
declare v_hash text; v_lock timestamptz; v_failed integer;
begin
  if p_pin !~ '^[0-9]{4}$' then return false; end if;
  select donor_pin_hash into v_hash from public.hn_items where id=p_item_id;
  if v_hash is null then return false; end if;
  select locked_until,failed_attempts into v_lock,v_failed
    from public.hn_pin_attempts where item_id=p_item_id;
  if v_lock is not null and v_lock>now() then return false; end if;
  if extensions.crypt(p_pin,v_hash)=v_hash then
    delete from public.hn_pin_attempts where item_id=p_item_id;
    return true;
  end if;
  insert into public.hn_pin_attempts as a(item_id,failed_attempts,locked_until)
  values(p_item_id,1,null)
  on conflict(item_id) do update set
    failed_attempts=case when a.locked_until is not null and a.locked_until<=now() then 1 else a.failed_attempts+1 end,
    locked_until=case when (case when a.locked_until is not null and a.locked_until<=now() then 1 else a.failed_attempts+1 end)>=5
      then now()+interval '15 minutes' else null end;
  return false;
end;
$$;
revoke all on function public.hn_check_donor_pin(uuid,text) from public;

-- Donor can see request details only after the correct item PIN is supplied.
create or replace function public.hn_get_donor_requests(p_item_id uuid,p_pin text)
returns table(id uuid,requester_name text,requester_contact text,requester_contact_type text,message text,status text,created_at timestamptz)
language plpgsql security definer set search_path=''
as $$
begin
  if not public.hn_check_donor_pin(p_item_id,p_pin) then raise exception 'Incorrect PIN or temporarily locked'; end if;
  return query
    select r.id,r.requester_name,r.requester_phone,r.requester_contact_type,r.message,r.status,r.created_at
    from public.hn_requests r where r.item_id=p_item_id order by r.created_at desc;
end;
$$;
revoke all on function public.hn_get_donor_requests(uuid,text) from public;
grant execute on function public.hn_get_donor_requests(uuid,text) to anon, authenticated;

create or replace function public.hn_approve_request(p_item_id uuid,p_request_id uuid,p_pin text)
returns boolean
language plpgsql security definer set search_path=''
as $$
begin
  if not public.hn_check_donor_pin(p_item_id,p_pin) then return false; end if;
  update public.hn_requests set status='approved'
    where id=p_request_id and item_id=p_item_id and status='pending';
  return found;
end;
$$;
revoke all on function public.hn_approve_request(uuid,uuid,text) from public;
grant execute on function public.hn_approve_request(uuid,uuid,text) to anon, authenticated;

-- Requester can check their own request using its unguessable UUID + submitted contact.
-- Donor details are returned only after the donor has approved.
create or replace function public.hn_request_status(p_request_id uuid,p_requester_contact text)
returns jsonb
language plpgsql security definer set search_path=''
as $$
declare v_status text; v_phone text; v_pref text; v_name text;
begin
  select r.status,i.phone,i.contact_pref,i.donor_name
    into v_status,v_phone,v_pref,v_name
  from public.hn_requests r join public.hn_items i on i.id=r.item_id
  where r.id=p_request_id and r.requester_phone=trim(p_requester_contact);
  if v_status is null then raise exception 'Request not found'; end if;
  if v_status<>'approved' then return jsonb_build_object('status',v_status); end if;
  return jsonb_build_object('status','approved','donor_phone',v_phone,'contact_pref',v_pref,'donor_name',v_name);
end;
$$;
revoke all on function public.hn_request_status(uuid,text) from public;
grant execute on function public.hn_request_status(uuid,text) to anon, authenticated;

-- Public clients must not read the underlying private phone/request tables.
revoke select,insert,update,delete on public.hn_items from anon;
revoke select,insert,update,delete on public.hn_requests from anon,authenticated;

-- Supporters are private by default. A name appears publicly immediately only when
-- the supporter explicitly opts in; unchecked names remain hidden.
create table if not exists public.hn_supporters (
  id uuid primary key default gen_random_uuid(),
  supporter_name text not null,
  amount numeric(10,2),
  show_name boolean not null default false,
  status text not null default 'pending' check(status in ('pending','approved','rejected')),
  created_at timestamptz not null default now()
);
alter table public.hn_supporters enable row level security;
revoke all on public.hn_supporters from anon,authenticated;

create or replace function public.hn_add_supporter(p_supporter_name text,p_amount numeric,p_show_name boolean)
returns uuid
language plpgsql security definer set search_path=''
as $$
declare v_id uuid;
begin
  if length(trim(coalesce(p_supporter_name,'')))<2 then raise exception 'Please enter your name'; end if;
  if p_amount is not null and p_amount<1 then raise exception 'Amount must be positive'; end if;
  insert into public.hn_supporters(supporter_name,amount,show_name,status)
  values(left(trim(p_supporter_name),80),p_amount,coalesce(p_show_name,false),'approved')
  returning id into v_id;
  return v_id;
end;
$$;
revoke all on function public.hn_add_supporter(text,numeric,boolean) from public;
grant execute on function public.hn_add_supporter(text,numeric,boolean) to anon,authenticated;

create or replace function public.hn_public_supporters()
returns table(supporter_name text,amount numeric)
language sql stable security definer set search_path=''
as $$
  select s.supporter_name,s.amount from public.hn_supporters s
  where s.status='approved' and s.show_name=true order by s.created_at desc
$$;
revoke all on function public.hn_public_supporters() from public;
grant execute on function public.hn_public_supporters() to anon,authenticated;
