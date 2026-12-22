-- =====================================================================
-- Tapis de course : schéma Supabase v1
-- Chaque compte ne voit que ses propres données (Row Level Security).
-- Le back office ne voit que des chiffres d'ensemble et la liste des
-- comptes, jamais les poids ni le détail des profils.
-- =====================================================================

-- ---------- Profils (une personne qui court : toi, Barbara, une amie…)
create table if not exists public.profiles (
  id          uuid primary key default gen_random_uuid(),
  owner       uuid not null default auth.uid() references auth.users(id) on delete cascade,
  name        text not null check (char_length(name) between 1 and 40),
  config      jsonb not null default '{}'::jsonb,  -- objectif, sexe, année de naissance, taille, séances/semaine, durée…
  state       jsonb not null default '{}'::jsonb,  -- avancement : séance en cours, tests, bonus, notes
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now()
);
create index if not exists profiles_owner_idx on public.profiles(owner);

-- ---------- Journal des séances
create table if not exists public.sessions (
  id          bigint generated always as identity primary key,
  owner       uuid not null default auth.uid() references auth.users(id) on delete cascade,
  profile_id  uuid not null references public.profiles(id) on delete cascade,
  day         date not null default current_date,
  title       text,
  ok          boolean,
  minutes     numeric(6,1),
  km          numeric(6,2),
  kcal        integer,
  feel        text,
  test        text,
  created_at  timestamptz not null default now()
);
create index if not exists sessions_owner_idx on public.sessions(owner);
create index if not exists sessions_profile_idx on public.sessions(profile_id, day);

-- ---------- Pesées (donnée de santé : jamais visible par le back office)
create table if not exists public.weighins (
  id          bigint generated always as identity primary key,
  owner       uuid not null default auth.uid() references auth.users(id) on delete cascade,
  profile_id  uuid not null references public.profiles(id) on delete cascade,
  day         date not null default current_date,
  kg          numeric(5,1) not null check (kg between 25 and 300),
  unique (profile_id, day)
);
create index if not exists weighins_owner_idx on public.weighins(owner);

-- ---------- Rapports de compatibilité des tapis (testeurs)
create table if not exists public.treadmill_reports (
  id               bigint generated always as identity primary key,
  owner            uuid default auth.uid() references auth.users(id) on delete set null,
  brand            text,
  model            text,
  connects         boolean,
  speed_control    boolean,
  incline_control  boolean,
  comment          text check (char_length(comment) <= 1000),
  created_at       timestamptz not null default now()
);

-- ---------- Administrateurs du back office
create table if not exists public.admins (
  user_id uuid primary key references auth.users(id) on delete cascade
);

-- ---------- Relance automatique (évite la mise en pause du projet gratuit)
create table if not exists public.ping (
  id  integer primary key,
  at  timestamptz not null default now()
);
insert into public.ping(id) values (1) on conflict (id) do nothing;

-- =====================================================================
-- Sécurité : Row Level Security
-- =====================================================================
alter table public.profiles          enable row level security;
alter table public.sessions          enable row level security;
alter table public.weighins          enable row level security;
alter table public.treadmill_reports enable row level security;
alter table public.admins            enable row level security;
alter table public.ping              enable row level security;

create or replace function public.is_admin()
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.admins where user_id = auth.uid());
$$;

create or replace function public.owns_profile(p uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.profiles where id = p and owner = auth.uid());
$$;

drop policy if exists "profils : les miens" on public.profiles;
create policy "profils : les miens" on public.profiles for all to authenticated
  using (owner = (select auth.uid())) with check (owner = (select auth.uid()));

drop policy if exists "séances : les miennes" on public.sessions;
create policy "séances : les miennes" on public.sessions for all to authenticated
  using (owner = (select auth.uid()))
  with check (owner = (select auth.uid()) and public.owns_profile(profile_id));

drop policy if exists "pesées : les miennes" on public.weighins;
create policy "pesées : les miennes" on public.weighins for all to authenticated
  using (owner = (select auth.uid()))
  with check (owner = (select auth.uid()) and public.owns_profile(profile_id));

drop policy if exists "rapports : écrire" on public.treadmill_reports;
create policy "rapports : écrire" on public.treadmill_reports for insert to authenticated
  with check (owner = (select auth.uid()));
drop policy if exists "rapports : lire" on public.treadmill_reports;
create policy "rapports : lire" on public.treadmill_reports for select to authenticated
  using (owner = (select auth.uid()) or public.is_admin());

drop policy if exists "admins : savoir si je le suis" on public.admins;
create policy "admins : savoir si je le suis" on public.admins for select to authenticated
  using (user_id = (select auth.uid()));

drop policy if exists "ping : lecture" on public.ping;
create policy "ping : lecture" on public.ping for select to anon, authenticated using (true);

-- Droits d'accès par l'API (pas d'accès automatique aux nouvelles tables)
grant usage on schema public to anon, authenticated;
grant select, insert, update, delete on public.profiles, public.sessions, public.weighins to authenticated;
grant select, insert on public.treadmill_reports to authenticated;
grant select on public.admins to authenticated;
grant select on public.ping to anon, authenticated;

-- updated_at automatique
create or replace function public.touch_updated_at()
returns trigger language plpgsql set search_path = '' as $$
begin new.updated_at := now(); return new; end $$;
drop trigger if exists profiles_touch on public.profiles;
create trigger profiles_touch before update on public.profiles
  for each row execute function public.touch_updated_at();

-- =====================================================================
-- Supprimer mon compte (RGPD) : efface le compte et toutes ses données
-- =====================================================================
create or replace function public.delete_my_account()
returns void language plpgsql security definer set search_path = '' as $$
begin
  if auth.uid() is null then raise exception 'non connecté'; end if;
  delete from auth.users where id = auth.uid();
end $$;
revoke all on function public.delete_my_account() from public, anon;
grant execute on function public.delete_my_account() to authenticated;

-- =====================================================================
-- Back office (administrateurs seulement)
-- =====================================================================
create or replace function public.admin_stats()
returns json language plpgsql stable security definer set search_path = '' as $$
begin
  if not public.is_admin() then raise exception 'accès refusé'; end if;
  return json_build_object(
    'comptes',            (select count(*) from auth.users),
    'comptes_7j',         (select count(*) from auth.users where created_at > now() - interval '7 days'),
    'profils',            (select count(*) from public.profiles),
    'actifs_7j',          (select count(distinct owner) from public.sessions where day > current_date - 7),
    'seances_7j',         (select count(*) from public.sessions where day > current_date - 7),
    'seances_total',      (select count(*) from public.sessions),
    'seances_terminees',  (select count(*) from public.sessions where ok),
    'rapports_tapis',     (select count(*) from public.treadmill_reports)
  );
end $$;

create or replace function public.admin_accounts()
returns table (email text, inscrit timestamptz, derniere_connexion timestamptz,
               profils bigint, seances bigint, derniere_seance date)
language plpgsql stable security definer set search_path = '' as $$
begin
  if not public.is_admin() then raise exception 'accès refusé'; end if;
  return query
    select u.email::text, u.created_at, u.last_sign_in_at,
           (select count(*) from public.profiles p where p.owner = u.id),
           (select count(*) from public.sessions s where s.owner = u.id),
           (select max(s.day) from public.sessions s where s.owner = u.id)
    from auth.users u order by u.created_at desc;
end $$;

revoke all on function public.admin_stats(), public.admin_accounts() from public, anon;
grant execute on function public.admin_stats(), public.admin_accounts() to authenticated;
revoke all on function public.is_admin(), public.owns_profile(uuid) from public, anon;
grant execute on function public.is_admin(), public.owns_profile(uuid) to authenticated;
