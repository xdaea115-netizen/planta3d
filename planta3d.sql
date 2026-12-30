-- Planta 3D: guardado compartido. Se ejecuta una vez en Supabase (SQL Editor).
-- Nadie lee ni escribe las tablas directamente: solo por las dos funciones, y solo con la clave del link del equipo.
create table if not exists public.planta3d_salas(sala text primary key check(length(sala) between 20 and 64), creada timestamptz not null default now());
create table if not exists public.planta3d_estado(
  sala text not null references public.planta3d_salas(sala) on delete cascade,
  clave text not null, valor jsonb not null, actualizado timestamptz not null default now(), primary key(sala,clave));
alter table public.planta3d_salas enable row level security;
alter table public.planta3d_estado enable row level security;
revoke all on public.planta3d_salas, public.planta3d_estado from public, anon, authenticated;

create or replace function public.planta3d_leer(p_sala text) returns jsonb
language plpgsql stable security definer set search_path='' as $$
begin
  if not exists(select 1 from public.planta3d_salas where sala=p_sala) then raise exception 'sala desconocida' using errcode='P0002'; end if;
  return coalesce((select jsonb_object_agg(clave,valor) from public.planta3d_estado where sala=p_sala),'{}'::jsonb);
end $$;

create or replace function public.planta3d_guardar(p_sala text, p_cambios jsonb) returns void
language plpgsql security definer set search_path='' as $$
begin
  -- el bloqueo pone en fila los guardados: así todos reciben los cambios en el mismo orden
  perform 1 from public.planta3d_salas where sala=p_sala for update;
  if not found then raise exception 'sala desconocida' using errcode='P0002'; end if;
  if jsonb_typeof(p_cambios) is distinct from 'object' or octet_length(p_cambios::text)>200000 then raise exception 'cambios no válidos'; end if;
  if exists(select 1 from jsonb_each(p_cambios) e where e.key !~ '^(z|listo|[pnckb]/i[0-9]{1,9})$' or jsonb_typeof(e.value) not in('string','number','null') or (e.key<>'z' and octet_length(e.value::text)>120))
    then raise exception 'cambios no válidos'; end if;
  delete from public.planta3d_estado d using jsonb_each(p_cambios) e where d.sala=p_sala and d.clave=e.key and jsonb_typeof(e.value)='null';
  insert into public.planta3d_estado(sala,clave,valor) select p_sala,e.key,e.value from jsonb_each(p_cambios) e where jsonb_typeof(e.value)<>'null'
    on conflict(sala,clave) do update set valor=excluded.valor, actualizado=now();
  if (select count(*) from public.planta3d_estado where sala=p_sala)>10000 then raise exception 'sala llena'; end if;
  perform realtime.send(p_cambios,'c','planta3d:'||p_sala,false);
end $$;
revoke all on function public.planta3d_leer(text), public.planta3d_guardar(text,jsonb) from public;
grant execute on function public.planta3d_leer(text), public.planta3d_guardar(text,jsonb) to anon, authenticated;

-- La única planta, compartida por todos los que abren la página.
insert into public.planta3d_salas(sala) values('planta-rmb-sateci-general') on conflict do nothing;
