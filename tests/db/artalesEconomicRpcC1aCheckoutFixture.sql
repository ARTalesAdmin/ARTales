-- Disposable only; match relevant production purchase_intents columns.
create table public.purchase_intents (
  id uuid primary key default gen_random_uuid(),user_id uuid references public.profiles(id),
  product_id uuid,work_id uuid,
  status text not null default 'captured' check(status in ('captured','converted','cancelled','abandoned')),
  source_context text not null default 'checkout_coming_soon',user_role text,
  metadata jsonb not null default '{}',created_at timestamptz not null default now(),updated_at timestamptz not null default now()
);
alter table public.purchase_intents enable row level security;
grant all on public.purchase_intents to service_role,anon,authenticated;
