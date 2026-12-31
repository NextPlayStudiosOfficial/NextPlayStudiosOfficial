-- Help Nearby: private chat, required listing photos, and no phone-number exchange.
-- Run once in Supabase SQL Editor AFTER the existing Help Nearby migrations.
create extension if not exists pgcrypto with schema extensions;

-- Remove phone-number collection from the active item/request workflow.
alter table public.hn_items alter column phone drop not null;
alter table public.hn_requests alter column requester_phone drop not null;
alter table public.hn_items add column if not exists image_data text;
alter table public.hn_requests add column if not exists requester_token_hash text;
-- The old status RPC exposed donor phone details; remove it entirely.
drop function if exists public.hn_request_status(uuid,text);

-- Normalize request states to the workflow used by the app.
do $$
declare c record;
begin
  for c in
    select conname from pg_constraint
    where conrelid='public.hn_requests'::regclass
      and contype='c' and pg_get_constraintdef(oid) ilike '%status%'
  loop
    execute format('alter table public.hn_requests drop constraint %I', c.conname);
  end loop;
end $$;
update public.hn_requests set status='accepted' where status='approved';
alter table public.hn_requests add constraint hn_requests_status_check
  check (status in ('pending','accepted','rejected'));

-- Private chat records. Direct table access is blocked; all access is through checked RPCs.
create table if not exists public.hn_chats (
  id uuid primary key default extensions.gen_random_uuid(),
  request_id uuid not null unique references public.hn_requests(id) on delete cascade,
  item_id uuid not null references public.hn_items(id) on delete cascade,
  created_at timestamptz not null default now()
);
create table if not exists public.hn_chat_messages (
  id uuid primary key default extensions.gen_random_uuid(),
  chat_id uuid not null references public.hn_chats(id) on delete cascade,
  sender_role text not null check(sender_role in ('requester','donor')),
  message_text text not null default '',
  media_data text,
  media_type text,
  created_at timestamptz not null default now(),
  constraint hn_chat_message_content_check check (
    length(message_text) <= 2000 and
    (length(message_text)>0 or media_data is not null)
  )
);
create index if not exists hn_chat_messages_chat_created_idx
  on public.hn_chat_messages(chat_id,created_at);

alter table public.hn_chats enable row level security;
alter table public.hn_chat_messages enable row level security;
revoke all on public.hn_chats, public.hn_chat_messages from anon, authenticated;

-- Public listing contains the item photo, but never a phone number or PIN.
drop function if exists public.hn_public_listings();
create function public.hn_public_listings()
returns table(
  id uuid, category text, title text, description text, donor_name text,
  location text, status text, created_at timestamptz, has_pending_request boolean,
  image_data text
)
language sql stable security definer set search_path=''
as $$
  select i.id,i.category,i.title,i.description,i.donor_name,i.location,i.status,
         i.created_at,
         exists(select 1 from public.hn_requests r where r.item_id=i.id and r.status='pending'),
         i.image_data
  from public.hn_items i order by i.created_at desc
$$;
revoke all on function public.hn_public_listings() from public;
grant execute on function public.hn_public_listings() to anon,authenticated;

-- Create listing with required image data. No donor phone number is collected.
drop function if exists public.hn_create_listing(text,text,text,text,text,text,text,text);
create function public.hn_create_listing(
  p_category text,p_title text,p_description text,p_donor_name text,
  p_location text,p_pin text,p_image_data text
) returns uuid
language plpgsql security definer set search_path=''
as $$
declare v_id uuid;
begin
  if p_pin !~ '^[0-9]{4}$' then raise exception 'PIN must be exactly 4 digits'; end if;
  if coalesce(length(p_image_data),0)<20 or length(p_image_data)>1800000
    or p_image_data not like 'data:image/%' then
    raise exception 'Please add a valid item photo (maximum 1.3 MB after compression)';
  end if;
  insert into public.hn_items(
    donor_id,category,title,description,donor_name,location,phone,
    contact_pref,status,donor_pin_hash,image_data
  ) values (
    null,left(trim(p_category),80),left(trim(p_title),120),left(trim(p_description),1000),
    left(trim(p_donor_name),80),left(trim(p_location),120),null,'chat','available',
    extensions.crypt(p_pin,extensions.gen_salt('bf')),p_image_data
  ) returning id into v_id;
  return v_id;
end;
$$;
revoke all on function public.hn_create_listing(text,text,text,text,text,text,text) from public;
grant execute on function public.hn_create_listing(text,text,text,text,text,text,text) to anon,authenticated;

-- Requester creates a random private access token in their browser; only its hash is stored.
drop function if exists public.hn_create_request(uuid,text,text,text);
drop function if exists public.hn_create_request(uuid,text,text,text,text);
create function public.hn_create_request(
  p_item_id uuid,p_requester_name text,p_message text,p_requester_token text
) returns uuid
language plpgsql security definer set search_path=''
as $$
declare v_id uuid;
begin
  if length(trim(coalesce(p_requester_name,'')))<2 then raise exception 'Please enter your name'; end if;
  if p_requester_token !~ '^[a-f0-9]{64}$' then raise exception 'Invalid private session token'; end if;
  if not exists(select 1 from public.hn_items i where i.id=p_item_id and i.status='available') then
    raise exception 'This item is no longer available';
  end if;
  insert into public.hn_requests(
    item_id,requester_id,requester_name,requester_phone,requester_token_hash,message,status
  ) values (
    p_item_id,null,left(trim(p_requester_name),80),null,
    encode(extensions.digest(p_requester_token,'sha256'),'hex'),
    left(coalesce(trim(p_message),''),300),'pending'
  ) returning id into v_id;
  return v_id;
end;
$$;
revoke all on function public.hn_create_request(uuid,text,text,text) from public;
grant execute on function public.hn_create_request(uuid,text,text,text) to anon,authenticated;

-- Donor checks requests using the existing item PIN.
drop function if exists public.hn_get_donor_requests(uuid,text);
create function public.hn_get_donor_requests(p_item_id uuid,p_pin text)
returns table(id uuid,requester_name text,message text,status text,created_at timestamptz)
language plpgsql security definer set search_path=''
as $$
begin
  if not public.hn_check_donor_pin(p_item_id,p_pin) then
    raise exception 'Incorrect PIN or temporarily locked';
  end if;
  return query select r.id,r.requester_name,r.message,r.status,r.created_at
    from public.hn_requests r where r.item_id=p_item_id order by r.created_at desc;
end;
$$;
revoke all on function public.hn_get_donor_requests(uuid,text) from public;
grant execute on function public.hn_get_donor_requests(uuid,text) to anon,authenticated;

-- Accept a request and create its private conversation.
create or replace function public.hn_approve_request(p_item_id uuid,p_request_id uuid,p_pin text)
returns boolean
language plpgsql security definer set search_path=''
as $$
begin
  if not public.hn_check_donor_pin(p_item_id,p_pin) then return false; end if;
  update public.hn_requests set status='accepted'
    where id=p_request_id and item_id=p_item_id and status='pending';
  if not found then
    return exists(select 1 from public.hn_chats c where c.request_id=p_request_id and c.item_id=p_item_id);
  end if;
  insert into public.hn_chats(request_id,item_id) values(p_request_id,p_item_id)
    on conflict(request_id) do nothing;
  return true;
end;
$$;
revoke all on function public.hn_approve_request(uuid,uuid,text) from public;
grant execute on function public.hn_approve_request(uuid,uuid,text) to anon,authenticated;

-- Requester obtains the chat id only with the private token and after acceptance.
create or replace function public.hn_requester_chat(p_request_id uuid,p_requester_token text)
returns uuid
language plpgsql security definer set search_path=''
as $$
declare v_chat uuid;
begin
  select c.id into v_chat
  from public.hn_chats c join public.hn_requests r on r.id=c.request_id
  where r.id=p_request_id and r.status='accepted'
    and r.requester_token_hash=encode(extensions.digest(p_requester_token,'sha256'),'hex');
  if v_chat is null then raise exception 'Chat is not available yet'; end if;
  return v_chat;
end;
$$;
revoke all on function public.hn_requester_chat(uuid,text) from public;
grant execute on function public.hn_requester_chat(uuid,text) to anon,authenticated;

-- Both parties read/send only after proving their role-specific secret.
create or replace function public.hn_chat_messages(
  p_chat_id uuid,p_role text,p_secret text
) returns table(id uuid,sender_role text,message_text text,media_data text,media_type text,created_at timestamptz)
language plpgsql security definer set search_path=''
as $$
declare v_item uuid; v_req uuid; v_ok boolean:=false;
begin
  select c.item_id,c.request_id into v_item,v_req from public.hn_chats c where c.id=p_chat_id;
  if v_item is null then raise exception 'Chat not found'; end if;
  if p_role='requester' then
    select exists(select 1 from public.hn_requests r where r.id=v_req and r.status='accepted'
      and r.requester_token_hash=encode(extensions.digest(p_secret,'sha256'),'hex')) into v_ok;
  elsif p_role='donor' then
    v_ok:=public.hn_check_donor_pin(v_item,p_secret);
  end if;
  if not v_ok then raise exception 'You are not authorized to view this chat'; end if;
  return query select m.id,m.sender_role,m.message_text,m.media_data,m.media_type,m.created_at
    from public.hn_chat_messages m where m.chat_id=p_chat_id order by m.created_at asc;
end;
$$;
revoke all on function public.hn_chat_messages(uuid,text,text) from public;
grant execute on function public.hn_chat_messages(uuid,text,text) to anon,authenticated;

create or replace function public.hn_send_chat_message(
  p_chat_id uuid,p_role text,p_secret text,p_message text,p_media_data text,p_media_type text
) returns uuid
language plpgsql security definer set search_path=''
as $$
declare v_item uuid; v_req uuid; v_ok boolean:=false; v_id uuid;
begin
  select c.item_id,c.request_id into v_item,v_req from public.hn_chats c where c.id=p_chat_id;
  if v_item is null then raise exception 'Chat not found'; end if;
  if p_role='requester' then
    select exists(select 1 from public.hn_requests r where r.id=v_req and r.status='accepted'
      and r.requester_token_hash=encode(extensions.digest(p_secret,'sha256'),'hex')) into v_ok;
  elsif p_role='donor' then
    v_ok:=public.hn_check_donor_pin(v_item,p_secret);
  end if;
  if not v_ok then raise exception 'You are not authorized to send messages'; end if;
  if length(coalesce(p_message,''))>2000 then raise exception 'Message is too long'; end if;
  if p_media_data is not null and (
    length(p_media_data)>1800000 or p_media_data not like 'data:%'
    or p_media_type not in ('image','audio')
  ) then raise exception 'Invalid attachment or attachment too large'; end if;
  if length(trim(coalesce(p_message,'')))=0 and p_media_data is null then
    raise exception 'Write a message or attach a photo/voice note';
  end if;
  insert into public.hn_chat_messages(chat_id,sender_role,message_text,media_data,media_type)
  values(p_chat_id,p_role,left(coalesce(trim(p_message),''),2000),p_media_data,p_media_type)
  returning id into v_id;
  return v_id;
end;
$$;
revoke all on function public.hn_send_chat_message(uuid,text,text,text,text,text) from public;
grant execute on function public.hn_send_chat_message(uuid,text,text,text,text,text) to anon,authenticated;

-- Supporter opt-in behavior is already implemented by hn_add_supporter + hn_public_supporters.

create or replace function public.hn_donor_chat(p_item_id uuid,p_request_id uuid,p_pin text)
returns uuid
language plpgsql security definer set search_path=''
as $$
declare v_chat uuid;
begin
  if not public.hn_check_donor_pin(p_item_id,p_pin) then
    raise exception 'Incorrect PIN or temporarily locked';
  end if;
  select c.id into v_chat from public.hn_chats c
    join public.hn_requests r on r.id=c.request_id
    where c.item_id=p_item_id and c.request_id=p_request_id and r.status='accepted';
  if v_chat is null then raise exception 'Chat is not available yet'; end if;
  return v_chat;
end;
$$;
revoke all on function public.hn_donor_chat(uuid,uuid,text) from public;
grant execute on function public.hn_donor_chat(uuid,uuid,text) to anon,authenticated;
