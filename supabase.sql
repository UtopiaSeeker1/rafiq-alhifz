-- رفيق الحفظ: جدول المزامنة بين الأجهزة
-- شغّل هذا الملف مرة واحدة في Supabase ← SQL Editor
create table if not exists public.progress (
  user_id    uuid primary key default auth.uid() references auth.users(id) on delete cascade,
  data       jsonb not null,
  updated_at timestamptz not null default now()
);

alter table public.progress enable row level security;

-- كل مستخدم يرى صفّه فقط ويعدّله
drop policy if exists "progress_select_own" on public.progress;
drop policy if exists "progress_insert_own" on public.progress;
drop policy if exists "progress_update_own" on public.progress;
drop policy if exists "progress_delete_own" on public.progress;
create policy "progress_select_own" on public.progress for select to authenticated using (auth.uid() = user_id);
create policy "progress_insert_own" on public.progress for insert to authenticated with check (auth.uid() = user_id);
create policy "progress_update_own" on public.progress for update to authenticated using (auth.uid() = user_id) with check (auth.uid() = user_id);
create policy "progress_delete_own" on public.progress for delete to authenticated using (auth.uid() = user_id);

grant select, insert, update, delete on public.progress to authenticated;
revoke all on public.progress from anon;


-- =====================================================================
-- وضع الحلقة: معلّم ينشئ حلقة بكود، والطلاب ينضمون به
-- المعلّم يرى ملخص تقدم طلابه ويكلّفهم بواجبات، والطالب لا يرى إلا نفسه
-- (الملف آمن لإعادة التشغيل)
-- =====================================================================
create table if not exists public.halaqas (
  id         uuid primary key default gen_random_uuid(),
  name       text not null check (char_length(name) between 1 and 60),
  tname      text not null default '' check (char_length(tname) <= 60),
  code       text not null unique,
  teacher    uuid not null default auth.uid() references auth.users(id) on delete cascade,
  created_at timestamptz not null default now()
);

create table if not exists public.halaqa_members (
  halaqa_id  uuid not null references public.halaqas(id) on delete cascade,
  user_id    uuid not null default auth.uid() references auth.users(id) on delete cascade,
  name       text not null default '' check (char_length(name) <= 60),
  summary    jsonb not null default '{}'::jsonb check (pg_column_size(summary) < 65536),
  joined_at  timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  primary key (halaqa_id, user_id)
);
create index if not exists halaqa_members_user_idx on public.halaqa_members(user_id);

create table if not exists public.assignments (
  id         uuid primary key default gen_random_uuid(),
  halaqa_id  uuid not null references public.halaqas(id) on delete cascade,
  student    uuid references auth.users(id) on delete cascade,  -- فارغ = لكل طلاب الحلقة
  kind       text not null check (kind in ('hifz','rev','test')),
  g1         int  not null check (g1 between 1 and 6236),
  g2         int  not null check (g2 between 1 and 6236 and g2 >= g1),
  note       text not null default '' check (char_length(note) <= 300),
  due        date,
  created_at timestamptz not null default now()
);
create index if not exists assignments_halaqa_idx on public.assignments(halaqa_id);

-- دوال مساعدة للسياسات (security definer حتى لا تستدعي السياسات بعضها بلا نهاية)
create or replace function public.hq_is_teacher(h uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.halaqas where id = h and teacher = auth.uid())
$$;
create or replace function public.hq_is_member(h uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.halaqa_members where halaqa_id = h and user_id = auth.uid())
$$;

alter table public.halaqas        enable row level security;
alter table public.halaqa_members enable row level security;
alter table public.assignments    enable row level security;

-- الحلقات: يراها معلّمها وأعضاؤها، ولا يعدّلها إلا معلّمها. الإنشاء عبر create_halaqa فقط
drop policy if exists "hq_select" on public.halaqas;
drop policy if exists "hq_update" on public.halaqas;
drop policy if exists "hq_delete" on public.halaqas;
create policy "hq_select" on public.halaqas for select to authenticated using (teacher = auth.uid() or public.hq_is_member(id));
create policy "hq_update" on public.halaqas for update to authenticated using (teacher = auth.uid()) with check (teacher = auth.uid());
create policy "hq_delete" on public.halaqas for delete to authenticated using (teacher = auth.uid());

-- الأعضاء: الطالب يرى صفّه فقط ويحدّث ملخصه ويغادر، والمعلّم يرى طلابه ويزيل من شاء. الانضمام عبر join_halaqa فقط
drop policy if exists "hm_select" on public.halaqa_members;
drop policy if exists "hm_update" on public.halaqa_members;
drop policy if exists "hm_delete" on public.halaqa_members;
create policy "hm_select" on public.halaqa_members for select to authenticated using (user_id = auth.uid() or public.hq_is_teacher(halaqa_id));
create policy "hm_update" on public.halaqa_members for update to authenticated using (user_id = auth.uid()) with check (user_id = auth.uid());
create policy "hm_delete" on public.halaqa_members for delete to authenticated using (user_id = auth.uid() or public.hq_is_teacher(halaqa_id));

-- الواجبات: يكتبها المعلّم، ويرى الطالب ما كان للحلقة كلها أو له وحده
drop policy if exists "as_select" on public.assignments;
drop policy if exists "as_insert" on public.assignments;
drop policy if exists "as_update" on public.assignments;
drop policy if exists "as_delete" on public.assignments;
create policy "as_select" on public.assignments for select to authenticated
  using (public.hq_is_teacher(halaqa_id) or (public.hq_is_member(halaqa_id) and (student is null or student = auth.uid())));
create policy "as_insert" on public.assignments for insert to authenticated
  with check (public.hq_is_teacher(halaqa_id) and (student is null or exists (select 1 from public.halaqa_members m where m.halaqa_id = assignments.halaqa_id and m.user_id = assignments.student)));
create policy "as_update" on public.assignments for update to authenticated
  using (public.hq_is_teacher(halaqa_id))
  with check (public.hq_is_teacher(halaqa_id) and (student is null or exists (select 1 from public.halaqa_members m where m.halaqa_id = assignments.halaqa_id and m.user_id = assignments.student)));
create policy "as_delete" on public.assignments for delete to authenticated using (public.hq_is_teacher(halaqa_id));

-- الصلاحيات: أعمدة محددة فقط قابلة للتعديل (لا يغيّر أحد كود الحلقة أو ينقل نفسه لحلقة أخرى)
revoke all on public.halaqas, public.halaqa_members, public.assignments from anon, authenticated;
grant select, delete on public.halaqas to authenticated;
grant update (name, tname) on public.halaqas to authenticated;
grant select, delete on public.halaqa_members to authenticated;
grant update (name, summary, updated_at) on public.halaqa_members to authenticated;
grant select, insert, delete on public.assignments to authenticated;
grant update (student, kind, g1, g2, note, due) on public.assignments to authenticated;

-- إنشاء حلقة بكود من ٦ خانات يسهل نطقه (بلا 0/O ولا 1/I)
-- رموز PTxxx تجعل الواجهة تستلم حالة HTTP واضحة (404 للكود الخاطئ مثلًا)
create or replace function public.create_halaqa(p_name text, p_tname text default '')
returns json language plpgsql volatile security definer set search_path = public as $$
declare h public.halaqas; c text; tries int := 0;
begin
  if auth.uid() is null then raise exception 'not signed in' using errcode = 'PT401'; end if;
  if coalesce(trim(p_name), '') = '' then raise exception 'name required' using errcode = 'PT400'; end if;
  if (select count(*) from public.halaqas where teacher = auth.uid()) >= 20 then
    raise exception 'too many halaqas' using errcode = 'PT403';
  end if;
  loop
    select string_agg(substr('ABCDEFGHJKLMNPQRSTUVWXYZ23456789', 1 + floor(random() * 32)::int, 1), '')
      into c from generate_series(1, 6);
    begin
      insert into public.halaqas (name, tname, code, teacher)
      values (left(trim(p_name), 60), left(coalesce(trim(p_tname), ''), 60), c, auth.uid())
      returning * into h;
      return json_build_object('id', h.id, 'name', h.name, 'tname', h.tname, 'code', h.code, 'teacher', h.teacher);
    exception when unique_violation then
      tries := tries + 1;
      if tries > 8 then raise; end if;
    end;
  end loop;
end $$;

-- الانضمام بالكود (أو تحديث الاسم إن كان عضوًا)
create or replace function public.join_halaqa(p_code text, p_name text default '')
returns json language plpgsql volatile security definer set search_path = public as $$
declare h public.halaqas;
begin
  if auth.uid() is null then raise exception 'not signed in' using errcode = 'PT401'; end if;
  select * into h from public.halaqas where code = upper(regexp_replace(coalesce(p_code, ''), '\s', '', 'g'));
  if not found then raise exception 'code not found' using errcode = 'PT404'; end if;
  if h.teacher = auth.uid() then raise exception 'own halaqa' using errcode = 'PT409'; end if;
  if (select count(*) from public.halaqa_members where user_id = auth.uid()) >= 10
     and not exists (select 1 from public.halaqa_members where halaqa_id = h.id and user_id = auth.uid()) then
    raise exception 'too many memberships' using errcode = 'PT403';
  end if;
  insert into public.halaqa_members (halaqa_id, user_id, name)
  values (h.id, auth.uid(), left(coalesce(trim(p_name), ''), 60))
  on conflict (halaqa_id, user_id) do update set name = excluded.name;
  return json_build_object('id', h.id, 'name', h.name, 'tname', h.tname, 'teacher', h.teacher);
end $$;

revoke execute on function public.create_halaqa(text, text), public.join_halaqa(text, text),
  public.hq_is_teacher(uuid), public.hq_is_member(uuid) from public, anon;
grant execute on function public.create_halaqa(text, text), public.join_halaqa(text, text),
  public.hq_is_teacher(uuid), public.hq_is_member(uuid) to authenticated;
