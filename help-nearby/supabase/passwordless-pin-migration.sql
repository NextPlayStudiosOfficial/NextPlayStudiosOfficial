-- Help Nearby: passwordless public requests + donor PIN verification
-- Run this file once in Supabase SQL Editor.

create extension if not exists pgcrypto with schema extensions;

alter table public.hn_items
  alter column donor_id drop not null;
alter table public.hn_requests
  alter column requester_id drop not null;

alter table public.hn_items
  add column if not exists donor_pin_hash text;

-- Public listing data never includes donor phone or PIN hash.
drop function if exists public.hn_public_listings();
create function public.hn_public_listings()
returns table(
  id uuid,
  category text,
  title text,
  description text,
  donor_name text,
  location text,
  status text,
  created_at timestamptz,
  has_pending_request boolean
)
language sql stable security definer set search_path=''
as $$
  select i.id,i.category,i.title,i.description,i.donor_name,i.location,i.status,i.created_at,
    exists(select 1 from public.hn_requests r where r.item_id=i.id and r.status='pending')
  from public.hn_items i
  order by i.created_at desc
$$;
revoke all on function public.hn_public_listings() from public;
grant execute on function public.hn_public_listings() to anon, authenticated;

-- Create a listing without an account; store only a bcrypt hash of the donor PIN.
create or replace function public.hn_create_listing(
  p_category text,p_title text,p_description text,p_donor_name text,p_location text,
  p_phone text,p_contact_pref text,p_pin text
) returns uuid
language plpgsql security definer set search_path=''
as $$
declare v_id uuid;
begin
  if p_pin !~ '^[0-9]{4}$' then raise exception 'PIN must be exactly 4 digits'; end if;
  if p_phone !~ '^[0-9]{10}$' then raise exception 'Phone must be 10 digits'; end if;
  insert into public.hn_items(donor_id,category,title,description,donor_name,location,phone,contact_pref,status,donor_pin_hash)
  values(null,p_category,p_title,p_description,p_donor_name,p_location,p_phone,p_contact_pref,'available',extensions.crypt(p_pin,extensions.gen_salt('bf')))
  returning id into v_id;
  return v_id;
end;
$$;
revoke all on function public.hn_create_listing(text,text,text,text,text,text,text,text) from public;
grant execute on function public.hn_create_listing(text,text,text,text,text,text,text,text) to anon,authenticated;

-- Create pending request; return donor WhatsApp number only to the person who just requested.
create or replace function public.hn_create_request(
  p_item_id uuid,p_requester_name text,p_requester_phone text,p_message text
) returns jsonb
language plpgsql security definer set search_path=''
as $$
declare v_phone text; v_title text;
begin
  if p_requester_phone !~ '^[0-9]{10}$' then raise exception 'Phone must be 10 digits'; end if;
  select i.phone,i.title into v_phone,v_title
  from public.hn_items i where i.id=p_item_id and i.status='available';
  if v_phone is null then raise exception 'This item is no longer available'; end if;
  insert into public.hn_requests(item_id,requester_id,requester_name,requester_phone,message,status)
  values(p_item_id,null,p_requester_name,p_requester_phone,coalesce(nullif(p_message,''),'I would like this item'),'pending');
  return jsonb_build_object('donor_phone',v_phone,'item_title',v_title);
end;
$$;
revoke all on function public.hn_create_request(uuid,text,text,text) from public;
grant execute on function public.hn_create_request(uuid,text,text,text) to anon,authenticated;

-- Only the matching donor PIN can mark the item donated.
create or replace function public.hn_mark_donated(p_item_id uuid,p_pin text)
returns boolean
language plpgsql security definer set search_path=''
as $$
declare v_hash text;
begin
  if p_pin !~ '^[0-9]{4}$' then return false; end if;
  select donor_pin_hash into v_hash from public.hn_items
  where id=p_item_id and status<>'completed';
  if v_hash is null or extensions.crypt(p_pin,v_hash)<>v_hash then return false; end if;
  update public.hn_items set status='completed',updated_at=now()
  where id=p_item_id and status<>'completed';
  return found;
end;
$$;
revoke all on function public.hn_mark_donated(uuid,text) from public;
grant execute on function public.hn_mark_donated(uuid,text) to anon,authenticated;

-- Remove old authenticated-only policies; all public writes go through the checked RPCs above.
drop policy if exists "HN donors can create listings" on public.hn_items;
drop policy if exists "HN users can create requests" on public.hn_requests;
