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
