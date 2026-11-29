-- הגנה נוספת: פונקציות ניהול ופונקציות של לקוחה מחוברת לא ניתנות להפעלה בלי
-- התחברות. כל אחת מהן כבר חוסמת מבפנים (is_admin / auth.uid), כך שזה לא
-- משנה התנהגות — רק סוגר את הדלת מבחוץ. ההרשאה ל-authenticated נשארת.
-- לא נוגעים בפונקציות הציבוריות (קטלוג, הזמנת אורח), בפונקציות עזר שמשמשות
-- את RLS, ובפונקציות טריגר.
revoke execute on function
  public.admin_create_order(uuid,jsonb,text,jsonb),
  public.admin_update_customer(uuid,jsonb),
  public.approve_order(uuid),
  public.archive_order(uuid,boolean),
  public.archive_orders(uuid[]),
  public.assign_user_to_customer(uuid,uuid,boolean),
  public.complete_profile(text,text,text,text),
  public.create_order(text,text,text,text,jsonb),
  public.create_return(text,date,uuid,text,jsonb),
  public.credit_return(uuid),
  public.delete_customer(uuid),
  public.delete_order(uuid),
  public.delete_return(uuid),
  public.edit_order_item(bigint,integer),
  public.merge_customer_orders(uuid[]),
  public.merge_customers(uuid,uuid),
  public.recalc_order(uuid),
  public.remove_product_safely(uuid,boolean),
  public.rename_product_model(uuid,text),
  public.reorder_collections(uuid[]),
  public.reorder_products(uuid[]),
  public.review_duplicate_customer(uuid,boolean),
  public.set_demand_customer_order(text,text[]),
  public.set_my_customer_emails(text[]),
  public.set_order_bucket_order(text,uuid[]),
  public.set_order_discount(uuid,text,numeric),
  public.set_order_model_checked(uuid,text,boolean),
  public.set_order_model_order(uuid,text[]),
  public.set_order_status(uuid,text),
  public.set_orders_model_checked(uuid[],text,boolean),
  public.set_products_prices(uuid[],numeric,numeric,numeric),
  public.set_return_discount(uuid,numeric),
  public.set_return_discount_v2(uuid,text,numeric),
  public.set_stock(uuid,text,integer),
  public.set_user_role(uuid,text),
  public.split_checked_order(uuid)
from public, anon;
