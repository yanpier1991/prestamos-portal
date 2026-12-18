-- Control de préstamos: base de datos
-- Pega todo esto en Supabase > SQL Editor > New query, y toca "Run".

create table if not exists public.clientes (
  id uuid primary key default gen_random_uuid(),
  owner uuid not null default auth.uid() references auth.users on delete cascade,
  nombre text not null,
  tel text default '',
  dir text default '',
  nota text default '',
  token text not null unique default replace(gen_random_uuid()::text, '-', ''),
  creado timestamptz not null default now()
);

create table if not exists public.prestamos (
  id uuid primary key default gen_random_uuid(),
  owner uuid not null default auth.uid() references auth.users on delete cascade,
  cliente uuid not null references public.clientes on delete cascade,
  monto numeric not null default 0,
  tasa numeric not null default 0,
  dias int,
  cuotas int not null default 1,
  frec text not null default 'd' check (frec in ('d','s','q','m')),
  inicio date not null default current_date,
  domingos boolean not null default false,
  nota text default '',
  creado timestamptz not null default now()
);

create table if not exists public.pagos (
  id uuid primary key default gen_random_uuid(),
  owner uuid not null default auth.uid() references auth.users on delete cascade,
  prestamo uuid not null references public.prestamos on delete cascade,
  monto numeric not null,
  fecha date not null default current_date,
  cuota int,
  nota text default '',
  creado timestamptz not null default now()
);

alter table public.pagos add column if not exists cuota int;
alter table public.pagos add column if not exists metodo text default 'efectivo';

alter table public.clientes add column if not exists dni text default '';
alter table public.clientes add column if not exists ubic text default '';

create index if not exists prestamos_cliente on public.prestamos (cliente);
create index if not exists pagos_prestamo on public.pagos (prestamo);

-- Seguridad: solo tú (el dueño) puedes ver y cambiar tus datos.
alter table public.clientes enable row level security;
alter table public.prestamos enable row level security;
alter table public.pagos enable row level security;

drop policy if exists dueno on public.clientes;
drop policy if exists dueno on public.prestamos;
drop policy if exists dueno on public.pagos;
create policy dueno on public.clientes for all to authenticated
  using (owner = auth.uid()) with check (owner = auth.uid());
create policy dueno on public.prestamos for all to authenticated
  using (owner = auth.uid()) with check (owner = auth.uid());
create policy dueno on public.pagos for all to authenticated
  using (owner = auth.uid()) with check (owner = auth.uid());

-- Permisos de acceso para tu usuario (las reglas de arriba siguen limitando a tus propios datos).
grant usage on schema public to anon, authenticated;
grant select, insert, update, delete on public.clientes, public.prestamos, public.pagos to authenticated;

-- ===== Configuración del sistema =====
create table if not exists public.config (
  owner uuid primary key default auth.uid() references auth.users on delete cascade,
  data jsonb not null default '{}'::jsonb
);
alter table public.config enable row level security;
drop policy if exists dueno on public.config;
create policy dueno on public.config for all to authenticated
  using (owner = auth.uid()) with check (owner = auth.uid());
grant select, insert, update, delete on public.config to authenticated;

-- Vista del cliente: con su enlace secreto ve SOLO sus préstamos y pagos, sin poder cambiar nada.
create or replace function public.portal(k text)
returns json
language plpgsql
stable
security definer
set search_path = public
as $$
declare c public.clientes;
begin
  if k is null or length(k) < 24 then return null; end if;
  select * into c from public.clientes where token = k;
  if not found then return null; end if;
  return json_build_object(
    'nombre', c.nombre,
    'cfg', (select json_build_object('nombre', f.data->>'nombre', 'moneda', f.data->>'moneda', 'color', f.data->>'color',
                                     'yape', f.data->>'yape', 'titular', f.data->>'titular', 'tel', f.data->>'tel')
            from public.config f where f.owner = c.owner),
    'prestamos', coalesce((
      select json_agg(json_build_object(
        'id', p.id, 'monto', p.monto, 'tasa', p.tasa, 'dias', p.dias, 'cuotas', p.cuotas,
        'frec', p.frec, 'inicio', p.inicio, 'domingos', p.domingos,
        'pagos', coalesce((
          select json_agg(json_build_object('id', g.id, 'monto', g.monto, 'fecha', g.fecha, 'cuota', g.cuota, 'metodo', g.metodo, 'creado', g.creado) order by g.fecha, g.creado)
          from public.pagos g where g.prestamo = p.id), '[]'::json)
      ) order by p.inicio desc)
      from public.prestamos p where p.cliente = c.id), '[]'::json)
  );
end;
$$;

revoke all on function public.portal(text) from public;
grant execute on function public.portal(text) to anon, authenticated;

-- ===== Comprobantes (capturas de Yape que envía el cliente) =====
create table if not exists public.comprobantes (
  id uuid primary key default gen_random_uuid(),
  owner uuid not null references auth.users on delete cascade,
  cliente uuid not null references public.clientes on delete cascade,
  path text not null,
  monto numeric,
  nota text default '',
  estado text not null default 'pendiente' check (estado in ('pendiente','registrado','descartado')),
  pago uuid references public.pagos on delete set null,
  creado timestamptz not null default now()
);
alter table public.comprobantes enable row level security;
drop policy if exists dueno on public.comprobantes;
create policy dueno on public.comprobantes for all to authenticated
  using (owner = auth.uid()) with check (owner = auth.uid());
grant select, insert, update, delete on public.comprobantes to authenticated;

-- Carpeta privada para las capturas (máx. 5 MB, solo imágenes)
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('comprobantes', 'comprobantes', false, 5242880, array['image/jpeg','image/png','image/webp'])
on conflict (id) do nothing;

create or replace function public.token_valido(t text)
returns boolean language sql stable security definer set search_path = public
as $$ select t is not null and length(t) >= 24 and exists (select 1 from public.clientes where token = t) $$;
revoke all on function public.token_valido(text) from public;
grant execute on function public.token_valido(text) to anon, authenticated;

-- El cliente solo puede SUBIR a su propia carpeta (su código); no puede ver ni listar nada.
drop policy if exists "cliente sube comprobante" on storage.objects;
create policy "cliente sube comprobante" on storage.objects for insert to anon, authenticated
  with check (bucket_id = 'comprobantes' and public.token_valido((storage.foldername(name))[1]));
-- Tú puedes ver y borrar las capturas de tus clientes.
drop policy if exists "dueno ve comprobantes" on storage.objects;
create policy "dueno ve comprobantes" on storage.objects for select to authenticated
  using (bucket_id = 'comprobantes' and exists (select 1 from public.clientes c where c.token = (storage.foldername(name))[1] and c.owner = auth.uid()));
drop policy if exists "dueno borra comprobantes" on storage.objects;
create policy "dueno borra comprobantes" on storage.objects for delete to authenticated
  using (bucket_id = 'comprobantes' and exists (select 1 from public.clientes c where c.token = (storage.foldername(name))[1] and c.owner = auth.uid()));

create or replace function public.enviar_comprobante(k text, p text, m numeric, n text)
returns uuid language plpgsql security definer set search_path = public
as $$
declare c public.clientes; nid uuid;
begin
  select * into c from public.clientes where token = k and length(k) >= 24;
  if not found then raise exception 'Enlace no válido'; end if;
  if split_part(p, '/', 1) <> k then raise exception 'Archivo no válido'; end if;
  if (select count(*) from public.comprobantes where cliente = c.id and creado > now() - interval '1 day') >= 20 then
    raise exception 'Demasiados envíos hoy';
  end if;
  insert into public.comprobantes (owner, cliente, path, monto, nota)
  values (c.owner, c.id, p, nullif(m, 0), left(coalesce(n, ''), 200)) returning id into nid;
  return nid;
end;
$$;
revoke all on function public.enviar_comprobante(text, text, numeric, text) from public;
grant execute on function public.enviar_comprobante(text, text, numeric, text) to anon, authenticated;

create or replace function public.mis_comprobantes(k text)
returns json language sql stable security definer set search_path = public
as $$
  select coalesce(json_agg(json_build_object('creado', v.creado, 'monto', v.monto, 'estado', v.estado) order by v.creado desc), '[]'::json)
  from (select v.* from public.comprobantes v join public.clientes c on c.id = v.cliente
        where c.token = k and length(k) >= 24 order by v.creado desc limit 20) v
$$;
revoke all on function public.mis_comprobantes(text) from public;
grant execute on function public.mis_comprobantes(text) to anon, authenticated;

-- ===== Lectura automática: guardar el Nro. de operación y evitar capturas repetidas =====
alter table public.comprobantes add column if not exists operacion text;
create unique index if not exists comprobantes_operacion on public.comprobantes (owner, operacion) where operacion is not null and operacion <> '';
drop function if exists public.enviar_comprobante(text, text, numeric, text);
create or replace function public.enviar_comprobante(k text, p text, m numeric, n text, o text default null)
returns uuid language plpgsql security definer set search_path = public
as $$
declare c public.clientes; nid uuid;
begin
  select * into c from public.clientes where token = k and length(k) >= 24;
  if not found then raise exception 'Enlace no válido'; end if;
  if split_part(p, '/', 1) <> k then raise exception 'Archivo no válido'; end if;
  if (select count(*) from public.comprobantes where cliente = c.id and creado > now() - interval '1 day') >= 20 then
    raise exception 'Demasiados envíos hoy';
  end if;
  if o is not null and o <> '' and exists (select 1 from public.comprobantes where owner = c.owner and operacion = o) then
    raise exception 'Esta captura ya fue enviada antes';
  end if;
  insert into public.comprobantes (owner, cliente, path, monto, nota, operacion)
  values (c.owner, c.id, p, nullif(m, 0), left(coalesce(n, ''), 200), nullif(left(o, 30), '')) returning id into nid;
  return nid;
end;
$$;
revoke all on function public.enviar_comprobante(text, text, numeric, text, text) from public;
grant execute on function public.enviar_comprobante(text, text, numeric, text, text) to anon, authenticated;

-- ===== Avisos en tiempo real cuando llega una captura =====
do $$ begin
  alter publication supabase_realtime add table public.comprobantes;
exception when duplicate_object then null; when undefined_object then null;
end $$;

-- ===== Avisos push (celular bloqueado) =====
create table if not exists public.push_subs (
  endpoint text primary key,
  owner uuid not null default auth.uid() references auth.users on delete cascade,
  subscription jsonb not null,
  creado timestamptz not null default now()
);
alter table public.push_subs enable row level security;
drop policy if exists dueno on public.push_subs;
create policy dueno on public.push_subs for all to authenticated
  using (owner = auth.uid()) with check (owner = auth.uid());
grant select, insert, update, delete on public.push_subs to authenticated;
alter table public.comprobantes add column if not exists avisado boolean not null default false;


-- Copias de seguridad en Google Drive (las hace la laptop; el panel las ve y las configura)
create table if not exists public.respaldo_cfg (
  owner uuid primary key default auth.uid() references auth.users on delete cascade,
  horas int not null default 6 check (horas between 1 and 168),
  guardar int not null default 28 check (guardar between 1 and 500),
  activo boolean not null default true,
  pedir_ahora timestamptz,
  visto timestamptz,
  carpeta text,
  actualizado timestamptz not null default now()
);
alter table public.respaldo_cfg enable row level security;
drop policy if exists dueno on public.respaldo_cfg;
create policy dueno on public.respaldo_cfg for all to authenticated
  using (owner = auth.uid()) with check (owner = auth.uid());
grant select, insert, update on public.respaldo_cfg to authenticated;

create table if not exists public.respaldos (
  id bigserial primary key,
  owner uuid not null references auth.users on delete cascade,
  inicio timestamptz not null default now(),
  fin timestamptz,
  estado text not null default 'en_curso' check (estado in ('en_curso','ok','error')),
  archivo text,
  bytes bigint,
  resumen jsonb,
  detalle text
);
create index if not exists respaldos_owner_inicio on public.respaldos (owner, inicio desc);
alter table public.respaldos enable row level security;
drop policy if exists dueno_ve on public.respaldos;
create policy dueno_ve on public.respaldos for select to authenticated using (owner = auth.uid());
grant select on public.respaldos to authenticated;

-- Recargar para que la app vea los cambios al instante
notify pgrst, 'reload schema';
