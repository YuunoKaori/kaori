-- Kaori database schema (Supabase / Postgres).
-- Run this whole file once in Supabase → SQL Editor → New query → Run.
-- Accounts are managed by Supabase Auth (email/password + Google provider);
-- this schema only stores the profile row and each user's anime lists.

create extension if not exists pgcrypto;

-- ---------------------------------------------------------------------------
-- profiles: one row per auth user (username shown in the app)
-- ---------------------------------------------------------------------------
create table if not exists public.profiles (
  id uuid primary key,
  username text,
  created_at timestamptz not null default now()
);

alter table public.profiles enable row level security;

create policy "profiles_select_own"
  on public.profiles for select
  to authenticated
  using (auth.uid() = id);

create policy "profiles_insert_own"
  on public.profiles for insert
  to authenticated
  with check (auth.uid() = id);

create policy "profiles_update_own"
  on public.profiles for update
  to authenticated
  using (auth.uid() = id)
  with check (auth.uid() = id);

-- ---------------------------------------------------------------------------
-- user_lists: favorite / watchlist / watched rows per user
-- ---------------------------------------------------------------------------
create table if not exists public.user_lists (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users (id) on delete cascade,
  anime_slug text not null,
  list_type text not null check (list_type in ('favorite', 'watchlist', 'watched')),
  anime_title text,
  anime_image text,
  added_at timestamptz not null default now(),
  unique (user_id, anime_slug, list_type)
);

create index if not exists user_lists_user_idx on public.user_lists (user_id);

alter table public.user_lists enable row level security;

create policy "user_lists_select_own"
  on public.user_lists for select
  to authenticated
  using (auth.uid() = user_id);

create policy "user_lists_insert_own"
  on public.user_lists for insert
  to authenticated
  with check (auth.uid() = user_id);

create policy "user_lists_update_own"
  on public.user_lists for update
  to authenticated
  using (auth.uid() = user_id)
  with check (auth.uid() = user_id);

create policy "user_lists_delete_own"
  on public.user_lists for delete
  to authenticated
  using (auth.uid() = user_id);

-- ---------------------------------------------------------------------------
-- sync_rooms: public "watch together" room announcements
-- (ephemeral: host deletes its row on leave; stale rows are cleaned lazily)
-- ---------------------------------------------------------------------------
create table if not exists public.sync_rooms (
  code text primary key,
  host_name text not null,
  slug text not null,
  episode int not null,
  updated_at timestamptz not null default now()
);

alter table public.sync_rooms enable row level security;

drop policy if exists "sync_rooms_public_all" on public.sync_rooms;
create policy "sync_rooms_public_all"
  on public.sync_rooms for all
  to anon, authenticated
  using (true)
  with check (true);
