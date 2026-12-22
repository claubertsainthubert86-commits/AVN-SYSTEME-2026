-- AVN-SYSTEME-2026 V65 — field-level three-way merge for shared records.
-- Run once in Supabase SQL Editor BEFORE deploying V65.
-- No table is truncated and no existing school data is deleted.

create or replace function public.avn_merge_object_fields(
  p_base jsonb, p_local jsonb, p_remote jsonb
) returns jsonb
language plpgsql immutable set search_path=public,pg_temp
as $$
declare
  v_result jsonb := coalesce(p_remote,'{}'::jsonb);
  v_key text;
  b_has boolean; l_has boolean; r_has boolean;
  b_val jsonb; l_val jsonb; r_val jsonb;
begin
  if jsonb_typeof(coalesce(p_base,'{}'::jsonb)) <> 'object'
     or jsonb_typeof(coalesce(p_local,'{}'::jsonb)) <> 'object'
     or jsonb_typeof(coalesce(p_remote,'{}'::jsonb)) <> 'object' then
    raise exception 'AVN_SYNC_CONFLICT: dosye a pa yon objè.';
  end if;
  for v_key in
    select key from (
      select jsonb_object_keys(coalesce(p_base,'{}'::jsonb)) key
      union select jsonb_object_keys(coalesce(p_local,'{}'::jsonb))
      union select jsonb_object_keys(coalesce(p_remote,'{}'::jsonb))
    ) all_keys
  loop
    b_has := p_base ? v_key; l_has := p_local ? v_key; r_has := p_remote ? v_key;
    b_val := p_base->v_key; l_val := p_local->v_key; r_val := p_remote->v_key;
    -- Lokal pa chanje jaden an: kenbe valè Cloud la.
    if l_has=b_has and l_val is not distinct from b_val then continue; end if;
    -- Cloud pa chanje jaden an: pran nouvo valè lokal la.
    if r_has=b_has and r_val is not distinct from b_val then
      if l_has then v_result:=jsonb_set(v_result,array[v_key],l_val,true);
      else v_result:=v_result-v_key; end if;
      continue;
    end if;
    -- Toude aparèy yo rive sou menm valè a.
    if l_has=r_has and l_val is not distinct from r_val then continue; end if;
    raise exception 'AVN_SYNC_CONFLICT: menm jaden dosye a modifye diferan sou plizyè aparèy (jaden=%).',v_key;
  end loop;
  return v_result;
end;
$$;

create or replace function public.avn_merge_array_by_id(
  p_base jsonb, p_local jsonb, p_remote jsonb
) returns jsonb
language plpgsql immutable set search_path=public,pg_temp
as $$
declare
  v_result jsonb := coalesce(p_remote,'[]'::jsonb);
  v_base_item jsonb; v_local_item jsonb; v_remote_item jsonb;
  v_id text; v_local_found boolean; v_remote_found boolean;
begin
  if jsonb_typeof(coalesce(p_base,'[]'::jsonb)) <> 'array'
     or jsonb_typeof(coalesce(p_local,'[]'::jsonb)) <> 'array'
     or jsonb_typeof(coalesce(p_remote,'[]'::jsonb)) <> 'array' then
    raise exception 'AVN_SYNC_CONFLICT: collection pa gen fòma lis.';
  end if;
  for v_base_item in select value from jsonb_array_elements(coalesce(p_base,'[]'::jsonb)) loop
    v_id := v_base_item->>'id';
    if v_id is null or v_id='' then raise exception 'AVN_SYNC_CONFLICT: dosye baz la pa gen ID estab.'; end if;
    select value into v_local_item from jsonb_array_elements(coalesce(p_local,'[]'::jsonb)) where value->>'id'=v_id limit 1;
    v_local_found := found;
    select value into v_remote_item from jsonb_array_elements(coalesce(p_remote,'[]'::jsonb)) where value->>'id'=v_id limit 1;
    v_remote_found := found;
    if v_local_found and v_local_item is distinct from v_base_item then
      if not v_remote_found then raise exception 'AVN_SYNC_CONFLICT: dosye a efase sou Cloud pandan li modifye lokalman (ID=%).',v_id; end if;
      if v_remote_item is distinct from v_base_item and v_remote_item is distinct from v_local_item then
        if jsonb_typeof(v_base_item)='object' and jsonb_typeof(v_local_item)='object' and jsonb_typeof(v_remote_item)='object' then
          v_result := (select coalesce(jsonb_agg(case when value->>'id'=v_id then public.avn_merge_object_fields(v_base_item,v_local_item,v_remote_item) else value end),'[]'::jsonb) from jsonb_array_elements(v_result));
        else raise exception 'AVN_SYNC_CONFLICT: menm dosye a modifye sou plizyè aparèy (ID=%).',v_id;
        end if;
      else
        select coalesce(jsonb_agg(value),'[]'::jsonb) into v_result from jsonb_array_elements(v_result) where value->>'id' is distinct from v_id;
        v_result := v_result || jsonb_build_array(v_local_item);
      end if;
    elsif not v_local_found and v_remote_found and v_remote_item is distinct from v_base_item then
      raise exception 'AVN_SYNC_CONFLICT: dosye a modifye sou Cloud pandan li efase lokalman (ID=%).',v_id;
    elsif not v_local_found and v_remote_found then
      select coalesce(jsonb_agg(value),'[]'::jsonb) into v_result from jsonb_array_elements(v_result) where value->>'id' is distinct from v_id;
    end if;
  end loop;
  for v_local_item in select value from jsonb_array_elements(coalesce(p_local,'[]'::jsonb)) loop
    v_id := v_local_item->>'id';
    if v_id is null or v_id='' then raise exception 'AVN_SYNC_CONFLICT: nouvo dosye a pa gen ID estab.'; end if;
    if not exists(select 1 from jsonb_array_elements(coalesce(p_base,'[]'::jsonb)) b where b->>'id'=v_id) then
      select value into v_remote_item from jsonb_array_elements(v_result) where value->>'id'=v_id limit 1;
      if not found then v_result:=v_result||jsonb_build_array(v_local_item);
      elsif v_remote_item is distinct from v_local_item then raise exception 'AVN_SYNC_CONFLICT: ID dosye an deja itilize (ID=%).',v_id;
      end if;
    end if;
  end loop;
  return v_result;
end;
$$;

revoke all on function public.avn_merge_object_fields(jsonb,jsonb,jsonb) from public,anon,authenticated;
revoke all on function public.avn_merge_array_by_id(jsonb,jsonb,jsonb) from public,anon,authenticated;
-- avn_sync_merge remains the same RPC with its existing authenticated grant.
