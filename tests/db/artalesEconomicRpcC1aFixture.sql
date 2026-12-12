-- Additional synthetic order tables, loaded only in disposable PostgreSQL.
-- Match the relevant production columns, checks, defaults, and FK boundary.
create table public.orders (
  id uuid primary key default gen_random_uuid(),user_id uuid references public.profiles(id),
  status text not null default 'draft' check(status in ('draft','pending_payment','paid','failed','cancelled','refunded','fulfilled')),
  payment_status text not null default 'not_started' check(payment_status in ('not_started','pending','paid','failed','refunded','partially_refunded')),
  currency text not null default 'EUR',subtotal_amount_cents integer not null default 0 check(subtotal_amount_cents>=0),
  discount_amount_cents integer not null default 0 check(discount_amount_cents>=0),
  total_amount_cents integer not null default 0 check(total_amount_cents>=0),
  provider text,provider_session_id text,provider_payment_id text,
  paid_at timestamptz,fulfilled_at timestamptz,cancelled_at timestamptz,
  metadata jsonb not null default '{}',created_at timestamptz not null default now(),updated_at timestamptz not null default now()
);
create table public.order_items (
  id uuid primary key default gen_random_uuid(),order_id uuid not null references public.orders(id) on delete cascade,
  product_id uuid,work_id uuid,product_type text not null check(product_type in ('online_unlock','pdf_download','epub_download','pdf_epub_bundle','print','membership','credit_topup','support','donation')),
  title text not null,quantity integer not null default 1 check(quantity>0),
  unit_amount_cents integer not null default 0 check(unit_amount_cents>=0),
  total_amount_cents integer not null default 0 check(total_amount_cents>=0),
  currency text not null default 'EUR',entitlement_type text,
  fulfillment_status text not null default 'not_ready' check(fulfillment_status in ('not_ready','pending','fulfilled','failed','manual_required')),
  metadata jsonb not null default '{}',created_at timestamptz not null default now(),updated_at timestamptz not null default now()
);
alter table public.orders enable row level security;
alter table public.order_items enable row level security;
grant all on public.orders,public.order_items to service_role,anon,authenticated;
insert into public.profiles(id,role,is_active) values
 ('c1000000-0000-4000-8000-000000000001','admin',true),
 ('c1000000-0000-4000-8000-000000000002','reader',true),
 ('c1000000-0000-4000-8000-000000000003','reader',true),
 ('c1000000-0000-4000-8000-000000000004','admin',false);
-- 1 topup; 2 support; 3 competing order; 4 cancelled; 5 incomplete;
-- 6 injected rollback; 7/8 concurrent; 9 legacy fulfilled; 10 paid unfulfilled.
insert into public.orders(id,user_id,status,payment_status,provider,currency,subtotal_amount_cents,total_amount_cents,metadata)
select ('c2000000-0000-4000-8000-'||lpad(n::text,12,'0'))::uuid,
  case when n in (3,8) then 'c1000000-0000-4000-8000-000000000003'::uuid else 'c1000000-0000-4000-8000-000000000002'::uuid end,
  case n when 4 then 'cancelled' when 9 then 'fulfilled' when 10 then 'paid' else 'pending_payment' end,
  case when n=4 then 'failed' when n in (9,10) then 'paid' else 'pending' end,
  'manual_qr',case when n=2 then 'CZK' else 'EUR' end,
  case when n=2 then 12500 else 500 end,case when n=2 then 12500 else 500 end,
  case when n=2 then '{"checkout_kind":"support","credit_amount":null}'::jsonb
       else '{"checkout_kind":"credit_topup","credit_amount":5}'::jsonb end
from generate_series(1,10) as n;
insert into public.order_items(order_id,product_type,title,unit_amount_cents,total_amount_cents,currency,fulfillment_status,metadata)
select id,metadata->>'checkout_kind','Synthetic purchase',total_amount_cents,total_amount_cents,currency,
 case when status='fulfilled' then 'fulfilled' when status='cancelled' then 'failed'
      when metadata->>'checkout_kind'='support' then 'not_ready' else 'manual_required' end,metadata
from public.orders where id<>'c2000000-0000-4000-8000-000000000005';
