-- BOX MD SURF — catálogo e painel administrativo
-- Rode inteiro no Supabase: SQL Editor > New query > colar > Run.
-- Pode rodar de novo sem perder dados (tudo é "if not exists" / "or replace").

create extension if not exists pgcrypto;

-- ---------- administradores ----------
create table if not exists public.admins (
  user_id    uuid primary key references auth.users(id) on delete cascade,
  email      text not null unique,
  created_at timestamptz not null default now()
);
alter table public.admins enable row level security;

-- Usada pelas políticas. security definer: lê admins sem depender da RLS dela.
create or replace function public.is_admin() returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.admins where user_id = auth.uid());
$$;
revoke all on function public.is_admin() from public;
grant execute on function public.is_admin() to anon, authenticated;

drop policy if exists "admin ve a si mesmo" on public.admins;
create policy "admin ve a si mesmo" on public.admins
  for select to authenticated using (user_id = auth.uid());
-- Sem políticas de insert/update/delete: admins só entram pelo SQL Editor.

-- ---------- produtos ----------
create table if not exists public.products (
  id                uuid primary key default gen_random_uuid(),
  slug              text not null unique,
  name              text not null check (length(btrim(name)) > 0),
  brand             text not null check (length(btrim(brand)) > 0),
  model             text,
  category          text not null default 'Tênis',
  color             text,
  price_cents       integer not null check (price_cents > 0),
  promo_price_cents integer check (promo_price_cents is null or (promo_price_cents > 0 and promo_price_cents < price_cents)),
  description       text,
  specs             text,
  published         boolean not null default false,
  sort_order        integer not null default 0,
  created_at        timestamptz not null default now(),
  updated_at        timestamptz not null default now()
);

create table if not exists public.product_images (
  id           uuid primary key default gen_random_uuid(),
  product_id   uuid not null references public.products(id) on delete cascade,
  url          text not null,
  storage_path text,
  position     integer not null default 0,
  is_main      boolean not null default false,
  created_at   timestamptz not null default now()
);
create index if not exists product_images_product_idx on public.product_images(product_id, position);
create unique index if not exists product_images_one_main on public.product_images(product_id) where is_main;

create table if not exists public.product_variants (
  id         uuid primary key default gen_random_uuid(),
  product_id uuid not null references public.products(id) on delete cascade,
  size       text not null check (length(btrim(size)) > 0),
  stock      integer not null default 0 check (stock >= 0),
  unique (product_id, size)
);

-- updated_at do produto acompanha mudanças nele, nas fotos e nas numerações
create or replace function public.touch_product() returns trigger
language plpgsql as $$
begin
  if tg_table_name = 'products' then
    new.updated_at := now();
    return new;
  end if;
  update public.products set updated_at = now()
   where id = coalesce(new.product_id, old.product_id);
  return null;
end $$;

drop trigger if exists products_touch on public.products;
create trigger products_touch before update on public.products
  for each row execute function public.touch_product();
drop trigger if exists images_touch on public.product_images;
create trigger images_touch after insert or update or delete on public.product_images
  for each row execute function public.touch_product();
drop trigger if exists variants_touch on public.product_variants;
create trigger variants_touch after insert or update or delete on public.product_variants
  for each row execute function public.touch_product();

-- ---------- RLS: visitante lê só o publicado, admin faz tudo ----------
alter table public.products         enable row level security;
alter table public.product_images   enable row level security;
alter table public.product_variants enable row level security;

-- Acesso pela API (projetos novos não liberam sozinhos). Quem decide o que cada
-- um enxerga ou altera continua sendo a RLS abaixo: anon só lê o publicado.
grant usage on schema public to anon, authenticated;
grant select on public.products, public.product_images, public.product_variants to anon, authenticated;
grant insert, update, delete on public.products, public.product_images, public.product_variants to authenticated;
grant select on public.admins to authenticated;

drop policy if exists "ler produtos" on public.products;
create policy "ler produtos" on public.products for select
  using (published or public.is_admin());
drop policy if exists "admin escreve produtos" on public.products;
create policy "admin escreve produtos" on public.products for all to authenticated
  using (public.is_admin()) with check (public.is_admin());

drop policy if exists "ler imagens" on public.product_images;
create policy "ler imagens" on public.product_images for select
  using (exists (select 1 from public.products p where p.id = product_id and (p.published or public.is_admin())));
drop policy if exists "admin escreve imagens" on public.product_images;
create policy "admin escreve imagens" on public.product_images for all to authenticated
  using (public.is_admin()) with check (public.is_admin());

drop policy if exists "ler numeracoes" on public.product_variants;
create policy "ler numeracoes" on public.product_variants for select
  using (exists (select 1 from public.products p where p.id = product_id and (p.published or public.is_admin())));
drop policy if exists "admin escreve numeracoes" on public.product_variants;
create policy "admin escreve numeracoes" on public.product_variants for all to authenticated
  using (public.is_admin()) with check (public.is_admin());

-- ---------- salvar produto inteiro numa transação ----------
-- payload: {id?, slug, name, brand, model, category, color, price_cents,
--           promo_price_cents?, description, specs, published,
--           variants:[{size,stock}], images:[{url,path,main}]}
create or replace function public.admin_save_product(payload jsonb) returns uuid
language plpgsql security invoker set search_path = public as $$
declare
  pid  uuid := nullif(payload->>'id', '')::uuid;
  base text := coalesce(nullif(payload->>'slug', ''), 'produto');
  s    text := base;
begin
  if not public.is_admin() then
    raise exception 'sem_permissao' using errcode = '42501';
  end if;
  if jsonb_array_length(coalesce(payload->'variants', '[]')) = 0 then
    raise exception 'sem_numeracao';
  end if;

  if pid is null then
    while exists (select 1 from public.products where slug = s) loop
      s := base || '-' || substr(gen_random_uuid()::text, 1, 5);
    end loop;
    insert into public.products (slug, name, brand, model, category, color, price_cents,
      promo_price_cents, description, specs, published)
    values (s, btrim(payload->>'name'), btrim(payload->>'brand'), nullif(btrim(payload->>'model'), ''),
      coalesce(nullif(btrim(payload->>'category'), ''), 'Tênis'), nullif(btrim(payload->>'color'), ''),
      (payload->>'price_cents')::int, nullif(payload->>'promo_price_cents', '')::int,
      nullif(payload->>'description', ''), nullif(payload->>'specs', ''),
      coalesce((payload->>'published')::boolean, false))
    returning id into pid;
  else
    update public.products set
      name = btrim(payload->>'name'), brand = btrim(payload->>'brand'),
      model = nullif(btrim(payload->>'model'), ''),
      category = coalesce(nullif(btrim(payload->>'category'), ''), 'Tênis'),
      color = nullif(btrim(payload->>'color'), ''),
      price_cents = (payload->>'price_cents')::int,
      promo_price_cents = nullif(payload->>'promo_price_cents', '')::int,
      description = nullif(payload->>'description', ''), specs = nullif(payload->>'specs', ''),
      published = coalesce((payload->>'published')::boolean, published)
    where id = pid;
    if not found then raise exception 'nao_encontrado'; end if;
  end if;

  delete from public.product_variants where product_id = pid;
  insert into public.product_variants (product_id, size, stock)
  select pid, btrim(v->>'size'), (v->>'stock')::int
    from jsonb_array_elements(payload->'variants') v;

  delete from public.product_images where product_id = pid;
  insert into public.product_images (product_id, url, storage_path, position, is_main)
  select pid, i->>'url', nullif(i->>'path', ''), (n - 1)::int, coalesce((i->>'main')::boolean, false)
    from jsonb_array_elements(coalesce(payload->'images', '[]')) with ordinality as t(i, n);

  return pid;
end $$;
revoke all on function public.admin_save_product(jsonb) from public, anon;
grant execute on function public.admin_save_product(jsonb) to authenticated;

-- ---------- Storage: fotos públicas para leitura, escrita só de admin ----------
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('produtos', 'produtos', true, 5242880, array['image/webp', 'image/jpeg', 'image/png'])
on conflict (id) do update set public = true, file_size_limit = excluded.file_size_limit,
  allowed_mime_types = excluded.allowed_mime_types;

drop policy if exists "admin envia fotos" on storage.objects;
create policy "admin envia fotos" on storage.objects for insert to authenticated
  with check (bucket_id = 'produtos' and public.is_admin());
drop policy if exists "admin altera fotos" on storage.objects;
create policy "admin altera fotos" on storage.objects for update to authenticated
  using (bucket_id = 'produtos' and public.is_admin());
drop policy if exists "admin apaga fotos" on storage.objects;
create policy "admin apaga fotos" on storage.objects for delete to authenticated
  using (bucket_id = 'produtos' and public.is_admin());
