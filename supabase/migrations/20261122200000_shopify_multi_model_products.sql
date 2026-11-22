-- A Shopify product can combine several app models as colors
-- (e.g. "3619 חום…" and "3619 שחור…" → one product with a צבע option).
-- Each model keeps its own link row, so one Shopify product may have several links.

alter table public.shopify_product_links
  drop constraint if exists shopify_product_links_shopify_product_id_key;
create index if not exists shopify_product_links_shopify_product_id_idx
  on public.shopify_product_links (shopify_product_id);

-- Retail stock events: a product linked to one model → that model.
-- A product linked to several models → the linked model whose name is the SKU base
-- or starts with it ("3619 שחור-M" → "3619 שחור סרפן קטיפה וי").
create or replace function public.shopify_match_product(p_shopify_product_id bigint, p_sku_base text)
returns uuid language plpgsql stable security definer set search_path = public
as $$
declare
  v_product uuid;
  v_links integer;
  v_gid text;
begin
  if p_shopify_product_id is not null then
    v_gid := 'gid://shopify/Product/' || p_shopify_product_id;
    select count(*) into v_links from public.shopify_product_links where shopify_product_id = v_gid;
    if v_links = 1 then
      select product_id into v_product from public.shopify_product_links where shopify_product_id = v_gid;
      return v_product;
    end if;
    if v_links > 1 and coalesce(p_sku_base, '') <> '' then
      select min(l.product_id::text)::uuid into v_product
        from public.shopify_product_links l
        join public.products p on p.id = l.product_id
       where l.shopify_product_id = v_gid
         and (upper(regexp_replace(btrim(p.model), '\s+', ' ', 'g')) = p_sku_base
              or left(upper(regexp_replace(btrim(p.model), '\s+', ' ', 'g')), length(p_sku_base) + 1) = p_sku_base || ' ')
      having count(*) = 1;
      if v_product is not null then return v_product; end if;
    end if;
  end if;
  if p_sku_base is null or p_sku_base = '' then return null; end if;

  select id into v_product from public.products where upper(btrim(model)) = p_sku_base limit 1;
  if v_product is not null then return v_product; end if;

  -- Leading code is used only when exactly one model starts with it.
  select min(id::text)::uuid into v_product from public.products
   where upper(substring(btrim(model) from '^([0-9]{3,6}[A-Za-z]?(?:-[0-9]+)?)\s')) = p_sku_base
  having count(*) = 1;
  return v_product;
end $$;
revoke all on function public.shopify_match_product(bigint, text) from public, anon, authenticated;
