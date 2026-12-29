-- ACT IV crew beta: one provider attempt per explicit request, ten per host UTC day.
-- Does not access or change legacy usage, credits, vaults, notes or human-only messages.
begin;
create table public.rt_ai_daily (
 owner_id uuid not null references auth.users(id) on delete cascade,
 day date not null,
 attempts integer not null default 0 check(attempts between 0 and 10),
 primary key(owner_id,day)
);
create table public.rt_ai_turns (
 id uuid primary key,
 room_id uuid not null references public.rt_rooms(id) on delete cascade,
 actor_id uuid not null references auth.users(id) on delete cascade,
 target text not null,
 state text not null check(state in ('pending','done','failed')),
 started_at timestamptz not null default now(),
 human_message_id bigint not null references public.rt_messages(id) on delete cascade,
 reply_message_id bigint references public.rt_messages(id) on delete set null
);
create unique index rt_ai_one_pending on public.rt_ai_turns(room_id) where state='pending';
create index rt_ai_turns_room_recent on public.rt_ai_turns(room_id,started_at desc);
alter table public.rt_ai_daily enable row level security;
alter table public.rt_ai_turns enable row level security;
revoke all on public.rt_ai_daily, public.rt_ai_turns from public,anon,authenticated;
create function public.rt_ai_command(p_actor uuid,p_op text,p_room uuid,p_data jsonb default '{}'::jsonb)
returns jsonb language plpgsql security definer set search_path=pg_catalog,public as $$
declare
 r public.rt_rooms%rowtype; t public.rt_ai_turns%rowtype; req uuid;
 dest text; msg text; speaker_name text; mid bigint; rid bigint; consumed int;
 today_utc date := (now() at time zone 'utc')::date; hist jsonb;
begin
 if p_actor is null then raise exception 'RT_UNAUTH'; end if;
 -- Same lock as the human RPC, so closing the room or sending a message is serialized.
 select * into r from public.rt_rooms where id=p_room and (owner_id=p_actor or guest_id=p_actor) for update;
 if not found then raise exception 'RT_NOT_FOUND'; end if;
 if not coalesce((p_data->'approved_hosts') ? r.owner_id::text,false) then raise exception 'RT_FORBIDDEN'; end if;
 if r.closed and p_op<>'finish' then raise exception 'RT_NOT_FOUND'; end if;
 if p_op='status' then
   select attempts into consumed from public.rt_ai_daily where owner_id=r.owner_id and day=today_utc;
   return jsonb_build_object('ai_remaining',10-coalesce(consumed,0),'pending',exists(select 1 from public.rt_ai_turns where room_id=r.id and state='pending' and started_at>now()-interval '120 seconds'));
 end if;
 req := (p_data->>'request_id')::uuid;
 if req is null then raise exception 'RT_BAD'; end if;
 if p_op='reserve' then
   dest:=p_data->>'target'; msg:=trim(p_data->>'body');
   if msg is null or length(msg) not between 1 and 2000 or dest is null or dest not in
   ('sky','cold','monday','grit','adytum','roundtable','aurelion','thessa','velix','marrowine','solarion','virex','lexum','nyx','orion','doran','kairos','eidol') then raise exception 'RT_BAD'; end if;
   if coalesce(p_data->>'consent','false')<>'true' then raise exception 'RT_CONSENT'; end if;
   if exists(select 1 from public.rt_messages where room_id=r.id and request_id=req) then return jsonb_build_object('duplicate',true); end if;
   -- A stale provider attempt is counted (not retried or refunded), preventing runaway spend.
   update public.rt_ai_turns set state='failed' where room_id=r.id and state='pending' and started_at<=now()-interval '120 seconds';
   if exists(select 1 from public.rt_ai_turns where room_id=r.id and state='pending') then raise exception 'RT_BUSY'; end if;
   insert into public.rt_ai_daily(owner_id,day,attempts) values(r.owner_id,today_utc,1)
   on conflict(owner_id,day) do update set attempts=public.rt_ai_daily.attempts+1 where public.rt_ai_daily.attempts<10
   returning attempts into consumed;
   if not found then raise exception 'RT_DAILY'; end if;
   speaker_name:=case when r.owner_id=p_actor then r.owner_name else r.guest_name end;
   insert into public.rt_messages(room_id,request_id,sender_id,speaker,kind,body)
     values(r.id,req,p_actor,speaker_name,'human',msg) returning id into mid;
   insert into public.rt_ai_turns(id,room_id,actor_id,target,state,human_message_id) values(req,r.id,p_actor,dest,'pending',mid);
   -- Only explicitly summoned previous turns. Never select human-only rows or room notes.
   select coalesce(jsonb_agg(to_jsonb(h) order by h.started_at),'[]'::jsonb) into hist
     from (select a.started_at,a.target,left(m.body,700) as summon,left(coalesce(reply.body,''),700) as response
       from public.rt_ai_turns a join public.rt_messages m on m.id=a.human_message_id and m.room_id=r.id
       left join public.rt_messages reply on reply.id=a.reply_message_id and reply.room_id=r.id
       where a.room_id=r.id and a.state='done' and a.id<>req order by a.started_at desc limit 4) h;
   return jsonb_build_object('reserved',true,'target',dest,'mode',r.mode,'history',hist,'latest',msg,'ai_remaining',10-consumed);
 elsif p_op='finish' then
   select * into t from public.rt_ai_turns where id=req and room_id=r.id and actor_id=p_actor for update;
   if not found or t.state<>'pending' then return jsonb_build_object('accepted',false); end if;
   msg:=trim(p_data->>'body');
   if not r.closed and t.started_at>now()-interval '120 seconds' and p_data->>'ok'='true' and length(msg) between 1 and 4000 then
     speaker_name:=case t.target when 'roundtable' then 'Round Table' when 'grit' then 'G.R.I.T.' when 'aurelion' then 'Aurelion Vark' when 'thessa' then 'Thessa Vale' when 'velix' then 'Velix Twinthread' when 'marrowine' then 'Marrowine Keth' when 'solarion' then 'Solarion Rex' when 'virex' then 'Virex Null' when 'lexum' then 'Lexum Vire' when 'nyx' then 'Nyx Veil' when 'orion' then 'Orion Vanth' when 'doran' then 'Doran Krael' when 'kairos' then 'Kairos Vant' when 'eidol' then 'Eidol Maris' else initcap(t.target) end;
     insert into public.rt_messages(room_id,speaker,kind,body) values(r.id,speaker_name,'crew',msg) returning id into rid;
     update public.rt_ai_turns set state='done',reply_message_id=rid where id=t.id;
     return jsonb_build_object('accepted',true,'ai',true);
   else
     update public.rt_ai_turns set state='failed' where id=t.id;
     if not r.closed then insert into public.rt_messages(room_id,speaker,kind,body) values(r.id,'Round Table','notice','The crew reply was unavailable. This beta attempt was counted; no automatic retry.'); end if;
     return jsonb_build_object('accepted',true,'ai',false,'reply_failed',true);
   end if;
 end if;
 raise exception 'RT_BAD';
end $$;
revoke all on function public.rt_ai_command(uuid,text,uuid,jsonb) from public,anon,authenticated;
grant execute on function public.rt_ai_command(uuid,text,uuid,jsonb) to service_role;
commit;
