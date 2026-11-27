-- BOX MD SURF — vitrines (categorias da página inicial)
-- Rode inteiro no Supabase: SQL Editor > New query > colar > Run.
-- Pode rodar de novo sem perder dados. Precisa do schema.sql já aplicado.

create table if not exists public.collections (
  id         uuid primary key default gen_random_uuid(),
  slug       text not null unique,
  title      text not null check (length(btrim(title)) > 0),
  subtitle   text,
  destaque   boolean not null default false,  -- painel colorido no topo da home
  published  boolean not null default true,
  sort_order integer not null default 0,
  created_at timestamptz not null default now()
);

create table if not exists public.product_collections (
  collection_id uuid not null references public.collections(id) on delete cascade,
  product_id    uuid not null references public.products(id) on delete cascade,
  position      integer not null default 0,
  primary key (collection_id, product_id)
);
create index if not exists product_collections_product_idx on public.product_collections(product_id);

alter table public.collections         enable row level security;
alter table public.product_collections enable row level security;
grant select on public.collections, public.product_collections to anon, authenticated;
grant insert, update, delete on public.collections, public.product_collections to authenticated;

drop policy if exists "ler vitrines" on public.collections;
create policy "ler vitrines" on public.collections for select
  using (published or public.is_admin());
drop policy if exists "admin escreve vitrines" on public.collections;
create policy "admin escreve vitrines" on public.collections for all to authenticated
  using (public.is_admin()) with check (public.is_admin());

-- O vínculo é público; o produto em si continua escondido pela RLS de products.
drop policy if exists "ler vinculos" on public.product_collections;
create policy "ler vinculos" on public.product_collections for select using (true);
drop policy if exists "admin escreve vinculos" on public.product_collections;
create policy "admin escreve vinculos" on public.product_collections for all to authenticated
  using (public.is_admin()) with check (public.is_admin());

-- ---------- salvar vitrine inteira numa transação ----------
-- payload: {id?, slug, title, subtitle, destaque, published, products:[product_id, ...]}
create or replace function public.admin_save_collection(payload jsonb) returns uuid
language plpgsql security invoker set search_path = public as $$
declare
  cid  uuid := nullif(payload->>'id', '')::uuid;
  base text := coalesce(nullif(payload->>'slug', ''), 'vitrine');
  s    text := base;
  dest boolean := coalesce((payload->>'destaque')::boolean, false);
begin
  if not public.is_admin() then
    raise exception 'sem_permissao' using errcode = '42501';
  end if;
  if cid is null then
    while exists (select 1 from public.collections where slug = s) loop
      s := base || '-' || substr(gen_random_uuid()::text, 1, 4);
    end loop;
    insert into public.collections (slug, title, subtitle, destaque, published, sort_order)
    values (s, btrim(payload->>'title'), nullif(btrim(payload->>'subtitle'), ''), dest,
      coalesce((payload->>'published')::boolean, true),
      coalesce((select max(sort_order) + 1 from public.collections), 0))
    returning id into cid;
  else
    update public.collections set title = btrim(payload->>'title'),
      subtitle = nullif(btrim(payload->>'subtitle'), ''), destaque = dest,
      published = coalesce((payload->>'published')::boolean, published)
    where id = cid;
    if not found then raise exception 'nao_encontrado'; end if;
  end if;
  -- Só uma vitrine é o destaque da home.
  if dest then update public.collections set destaque = false where id <> cid and destaque; end if;

  if payload ? 'products' then
    delete from public.product_collections where collection_id = cid;
    insert into public.product_collections (collection_id, product_id, position)
    select cid, (x.v)::uuid, (x.n - 1)::int
      from jsonb_array_elements_text(payload->'products') with ordinality as x(v, n)
    on conflict do nothing;
  end if;
  return cid;
end $$;
revoke all on function public.admin_save_collection(jsonb) from public, anon;
grant execute on function public.admin_save_collection(jsonb) to authenticated;

-- ---------- vitrines de um produto (usado no cadastro do tênis) ----------
create or replace function public.admin_set_product_collections(pid uuid, ids uuid[]) returns void
language plpgsql security invoker set search_path = public as $$
begin
  if not public.is_admin() then
    raise exception 'sem_permissao' using errcode = '42501';
  end if;
  delete from public.product_collections
   where product_id = pid and not (collection_id = any(coalesce(ids, '{}')));
  -- Entra no fim das vitrines novas; nas que já estava, mantém a posição.
  insert into public.product_collections (collection_id, product_id, position)
  select c, pid, coalesce((select max(position) + 1 from public.product_collections where collection_id = c), 0)
    from unnest(coalesce(ids, '{}')) as c
  on conflict do nothing;
end $$;
revoke all on function public.admin_set_product_collections(uuid, uuid[]) from public, anon;
grant execute on function public.admin_set_product_collections(uuid, uuid[]) to authenticated;

-- ---------- vitrines iniciais (as mesmas da loja original) ----------
insert into public.collections (slug, title, subtitle, destaque, sort_order) values
  ('mais-vendidos',   'Mais Vendidos',   'Os pares que mais saem. Escolha o seu antes que acabe.', true, 0),
  ('air-max-tn-plus', 'Air Max TN Plus', null, false, 1),
  ('stickers',        'Stickers',        null, false, 2),
  ('tesla',           'Tesla',           null, false, 3)
on conflict (slug) do nothing;

insert into public.product_collections (collection_id, product_id, position)
select c.id, p.id, (x.n - 1)::int
  from public.collections c
  cross join unnest(array['hocks-concorde-indigo','tenis-mad-rats-bulky-classic-90-chocolate',
    'tenis-stickers-cali-furta-cor','nike-air-max-tn-plus-azul-branco','tesla-shine-red',
    'nike-air-max-tn-plus-cinza-c-preto-e-vermelho','nike-air-max-tn-plus-branco-verde-militar',
    'nike-air-max-tn-plus-preto-c-vermelho','air-max-tn-plus-azul','puma-park-lifestyle-og-white-grey',
    'puma-park-lifestyle-easy-preto']) with ordinality as x(slug, n)
  join public.products p on p.slug = x.slug
 where c.slug = 'mais-vendidos'
on conflict do nothing;

insert into public.product_collections (collection_id, product_id, position)
select c.id, p.id, p.sort_order from public.collections c
  join public.products p on lower(p.model) = 'air max tn plus'
 where c.slug = 'air-max-tn-plus' on conflict do nothing;
insert into public.product_collections (collection_id, product_id, position)
select c.id, p.id, p.sort_order from public.collections c
  join public.products p on lower(p.brand) = 'stickers'
 where c.slug = 'stickers' on conflict do nothing;
insert into public.product_collections (collection_id, product_id, position)
select c.id, p.id, p.sort_order from public.collections c
  join public.products p on lower(p.brand) = 'tesla'
 where c.slug = 'tesla' on conflict do nothing;

-- Conferência: vitrines e quantos tênis cada uma tem.
select c.sort_order, c.title, c.destaque, count(pc.product_id) as tenis
  from public.collections c left join public.product_collections pc on pc.collection_id = c.id
 group by c.id order by c.sort_order;
