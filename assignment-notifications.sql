begin;
-- Additive migration. Run as the project database owner. No backfill.
create schema if not exists work_program_private;
revoke all on schema work_program_private from public, anon, authenticated;
create table if not exists public.assignment_notifications (
  id uuid primary key default gen_random_uuid(),
  recipient_id uuid not null references public.profiles(id) on delete cascade,
  work_item_id uuid not null references public.work_items(id) on delete cascade,
  assignment_role text not null check (assignment_role in ('PE', 'QA')),
  item_name text not null,
  project_name text not null default '',
  created_at timestamptz not null default now(),
  read_at timestamptz
);
create index if not exists assignment_notifications_recipient_time
  on public.assignment_notifications (recipient_id, created_at desc, id desc);
create index if not exists assignment_notifications_item on public.assignment_notifications (work_item_id);
alter table public.assignment_notifications enable row level security;
revoke all on table public.assignment_notifications from public, anon, authenticated;
grant select on table public.assignment_notifications to authenticated;
grant update (read_at) on table public.assignment_notifications to authenticated;
drop policy if exists own_assignment_notifications_read on public.assignment_notifications;
create policy own_assignment_notifications_read on public.assignment_notifications
  for select to authenticated using (recipient_id = (select auth.uid()));
drop policy if exists own_assignment_notifications_mark_read on public.assignment_notifications;
create policy own_assignment_notifications_mark_read on public.assignment_notifications
  for update to authenticated
  using (recipient_id = (select auth.uid()) and read_at is null)
  with check (recipient_id = (select auth.uid()) and read_at is not null);

create or replace function work_program_private.notify_new_assignment()
returns trigger language plpgsql security definer set search_path = ''
as $notify$
declare
  prior_pe uuid;
  prior_qa uuid;
begin
  if TG_OP = 'UPDATE' then
    prior_pe := OLD.pe;
    prior_qa := OLD.qa;
  end if;
  if NEW.pe is not distinct from prior_pe and NEW.qa is not distinct from prior_qa then
    return NEW;
  end if;
  -- The current application links its directory to accounts by full name.
  -- Deliver only when that name resolves to exactly one directory entry and one login.
  insert into public.assignment_notifications
    (recipient_id, work_item_id, assignment_role, item_name, project_name)
  select recipient.id, NEW.id, event.role_name, NEW.item, coalesce(proj.project_name, '')
  from (values ('PE', NEW.pe, prior_pe), ('QA', NEW.qa, prior_qa))
    as event(role_name, person_id, previous_id)
  join public.people person on person.id = event.person_id
  join public.profiles recipient
    on lower(btrim(recipient.full_name)) = lower(btrim(person.full_name))
   and recipient.role = 'member'
  left join public.projects proj on proj.id = NEW.project_id
  where event.person_id is distinct from event.previous_id
    and btrim(person.full_name) <> ''
    and (select count(*) from public.people other
         where lower(btrim(other.full_name)) = lower(btrim(person.full_name))) = 1
    and (select count(*) from public.profiles other
         where lower(btrim(other.full_name)) = lower(btrim(person.full_name))) = 1;
  return NEW;
end;
$notify$;
revoke all on function work_program_private.notify_new_assignment() from public, anon, authenticated;
drop trigger if exists notify_new_pe_qa_assignment on public.work_items;
create trigger notify_new_pe_qa_assignment
  after insert or update of pe, qa on public.work_items
  for each row execute function work_program_private.notify_new_assignment();
commit;
