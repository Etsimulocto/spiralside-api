-- Act IV: Round Table v0.2 human chat only. No reference to user_usage.
-- No client table access. Only the authenticated API service role may call rt_command.
begin;
create table public.rt_rooms (
 id uuid primary key default gen_random_uuid(), owner_id uuid not null references auth.users(id) on delete cascade,
 guest_id uuid references auth.users(id) on delete set null, guest_ever_joined boolean not null default false,
 owner_name text not null default 'Architect', guest_name text not null default 'Cat',
 invite_email text, invite_hash text, invite_until timestamptz,
 title text not null default 'Act IV: The Round Table', mode text not null default 'hangout', room_note text not null default '' check(length(room_note)<=2000),
 closed boolean not null default false, created_at timestamptz not null default now(),
 check (mode in ('hangout','brainstorm','story','adventure'))
);
create unique index rt_one_active_room on public.rt_rooms(owner_id) where not closed;
create unique index rt_invite_hash on public.rt_rooms(invite_hash) where invite_hash is not null;
create table public.rt_messages (
 id bigint generated always as identity primary key, room_id uuid not null references public.rt_rooms(id) on delete cascade,
 request_id uuid, sender_id uuid references auth.users(id) on delete set null,
 speaker text not null, kind text not null check(kind in ('human','crew','notice')), body text not null check(length(body) between 1 and 8000),
 created_at timestamptz not null default now(), unique(room_id,request_id)
);
create index rt_messages_room_id on public.rt_messages(room_id,id);
alter table public.rt_rooms enable row level security;
alter table public.rt_messages enable row level security;
revoke all on public.rt_rooms, public.rt_messages from public, anon, authenticated;
-- Return only shared room data; never owner/guest emails, IDs, invitation hashes, vaults or canon.
create function public.rt_command(p_actor uuid,p_op text,p_room uuid default null,p_data jsonb default '{}'::jsonb)
returns jsonb language plpgsql security definer set search_path=pg_catalog,public as $$
declare
 r public.rt_rooms%rowtype;
 req uuid; dest text; msg text; actor_name text; hist jsonb;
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
    where rr.invite_hash=p_data->>'invite_hash' and rr.invite_until>now() and rr.guest_id is null and not rr.guest_ever_joined and not rr.closed
    for update;
   if not found or r.owner_id=p_actor or not exists(select 1 from auth.users au where au.id=p_actor and au.email_confirmed_at is not null and lower(au.email)=r.invite_email) then
     raise exception 'RT_INVITE';
   end if;
   update public.rt_rooms set guest_id=p_actor,guest_ever_joined=true,invite_hash=null,invite_email=null,invite_until=null where id=r.id;
   return jsonb_build_object('id',r.id);
 end if;
 select * into r from public.rt_rooms where id=p_room and not closed and (owner_id=p_actor or guest_id=p_actor) for update;
 if not found then raise exception 'RT_NOT_FOUND'; end if;
 is_owner := r.owner_id=p_actor;
 actor_name := case when is_owner then r.owner_name else r.guest_name end;
 if p_op='snapshot' then
   select coalesce(jsonb_agg(to_jsonb(s) order by s.id),'[]'::jsonb) into hist from (
     select id,speaker,kind,body,created_at from public.rt_messages where room_id=r.id order by id desc limit 100
   ) s;
   return jsonb_build_object('id',r.id,'title',r.title,'mode',r.mode,'owner',is_owner,'owner_name',r.owner_name,
     'guest_name',r.guest_name,'room_note',r.room_note,'guest_joined',r.guest_id is not null,'invite_pending',r.invite_until>now(),
     'pending',false,
     'messages',hist);
 end if;
 if p_op in ('invite','revoke_invite','mode','close','note') and not is_owner then raise exception 'RT_FORBIDDEN'; end if;
 if p_op='invite' then
   if r.guest_ever_joined then raise exception 'RT_FULL'; end if;
   update public.rt_rooms set invite_email=lower(trim(p_data->>'email')),invite_hash=p_data->>'invite_hash',invite_until=now()+interval '24 hours' where id=r.id;
   return jsonb_build_object('ok',true);
 elsif p_op='revoke_invite' then
   update public.rt_rooms set invite_email=null,invite_hash=null,invite_until=null where id=r.id;
   return jsonb_build_object('ok',true);
 elsif p_op in ('close','leave') then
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
   if msg is null or length(msg)<1 or length(msg)>2000 or dest is distinct from 'none' or req is null then raise exception 'RT_BAD'; end if;
   if exists(select 1 from public.rt_messages where room_id=r.id and request_id=req) then return jsonb_build_object('duplicate',true); end if;
   insert into public.rt_messages(room_id,request_id,sender_id,speaker,kind,body) values(r.id,req,p_actor,actor_name,'human',msg);
   return jsonb_build_object('accepted',true,'ai',false);
 end if;
 raise exception 'RT_BAD';
end $$;
revoke all on function public.rt_command(uuid,text,uuid,jsonb) from public,anon,authenticated;
grant execute on function public.rt_command(uuid,text,uuid,jsonb) to service_role;
commit;
