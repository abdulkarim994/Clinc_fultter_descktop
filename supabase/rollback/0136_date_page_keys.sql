-- Restore 0137_indexed_date_readers.sql first, then remove the helper.
DROP FUNCTION IF EXISTS app_private.fetch_date_page_keys(text,text,text,text,text,integer,boolean,boolean,text,boolean,boolean,boolean);
