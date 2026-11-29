-- מחירי עלות וסיטונאי למסך הניהול בלבד.
-- שלב 1 מתוך 2: הפונקציה נוספת לפני שחוסמים את העמודות בטבלה, כדי שמסך
-- הניהול החדש יעבוד גם לפני החסימה וגם אחריה.
create or replace function public.admin_get_product_prices()
returns table (id uuid, cost_price numeric, wholesale_price numeric)
language plpgsql
stable
security definer
set search_path = public
as $$
begin
  if not public.is_admin() then
    raise exception 'אין הרשאה';
  end if;
  return query
    select p.id, p.cost_price::numeric, p.wholesale_price::numeric
    from public.products p;
end;
$$;

revoke all on function public.admin_get_product_prices() from public, anon;
grant execute on function public.admin_get_product_prices() to authenticated, service_role;
