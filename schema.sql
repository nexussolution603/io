-- PAKISTAN FF GUILD CHAT: run once in Supabase SQL Editor (use this file, not the older schema.sql)

create table profiles (
  id uuid primary key references auth.users on delete cascade,
  display_name text not null,
  game_uid text not null,
  email text,
  status text not null default 'pending' check (status in ('pending','approved','rejected','banned')),
  role text not null default 'member' check (role in ('member','admin')),
  created_at timestamptz default now()
);
create table groups (id text primary key, name text not null, created_at timestamptz default now());
insert into groups values ('general','General'),('announce','Announcements');
create table messages (
  id uuid primary key default gen_random_uuid(),
  room_id text not null,
  sender_id uuid not null references profiles(id) on delete cascade,
  body text not null check (length(body) between 1 and 2000),
  created_at timestamptz default now()
);
create index on messages (room_id, created_at desc);

-- Signup is refused by the DATABASE unless the Guild UID is correct
create function handle_new_user() returns trigger language plpgsql security definer set search_path = public as $$
begin
  if coalesce(new.raw_user_meta_data->>'guild_uid','') <> '1041087402' then raise exception 'Invalid guild uid'; end if;
  if coalesce(new.raw_user_meta_data->>'game_uid','') !~ '^\d{6,14}$' then raise exception 'Invalid game uid'; end if;
  insert into profiles(id, display_name, game_uid, email)
  values (new.id, left(coalesce(nullif(trim(new.raw_user_meta_data->>'display_name'),''),'Warrior'),24), new.raw_user_meta_data->>'game_uid', new.email);
  return new;
end $$;
create trigger on_auth_user_created after insert on auth.users for each row execute function handle_new_user();

create function is_admin() returns boolean language sql stable security definer set search_path = public as $$
  select exists(select 1 from profiles where id = auth.uid() and role='admin' and status='approved') $$;
create function is_approved() returns boolean language sql stable security definer set search_path = public as $$
  select exists(select 1 from profiles where id = auth.uid() and status='approved') $$;

-- Only admins can approve/reject/ban (members can never edit their own status)
create function set_status(target uuid, new_status text) returns void language plpgsql security definer set search_path = public as $$
begin
  if not is_admin() then raise exception 'Admin only'; end if;
  if new_status not in ('pending','approved','rejected','banned') then raise exception 'Bad status'; end if;
  update profiles set status = new_status where id = target and role <> 'admin';
end $$;

alter table profiles enable row level security;
alter table groups enable row level security;
alter table messages enable row level security;

create policy "own or admin or approved-peers" on profiles for select
  using (id = auth.uid() or is_admin() or (is_approved() and status = 'approved'));
-- no update/insert/delete policy on profiles: nobody can edit it directly

create policy "approved read groups" on groups for select using (is_approved());
create policy "admin add groups" on groups for insert with check (is_admin());
create policy "admin delete groups" on groups for delete using (is_admin() and id not in ('general','announce'));

create policy "read messages" on messages for select using (
  is_approved() and (
    room_id in (select id from groups)
    or (room_id like 'dm\_%' and position(auth.uid()::text in room_id) > 0)));
create policy "send messages" on messages for insert with check (
  sender_id = auth.uid() and is_approved() and (
    (room_id = 'announce' and is_admin())
    or (room_id <> 'announce' and room_id in (select id from groups))
    or (room_id like 'dm\_%' and position(auth.uid()::text in room_id) > 0)));
create policy "delete own or admin" on messages for delete using (sender_id = auth.uid() or is_admin());

-- Spam protection: max 20 messages per 30 seconds per user
create function limit_rate() returns trigger language plpgsql as $$
begin
  if (select count(*) from messages where sender_id = new.sender_id and created_at > now() - interval '30 seconds') >= 20
  then raise exception 'Rate limit'; end if;
  return new;
end $$;
create trigger messages_rate before insert on messages for each row execute function limit_rate();

alter publication supabase_realtime add table messages, profiles;

-- AFTER you register your own account in the app, make yourself admin (put your email):
-- update profiles set role='admin', status='approved' where email='YOUR-EMAIL@gmail.com';
