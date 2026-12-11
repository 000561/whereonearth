-- Existing WHEREONEARTH project: migrate new room codes to 100-999.
-- Preserve rooms, players, matches and history. Finished rooms release their codes.
begin;
alter table woe.rooms drop constraint if exists rooms_code_key;
create unique index if not exists woe_active_room_code_idx on woe.rooms(code) where phase <> 'finished';
create or replace function public.woe_create(p_name text,p_settings jsonb) returns uuid language plpgsql security definer set search_path='' as $$
declare rid uuid;c text;nr int;sec int;gr int;cap int;sc float8;code_start int:=floor(random()*900)::int;begin
if auth.uid() is null or p_name is null or char_length(trim(p_name)) not between 1 and 24 then raise exception 'Invalid identity or nickname';end if;
nr:=(p_settings->>'rounds')::int;sec:=(p_settings->>'seconds')::int;gr:=(p_settings->>'grace')::int;cap:=(p_settings->>'capacity')::int;sc:=(p_settings->>'scale')::float8;
if nr is null or nr not in(3,5,10,15,20) or sec is null or (sec<>0 and sec not between 30 and 600) or gr is null or gr not between 5 and 60 or cap is null or cap not between 2 and 10 or sc is null or sc not between 100 and 20000000 or coalesce(char_length(p_settings->>'region'),0) not between 1 and 120 or jsonb_typeof(p_settings->'area') is distinct from 'object' or octet_length((p_settings->'area')::text)>1000 then raise exception 'Invalid settings';end if;
for i in 0..899 loop c:=(100+((code_start+i)%900))::text;insert into woe.rooms(code,host,settings) values(c,auth.uid(),jsonb_build_object('rounds',nr,'seconds',sec,'grace',gr,'capacity',cap,'scale',sc,'region',p_settings->>'region','area',p_settings->'area')) on conflict(code) where phase <> 'finished' do nothing returning id into rid;exit when rid is not null;end loop;
if rid is null then raise exception 'All 3-digit room codes are in use';end if;
insert into woe.members(room_id,uid,nickname) values(rid,auth.uid(),trim(p_name));insert into public.woe_events(room_id) values(rid);return rid;end$$;
create or replace function public.woe_join(p_code text,p_name text) returns uuid language plpgsql security definer set search_path='' as $$declare r woe.rooms%rowtype;begin
if auth.uid() is null or p_name is null or char_length(trim(p_name)) not between 1 and 24 then raise exception 'Invalid identity or nickname';end if;
select * into r from woe.rooms where code=upper(trim(p_code)) and phase <> 'finished' for update;if not found then raise exception 'Room not found';end if;
if exists(select 1 from woe.members where room_id=r.id and uid=auth.uid()) then return r.id;end if;
if r.phase<>'lobby' then raise exception 'Game already started';end if;if (select count(*) from woe.members where room_id=r.id)>=(r.settings->>'capacity')::int then raise exception 'Room full';end if;
insert into woe.members(room_id,uid,nickname) values(r.id,auth.uid(),trim(p_name));perform woe.bump(r.id);return r.id;end$$;
commit;
