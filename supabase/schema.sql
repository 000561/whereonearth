-- Install once in a fresh Supabase project. Do not expose the woe schema.
begin;
create schema woe;
revoke all on schema woe from public,anon,authenticated;
create table woe.rooms(id uuid primary key default gen_random_uuid(),code text not null,host uuid not null,settings jsonb not null,phase text not null default 'lobby',round_no int not null default 0,deadline timestamptz,created_at timestamptz default now());
create unique index woe_active_room_code_idx on woe.rooms(code) where phase <> 'finished';
create table woe.members(room_id uuid references woe.rooms on delete cascade,uid uuid,nickname text not null,joined_at timestamptz default now(),primary key(room_id,uid));
create table woe.rounds(room_id uuid references woe.rooms on delete cascade,n int,provider text not null check(provider in('mapillary','karta')),image_id text not null,sequence_id text,lat float8 not null check(lat between -90 and 90),lng float8 not null check(lng between -180 and 180),primary key(room_id,n));
create table woe.guesses(room_id uuid,n int,uid uuid,lat float8 not null,lng float8 not null,distance_m float8 not null,score int not null check(score between 0 and 5000),primary key(room_id,n,uid),foreign key(room_id,n) references woe.rounds on delete cascade,foreign key(room_id,uid) references woe.members on delete cascade);
create table woe.pins(
 room_id uuid not null,n int not null,uid uuid not null,
 lat float8 not null check(lat between -90 and 90),
 lng float8 not null check(lng between -180 and 180),
 primary key(room_id,n,uid),
 foreign key(room_id,n) references woe.rounds on delete cascade,
 foreign key(room_id,uid) references woe.members on delete cascade
);
alter table woe.pins enable row level security;
revoke all on woe.pins from public,anon,authenticated;
revoke all on all tables in schema woe from public,anon,authenticated;
create table public.woe_events(room_id uuid primary key references woe.rooms on delete cascade,revision bigint not null default 0);
alter table public.woe_events enable row level security;
revoke all on public.woe_events from anon,authenticated;
grant select on public.woe_events to authenticated;
create function woe.is_member(p_room uuid) returns boolean language sql stable security definer set search_path='' as $$select exists(select 1 from woe.members where room_id=p_room and uid=auth.uid())$$;
grant usage on schema woe to authenticated;
create policy woe_events_member on public.woe_events for select to authenticated using(woe.is_member(room_id));
alter publication supabase_realtime add table public.woe_events;
create function woe.bump(p_room uuid) returns void language sql set search_path='' as $$update public.woe_events set revision=revision+1 where room_id=p_room$$;
create function woe.require_member(p_room uuid) returns void language plpgsql set search_path='' as $$begin if not woe.is_member(p_room) then raise exception 'Not a room member'; end if; end$$;
create function woe.finish_due(p_room uuid) returns void language plpgsql set search_path='' as $$
declare r woe.rooms%rowtype;begin
select * into r from woe.rooms where id=p_room for update;
if r.phase='playing' and ((r.deadline is not null and clock_timestamp()>=r.deadline) or (select count(*) from woe.guesses where room_id=p_room and n=r.round_no)=(select count(*) from woe.members where room_id=p_room)) then
-- Only confirmed guesses trigger the early countdown. At expiry, score the last saved pin for every unconfirmed player.
insert into woe.guesses(room_id,n,uid,lat,lng,distance_m,score)
select p.room_id,p.n,p.uid,p.lat,p.lng,v.d,round(5000*exp(-v.d/(r.settings->>'scale')::float8))::int
from woe.pins p join woe.rounds t on t.room_id=p.room_id and t.n=p.n
cross join lateral (select 12742000*asin(sqrt(least(1.0,greatest(0.0,power(sin(radians(p.lat-t.lat)/2),2)+cos(radians(t.lat))*cos(radians(p.lat))*power(sin(radians(p.lng-t.lng)/2),2))))) as d) v
where p.room_id=p_room and p.n=r.round_no
on conflict(room_id,n,uid) do nothing;
update woe.rooms set phase='result',deadline=null where id=p_room;perform woe.bump(p_room);end if;end$$;
create function public.woe_save_pin(p_room uuid,p_round int,p_lat float8,p_lng float8) returns void language plpgsql security definer set search_path='' as $$
declare r woe.rooms%rowtype;begin
perform woe.require_member(p_room);
select * into r from woe.rooms where id=p_room for update;
if r.phase<>'playing' or r.round_no<>p_round or (r.deadline is not null and clock_timestamp()>=r.deadline) then raise exception 'Round closed';end if;
if p_lat is null or p_lng is null or not(p_lat between -90 and 90 and p_lng between -180 and 180) then raise exception 'Invalid coordinates';end if;
if exists(select 1 from woe.guesses where room_id=p_room and n=p_round and uid=auth.uid()) then raise exception 'Already confirmed';end if;
insert into woe.pins(room_id,n,uid,lat,lng) values(p_room,p_round,auth.uid(),p_lat,p_lng)
on conflict(room_id,n,uid) do update set lat=excluded.lat,lng=excluded.lng;
end$$;
revoke execute on function public.woe_save_pin(uuid,int,float8,float8) from public,anon;
grant execute on function public.woe_save_pin(uuid,int,float8,float8) to authenticated;
create function public.woe_create(p_name text,p_settings jsonb) returns uuid language plpgsql security definer set search_path='' as $$
declare rid uuid;c text;nr int;sec int;gr int;cap int;sc float8;code_start int:=floor(random()*900)::int;begin
if auth.uid() is null or p_name is null or char_length(trim(p_name)) not between 1 and 24 then raise exception 'Invalid identity or nickname';end if;
nr:=(p_settings->>'rounds')::int;sec:=(p_settings->>'seconds')::int;gr:=(p_settings->>'grace')::int;cap:=(p_settings->>'capacity')::int;sc:=(p_settings->>'scale')::float8;
if nr is null or nr not in(3,5,10,15,20) or sec is null or (sec<>0 and sec not between 30 and 600) or gr is null or gr not between 5 and 60 or cap is null or cap not between 2 and 10 or sc is null or sc not between 100 and 20000000 or coalesce(char_length(p_settings->>'region'),0) not between 1 and 120 or jsonb_typeof(p_settings->'area') is distinct from 'object' or octet_length((p_settings->'area')::text)>1000 then raise exception 'Invalid settings';end if;
for i in 0..899 loop c:=(100+((code_start+i)%900))::text;insert into woe.rooms(code,host,settings) values(c,auth.uid(),jsonb_build_object('rounds',nr,'seconds',sec,'grace',gr,'capacity',cap,'scale',sc,'region',p_settings->>'region','area',p_settings->'area')) on conflict(code) where phase <> 'finished' do nothing returning id into rid;exit when rid is not null;end loop;
if rid is null then raise exception 'All 3-digit room codes are in use';end if;
insert into woe.members(room_id,uid,nickname) values(rid,auth.uid(),trim(p_name));insert into public.woe_events(room_id) values(rid);return rid;end$$;
create function public.woe_join(p_code text,p_name text) returns uuid language plpgsql security definer set search_path='' as $$declare r woe.rooms%rowtype;begin
if auth.uid() is null or p_name is null or char_length(trim(p_name)) not between 1 and 24 then raise exception 'Invalid identity or nickname';end if;
select * into r from woe.rooms where code=upper(trim(p_code)) and phase <> 'finished' for update;if not found then raise exception 'Room not found';end if;
if exists(select 1 from woe.members where room_id=r.id and uid=auth.uid()) then return r.id;end if;
if r.phase<>'lobby' then raise exception 'Game already started';end if;if (select count(*) from woe.members where room_id=r.id)>=(r.settings->>'capacity')::int then raise exception 'Room full';end if;
insert into woe.members(room_id,uid,nickname) values(r.id,auth.uid(),trim(p_name));perform woe.bump(r.id);return r.id;end$$;
create function public.woe_leave_lobby(p_room uuid) returns void language plpgsql security definer set search_path='' as $$
declare r woe.rooms%rowtype; successor uuid;begin
perform woe.require_member(p_room);select * into r from woe.rooms where id=p_room for update;
if r.phase<>'lobby' then return;end if;
delete from woe.members where room_id=p_room and uid=auth.uid();
select uid into successor from woe.members where room_id=p_room order by joined_at,uid limit 1;
if successor is null then delete from woe.rooms where id=p_room;return;end if;
if r.host=auth.uid() then update woe.rooms set host=successor where id=p_room;end if;
perform woe.bump(p_room);end$$;
create function public.woe_start(p_room uuid,p_rounds jsonb) returns void language plpgsql security definer set search_path='' as $$declare r woe.rooms%rowtype;x jsonb;i int:=0;begin
perform woe.require_member(p_room);select * into r from woe.rooms where id=p_room for update;
if r.host<>auth.uid() or r.phase<>'lobby' then raise exception 'Host only / wrong phase';end if;if (select count(*) from woe.members where room_id=p_room)<2 then raise exception 'Need at least two players';end if;
if jsonb_typeof(p_rounds) is distinct from 'array' then raise exception 'Invalid rounds';end if;if jsonb_array_length(p_rounds)<>(r.settings->>'rounds')::int then raise exception 'Wrong round count';end if;
for x in select value from jsonb_array_elements(p_rounds) loop i:=i+1;if coalesce(x->>'provider','') not in('mapillary','karta') or coalesce(x->>'id','') !~ '^[0-9]{1,32}$' or ((x->>'provider')='karta' and coalesce(x->>'sequence','') !~ '^[0-9]{1,32}$') then raise exception 'Invalid image';end if;
insert into woe.rounds values(p_room,i,x->>'provider',x->>'id',x->>'sequence',(x->>'lat')::float8,(x->>'lng')::float8);end loop;
update woe.rooms set phase='playing',round_no=1,deadline=case when (settings->>'seconds')::int=0 then null else clock_timestamp()+make_interval(secs=>(settings->>'seconds')::int) end where id=p_room;perform woe.bump(p_room);end$$;
create function public.woe_guess(p_room uuid,p_round int,p_lat float8,p_lng float8) returns void language plpgsql security definer set search_path='' as $$declare r woe.rooms%rowtype;t woe.rounds%rowtype;d float8;s int;first_guess boolean;cutoff timestamptz;begin
perform woe.require_member(p_room);select * into r from woe.rooms where id=p_room for update;
if r.phase<>'playing' or r.round_no<>p_round or (r.deadline is not null and clock_timestamp()>=r.deadline) then raise exception 'Round closed';end if;
if p_lat is null or p_lng is null or not(p_lat between -90 and 90 and p_lng between -180 and 180) then raise exception 'Invalid coordinates';end if;
if exists(select 1 from woe.guesses where room_id=p_room and n=p_round and uid=auth.uid()) then return;end if;
select * into t from woe.rounds where room_id=p_room and n=p_round;
d:=12742000*asin(sqrt(least(1.0,greatest(0.0,power(sin(radians(p_lat-t.lat)/2),2)+cos(radians(t.lat))*cos(radians(p_lat))*power(sin(radians(p_lng-t.lng)/2),2)))));s:=round(5000*exp(-d/(r.settings->>'scale')::float8))::int;
first_guess:=not exists(select 1 from woe.guesses where room_id=p_room and n=p_round);insert into woe.guesses values(p_room,p_round,auth.uid(),p_lat,p_lng,d,s);
if first_guess then cutoff:=clock_timestamp()+make_interval(secs=>(r.settings->>'grace')::int);update woe.rooms set deadline=case when deadline is null then cutoff else least(deadline,cutoff) end where id=p_room;end if;
perform woe.finish_due(p_room);perform woe.bump(p_room);end$$;
create function public.woe_next(p_room uuid) returns void language plpgsql security definer set search_path='' as $$declare r woe.rooms%rowtype;begin
perform woe.require_member(p_room);select * into r from woe.rooms where id=p_room for update;if r.host<>auth.uid() or r.phase<>'result' then raise exception 'Host only / wrong phase';end if;
if r.round_no=(r.settings->>'rounds')::int then update woe.rooms set phase='finished' where id=p_room;else update woe.rooms set phase='playing',round_no=round_no+1,deadline=case when (settings->>'seconds')::int=0 then null else clock_timestamp()+make_interval(secs=>(settings->>'seconds')::int) end where id=p_room;end if;perform woe.bump(p_room);end$$;
create function public.woe_state(p_room uuid) returns jsonb language plpgsql security definer set search_path='' as $$declare r woe.rooms%rowtype;t woe.rounds%rowtype;players jsonb;results jsonb;image jsonb;begin
perform woe.require_member(p_room);perform woe.finish_due(p_room);select * into r from woe.rooms where id=p_room;
select coalesce(jsonb_agg(jsonb_build_object('uid',m.uid,'name',m.nickname,'answered',exists(select 1 from woe.guesses g where g.room_id=p_room and g.n=r.round_no and g.uid=m.uid),'total',coalesce((select sum(g.score) from woe.guesses g where g.room_id=p_room and g.uid=m.uid and (g.n<r.round_no or r.phase in('result','finished'))),0)) order by m.joined_at),'[]') into players from woe.members m where m.room_id=p_room;
if r.round_no>0 then select * into t from woe.rounds where room_id=p_room and n=r.round_no;image:=jsonb_build_object('provider',t.provider,'id',t.image_id,'sequence',t.sequence_id);
if r.phase in('result','finished') then image:=image||jsonb_build_object('lat',t.lat,'lng',t.lng);select coalesce(jsonb_agg(jsonb_build_object('uid',m.uid,'name',m.nickname,'score',coalesce(g.score,0),'distance',g.distance_m,'lat',g.lat,'lng',g.lng) order by coalesce(g.score,0) desc),'[]') into results from woe.members m left join woe.guesses g on g.room_id=m.room_id and g.uid=m.uid and g.n=r.round_no where m.room_id=p_room;end if;end if;
return jsonb_build_object('id',r.id,'code',r.code,'host',r.host,'settings',r.settings,'phase',r.phase,'round',r.round_no,'deadline',r.deadline,'now',clock_timestamp(),'players',players,'image',image,'results',results,'my_pin',case when r.phase='playing' then (select jsonb_build_object('lat',q.lat,'lng',q.lng) from (select g.lat,g.lng,0 as priority from woe.guesses g where g.room_id=p_room and g.n=r.round_no and g.uid=auth.uid() union all select p.lat,p.lng,1 from woe.pins p where p.room_id=p_room and p.n=r.round_no and p.uid=auth.uid()) q order by q.priority limit 1) else null end);end$$;
create function public.woe_history() returns jsonb language sql stable security definer set search_path='' as $$
select coalesce(jsonb_agg(z order by z->>'date' desc),'[]') from (select jsonb_build_object('date',r.created_at,'region',r.settings->>'region','score',coalesce((select sum(g.score) from woe.guesses g where g.room_id=r.id and g.uid=auth.uid()),0),'rank',1+(select count(*) from woe.members m where m.room_id=r.id and coalesce((select sum(g.score) from woe.guesses g where g.room_id=r.id and g.uid=m.uid),0)>coalesce((select sum(g.score) from woe.guesses g where g.room_id=r.id and g.uid=auth.uid()),0)),'players',(select count(*) from woe.members m where m.room_id=r.id)) z from woe.rooms r join woe.members m on m.room_id=r.id and m.uid=auth.uid() where r.phase='finished' and coalesce((auth.jwt()->>'is_anonymous')::boolean,true)=false order by r.created_at desc limit 50) h$$;
revoke execute on all functions in schema woe from public,anon,authenticated;grant execute on function woe.is_member(uuid) to authenticated;
revoke execute on function public.woe_create(text,jsonb),public.woe_join(text,text),public.woe_leave_lobby(uuid),public.woe_start(uuid,jsonb),public.woe_guess(uuid,int,float8,float8),public.woe_next(uuid),public.woe_state(uuid),public.woe_history() from public,anon;
grant execute on function public.woe_create(text,jsonb),public.woe_join(text,text),public.woe_leave_lobby(uuid),public.woe_start(uuid,jsonb),public.woe_guess(uuid,int,float8,float8),public.woe_next(uuid),public.woe_state(uuid),public.woe_history() to authenticated;
commit;
