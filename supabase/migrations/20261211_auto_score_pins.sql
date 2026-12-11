-- Save provisional pins; score them when time expires. No existing data is deleted.
begin;
create table if not exists woe.pins(
 room_id uuid not null,n int not null,uid uuid not null,
 lat float8 not null check(lat between -90 and 90),
 lng float8 not null check(lng between -180 and 180),
 primary key(room_id,n,uid),
 foreign key(room_id,n) references woe.rounds on delete cascade,
 foreign key(room_id,uid) references woe.members on delete cascade
);
alter table woe.pins enable row level security;
revoke all on woe.pins from public,anon,authenticated;
create or replace function woe.finish_due(p_room uuid) returns void language plpgsql set search_path='' as $$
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
create or replace function public.woe_save_pin(p_room uuid,p_round int,p_lat float8,p_lng float8) returns void language plpgsql security definer set search_path='' as $$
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
create or replace function public.woe_state(p_room uuid) returns jsonb language plpgsql security definer set search_path='' as $$declare r woe.rooms%rowtype;t woe.rounds%rowtype;players jsonb;results jsonb;image jsonb;begin
perform woe.require_member(p_room);perform woe.finish_due(p_room);select * into r from woe.rooms where id=p_room;
select coalesce(jsonb_agg(jsonb_build_object('uid',m.uid,'name',m.nickname,'answered',exists(select 1 from woe.guesses g where g.room_id=p_room and g.n=r.round_no and g.uid=m.uid),'total',coalesce((select sum(g.score) from woe.guesses g where g.room_id=p_room and g.uid=m.uid and (g.n<r.round_no or r.phase in('result','finished'))),0)) order by m.joined_at),'[]') into players from woe.members m where m.room_id=p_room;
if r.round_no>0 then select * into t from woe.rounds where room_id=p_room and n=r.round_no;image:=jsonb_build_object('provider',t.provider,'id',t.image_id,'sequence',t.sequence_id);
if r.phase in('result','finished') then image:=image||jsonb_build_object('lat',t.lat,'lng',t.lng);select coalesce(jsonb_agg(jsonb_build_object('uid',m.uid,'name',m.nickname,'score',coalesce(g.score,0),'distance',g.distance_m,'lat',g.lat,'lng',g.lng) order by coalesce(g.score,0) desc),'[]') into results from woe.members m left join woe.guesses g on g.room_id=m.room_id and g.uid=m.uid and g.n=r.round_no where m.room_id=p_room;end if;end if;
return jsonb_build_object('id',r.id,'code',r.code,'host',r.host,'settings',r.settings,'phase',r.phase,'round',r.round_no,'deadline',r.deadline,'now',clock_timestamp(),'players',players,'image',image,'results',results,'my_pin',case when r.phase='playing' then (select jsonb_build_object('lat',q.lat,'lng',q.lng) from (select g.lat,g.lng,0 as priority from woe.guesses g where g.room_id=p_room and g.n=r.round_no and g.uid=auth.uid() union all select p.lat,p.lng,1 from woe.pins p where p.room_id=p_room and p.n=r.round_no and p.uid=auth.uid()) q order by q.priority limit 1) else null end);end$$;
commit;
