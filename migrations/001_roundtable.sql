-- Act IV: Round Table v0.1. Run in a staging Supabase project first.
-- No client table access. Only the authenticated API service role may call rt_command.
begin;
create table if not exists public.rt_rooms (
 id uuid primary key default gen_random_uuid(), owner_id uuid not null references auth.users(id) on delete cascade,
 guest_id uuid references auth.users(id) on delete set null,
 owner_name text not null default 'Architect', guest_name text not null default 'Cat',
 invite_email text, invite_hash text, invite_until timestamptz,
 title text not null default 'Act IV: The Round Table', mode text not null default 'hangout', room_note text not null default '' check(length(room_note)<=2000),
 closed boolean not null default false, created_at timestamptz not null default now(),
 check (mode in ('hangout','brainstorm','story','adventure'))
);
create unique index if not exists rt_one_active_room on public.rt_rooms(owner_id) where not closed;
create unique index if not exists rt_invite_hash on public.rt_rooms(invite_hash) where invite_hash is not null;
create table if not exists public.rt_messages (
 id bigint generated always as identity primary key, room_id uuid not null references public.rt_rooms(id) on delete cascade,
 request_id uuid, sender_id uuid references auth.users(id) on delete set null,
 speaker text not null, kind text not null check(kind in ('human','crew','notice')), body text not null check(length(body) between 1 and 8000),
 created_at timestamptz not null default now(), unique(room_id,request_id)
);
create index if not exists rt_messages_room_id on public.rt_messages(room_id,id);
create table if not exists public.rt_turns (
 id uuid primary key, room_id uuid not null references public.rt_rooms(id) on delete cascade,
 actor_id uuid not null references auth.users(id) on delete cascade,
 target text not null, state text not null check(state in ('pending','done','failed')),
 started_at timestamptz not null default now(), paid boolean not null, charge numeric not null,
 usage_day date not null
);
create unique index if not exists rt_one_pending on public.rt_turns(room_id) where state='pending';
create index if not exists rt_turns_room_day on public.rt_turns(room_id,started_at);
alter table public.rt_rooms enable row level security;
alter table public.rt_messages enable row level security;
alter table public.rt_turns enable row level security;
revoke all on public.rt_rooms, public.rt_messages, public.rt_turns from public, anon, authenticated;
-- Return only shared room data; never owner/guest emails, IDs, invitation hashes, vaults or canon.
create or replace function public.rt_command(p_actor uuid,p_op text,p_room uuid default null,p_data jsonb default '{}'::jsonb)
returns jsonb language plpgsql security definer set search_path=pg_catalog,public as $$
declare
 r public.rt_rooms%rowtype; t public.rt_turns%rowtype; u public.user_usage%rowtype;
 req uuid; dest text; msg text; actor_name text; hist jsonb; today_utc date := (now() at time zone 'utc')::date;
 cost numeric := 17.55; -- same Luna estimate as the existing site (500 input, 200 output, 1.17 margin)
 is_owner boolean;
begin
 if p_actor is null then raise exception 'RT_UNAUTH'; end if;
 if p_op='list' then
   select coalesce(jsonb_agg(jsonb_build_object('id',id,'title',title,'mode',mode,'owner',owner_id=p_actor,'guest_joined',guest_id is not null) order by created_at desc),'[]'::jsonb)
   into hist from public.rt_rooms where not closed and (owner_id=p_actor or guest_id=p_actor);
   return hist;
 end if;
 if p_op='create' then
   insert into public.rt_rooms(owner_id,owner_name,guest_name)
   values(p_actor,left(coalesce(nullif(trim(p_data->>'owner_name'),''),'Architect'),40),left(coalesce(nullif(trim(p_data->>'guest_name'),''),'Cat'),40))
   on conflict(owner_id) where not closed do nothing returning * into r;
   if not found then raise exception 'RT_EXISTS'; end if;
   return jsonb_build_object('id',r.id);
 end if;
 if p_op='join' then
   select rr.* into r from public.rt_rooms rr
    where rr.invite_hash=p_data->>'invite_hash' and rr.invite_until>now() and rr.guest_id is null and not rr.closed
    for update;
   if not found or r.owner_id=p_actor or not exists(select 1 from auth.users au where au.id=p_actor and au.email_confirmed_at is not null and lower(au.email)=r.invite_email) then
     raise exception 'RT_INVITE';
   end if;
   update public.rt_rooms set guest_id=p_actor,invite_hash=null,invite_email=null,invite_until=null where id=r.id;
   return jsonb_build_object('id',r.id);
 end if;
 select * into r from public.rt_rooms where id=p_room and not closed and (owner_id=p_actor or guest_id=p_actor) for update;
 if not found then raise exception 'RT_NOT_FOUND'; end if;
 is_owner := r.owner_id=p_actor;
 actor_name := case when is_owner then r.owner_name else r.guest_name end;
 if p_op in ('send','close','leave') then
     -- Expired calls are failed visibly and not blindly retried. Refund a reservation with no delivered response.
     for t in select * from public.rt_turns where room_id=r.id and state='pending' and started_at<=now()-interval '120 seconds' for update loop
       update public.user_usage set credits=credits+case when t.paid then t.charge else 0 end,
         free_messages_today=case when not t.paid and last_reset_date::text=t.usage_day::text then greatest(0,free_messages_today-1) else free_messages_today end
       where user_id=t.actor_id;
       update public.rt_turns set state='failed' where id=t.id;
       insert into public.rt_messages(room_id,speaker,kind,body) values(r.id,'Round Table','notice','A crew reply timed out. Its reservation was returned; ask again if needed.');
     end loop;
 end if;
 if p_op='snapshot' then
   select coalesce(jsonb_agg(to_jsonb(s) order by s.id),'[]'::jsonb) into hist from (
     select id,speaker,kind,body,created_at from public.rt_messages where room_id=r.id order by id desc limit 100
   ) s;
   return jsonb_build_object('id',r.id,'title',r.title,'mode',r.mode,'owner',is_owner,'owner_name',r.owner_name,
     'guest_name',r.guest_name,'room_note',r.room_note,'guest_joined',r.guest_id is not null,'invite_pending',r.invite_until>now(),
     'pending',exists(select 1 from public.rt_turns where room_id=r.id and state='pending' and started_at>now()-interval '120 seconds'),
     'messages',hist);
 end if;
 if p_op in ('invite','revoke_invite','mode','close','note') and not is_owner then raise exception 'RT_FORBIDDEN'; end if;
 if p_op='invite' then
   if r.guest_id is not null then raise exception 'RT_FULL'; end if;
   update public.rt_rooms set invite_email=lower(trim(p_data->>'email')),invite_hash=p_data->>'invite_hash',invite_until=now()+interval '24 hours' where id=r.id;
   return jsonb_build_object('ok',true);
 elsif p_op='revoke_invite' then
   update public.rt_rooms set invite_email=null,invite_hash=null,invite_until=null where id=r.id;
   return jsonb_build_object('ok',true);
 elsif p_op in ('close','leave') then
   if exists(select 1 from public.rt_turns where room_id=r.id and state='pending') then raise exception 'RT_BUSY'; end if;
   -- Close rather than recycle a room: a later guest must never inherit its private transcript.
   update public.rt_rooms set closed=true,invite_email=null,invite_hash=null,invite_until=null where id=r.id;
   return jsonb_build_object('ok',true);
 elsif p_op='note' then
   update public.rt_rooms set room_note=coalesce(p_data->>'note','') where id=r.id;
   return jsonb_build_object('ok',true);
 elsif p_op='mode' then
   update public.rt_rooms set mode=p_data->>'mode' where id=r.id;
   return jsonb_build_object('ok',true);
 elsif p_op='send' then
   req := (p_data->>'request_id')::uuid; dest := p_data->>'target'; msg := trim(p_data->>'body');
   if msg is null or length(msg)<1 or length(msg)>2000 or dest not in ('none','sky','cold','monday','grit','adytum','roundtable') or req is null then raise exception 'RT_BAD'; end if;
   if exists(select 1 from public.rt_messages where room_id=r.id and request_id=req) then return jsonb_build_object('duplicate',true); end if;
   if dest<>'none' then
     if exists(select 1 from public.rt_turns where room_id=r.id and state='pending') then raise exception 'RT_BUSY'; end if;
     if (select count(*) from public.rt_turns where room_id=r.id and started_at>=(today_utc::timestamp at time zone 'utc'))>=10 then raise exception 'RT_DAILY'; end if;
     insert into public.user_usage(user_id,credits,total_messages,is_paid,free_messages_today,last_reset_date) values(p_actor,0,0,false,0,today_utc) on conflict(user_id) do nothing;
     select * into u from public.user_usage where user_id=p_actor for update;
     if u.last_reset_date::text is distinct from today_utc::text then
       update public.user_usage set free_messages_today=0,last_reset_date=today_utc where user_id=p_actor;
       u.free_messages_today:=0;
     end if;
     if u.is_paid then
       if coalesce(u.credits,0)<cost then raise exception 'RT_CREDITS'; end if;
       update public.user_usage set credits=credits-cost where user_id=p_actor;
     else
       if coalesce(u.free_messages_today,0)>=10 then raise exception 'RT_DAILY'; end if;
       update public.user_usage set free_messages_today=coalesce(free_messages_today,0)+1 where user_id=p_actor;
     end if;
     insert into public.rt_turns(id,room_id,actor_id,target,state,paid,charge,usage_day)
       values(req,r.id,p_actor,dest,'pending',coalesce(u.is_paid,false),cost,today_utc);
   end if;
   insert into public.rt_messages(room_id,request_id,sender_id,speaker,kind,body) values(r.id,req,p_actor,actor_name,'human',msg);
   if dest='none' then return jsonb_build_object('accepted',true,'ai',false); end if;
   select coalesce(jsonb_agg(to_jsonb(s) order by s.id),'[]'::jsonb) into hist from (
     select id,speaker,kind,left(body,2000) as body from public.rt_messages where room_id=r.id and kind<>'notice' order by id desc limit 16
   ) s;
   return jsonb_build_object('accepted',true,'ai',true,'turn_id',req,'target',dest,'mode',r.mode,'room_note',r.room_note,'history',hist);
 elsif p_op='finish' then
   req := (p_data->>'turn_id')::uuid;
   select * into t from public.rt_turns where id=req and room_id=r.id and actor_id=p_actor for update;
   if not found or t.state<>'pending' then return jsonb_build_object('accepted',false); end if;
   if p_data->>'ok'='true' and t.started_at>now()-interval '120 seconds' and length(trim(p_data->>'body')) between 1 and 8000 then
     update public.rt_turns set state='done' where id=t.id;
     update public.user_usage set total_messages=coalesce(total_messages,0)+1 where user_id=p_actor;
     insert into public.rt_messages(room_id,speaker,kind,body) values(r.id,case t.target when 'roundtable' then 'Round Table' when 'grit' then 'G.R.I.T.' else initcap(t.target) end,'crew',trim(p_data->>'body'));
   else
     update public.rt_turns set state='failed' where id=t.id;
     update public.user_usage set credits=credits+case when t.paid then t.charge else 0 end,
       free_messages_today=case when not t.paid and last_reset_date::text=t.usage_day::text then greatest(0,free_messages_today-1) else free_messages_today end
     where user_id=p_actor;
     insert into public.rt_messages(room_id,speaker,kind,body) values(r.id,'Round Table','notice','The crew could not reply. Your reservation was returned. Try again when ready.');
   end if;
   return jsonb_build_object('accepted',true);
 end if;
 raise exception 'RT_BAD';
end $$;
revoke all on function public.rt_command(uuid,text,uuid,jsonb) from public,anon,authenticated;
grant execute on function public.rt_command(uuid,text,uuid,jsonb) to service_role;
commit;
