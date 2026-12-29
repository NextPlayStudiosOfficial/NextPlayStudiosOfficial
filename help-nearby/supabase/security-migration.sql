-- Help Nearby security migration. Run once in Supabase SQL Editor.
drop policy if exists "HN public can view listings" on public.hn_items;
drop policy if exists "HN donors can update own listings" on public.hn_items;
drop policy if exists "HN donors can view own listings" on public.hn_items;
create policy "HN donors can view own listings" on public.hn_items for select to authenticated using (donor_id=(select auth.uid()));
create or replace function public.hn_public_listings()
returns table(id uuid,category text,title text,description text,donor_name text,location text,status text,created_at timestamptz)
language sql stable security definer set search_path=''
as $$ select i.id,i.category,i.title,i.description,i.donor_name,i.location,i.status,i.created_at from public.hn_items i order by i.created_at desc $$;
revoke all on function public.hn_public_listings() from public;
grant execute on function public.hn_public_listings() to anon,authenticated;
drop policy if exists "HN donors can create listings" on public.hn_items;
create policy "HN donors can create listings" on public.hn_items for insert to authenticated with check(donor_id=(select auth.uid()));
drop policy if exists "HN users can create requests" on public.hn_requests;
create policy "HN users can create requests" on public.hn_requests for insert to authenticated with check(requester_id=(select auth.uid()) and status='pending' and exists(select 1 from public.hn_items i where i.id=item_id and i.status='available' and i.donor_id<>(select auth.uid())));
drop policy if exists "HN users can view their requests" on public.hn_requests;
create policy "HN users can view their requests" on public.hn_requests for select to authenticated using(requester_id=(select auth.uid()) or exists(select 1 from public.hn_items i where i.id=item_id and i.donor_id=(select auth.uid())));
