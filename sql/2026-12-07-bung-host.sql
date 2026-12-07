-- 모임장 넘기기 (2026-12-07, 153차): 모임장이 채팅방을 나갔을 때 운영진이 그 모임을 다른 멤버에게 넘긴다
-- 지금까지의 '모임장 바꾸기'(bung_admin 의 author)는 글쓴이 이름만 바꿨다. 로그인으로 올린 글은 여전히 나간 사람의 글이었고
-- (그 사람만 로그인으로 고치고 지울 수 있었다), 비밀번호로 올린 글은 나간 사람이 아는 비밀번호가 그대로 먹었다.
-- 이 함수는 이름과 함께 권한을 넘긴다. bung_host_set(운영진 비밀번호, 글 번호, 새 모임장, 이전 모임장을 명단에서 뺄지):
--   1. 글쓴이를 새 모임장으로 바꾼다.
--   2. 권한: 새 모임장이 카카오 로그인으로 묶은 닉네임이면 그 계정의 글이 된다(모임장 메뉴가 로그인만으로 열린다).
--      아니면 누구의 계정에도 묶이지 않고 이전 글 비밀번호는 더는 먹지 않는다.
--      그때는 운영 화면의 '글 비밀번호 재설정' 으로 새 비밀번호를 정해 새 모임장에게 알려 준다(운영진 비밀번호로는 늘 고칠 수 있다).
--   3. 날짜가 있는 모임이면 새 모임장이 참석 명단에 없을 때 넣는다(모임장이 적은 줄과 같다). 이전 모임장은 고르면 명단에서 뺀다.
--   4. 모임 기록(site_bung_log)에 '모임장 바꿈' 으로 남는다(이전 이름, 넘김, 묶인 계정인지, 명단에서 뺐는지).
-- 운영진 비밀번호는 운영 화면과 같은 잠금(ops_auth)을 거친다. 거절은 예외가 아니라 {ok:false, error}.
-- 이 파일을 돌리기 전에도 화면의 '모임장 바꾸기' 는 동작한다(있던 bung_admin 으로 이름만 바꾼다).
-- 먼저 sql/backup.sql. SQL Editor 에 붙여넣고 Run. 다시 실행해도 안전하다. 함수 하나만 만들고 글과 명단은 건드리지 않는다. 봇은 멈추지 않아도 된다.
do $g$ begin
  if to_regprocedure('public.bung_admin(text,text,bigint,jsonb)') is null then raise exception '운영진 모임 관리(2026-10-15-admin-bung-1.sql 부터 세 쪽)를 먼저 실행하세요'; end if;
  if to_regclass('public.site_kakao_links') is null then raise exception '카카오 로그인(2026-10-25-kakao-login-1.sql 부터)을 먼저 실행하세요'; end if;
end $g$;

create or replace function bung_host_set(p_pass text, p_post_id bigint, p_author text, p_drop_old boolean default false)
returns jsonb language plpgsql volatile security definer set search_path = public as $$
declare
  st text := ops_auth(p_pass); rec site_posts; l site_kakao_links;
  v_new text := bung_nick_clean(p_author); v_key text := bung_nick_key(p_author); v_oldkey text; v_drop int := 0;
begin
  if st <> 'ok' then return jsonb_build_object('ok', false, 'error', case when st = 'locked' then 'LOCKED' else 'BAD_PASS' end); end if;
  select * into rec from site_posts where id = p_post_id for no key update;
  if not found then return jsonb_build_object('ok', false, 'error', 'NOT_FOUND'); end if;
  if rec.category <> '벙 소식' then return jsonb_build_object('ok', false, 'error', 'NOT_BUNG'); end if;
  if not bung_nick_ok(v_new) or v_key = '' then return jsonb_build_object('ok', false, 'error', 'BAD_NICK'); end if;
  v_oldkey := bung_nick_key(rec.author);
  if v_key = v_oldkey then return jsonb_build_object('ok', false, 'error', 'SAME_HOST'); end if;
  select * into l from site_kakao_links where nick_key = v_key;
  update site_posts
     set author = v_new,
         user_id = l.user_id,                                                          -- 묶인 계정이 없으면 비운다
         pass_hash = case when l.user_id is not null then 'KAKAO' else 'HANDOVER' end,  -- 둘 다 어떤 비밀번호와도 맞지 않는 값
         updated_at = now()
   where id = p_post_id;
  if bung_start(rec.meta) is not null then
    insert into site_bung_attend (post_id, nick, nick_key, pass_hash) values (p_post_id, v_new, v_key, 'HOST')
      on conflict (post_id, nick_key) do nothing;
    if coalesce(p_drop_old, false) then
      delete from site_bung_attend where post_id = p_post_id and nick_key = v_oldkey;
      get diagnostics v_drop = row_count;
    end if;
  end if;
  perform bung_log(p_post_id, 'admin_author', v_new, 'admin',
    jsonb_build_object('from', rec.author, 'handover', true, 'linked', l.user_id is not null, 'dropped', v_drop > 0));
  return jsonb_build_object('ok', true, 'linked', l.user_id is not null, 'dropped', v_drop > 0,
    'post', (select to_jsonb(v) from site_posts_v v where v.id = p_post_id),
    'attend', bung_attend_list(p_post_id));
end $$;
revoke execute on function bung_host_set(text, bigint, text, boolean) from public;
grant execute on function bung_host_set(text, bigint, text, boolean) to anon, authenticated;

select '모임장 넘기기 적용됨' as "결과",
       (select count(*) from pg_proc where proname = 'bung_host_set') as "함수";
