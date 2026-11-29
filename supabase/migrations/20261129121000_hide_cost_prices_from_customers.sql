-- שלב 2 מתוך 2: לקוחות לא יכולים לקרוא מחירי עלות וסיטונאי.
-- מנהלים ולקוחות משתמשים באותו תפקיד (authenticated), ולכן מסך הניהול
-- מקבל את המחירים דרך admin_get_product_prices() (מיגרציה 20261129120000).
-- חסימה של עמודה בודדת לא עובדת כשיש הרשאה על כל הטבלה, ולכן מבטלים את
-- ההרשאה על הטבלה ונותנים מחדש רק את העמודות שאינן רגישות.
revoke select on public.products from anon, authenticated;
grant select (id, model, description, image_url, collection_id, is_active, retail_price,
              sort_order, retired_at, created_at, updated_at)
  on public.products to anon, authenticated;

-- תצוגות שמציגות עלות/רווח ופועלות בהרשאות הקורא. האפליקציה לא משתמשת בהן.
revoke select on public.v_stock, public.v_model_demand, public.v_profit_monthly from anon, authenticated;
