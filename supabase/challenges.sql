-- =====================================================================
-- Tapis de course : challenges entre amis (v1)
-- On participe avec un PROFIL (pas tout le compte). Les membres d'un
-- challenge ne voient que les pseudos et les totaux, jamais le détail.
-- =====================================================================

-- Points d'effort et type de séance enregistrés avec chaque séance
alter table public.sessions add column if not exists points numeric(7,1);
alter table public.sessions add column if not exists kind text;   -- 'programme', 'libre' ou la séance à la carte (express, pente, frac, fete, zen)

create table if not exists public.challenges (
  id         uuid primary key default gen_random_uuid(),
  code       text not null unique default upper(substr(replace(gen_random_uuid()::text,'-',''),1,6)),
  name       text not null check (char_length(name) between 1 and 60),
  unit       text not null check (unit in ('points','km')),
  formula    text not null check (formula in ('course','classement','collectif')),
  target     numeric check (target is null or target > 0),
  starts_on  date not null default current_date,
  ends_on    date not null,
  kinds      text[] not null default array['programme','express','pente','frac','fete','zen','libre'],
  creator    uuid default auth.uid() references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  check (ends_on >= starts_on),
  check (formula = 'classement' or target is not null),
  check (cardinality(kinds) > 0)
);

create table if not exists public.challenge_members (
  challenge_id uuid not null references public.challenges(id) on delete cascade,
  profile_id   uuid not null references public.profiles(id) on delete cascade,
  owner        uuid not null default auth.uid() references auth.users(id) on delete cascade,
  display_name text not null,
  joined_at    timestamptz not null default now(),
  primary key (challenge_id, profile_id)
);
create index if not exists challenge_members_owner_idx on public.challenge_members(owner);

create table if not exists public.challenge_invites (
  challenge_id uuid not null references public.challenges(id) on delete cascade,
  email        text not null,
  invited_by   uuid default auth.uid() references auth.users(id) on delete set null,
  created_at   timestamptz not null default now(),
  primary key (challenge_id, email)
);

alter table public.challenges        enable row level security;
alter table public.challenge_members enable row level security;
alter table public.challenge_invites enable row level security;

create or replace function public.in_challenge(c uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.challenge_members where challenge_id = c and owner = auth.uid())
      or exists (select 1 from public.challenges where id = c and creator = auth.uid());
$$;

drop policy if exists "challenges : les miens" on public.challenges;
create policy "challenges : les miens" on public.challenges for select to authenticated using (public.in_challenge(id));
drop policy if exists "challenges : créer" on public.challenges;
create policy "challenges : créer" on public.challenges for insert to authenticated with check (creator = (select auth.uid()));
drop policy if exists "challenges : modifier (créateur)" on public.challenges;
create policy "challenges : modifier (créateur)" on public.challenges for update to authenticated using (creator = (select auth.uid())) with check (creator = (select auth.uid()));
drop policy if exists "challenges : supprimer (créateur)" on public.challenges;
create policy "challenges : supprimer (créateur)" on public.challenges for delete to authenticated using (creator = (select auth.uid()));

drop policy if exists "membres : mes participations" on public.challenge_members;
create policy "membres : mes participations" on public.challenge_members for select to authenticated using (owner = (select auth.uid()));
drop policy if exists "membres : quitter" on public.challenge_members;
create policy "membres : quitter" on public.challenge_members for delete to authenticated using (owner = (select auth.uid()));
-- (pas d'accès direct aux invitations : uniquement par les fonctions ci-dessous)

grant select, insert, update, delete on public.challenges to authenticated;
grant select, delete on public.challenge_members to authenticated;

-- Aperçu d'un challenge à partir de son code (pour la page « Rejoindre »)
create or replace function public.challenge_preview(p_code text)
returns table (id uuid, name text, unit text, formula text, target numeric, starts_on date, ends_on date, kinds text[], membres bigint)
language sql stable security definer set search_path = '' as $$
  select c.id, c.name, c.unit, c.formula, c.target, c.starts_on, c.ends_on, c.kinds,
         (select count(*) from public.challenge_members m where m.challenge_id = c.id)
  from public.challenges c where c.code = upper(trim(p_code));
$$;

-- Rejoindre avec un de ses profils (adulte), après consentement
create or replace function public.join_challenge(p_code text, p_profile uuid)
returns uuid language plpgsql security definer set search_path = '' as $$
declare c public.challenges; pname text; prog text;
begin
  if auth.uid() is null then raise exception 'non connecté'; end if;
  select * into c from public.challenges where code = upper(trim(p_code));
  if c.id is null then raise exception 'code inconnu'; end if;
  if c.ends_on < current_date then raise exception 'challenge terminé'; end if;
  select name, config->>'prog' into pname, prog from public.profiles where id = p_profile and owner = auth.uid();
  if pname is null then raise exception 'profil inconnu'; end if;
  if prog = 'enfant' then raise exception 'les challenges sont réservés aux adultes'; end if;
  insert into public.challenge_members(challenge_id, profile_id, owner, display_name)
    values (c.id, p_profile, auth.uid(), pname) on conflict do nothing;
  delete from public.challenge_invites where challenge_id = c.id and lower(email) = lower(coalesce(auth.email(),''));
  return c.id;
end $$;

-- Inviter par e-mail exact : on enregistre l'invitation sans jamais dire si l'adresse a un compte
create or replace function public.invite_by_email(p_challenge uuid, p_email text)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if not public.in_challenge(p_challenge) then raise exception 'accès refusé'; end if;
  if p_email !~ '^\S+@\S+\.\S+$' then raise exception 'adresse invalide'; end if;
  insert into public.challenge_invites(challenge_id, email) values (p_challenge, lower(trim(p_email))) on conflict do nothing;
end $$;

-- Mes invitations en attente (reçues sur l'e-mail de mon compte)
create or replace function public.my_invitations()
returns table (id uuid, code text, name text, unit text, formula text, target numeric, ends_on date, membres bigint)
language sql stable security definer set search_path = '' as $$
  select c.id, c.code, c.name, c.unit, c.formula, c.target, c.ends_on,
         (select count(*) from public.challenge_members m where m.challenge_id = c.id)
  from public.challenge_invites i join public.challenges c on c.id = i.challenge_id
  where lower(i.email) = lower(coalesce(auth.email(),'')) and c.ends_on >= current_date;
$$;

create or replace function public.decline_invitation(p_challenge uuid)
returns void language sql security definer set search_path = '' as $$
  delete from public.challenge_invites where challenge_id = p_challenge and lower(email) = lower(coalesce(auth.email(),''));
$$;

-- Classement / avancement : pseudo, total, date d'arrivée à l'objectif. Rien d'autre.
create or replace function public.challenge_board(p_challenge uuid)
returns table (profile_id uuid, display_name text, total numeric, arrive_le timestamptz, a_moi boolean)
language plpgsql stable security definer set search_path = '' as $$
declare c public.challenges;
begin
  if not public.in_challenge(p_challenge) then raise exception 'accès refusé'; end if;
  select * into c from public.challenges where id = p_challenge;
  return query
  with s as (
    select m.profile_id, m.display_name, m.owner, se.created_at,
           coalesce(case when c.unit = 'km' then se.km else se.points end, 0) as v
    from public.challenge_members m
    left join public.sessions se on se.profile_id = m.profile_id
      and se.day between c.starts_on and c.ends_on
      and coalesce(se.kind, 'programme') = any(c.kinds)
    where m.challenge_id = c.id
  ), cum as (
    select s.*, sum(s.v) over (partition by s.profile_id order by s.created_at rows unbounded preceding) as run
    from s
  )
  select cum.profile_id, min(cum.display_name), round(sum(cum.v)::numeric, 1),
         case when c.formula = 'course' then min(cum.created_at) filter (where cum.run >= c.target) end,
         bool_or(cum.owner = auth.uid())
  from cum group by cum.profile_id;
end $$;

revoke all on function public.in_challenge(uuid), public.challenge_preview(text), public.join_challenge(text,uuid),
  public.invite_by_email(uuid,text), public.my_invitations(), public.decline_invitation(uuid), public.challenge_board(uuid) from public, anon;
grant execute on function public.in_challenge(uuid), public.challenge_preview(text), public.join_challenge(text,uuid),
  public.invite_by_email(uuid,text), public.my_invitations(), public.decline_invitation(uuid), public.challenge_board(uuid) to authenticated;

-- Le créateur rejoint automatiquement avec le profil choisi : fait par l'appli via join_challenge.

-- Back office : nombre de challenges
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
    'rapports_tapis',     (select count(*) from public.treadmill_reports),
    'challenges_en_cours',(select count(*) from public.challenges where ends_on >= current_date)
  );
end $$;
