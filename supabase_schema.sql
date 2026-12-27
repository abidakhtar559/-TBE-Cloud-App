-- Run this entire script in Supabase Dashboard > SQL Editor.
create extension if not exists pgcrypto;

create table if not exists public.products (
 id uuid primary key default gen_random_uuid(),
 user_id uuid not null references auth.users(id) on delete cascade,
 name text not null,
 company text default '',
 stock_qty integer not null default 0 check(stock_qty >= 0),
 sale_rate numeric(12,2) not null default 0 check(sale_rate >= 0),
 created_at timestamptz not null default now(),
 unique(user_id,name)
);
create table if not exists public.invoices (
 id uuid primary key default gen_random_uuid(),
 user_id uuid not null references auth.users(id) on delete cascade,
 invoice_no text not null,
 invoice_date date not null,
 party_name text not null,
 total numeric(14,2) not null default 0,
 created_at timestamptz not null default now(),
 unique(user_id,invoice_no)
);
create table if not exists public.invoice_items (
 id uuid primary key default gen_random_uuid(),
 invoice_id uuid not null references public.invoices(id) on delete cascade,
 user_id uuid not null references auth.users(id) on delete cascade,
 product_id uuid references public.products(id) on delete set null,
 particular text not null,
 qty integer not null check(qty > 0),
 rate numeric(12,2) not null check(rate >= 0),
 amount numeric(14,2) not null
);
create table if not exists public.shop_settings (
 user_id uuid primary key references auth.users(id) on delete cascade,
 business_name text default 'THE BOOK EMPORIUM',
 gstin text default '10GAIPA9746K1ZK',
 address text default 'New Azimabad Colony, Patna - 800006 (Bihar)',
 email text default 'thebookemporiumpatna@gmail.com'
);

alter table public.products enable row level security;
alter table public.invoices enable row level security;
alter table public.invoice_items enable row level security;
alter table public.shop_settings enable row level security;

create policy "own products" on public.products for all to authenticated using (auth.uid()=user_id) with check (auth.uid()=user_id);
create policy "own invoices" on public.invoices for all to authenticated using (auth.uid()=user_id) with check (auth.uid()=user_id);
create policy "own invoice items" on public.invoice_items for all to authenticated using (auth.uid()=user_id) with check (auth.uid()=user_id);
create policy "own settings" on public.shop_settings for all to authenticated using (auth.uid()=user_id) with check (auth.uid()=user_id);

create or replace function public.create_tbe_invoice(
 p_invoice_no text, p_invoice_date date, p_party text, p_items jsonb
) returns uuid
language plpgsql security invoker set search_path=public
as $$
declare
 v_uid uuid := auth.uid();
 v_invoice uuid;
 v_total numeric(14,2) := 0;
 v_item jsonb;
 v_pid uuid;
 v_qty integer;
 v_rate numeric(12,2);
 v_name text;
 v_stock integer;
begin
 if v_uid is null then raise exception 'Please sign in.'; end if;
 if trim(coalesce(p_party,''))='' then raise exception 'Customer name is required.'; end if;
 if jsonb_typeof(p_items)<>'array' or jsonb_array_length(p_items)=0 then raise exception 'Add at least one item.'; end if;

 -- Validate stock for every inventory item before creating the invoice.
 for v_item in select * from jsonb_array_elements(p_items) loop
   v_pid := nullif(v_item->>'product_id','')::uuid;
   v_qty := (v_item->>'qty')::integer;
   v_rate := (v_item->>'rate')::numeric;
   v_name := trim(coalesce(v_item->>'name',''));
   if v_qty is null or v_qty<=0 or v_rate is null or v_rate<0 or v_name='' then
     raise exception 'Invalid item quantity, rate or name.';
   end if;
   if v_pid is not null then
     select stock_qty into v_stock from public.products where id=v_pid and user_id=v_uid for update;
     if not found then raise exception 'Book not found in your stock: %',v_name; end if;
     if v_stock<v_qty then raise exception 'Insufficient stock for %. Available: %',v_name,v_stock; end if;
   end if;
   v_total := v_total + (v_qty*v_rate);
 end loop;

 insert into public.invoices(user_id,invoice_no,invoice_date,party_name,total)
 values(v_uid,p_invoice_no,p_invoice_date,trim(p_party),v_total) returning id into v_invoice;

 for v_item in select * from jsonb_array_elements(p_items) loop
   v_pid := nullif(v_item->>'product_id','')::uuid;
   v_qty := (v_item->>'qty')::integer;
   v_rate := (v_item->>'rate')::numeric;
   v_name := trim(v_item->>'name');
   insert into public.invoice_items(invoice_id,user_id,product_id,particular,qty,rate,amount)
   values(v_invoice,v_uid,v_pid,v_name,v_qty,v_rate,v_qty*v_rate);
   if v_pid is not null then
     update public.products set stock_qty=stock_qty-v_qty where id=v_pid and user_id=v_uid;
   end if;
 end loop;
 return v_invoice;
end; $$;
grant execute on function public.create_tbe_invoice(text,date,text,jsonb) to authenticated;
