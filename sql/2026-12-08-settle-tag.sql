-- 정산 태그 (2026-12-08, 161차, docs/BOT_AUTOMATION_PLAN.md 12절): 모임장(입금 확인 링크의 관리 열쇠)이나 운영진(비밀번호)이 부탁하면
-- 봇이 정산표의 사람(모임장은 뺌)을 태그하고 '정산 확인 부탁드려요' 를 보낸다. 알릴 방은 한 링크에 한 번. 이름은 멤버 목록의 닉네임으로 맞춘다.
-- 단계(stag_step): off 끔, view 시험 방 보기(태그 없이), test 시험 방 태그, on 알릴 방. 시험 단계는 운영진 부탁만 받는다. 처음은 view.
-- 먼저 sql/backup.sql. SQL Editor 에 붙여넣고 Run. 다시 실행해도 안전하다. 글과 명단은 건드리지 않는다. 봇은 멈추지 않아도 된다.
do $g$ begin
  if to_regprocedure('public.bot_settings(text)') is null then raise exception '운영 화면에서 봇 다루기(2026-10-31-bot-remote.sql)를 먼저 실행하세요'; end if;
  if to_regclass('public.site_settlements') is null or to_regclass('public.site_members') is null then raise exception '정산 공유와 멤버 목록이 있어야 합니다'; end if;
end $g$;

alter table site_bot_control add column if not exists stag_step text not null default 'view', add column if not exists stag_req_at timestamptz;
create table if not exists site_settle_tags (
  id bigint generated always as identity primary key, settle_id text not null, who text not null, target text not null,
  names jsonb not null, miss int not null default 0, status text not null default 'wait', tagged int, note text,
  created_at timestamptz not null default now(), done_at timestamptz);
create unique index if not exists site_settle_tags_once on site_settle_tags (settle_id) where target = 'room' and status <> 'fail';
alter table site_settle_tags enable row level security;
revoke all on site_settle_tags from anon, authenticated;

-- 정산의 사람(차수마다 함께한 사람과 입금 명단, 모임장은 뺌)을 멤버 목록의 닉네임으로(40명까지). 못 찾은 이름은 수만
create or replace function settle_tag_names(p_id text)
returns jsonb language sql stable security definer set search_path = public as $$
  with s as (select payload p from site_settlements where id = p_id),
  a as (select x from s, jsonb_array_elements(case jsonb_typeof(s.p -> 'rounds') when 'array' then s.p -> 'rounds' else '[]' end) r,
          jsonb_array_elements_text(case jsonb_typeof(r -> 'active') when 'array' then r -> 'active' else '[]' end) x
        union select r ->> 'name' from s, jsonb_array_elements(case jsonb_typeof(s.p -> 'rows') when 'array' then s.p -> 'rows' else '[]' end) r),
  n as (select distinct bung_nick_key(x) k from a, s where coalesce(btrim(x), '') <> '' and bung_nick_key(x) <> bung_nick_key(coalesce(s.p ->> 'host', '')))
  select jsonb_build_object('names', coalesce((select jsonb_agg(name order by name) from (select m.name from n join site_members m on m.key = n.k order by m.name limit 40) q), '[]'),
                            'miss', (select count(*) from n where not exists (select 1 from site_members m where m.key = n.k)))
$$;

-- 부탁 넣기(안쪽). 알릴 방(room)은 한 링크에 한 번(못 보낸 것은 빼고)
create or replace function settle_tag_put(p_id text, p_who text, p_target text)
returns jsonb language plpgsql volatile security definer set search_path = public as $$
declare v jsonb := settle_tag_names(p_id); n int := jsonb_array_length(v -> 'names');
begin
  delete from site_settle_tags where created_at < now() - interval '120 days';
  if p_target = 'room' and exists (select 1 from site_settle_tags where settle_id = p_id and target = 'room' and status <> 'fail') then
    return jsonb_build_object('ok', false, 'error', 'ALREADY');
  end if;
  if n = 0 then return jsonb_build_object('ok', false, 'error', 'NO_NAMES', 'miss', v -> 'miss'); end if;
  insert into site_settle_tags (settle_id, who, target, names, miss) values (p_id, p_who, p_target, v -> 'names', (v ->> 'miss')::int);
  update site_bot_control set stag_req_at = now() where id = 1;
  return jsonb_build_object('ok', true, 'n', n, 'miss', v -> 'miss');
exception when unique_violation then return jsonb_build_object('ok', false, 'error', 'ALREADY');
end $$;
revoke execute on function settle_tag_names(text), settle_tag_put(text, text, text) from public, anon, authenticated;

-- 정산 화면: 모임장 단추를 보일지(알릴 방 단계이고 이 링크로 아직 부탁하지 않았을 때)
create or replace function settle_tag_state(p_id text)
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object('open', coalesce((select stag_step = 'on' from site_bot_control where id = 1), false),
    'asked', exists (select 1 from site_settle_tags where settle_id = p_id and target = 'room' and status <> 'fail'))
$$;

-- 모임장: 입금 확인 링크의 관리 열쇠로. 알릴 방 단계에서만
create or replace function settle_tag_ask(p_id text, p_manage text)
returns jsonb language plpgsql volatile security definer set search_path = public as $$
declare h text;
begin
  if not site_rate_ok('stag_ask', 10, interval '1 hour') then return jsonb_build_object('ok', false, 'error', 'RATE_LIMIT'); end if;
  if (select stag_step from site_bot_control where id = 1) is distinct from 'on' then return jsonb_build_object('ok', false, 'error', 'CLOSED'); end if;
  select manage_hash into h from site_settlements where id = p_id;
  if h is null then return jsonb_build_object('ok', false, 'error', 'NOT_FOUND'); end if;
  if h <> site_hash(p_manage) then return jsonb_build_object('ok', false, 'error', 'BAD_KEY'); end if;
  return settle_tag_put(p_id, 'host', 'room');
end $$;

-- 운영진: get(단계와 최근 부탁 15건), step(단계 바꾸기. off 면 기다리던 부탁은 그만), ask(정산 번호로 부탁. 지금 단계가 정한 곳으로)
create or replace function admin_settle_tag(p_pass text, p_what text, p_arg text)
returns jsonb language plpgsql volatile security definer set search_path = public as $$
declare st text := ops_auth(p_pass); v_step text := (select stag_step from site_bot_control where id = 1); r jsonb;
begin
  if st <> 'ok' then return jsonb_build_object('ok', false, 'error', case when st = 'locked' then 'LOCKED' else 'BAD_PASS' end); end if;
  if p_what = 'step' then
    if p_arg is null or p_arg not in ('off', 'view', 'test', 'on') then return jsonb_build_object('ok', false, 'error', 'BAD_ARG'); end if;
    update site_bot_control set stag_step = p_arg where id = 1;
    if p_arg = 'off' then update site_settle_tags set status = 'skip', note = '끔', done_at = now() where status = 'wait'; end if;
  elsif p_what = 'ask' then
    if v_step = 'off' then return jsonb_build_object('ok', false, 'error', 'CLOSED'); end if;
    if not exists (select 1 from site_settlements where id = p_arg) then return jsonb_build_object('ok', false, 'error', 'NOT_FOUND'); end if;
    r := settle_tag_put(p_arg, 'ops', case v_step when 'on' then 'room' else v_step end);
    if not (r ->> 'ok')::boolean then return r; end if;
  elsif p_what is distinct from 'get' then return jsonb_build_object('ok', false, 'error', 'BAD_ARG');
  end if;
  return jsonb_build_object('ok', true, 'step', (select stag_step from site_bot_control where id = 1), 'put', r,
    'items', coalesce((select jsonb_agg(jsonb_build_object('at', created_at, 'who', who, 'target', target, 'n', jsonb_array_length(names), 'miss', miss,
      'status', status, 'tagged', tagged, 'note', note, 'done_at', done_at) order by id desc) from (select * from site_settle_tags order by id desc limit 15) t), '[]'));
end $$;

-- 봇: 기다리는 부탁(하루 지난 것은 그만). 봇 열쇠로만
create or replace function bot_settle_tags(p_key text)
returns jsonb language plpgsql volatile security definer set search_path = public as $$
begin
  if not site_rate_ok('bot_stag', 120, interval '1 hour') then return jsonb_build_object('ok', false, 'error', 'RATE_LIMIT'); end if;
  if not bot_key_ok(p_key) then return jsonb_build_object('ok', false, 'error', 'BAD_KEY'); end if;
  update site_settle_tags set status = 'skip', note = '하루 넘게 지남', done_at = now() where status = 'wait' and created_at < now() - interval '1 day';
  return jsonb_build_object('ok', true, 'step', (select stag_step from site_bot_control where id = 1), 'items', coalesce((select jsonb_agg(jsonb_build_object(
    'id', id, 'target', target, 'names', names, 'at', extract(epoch from created_at)) order by id) from site_settle_tags where status = 'wait'), '[]'));
end $$;

-- 봇: 결과(sent 보냄, fail 못 보냄, skip 그만). 기다리던 것만 바꾼다
create or replace function bot_settle_tag_done(p_key text, p_id bigint, p_status text, p_tagged int, p_note text)
returns jsonb language plpgsql volatile security definer set search_path = public as $$
begin
  if not site_rate_ok('bot_stag', 120, interval '1 hour') then return jsonb_build_object('ok', false, 'error', 'RATE_LIMIT'); end if;
  if not bot_key_ok(p_key) then return jsonb_build_object('ok', false, 'error', 'BAD_KEY'); end if;
  if p_status is null or p_status not in ('sent', 'fail', 'skip') then return jsonb_build_object('ok', false, 'error', 'BAD_ARG'); end if;
  update site_settle_tags set status = p_status, tagged = p_tagged, note = left(coalesce(p_note, ''), 120), done_at = now() where id = p_id and status = 'wait';
  return jsonb_build_object('ok', true);
end $$;

-- 조종 값(2026-10-31-bot-remote.sql 판에 정산 태그 부탁 때와 단계를 더함)
create or replace function bot_control()
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'notice_until', case when notice_until > now() then notice_until end, 'pause_until', case when pause_until > now() then pause_until end,
    'notice_until_ts', case when notice_until > now() then extract(epoch from notice_until) end,
    'pause_until_ts', case when pause_until > now() then extract(epoch from pause_until) end,
    'updated_at', updated_at, 'seen_at', seen_at, 'seen_note', seen_note,
    'members_req_at', members_req_at, 'members_req_ts', extract(epoch from members_req_at),
    'members_done_at', members_done_at, 'members_done_ts', extract(epoch from members_done_at), 'members_done_ok', members_done_ok, 'members_done_note', members_done_note,
    'members_ask_at', members_ask_at, 'members_ask_ts', extract(epoch from members_ask_at),
    'export_req_at', export_req_at, 'export_req_ts', extract(epoch from export_req_at),
    'export_done_at', export_done_at, 'export_done_ts', extract(epoch from export_done_at), 'export_done_ok', export_done_ok, 'export_done_note', export_done_note,
    'update_req_ts', extract(epoch from update_req_at), 'restart_req_ts', extract(epoch from restart_req_at), 'ping_req_ts', extract(epoch from ping_req_at),
    'set_ts', (select extract(epoch from updated_at) from ops_store where key = 'botset'),
    'members_plan', member_times(), 'stag_step', stag_step, 'stag_req_ts', extract(epoch from stag_req_at))
    from site_bot_control where id = 1
$$;

revoke execute on function settle_tag_state(text), settle_tag_ask(text, text), admin_settle_tag(text, text, text), bot_settle_tags(text),
  bot_settle_tag_done(text, bigint, text, int, text), bot_control() from public;
grant execute on function settle_tag_state(text), settle_tag_ask(text, text), admin_settle_tag(text, text, text), bot_settle_tags(text),
  bot_settle_tag_done(text, bigint, text, int, text), bot_control() to anon, authenticated;

-- 확인: 칸 2, 함수 5, 조종 true
select (select count(*) from information_schema.columns where table_name = 'site_bot_control' and column_name in ('stag_step', 'stag_req_at')) as "칸",
       (select count(*) from pg_proc where proname in ('settle_tag_state', 'settle_tag_ask', 'admin_settle_tag', 'bot_settle_tags', 'bot_settle_tag_done')) as "함수",
       bot_control() ? 'stag_req_ts' as "조종";
