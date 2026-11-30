-- =====================================================================
-- HALL PASS (bathroom line) on Supabase · Ballantyne Ridge
-- Lives in the same Supabase project as the homework platforms and uses the same
-- student PINs and logins:
--   AP Stats students  → aps_students / aps_sessions (homework token "aps_token")
--   Math 1 Honors 4th  → hw_students  / hw_sessions  (homework token "hw_token")
-- Teachers log in with their AP Stats homework teacher password.
-- Every rule (class in session, first/last 10 minutes, paused, weekly limit) is checked here,
-- in the database, so it can't be skipped from a student's browser.
-- Safe to re-run.
-- =====================================================================

-- ---------- TABLES ----------
create table if not exists bp_settings (key text primary key, value jsonb not null);

create table if not exists bp_classes (
  id           text primary key,          -- '1A', '2A', '2B', '3B', '4th'
  label        text not null,             -- 'AP Stats 1A'
  block        int  not null,             -- 1-4 (which block of the bell schedule)
  day          text not null check (day in ('A', 'B', '*')),   -- '*' = meets every day
  source       text not null check (source in ('aps', 'hw')),  -- which homework roster
  aps_section  text,                      -- for source 'aps': the aps_sections id
  teacher_id   int  not null references aps_teachers(id) on delete cascade,
  weekly_limit int,                       -- passes per student per week (resets Monday); null = no limit
  sort         int  not null default 0
);

-- Per teacher, per day: pause, how many out at once, bell schedule override
create table if not exists bp_day_cfg (
  teacher_id int  not null references aps_teachers(id) on delete cascade,
  day        date not null,
  paused     boolean not null default false,
  out_limit  int     not null default 1,
  sched      text,                         -- null = automatic; 'R', 'N', 'H', 'E'
  primary key (teacher_id, day)
);

-- The live line (today's queue). The first out_limit people are "out".
create table if not exists bp_queue (
  id         bigserial primary key,
  day        date not null,
  class_id   text not null references bp_classes(id) on delete cascade,
  skey       text not null,                -- 'aps:123' or 'hw:45'
  name       text not null,                -- 'Nataly A.'
  joined     timestamptz not null default now(),
  unique (day, class_id, skey)
);
create index if not exists bp_queue_day on bp_queue(day, class_id, id);

-- When the last person came back (the next person's time out starts then)
create table if not exists bp_last (
  day date not null, class_id text not null references bp_classes(id) on delete cascade, at timestamptz not null,
  primary key (day, class_id)
);

-- Every trip
create table if not exists bp_log (
  id        bigserial primary key,
  day       date not null,
  class_id  text not null references bp_classes(id) on delete cascade,
  skey      text not null,
  name      text not null,
  left_at   timestamptz not null,
  back_at   timestamptz not null
);
alter table bp_log add column if not exists imported boolean not null default false;   -- brought over from Firebase
alter table bp_log add column if not exists auto boolean not null default false;       -- signed back in automatically when class ended
create index if not exists bp_log_day on bp_log(day);
create index if not exists bp_log_student on bp_log(skey, day);

-- Extra passes a teacher gave for one week
create table if not exists bp_extra (
  week date not null, class_id text not null references bp_classes(id) on delete cascade, skey text not null, n int not null default 0,
  primary key (week, class_id, skey)
);

alter table bp_settings enable row level security;
alter table bp_classes  enable row level security;
alter table bp_day_cfg  enable row level security;
alter table bp_queue    enable row level security;
alter table bp_last     enable row level security;
alter table bp_log      enable row level security;
alter table bp_extra    enable row level security;

-- ---------- SETTINGS (bell schedules and calendar, copied from the Firebase version) ----------
insert into bp_settings values ('cfg', $j${
  "start": "2026-08-25", "end": "2027-06-09", "nh_anchor": "2026-10-05", "buffer": 10,
  "names": {"R": "Regular", "N": "No Homeroom", "H": "Homeroom First", "E": "Early Release"},
  "sched": {
    "R": {"1": [["7:15","8:40"]], "2": [["8:46","10:09"]], "3": [["10:51","11:21"],["11:46","12:46"]], "4": [["12:52","14:15"]]},
    "N": {"1": [["7:15","8:49"]], "2": [["8:55","10:29"]], "3": [["10:35","11:07"],["11:32","12:37"]], "4": [["12:43","14:15"]]},
    "H": {"1": [["8:20","9:35"]], "2": [["9:41","10:56"]], "3": [["11:02","11:26"],["11:51","12:51"]], "4": [["12:57","14:15"]]},
    "E": {"1": [["7:15","8:09"]], "2": [["8:15","9:09"]], "3": [["9:15","10:09"]], "4": [["10:15","11:10"]]}
  },
  "off": ["2026-09-07","2026-09-21","2026-10-02","2026-11-02","2026-11-03","2026-11-11","2026-11-25","2026-11-26","2026-11-27",
          "2026-12-21","2026-12-22","2026-12-23","2026-12-24","2026-12-25","2026-12-28","2026-12-29","2026-12-30","2026-12-31",
          "2027-01-01","2027-01-18","2027-01-22","2027-02-15","2027-03-25","2027-03-26","2027-03-29","2027-03-30","2027-03-31",
          "2027-04-01","2027-04-02","2027-05-31","2027-06-10","2027-06-11"],
  "early": ["2026-10-14","2026-12-09","2027-02-24","2027-04-28"]
}$j$::jsonb)
on conflict (key) do nothing;
-- Homeroom First bell schedule (added Nov 30, 2026): chosen with the teacher's "Schedule today" menu, never automatic.
-- Homeroom 7:15-8:14 is not a class. 3rd block is split by 2nd lunch (11:26-11:51). This also adds it to an existing database.
update bp_settings
   set value = jsonb_set(jsonb_set(value, '{sched,H}',
         $j${"1": [["8:20","9:35"]], "2": [["9:41","10:56"]], "3": [["11:02","11:26"],["11:51","12:51"]], "4": [["12:57","14:15"]]}$j$::jsonb),
         '{names,H}', '"Homeroom First"'::jsonb)
 where key = 'cfg';
-- Test-only clock shift (leave at 0 minutes in real use)
insert into bp_settings values ('clock_offset_min', '0') on conflict (key) do nothing;
-- Minutes out before the student's screen reminds them to tap "I'm back"
insert into bp_settings values ('remind_min', '7') on conflict (key) do nothing;

-- Mr. Crouch's five classes (teacher #1)
insert into bp_classes(id, label, block, day, source, aps_section, teacher_id, weekly_limit, sort)
select v.id, v.label, v.block, v.day, v.source, v.aps, (select min(id) from aps_teachers), v.lim, v.sort
  from (values ('1A', 'AP Stats 1A', 1, 'A', 'aps', '1A', null::int, 1),
               ('2A', 'AP Stats 2A', 2, 'A', 'aps', '2A', null, 2),
               ('2B', 'AP Stats 2B', 2, 'B', 'aps', '2B', null, 3),
               ('3B', 'AP Stats 3B', 3, 'B', 'aps', '3B', null, 4),
               ('4th', 'Math 1 Honors (4th)', 4, '*', 'hw', null, 3, 5)) v(id, label, block, day, source, aps, lim, sort)
on conflict (id) do nothing;

-- ---------- TIME HELPERS ----------
create or replace function bp_cfg() returns jsonb language sql stable security definer set search_path = public as
$$ select value from bp_settings where key = 'cfg' $$;

create or replace function bp_now() returns timestamptz language sql stable security definer set search_path = public as
$$ select now() + make_interval(mins => coalesce((select (value #>> '{}')::int from bp_settings where key = 'clock_offset_min'), 0)) $$;

create or replace function bp_today() returns date language sql stable as
$$ select (bp_now() at time zone 'America/New_York')::date $$;

-- A or B day (null = no school)
create or replace function bp_ab(p_day date) returns text language plpgsql stable security definer set search_path = public as $$
declare c jsonb := bp_cfg(); st date := (c->>'start')::date; n int;
begin
  if extract(isodow from p_day) > 5 or p_day < st or p_day > (c->>'end')::date or (c->'off') ? p_day::text then return null; end if;
  select count(*) into n from generate_series(st + 1, p_day, interval '1 day') g(x)
   where extract(isodow from x) <= 5 and not (c->'off') ? (x::date)::text;
  return case when n % 2 = 1 then 'B' else 'A' end;
end $$;

-- Bell schedule for a day: override (R, N, H or E), early release, or the 1-week No Homeroom / 2-week Regular rotation
create or replace function bp_bell(p_day date, p_override text) returns text language plpgsql stable security definer set search_path = public as $$
declare c jsonb := bp_cfg(); n int;
begin
  if p_override in ('R', 'N', 'H', 'E') then return p_override; end if;
  if (c->'early') ? p_day::text then return 'E'; end if;
  n := p_day - (c->>'nh_anchor')::date;
  return case when n >= 0 and (n / 7) % 3 = 0 then 'N' else 'R' end;
end $$;

create or replace function bp_hm(p text) returns int language sql immutable as
$$ select split_part(p, ':', 1)::int * 60 + split_part(p, ':', 2)::int $$;

-- Where a class stands at a moment: {meets, insess, ok, early, at, until, t, ab, sched}
create or replace function bp_window(p_class text, p_at timestamptz default null) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare c jsonb := bp_cfg(); k bp_classes; ts timestamp; d date; ab text; st text; m numeric; buf int := (c->>'buffer')::int;
        seg jsonb; s int; e int; cfg bp_day_cfg; fm text;
begin
  select * into k from bp_classes where id = p_class;
  ts := coalesce(p_at, bp_now()) at time zone 'America/New_York';
  d := ts::date; ab := bp_ab(d);
  select * into cfg from bp_day_cfg where teacher_id = k.teacher_id and day = d;
  st := bp_bell(d, cfg.sched);
  m := extract(hour from ts) * 60 + extract(minute from ts) + extract(second from ts) / 60;
  if ab is null or not (k.day = '*' or k.day = ab) then
    return jsonb_build_object('meets', false, 'insess', false, 'ok', false, 't', 'No class today', 'ab', ab, 'sched', st);
  end if;
  for seg in select * from jsonb_array_elements(c->'sched'->st->(k.block::text)) loop
    s := bp_hm(seg->>0); e := bp_hm(seg->>1);
    if m >= s and m <= e then
      if m < s + buf then
        return jsonb_build_object('meets', true, 'insess', true, 'ok', false, 'early', true, 'at', s + buf, 'ab', ab, 'sched', st,
          't', 'Passes open at ' || to_char(time '00:00' + make_interval(mins => s + buf), 'FMHH12:MI'));
      elsif m > e - buf then
        return jsonb_build_object('meets', true, 'insess', true, 'ok', false, 'ab', ab, 'sched', st,
          't', 'Passes are closed for the last ' || buf || ' minutes');
      end if;
      return jsonb_build_object('meets', true, 'insess', true, 'ok', true, 'until', e - buf, 'ab', ab, 'sched', st,
        't', 'Passes open until ' || to_char(time '00:00' + make_interval(mins => e - buf), 'FMHH12:MI'));
    end if;
  end loop;
  select min(bp_hm(x->>0)) into s from jsonb_array_elements(c->'sched'->st->(k.block::text)) x where bp_hm(x->>0) > m;
  return jsonb_build_object('meets', true, 'insess', false, 'ok', false, 't', 'Class is not in session right now', 'ab', ab, 'sched', st,
    'next', s, 'next_t', case when s is not null then to_char(time '00:00' + make_interval(mins => s), 'FMHH12:MI') end);
end $$;

-- When passes opened in the class segment that contains a moment (so time out doesn't start before then)
create or replace function bp_open_at(p_class text, p_at timestamptz) returns timestamptz
language plpgsql stable security definer set search_path = public as $$
declare w jsonb := bp_window(p_class, p_at); ts timestamp := p_at at time zone 'America/New_York';
begin
  if coalesce((w->>'early')::boolean, false) then
    return (ts::date + make_interval(mins => (w->>'at')::int)) at time zone 'America/New_York';
  end if;
  return p_at;
end $$;

create or replace function bp_week(p_day date) returns date language sql immutable as
$$ select p_day - (extract(isodow from p_day)::int - 1) $$;

-- ---------- WHO IS THIS STUDENT? ----------
-- From the homework login saved on the Chromebook. Returns {skey, name, class} or null.
create or replace function bp_math1_student(p_token uuid) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare r record;
begin
  execute 'select st.id, st.first_name, st.last_name from hw_sessions se join hw_students st on st.id = se.student_id
            where se.token::text = $1 and st.active and not coalesce(st.is_test, false)
              and (se.expires_at is null or se.expires_at > now())' into r using p_token::text;
  if r.id is null then return null; end if;
  return jsonb_build_object('skey', 'hw:' || r.id, 'name', trim(r.first_name) || ' ' || left(trim(r.last_name), 1) || '.',
                            'class', (select id from bp_classes where source = 'hw' order by sort limit 1));
exception when others then return null;   -- Math 1 tables missing or different: treat as not logged in
end $$;

create or replace function bp_who(p_aps text, p_hw text) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare s aps_students; k text; a jsonb; h jsonb;
begin
  if coalesce(p_aps, '') ~ '^[0-9a-f-]{36}$' then
    select st.* into s from aps_sessions se join aps_students st on st.id = se.student_id
     where se.token = p_aps::uuid and se.expires > now() and st.active and not st.is_test;
    select id into k from bp_classes where source = 'aps' and aps_section = s.section;
    if s.id is not null and k is not null then
      a := jsonb_build_object('skey', 'aps:' || s.id, 'name', trim(s.first) || ' ' || left(trim(s.last), 1) || '.', 'class', k);
    end if;
  end if;
  if coalesce(p_hw, '') ~ '^[0-9a-f-]{36}$' then h := bp_math1_student(p_hw::uuid); end if;
  -- logged in to both: use the class that's in session now
  if a is not null and h is not null then
    return case when coalesce((bp_window(h->>'class')->>'insess')::boolean, false) then h else a end;
  end if;
  return coalesce(a, h);
end $$;

-- End of the class segment that contains a moment (null = not during class)
create or replace function bp_seg_end(p_class text, p_at timestamptz) returns timestamptz
language plpgsql stable security definer set search_path = public as $$
declare c jsonb := bp_cfg(); k bp_classes; ts timestamp := p_at at time zone 'America/New_York'; d date := ts::date;
        cfg bp_day_cfg; st text; m numeric; seg jsonb;
begin
  select * into k from bp_classes where id = p_class;
  select * into cfg from bp_day_cfg where teacher_id = k.teacher_id and day = d;
  st := bp_bell(d, cfg.sched);
  m := extract(hour from ts) * 60 + extract(minute from ts) + extract(second from ts) / 60;
  for seg in select * from jsonb_array_elements(c->'sched'->st->(k.block::text)) loop
    if m >= bp_hm(seg->>0) and m <= bp_hm(seg->>1) then
      return (d + make_interval(mins => bp_hm(seg->>1))) at time zone 'America/New_York';
    end if;
  end loop;
  return null;
end $$;

-- When a class ends: anyone still out is signed back in at the end of class (marked "auto"),
-- and anyone still waiting in line is taken off it. Runs whenever anyone opens or refreshes the page.
create or replace function bp_sweep() returns void
language plpgsql security definer set search_path = public as $$
declare x record; t timestamptz := bp_now(); lim int; lst timestamptz; en timestamptz; st timestamptz;
begin
  if not pg_try_advisory_xact_lock(424242) then return; end if;   -- someone else is already doing it
  for x in select q.*, k.teacher_id, (row_number() over (partition by q.day, q.class_id order by q.id) - 1)::int as pos
             from bp_queue q join bp_classes k on k.id = q.class_id order by q.id loop
    en := coalesce(bp_seg_end(x.class_id, x.joined), x.joined + interval '1 hour');
    if t <= en then continue; end if;
    select out_limit into lim from bp_day_cfg where teacher_id = x.teacher_id and day = x.day;
    delete from bp_queue where id = x.id;
    if x.pos < coalesce(lim, 1) then
      select at into lst from bp_last where day = x.day and class_id = x.class_id;
      st := greatest(x.joined, coalesce(lst, x.joined), bp_open_at(x.class_id, x.joined));
      if st < en then
        insert into bp_log(day, class_id, skey, name, left_at, back_at, auto) values (x.day, x.class_id, x.skey, x.name, st, en, true);
        insert into bp_last values (x.day, x.class_id, en) on conflict (day, class_id) do update set at = greatest(bp_last.at, excluded.at);
      end if;
    end if;
  end loop;
end $$;

create or replace function bp_remind_min() returns int language sql stable security definer set search_path = public as
$$ select coalesce((select (value #>> '{}')::int from bp_settings where key = 'remind_min'), 7) $$;

-- ---------- STUDENT API ----------
-- Settings the page needs to show which class is in session before anyone logs in
drop function if exists bp_public();
create or replace function bp_public() returns jsonb language plpgsql security definer set search_path = public as $$
begin
  perform bp_sweep();
  return jsonb_build_object('now', bp_now(), 'today', bp_today(), 'ab', bp_ab(bp_today()),
    'classes', (select coalesce(jsonb_agg(jsonb_build_object('id', k.id, 'label', k.label, 'source', k.source, 'aps_section', k.aps_section,
                 'window', bp_window(k.id)) order by k.sort, k.id), '[]') from bp_classes k),
    'sched_names', bp_cfg()->'names');
end $$;

-- Today's line for a class: [{id, name, mine, since}] in order; plus class state
create or replace function bp_class_state(p_class text, p_skey text, p_teacher boolean) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare k bp_classes; d date := bp_today(); cfg bp_day_cfg; lst timestamptz; q jsonb; w jsonb;
begin
  select * into k from bp_classes where id = p_class;
  select * into cfg from bp_day_cfg where teacher_id = k.teacher_id and day = d;
  select at into lst from bp_last where day = d and class_id = p_class;
  w := bp_window(p_class);
  select coalesce(jsonb_agg(jsonb_build_object('id', x.id, 'name', x.name, 'mine', x.skey = p_skey,
           'skey', case when p_teacher then x.skey end,
           'since', greatest(x.joined, coalesce(lst, x.joined), bp_open_at(p_class, x.joined))) order by x.id), '[]')
    into q from bp_queue x where x.day = d and x.class_id = p_class;
  return jsonb_build_object('class', p_class, 'label', k.label, 'window', w, 'queue', q,
    'paused', coalesce(cfg.paused, false), 'out_limit', coalesce(cfg.out_limit, 1), 'sched_override', cfg.sched,
    'weekly_limit', k.weekly_limit);
end $$;

create or replace function bp_used(p_class text, p_skey text) returns int language sql stable security definer set search_path = public as
$$ select count(*)::int from bp_log where class_id = p_class and skey = p_skey and day >= bp_week(bp_today()) $$;

create or replace function bp_cap(p_class text, p_skey text) returns int language sql stable security definer set search_path = public as $$
  select (select weekly_limit from bp_classes where id = p_class)
         + coalesce((select n from bp_extra where week = bp_week(bp_today()) and class_id = p_class and skey = p_skey), 0)
$$;

-- Everything the student screen needs, polled every few seconds
create or replace function bp_state(p_aps text, p_hw text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare me jsonb; st jsonb;
begin
  perform bp_sweep();
  me := bp_who(p_aps, p_hw);
  if me is null then return jsonb_build_object('me', null); end if;
  st := bp_class_state(me->>'class', me->>'skey', false);
  return st || jsonb_build_object('me', me, 'now', bp_now(), 'remind_min', bp_remind_min(),
    'used', case when (st->>'weekly_limit') is not null then bp_used(me->>'class', me->>'skey') end,
    'cap',  case when (st->>'weekly_limit') is not null then bp_cap(me->>'class', me->>'skey') end);
end $$;

-- Get in line (or request to go, if nobody is out)
create or replace function bp_join(p_aps text, p_hw text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare me jsonb; k bp_classes; w jsonb; cfg bp_day_cfg; d date := bp_today();
begin
  perform bp_sweep();
  me := bp_who(p_aps, p_hw);
  if me is null then return jsonb_build_object('error', 'Please log in again.'); end if;
  select * into k from bp_classes where id = me->>'class';
  w := bp_window(k.id);
  select * into cfg from bp_day_cfg where teacher_id = k.teacher_id and day = d;
  if exists (select 1 from bp_queue where day = d and class_id = k.id and skey = me->>'skey') then return bp_state(p_aps, p_hw); end if;
  if not (coalesce((w->>'ok')::boolean, false) or coalesce((w->>'early')::boolean, false)) then
    return jsonb_build_object('error', w->>'t'); end if;
  if coalesce(cfg.paused, false) then return jsonb_build_object('error', 'Passes are paused by your teacher right now.'); end if;
  if k.weekly_limit is not null and bp_used(k.id, me->>'skey') >= bp_cap(k.id, me->>'skey') then
    return jsonb_build_object('error', 'You''ve used all your passes for this week. They reset on Monday.'); end if;
  insert into bp_queue(day, class_id, skey, name, joined) values (d, k.id, me->>'skey', me->>'name', bp_now())
  on conflict do nothing;
  return bp_state(p_aps, p_hw);
end $$;

-- Remove someone from the line. p_back = they were out and are now back (logs the trip).
create or replace function bp_remove(p_queue bigint, p_back boolean) returns void
language plpgsql security definer set search_path = public as $$
declare x bp_queue; lst timestamptz; t timestamptz := bp_now();
begin
  select * into x from bp_queue where id = p_queue for update;
  if x.id is null then return; end if;
  delete from bp_queue where id = p_queue;
  if p_back then
    select at into lst from bp_last where day = x.day and class_id = x.class_id;
    insert into bp_log(day, class_id, skey, name, left_at, back_at)
    values (x.day, x.class_id, x.skey, x.name, least(t, greatest(x.joined, coalesce(lst, x.joined), bp_open_at(x.class_id, x.joined))), t);
    insert into bp_last values (x.day, x.class_id, t) on conflict (day, class_id) do update set at = excluded.at;
  end if;
end $$;

-- Student taps "I'm back" or "Leave the line"
create or replace function bp_leave(p_aps text, p_hw text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare me jsonb; x bp_queue; pos int; st jsonb; d date := bp_today();
begin
  perform bp_sweep();
  me := bp_who(p_aps, p_hw);
  if me is null then return jsonb_build_object('error', 'Please log in again.'); end if;
  select * into x from bp_queue where day = d and class_id = me->>'class' and skey = me->>'skey';
  if x.id is null then return bp_state(p_aps, p_hw); end if;
  st := bp_class_state(x.class_id, x.skey, false);
  select count(*) into pos from bp_queue where day = d and class_id = x.class_id and id < x.id;
  perform bp_remove(x.id, pos < (st->>'out_limit')::int and not coalesce((st->'window'->>'early')::boolean, false));
  return bp_state(p_aps, p_hw);
end $$;

-- ---------- TEACHER API (homework teacher password) ----------
create or replace function bp_need_class(p_teacher int, p_class text) returns void
language plpgsql stable security definer set search_path = public as $$
begin
  if not exists (select 1 from bp_classes where id = p_class and teacher_id = p_teacher) then
    raise exception 'That class is not one of yours.'; end if;
end $$;

create or replace function bp_teacher_state(p_password text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare t int; d date := bp_today(); cfg bp_day_cfg;
begin
  t := aps_teacher_check(p_password);
  perform bp_sweep();
  select * into cfg from bp_day_cfg where teacher_id = t and day = d;
  return jsonb_build_object('me', (select name from aps_teachers where id = t), 'now', bp_now(), 'today', d, 'ab', bp_ab(d),
    'remind_min', bp_remind_min(),
    'sched', bp_bell(d, cfg.sched), 'sched_override', cfg.sched, 'sched_names', bp_cfg()->'names',
    'paused', coalesce(cfg.paused, false), 'out_limit', coalesce(cfg.out_limit, 1),
    'classes', (select coalesce(jsonb_agg(bp_class_state(k.id, null, true) || jsonb_build_object(
        'meets', bp_window(k.id)->'meets',
        'weekly', case when k.weekly_limit is null then null else
          (select coalesce(jsonb_agg(jsonb_build_object('skey', r.skey, 'name', r.name, 'used', bp_used(k.id, r.skey), 'cap', bp_cap(k.id, r.skey))
                    order by r.name), '[]') from bp_roster(k.id) r) end) order by k.sort, k.id), '[]')
      from bp_classes k where k.teacher_id = t));
end $$;

-- Roster for a class from its homework platform: (skey, name)
create or replace function bp_roster(p_class text) returns table(skey text, name text)
language plpgsql stable security definer set search_path = public as $$
declare k bp_classes;
begin
  select * into k from bp_classes where id = p_class;
  if k.source = 'aps' then
    return query select 'aps:' || s.id, trim(s.first) || ' ' || left(trim(s.last), 1) || '.'
                   from aps_students s where s.section = k.aps_section and s.active and not s.is_test;
  else
    begin
      return query execute 'select ''hw:'' || s.id, trim(s.first_name) || '' '' || left(trim(s.last_name), 1) || ''.''
                              from hw_students s where s.active and not coalesce(s.is_test, false)';
    exception when others then return;
    end;
  end if;
end $$;

create or replace function bp_teacher_cfg(p_password text, p_paused boolean, p_out_limit int, p_sched text) returns void
language plpgsql security definer set search_path = public as $$
declare t int;
begin
  t := aps_teacher_check(p_password);
  insert into bp_day_cfg(teacher_id, day, paused, out_limit, sched)
  values (t, bp_today(), coalesce(p_paused, false), greatest(1, least(3, coalesce(p_out_limit, 1))), nullif(p_sched, ''))
  on conflict (teacher_id, day) do update set paused = excluded.paused, out_limit = excluded.out_limit, sched = excluded.sched;
end $$;

create or replace function bp_teacher_remove(p_password text, p_queue bigint, p_back boolean) returns void
language plpgsql security definer set search_path = public as $$
declare t int; c text;
begin
  t := aps_teacher_check(p_password);
  select class_id into c from bp_queue where id = p_queue;
  if c is null then return; end if;
  perform bp_need_class(t, c);
  perform bp_remove(p_queue, p_back);
end $$;

create or replace function bp_teacher_add_pass(p_password text, p_class text, p_skey text) returns void
language plpgsql security definer set search_path = public as $$
declare t int;
begin
  t := aps_teacher_check(p_password);
  perform bp_need_class(t, p_class);
  insert into bp_extra values (bp_week(bp_today()), p_class, p_skey, 1)
  on conflict (week, class_id, skey) do update set n = bp_extra.n + 1;
end $$;

-- Trips for reports (your classes), from a date (null = all time)
create or replace function bp_teacher_log(p_password text, p_from date) returns jsonb
language plpgsql security definer set search_path = public as $$
declare t int;
begin
  t := aps_teacher_check(p_password);
  return jsonb_build_object(
    'classes', (select coalesce(jsonb_agg(jsonb_build_object('id', id, 'label', label) order by sort), '[]') from bp_classes where teacher_id = t),
    'roster', (select coalesce(jsonb_agg(jsonb_build_object('class', k.id, 'skey', r.skey, 'name', r.name)), '[]')
                 from bp_classes k, bp_roster(k.id) r where k.teacher_id = t),
    'log', (select coalesce(jsonb_agg(jsonb_build_object('day', l.day, 'class', l.class_id, 'skey', l.skey, 'name', l.name,
                 'left', l.left_at, 'back', l.back_at, 'auto', l.auto) order by l.left_at), '[]')
              from bp_log l join bp_classes k on k.id = l.class_id
             where k.teacher_id = t and (p_from is null or l.day >= p_from)));
end $$;

-- ---------- PERMISSIONS ----------
do $$ declare f record; begin
  for f in select p.oid::regprocedure sig from pg_proc p join pg_namespace n on n.oid = p.pronamespace
            where n.nspname = 'public' and p.proname like 'bp\_%' loop
    execute format('revoke all on function %s from public, anon, authenticated', f.sig);
  end loop;
end $$;
grant execute on function bp_public() to anon, authenticated;
grant execute on function bp_state(text, text) to anon, authenticated;
grant execute on function bp_join(text, text) to anon, authenticated;
grant execute on function bp_leave(text, text) to anon, authenticated;
grant execute on function bp_teacher_state(text) to anon, authenticated;
grant execute on function bp_teacher_cfg(text, boolean, int, text) to anon, authenticated;
grant execute on function bp_teacher_remove(text, bigint, boolean) to anon, authenticated;
grant execute on function bp_teacher_add_pass(text, text, text) to anon, authenticated;
grant execute on function bp_teacher_log(text, date) to anon, authenticated;

-- Check: can the hall pass read the Math 1 homework logins? (should say true)
select (select count(*) from information_schema.columns
         where (table_name, column_name) in (('hw_sessions','token'), ('hw_sessions','student_id'), ('hw_sessions','expires_at'),
                                             ('hw_students','first_name'), ('hw_students','last_name'), ('hw_students','active'),
                                             ('hw_students','is_test'))) = 7
       as math1_logins_ok;
