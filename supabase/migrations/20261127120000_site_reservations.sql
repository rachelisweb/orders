-- שמירת מלאי לאתר: שריון מול הסיטונאים בלבד.
-- האתר (סנכרון שופיפיי) והמנהל רואים את כל המלאי; לקוחות ואורחים רואים מלאי פחות השריון.
-- מכירה באתר יורדת קודם מהשריון. שריון לעולם לא גדול מהמלאי.

create table if not exists public.site_reservations (
  product_id uuid not null references public.products(id) on delete cascade,
  size       text not null,
  qty        integer not null check (qty >= 0),   -- 0 רק לרגע, בתוך עדכון; שורות 0 נמחקות מיד
  until      date,
  updated_at timestamptz not null default now(),
  primary key (product_id, size)
);

alter table public.site_reservations enable row level security;
drop policy if exists site_reservations_admin on public.site_reservations;
create policy site_reservations_admin on public.site_reservations
  for all to authenticated using (public.is_admin()) with check (public.is_admin());
grant select, insert, update, delete on public.site_reservations to authenticated;

-- שריון בתוקף (תאריך שחרור לפי שעון ישראל), חסום במלאי הקיים
create or replace function public.site_reserved_effective()
returns table(product_id uuid, size text, qty integer)
language sql stable security definer set search_path to 'public'
as $$
  select r.product_id, r.size, least(r.qty, greatest(i.qty, 0))::integer
    from public.site_reservations r
    join public.inventory i on i.product_id = r.product_id and i.size = r.size
   where r.until is null or r.until >= (now() at time zone 'Asia/Jerusalem')::date;
$$;
revoke all on function public.site_reserved_effective() from public, anon, authenticated;

-- מנהל וסנכרון (service_role) רואים את כל המלאי; כל השאר — בלי השריון לאתר
create or replace function public.get_available_inventory()
 returns table(product_id uuid, size text, qty integer)
 language sql stable security definer set search_path to 'public'
as $function$
  select i.product_id, i.size,
    greatest(i.qty - coalesce(r.reserved, 0)
      - case when public.is_admin() or coalesce(auth.role(), '') = 'service_role' then 0
             else coalesce(s.qty, 0) end, 0)::integer as qty
  from public.inventory i
  left join (
    select oi.product_id, oi.size, sum(oi.qty)::integer as reserved
    from public.order_items oi
    join public.orders o on o.id = oi.order_id
    join public.products p on p.id = oi.product_id
    left join public.future_order_collections fc on fc.collection_id = p.collection_id
    where o.status = 'pending'
      and not o.stock_applied
      and o.future_order_at is null
      and fc.collection_id is null
      and oi.qty > 0
    group by oi.product_id, oi.size
  ) r on r.product_id = i.product_id and r.size = i.size
  left join public.site_reserved_effective() s on s.product_id = i.product_id and s.size = i.size;
$function$;

-- אכיפה בשרת: לקוח לא יכול להזמין יחידות שמורות לאתר. מנהל יכול (עם אזהרה בממשק).
create or replace function public.enforce_order_item_available_stock()
 returns trigger
 language plpgsql security definer set search_path to 'public'
as $function$
declare
  v_order record;
  v_stock integer;
  v_reserved integer;
  v_site integer := 0;
begin
  select status, stock_applied, future_order_at into v_order
    from public.orders where id = new.order_id;
  if v_order.status <> 'pending' or v_order.stock_applied or v_order.future_order_at is not null or new.qty <= 0 then
    return new;
  end if;
  if new.product_id is null then raise exception 'לא ניתן לשריין דגם שאינו קיים במלאי'; end if;

  -- A configured future collection is exempt even before the order-level
  -- automatic classifier runs at the end of order creation.
  if exists (
    select 1 from public.products p
    join public.future_order_collections fc on fc.collection_id = p.collection_id
    where p.id = new.product_id
  ) then
    return new;
  end if;

  if tg_op = 'UPDATE' and old.product_id = new.product_id and old.size = new.size and new.qty <= old.qty then
    return new;
  end if;

  select qty into v_stock from public.inventory
   where product_id = new.product_id and size = new.size for update;
  if v_stock is null then raise exception 'דגם % מידה % אינו קיים במלאי', new.model, new.size; end if;

  select coalesce(sum(oi.qty), 0)::integer into v_reserved
    from public.order_items oi
    join public.orders o on o.id = oi.order_id
    join public.products p on p.id = oi.product_id
    left join public.future_order_collections fc on fc.collection_id = p.collection_id
   where oi.product_id = new.product_id and oi.size = new.size
     and o.status = 'pending' and not o.stock_applied and o.future_order_at is null
     and fc.collection_id is null
     and (tg_op = 'INSERT' or oi.id <> old.id);
  if v_reserved + new.qty > v_stock then
    raise exception 'דגם % מידה %: הכמות הזמינה כבר תפוסה בהזמנות אחרות', new.model, new.size;
  end if;

  if not public.is_admin() then
    select coalesce(s.qty, 0) into v_site from public.site_reserved_effective() s
     where s.product_id = new.product_id and s.size = new.size;
    if v_reserved + new.qty + coalesce(v_site, 0) > v_stock then
      raise exception 'דגם % מידה %: ביקשת % אך יש רק % זמינות', new.model, new.size, new.qty,
        greatest(v_stock - v_reserved - coalesce(v_site, 0), 0);
    end if;
  end if;
  return new;
end $function$;

-- מכירה באתר יורדת קודם מהשריון (לפני עדכון המלאי, כדי שהחסימה במלאי לא תקטין אותו פעמיים)
create or replace function public.apply_shopify_stock_event(p_event_key text, p_topic text, p_order_id bigint, p_order_name text, p_direction integer, p_lines jsonb, p_requires_event text default null::text)
 returns jsonb
 language plpgsql security definer set search_path to 'public'
as $function$
declare
  v_line jsonb;
  v_sku text;
  v_qty integer;
  v_base text;
  v_size text;
  v_product uuid;
  v_before integer;
  v_after integer;
  v_applied jsonb := '[]'::jsonb;
  v_unmatched jsonb := '[]'::jsonb;
begin
  if p_direction not in (-1, 1) then raise exception 'invalid direction'; end if;

  insert into public.shopify_stock_events(event_key, topic, shopify_order_id, order_name, direction, lines)
  values (p_event_key, p_topic, p_order_id, p_order_name, p_direction, coalesce(p_lines, '[]'::jsonb))
  on conflict (event_key) do nothing;
  if not found then return jsonb_build_object('duplicate', true); end if;

  if p_requires_event is not null
     and not exists (select 1 from public.shopify_stock_events where event_key = p_requires_event) then
    update public.shopify_stock_events set skipped_reason = 'ההזמנה המקורית לא קוזזה מהמלאי'
     where event_key = p_event_key;
    return jsonb_build_object('duplicate', false, 'skipped', true);
  end if;

  for v_line in select value from jsonb_array_elements(coalesce(p_lines, '[]'::jsonb)) loop
    v_sku := upper(btrim(coalesce(v_line->>'sku', '')));
    v_qty := coalesce((v_line->>'qty')::integer, 0);
    continue when v_qty <= 0;

    v_base := substring(v_sku from '^(.+)-(?:XS|S|M|L|XL|XXL|3XL|4XL|5XL)$');
    v_size := coalesce(
      substring(v_sku from '-(XS|S|M|L|XL|XXL|3XL|4XL|5XL)$'),
      nullif(upper(btrim(coalesce(v_line->>'variant_title', ''))), ''));
    if v_size not in ('XS', 'S', 'M', 'L', 'XL', 'XXL', '3XL', '4XL', '5XL') then v_size := null; end if;

    v_product := public.shopify_match_product(nullif(v_line->>'product_id', '')::bigint, v_base);
    if v_product is null or v_size is null then
      v_unmatched := v_unmatched || jsonb_build_object('sku', v_sku, 'qty', v_qty);
      continue;
    end if;

    if p_direction < 0 then
      update public.site_reservations set qty = qty - least(qty, v_qty), updated_at = now()
       where product_id = v_product and size = v_size;
      delete from public.site_reservations where product_id = v_product and size = v_size and qty <= 0;
    end if;

    insert into public.inventory(product_id, size, qty) values (v_product, v_size, 0)
    on conflict (product_id, size) do nothing;
    select qty into v_before from public.inventory where product_id = v_product and size = v_size for update;
    v_after := greatest(v_before + p_direction * v_qty, 0);
    update public.inventory set qty = v_after where product_id = v_product and size = v_size;

    v_applied := v_applied || jsonb_build_object(
      'sku', v_sku, 'qty', v_qty, 'before', v_before, 'after', v_after,
      'short', case when p_direction < 0 and v_before < v_qty then v_qty - v_before else 0 end);
  end loop;

  update public.shopify_stock_events set applied = v_applied, unmatched = v_unmatched
   where event_key = p_event_key;
  return jsonb_build_object('duplicate', false, 'applied', v_applied, 'unmatched', v_unmatched);
end $function$;

-- שריון לא נשאר גדול מהמלאי אחרי ירידה במלאי
create or replace function public.clamp_site_reservation()
 returns trigger
 language plpgsql security definer set search_path to 'public'
as $$
begin
  if new.qty < old.qty then
    update public.site_reservations set qty = greatest(new.qty, 0), updated_at = now()
     where product_id = new.product_id and size = new.size and qty > new.qty;
    delete from public.site_reservations
     where product_id = new.product_id and size = new.size and qty <= 0;
  end if;
  return null;
end $$;
drop trigger if exists inventory_clamp_site_reservation on public.inventory;
create trigger inventory_clamp_site_reservation after update of qty on public.inventory
  for each row execute function public.clamp_site_reservation();

-- קטלוג הלקוחות מתרענן כשהשריון משתנה
drop trigger if exists catalog_realtime_touch on public.site_reservations;
create trigger catalog_realtime_touch after insert or update or delete on public.site_reservations
  for each statement execute function public.touch_catalog_realtime_signal();

-- שמירה מהממשק: מחליף את השריון של כל דגם ברשימה. p_items = [{product_id, sizes:{S:2}, until}]
create or replace function public.set_site_reservations(p_items jsonb)
 returns jsonb
 language plpgsql security definer set search_path to 'public'
as $$
declare
  v_item jsonb;
  v_product uuid;
  v_until date;
  v_size text;
  v_qty integer;
  v_stock integer;
  v_saved integer := 0;
begin
  if not public.is_admin() then raise exception 'אין הרשאה'; end if;
  if p_items is null or jsonb_typeof(p_items) <> 'array' or jsonb_array_length(p_items) = 0
     or jsonb_array_length(p_items) > 500 then
    raise exception 'לא נבחרו דגמים';
  end if;

  for v_item in select value from jsonb_array_elements(p_items) loop
    v_product := (v_item->>'product_id')::uuid;
    v_until := nullif(v_item->>'until', '')::date;
    if not exists (select 1 from public.products where id = v_product) then
      raise exception 'הדגם לא נמצא';
    end if;
    delete from public.site_reservations where product_id = v_product;
    for v_size, v_qty in
      select key, (value)::text::integer from jsonb_each(coalesce(v_item->'sizes', '{}'::jsonb))
    loop
      continue when v_qty is null or v_qty <= 0;
      select qty into v_stock from public.inventory where product_id = v_product and size = v_size;
      v_qty := least(v_qty, coalesce(v_stock, 0));
      continue when v_qty <= 0;
      insert into public.site_reservations(product_id, size, qty, until)
      values (v_product, v_size, v_qty, v_until);
      v_saved := v_saved + v_qty;
    end loop;
  end loop;
  return jsonb_build_object('ok', true, 'units', v_saved);
end $$;
revoke all on function public.set_site_reservations(jsonb) from public, anon;
grant execute on function public.set_site_reservations(jsonb) to authenticated;

-- (הוחל בנפרד כ-site_reservations_qty_nonneg כשהטבלה כבר נוצרה עם qty > 0)
alter table public.site_reservations drop constraint if exists site_reservations_qty_check;
alter table public.site_reservations add constraint site_reservations_qty_check check (qty >= 0);
