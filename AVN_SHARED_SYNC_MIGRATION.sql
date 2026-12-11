-- AVN-SYSTEME-2026: safe shared synchronization migration
-- Run once in Supabase SQL Editor BEFORE deploying the updated index.html.
-- This migration does not delete, truncate, or rewrite existing school data.

create table if not exists public.avn_sync_events (
  id bigint generated always as identity primary key,
  project_id text not null,
  actor_id uuid not null,
  changed_keys text[] not null default '{}',
  created_at timestamptz not null default now()
);

revoke all on table public.avn_sync_events from anon, authenticated;

create or replace function public.avn_merge_array_by_id(
  p_base jsonb, p_local jsonb, p_remote jsonb
) returns jsonb
language plpgsql
immutable
set search_path = public, pg_temp
as $$
declare
  v_result jsonb := coalesce(p_remote, '[]'::jsonb);
  v_base_item jsonb;
  v_local_item jsonb;
  v_remote_item jsonb;
  v_id text;
begin
  if jsonb_typeof(coalesce(p_base,'[]'::jsonb)) <> 'array'
     or jsonb_typeof(coalesce(p_local,'[]'::jsonb)) <> 'array'
     or jsonb_typeof(coalesce(p_remote,'[]'::jsonb)) <> 'array' then
    raise exception 'AVN_SYNC_CONFLICT: collection pa gen fòma lis.';
  end if;

  for v_base_item in select value from jsonb_array_elements(coalesce(p_base,'[]'::jsonb)) loop
    v_id := v_base_item->>'id';
    if v_id is null or v_id = '' then
      raise exception 'AVN_SYNC_CONFLICT: yon dosye nan lis la pa gen ID estab.';
    end if;
    select value into v_local_item from jsonb_array_elements(coalesce(p_local,'[]'::jsonb)) where value->>'id'=v_id limit 1;
    if not found then v_local_item := null; end if;
    select value into v_remote_item from jsonb_array_elements(coalesce(p_remote,'[]'::jsonb)) where value->>'id'=v_id limit 1;
    if not found then v_remote_item := null; end if;

    if v_local_item is distinct from v_base_item then
      if v_remote_item is distinct from v_base_item and v_remote_item is distinct from v_local_item then
        raise exception 'AVN_SYNC_CONFLICT: menm dosye a modifye sou plizyè aparèy (ID=%).', v_id;
      end if;
      select coalesce(jsonb_agg(value),'[]'::jsonb) into v_result
      from jsonb_array_elements(v_result) where value->>'id' is distinct from v_id;
      if v_local_item is not null then v_result := v_result || jsonb_build_array(v_local_item); end if;
    end if;
  end loop;

  for v_local_item in select value from jsonb_array_elements(coalesce(p_local,'[]'::jsonb)) loop
    v_id := v_local_item->>'id';
    if v_id is null or v_id = '' then
      raise exception 'AVN_SYNC_CONFLICT: nouvo dosye a pa gen ID estab.';
    end if;
    if not exists (select 1 from jsonb_array_elements(coalesce(p_base,'[]'::jsonb)) b where b->>'id'=v_id) then
      select value into v_remote_item from jsonb_array_elements(v_result) where value->>'id'=v_id limit 1;
      if not found then v_result := v_result || jsonb_build_array(v_local_item);
      elsif v_remote_item is distinct from v_local_item then
        raise exception 'AVN_SYNC_CONFLICT: ID dosye an deja itilize (ID=%).', v_id;
      end if;
    end if;
  end loop;
  return v_result;
end;
$$;

revoke all on function public.avn_merge_array_by_id(jsonb,jsonb,jsonb) from public, anon, authenticated;

create or replace function public.avn_sync_merge(
  p_project_id text,
  p_school_id uuid,
  p_base jsonb,
  p_local jsonb
) returns jsonb
language plpgsql
security definer
set search_path = public, auth, pg_temp
as $$
declare
  v_actor uuid := auth.uid();
  v_remote jsonb;
  v_merged jsonb;
  v_key text;
  v_base jsonb;
  v_local jsonb;
  v_remote_value jsonb;
  v_changed text[] := array[]::text[];
  v_stamp timestamptz;
begin
  if v_actor is null then raise exception 'AVN_SYNC_AUTH: koneksyon obligatwa.'; end if;
  if p_project_id <> 'avn-school' or p_school_id <> '40fda0a5-d018-4459-a008-402e1d0987cf' then
    raise exception 'AVN_SYNC_SCOPE: pwojè/lekòl AVN pa koresponn.';
  end if;
  if not exists (
    select 1 from public.school_members sm
    join public.avn_user_profiles up on up.id=sm.user_id
    where sm.school_id=p_school_id and sm.user_id=v_actor
      and sm.active is true and up.active is true and sm.role=up.role
  ) then raise exception 'AVN_SYNC_AUTH: kont lan pa yon manm AVN aktif.'; end if;
  if p_local is null or jsonb_typeof(p_local) <> 'object' then
    raise exception 'AVN_SYNC_INPUT: baz done lokal la pa valab.';
  end if;

  -- Serialize even the first insert, then lock the one shared state row.
  perform pg_advisory_xact_lock(hashtext(p_project_id));
  select payload, updated_at into v_remote, v_stamp
  from public.avn_app_state where project_id=p_project_id for update;

  if not found then
    if p_base is not null then raise exception 'AVN_SYNC_CONFLICT: Cloud te reset oswa pa jwenn baz done a.'; end if;
    v_merged := p_local;
    v_stamp := clock_timestamp();
    insert into public.avn_app_state(project_id,payload,updated_at)
      values(p_project_id,v_merged,v_stamp);
    v_changed := array['INITIAL_IMPORT'];
  else
    if p_base is null or jsonb_typeof(p_base) <> 'object' then
      raise exception 'AVN_SYNC_CONFLICT: aparèy sa a poko gen baz konparezon Cloud.';
    end if;
    v_merged := coalesce(v_remote,'{}'::jsonb);
    for v_key in
      select key from (
        select jsonb_object_keys(coalesce(p_base,'{}'::jsonb)) as key
        union select jsonb_object_keys(coalesce(p_local,'{}'::jsonb))
        union select jsonb_object_keys(coalesce(v_remote,'{}'::jsonb))
      ) keys_union
    loop
      v_base := case when p_base ? v_key then p_base->v_key else 'null'::jsonb end;
      v_local := case when p_local ? v_key then p_local->v_key else 'null'::jsonb end;
      -- normalize() adds default fields locally; an absent field in an older
      -- Cloud snapshot is therefore treated as unchanged from this device's base.
      v_remote_value := case when v_remote ? v_key then v_remote->v_key else v_base end;
      if v_local is not distinct from v_base then continue; end if;
      if v_remote_value is not distinct from v_base then
        if p_local ? v_key then v_merged := jsonb_set(v_merged,array[v_key],v_local,true);
        else v_merged := v_merged - v_key; end if;
      elsif v_remote_value is not distinct from v_local then
        continue;
      elsif jsonb_typeof(v_base)='array' and jsonb_typeof(v_local)='array' and jsonb_typeof(v_remote_value)='array' then
        v_merged := jsonb_set(v_merged,array[v_key],public.avn_merge_array_by_id(v_base,v_local,v_remote_value),true);
      else
        raise exception 'AVN_SYNC_CONFLICT: menm seksyon done a modifye sou plizyè aparèy (seksyon=%).',v_key;
      end if;
      v_changed := array_append(v_changed,v_key);
    end loop;
    if cardinality(v_changed)>0 then
      v_stamp := clock_timestamp();
      update public.avn_app_state set payload=v_merged,updated_at=v_stamp where project_id=p_project_id;
    end if;
  end if;

  -- Avoid creating an audit row on every 20-second poll when nothing changed.
  if cardinality(v_changed) > 0 then
    insert into public.avn_sync_events(project_id,actor_id,changed_keys)
      values(p_project_id,v_actor,v_changed);
  end if;
  return jsonb_build_object('ok',true,'payload',v_merged,'updated_at',v_stamp,'changed_keys',to_jsonb(v_changed));
end;
$$;

revoke all on function public.avn_sync_merge(text,uuid,jsonb,jsonb) from public, anon;
grant execute on function public.avn_sync_merge(text,uuid,jsonb,jsonb) to authenticated;
