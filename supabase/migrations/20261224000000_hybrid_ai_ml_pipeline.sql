-- ==============================================================================
-- Migration: 20261224000000_hybrid_ai_ml_pipeline.sql
-- Description: Idempotent tables for Hybrid AI validation logs, user feedback,
--              personalized spending profiles, model versions, and training events.
-- ==============================================================================

-- 1. ML Prediction & Validation Logs
create table if not exists public.ml_prediction_logs (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  prediction_type text not null check (prediction_type in ('category', 'expense_forecast', 'anomaly')),
  input_payload jsonb not null default '{}'::jsonb,
  nn_output jsonb not null default '{}'::jsonb,
  validation_status text not null check (validation_status in ('consistent', 'inconsistent', 'unverified')),
  validation_details jsonb not null default '{}'::jsonb,
  ai_explanation text,
  model_version text not null default 'current',
  created_at timestamptz not null default now()
);

create index if not exists idx_ml_prediction_logs_user_date
  on public.ml_prediction_logs(user_id, created_at desc);

alter table public.ml_prediction_logs enable row level security;

do $$ begin
  if not exists (
    select 1 from pg_policies
    where schemaname = 'public' and tablename = 'ml_prediction_logs'
      and policyname = 'ml_prediction_logs: own rows'
  ) then
    create policy "ml_prediction_logs: own rows"
      on public.ml_prediction_logs for all
      using (auth.uid() = user_id)
      with check (auth.uid() = user_id);
  end if;
end $$;

-- 2. ML User Feedback & Corrections (Labelled Learning Examples)
create table if not exists public.ml_feedback (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  prediction_log_id uuid references public.ml_prediction_logs(id) on delete set null,
  transaction_id text,
  feedback_type text not null check (
    feedback_type in (
      'category_correction',
      'category_confirmation',
      'anomaly_review',
      'forecast_feedback'
    )
  ),
  predicted_label text,
  corrected_label text not null,
  amount numeric,
  location text,
  notes text,
  is_validated boolean not null default true,
  created_at timestamptz not null default now()
);

create index if not exists idx_ml_feedback_user_date
  on public.ml_feedback(user_id, created_at desc);

create index if not exists idx_ml_feedback_type
  on public.ml_feedback(feedback_type, is_validated);

alter table public.ml_feedback enable row level security;

do $$ begin
  if not exists (
    select 1 from pg_policies
    where schemaname = 'public' and tablename = 'ml_feedback'
      and policyname = 'ml_feedback: own rows'
  ) then
    create policy "ml_feedback: own rows"
      on public.ml_feedback for all
      using (auth.uid() = user_id)
      with check (auth.uid() = user_id);
  end if;
end $$;

-- 3. Personalized User Spending Profile (User-isolated)
create table if not exists public.ml_user_profiles (
  user_id uuid primary key references auth.users(id) on delete cascade,
  top_categories jsonb not null default '[]'::jsonb,
  avg_monthly_spending numeric not null default 0,
  food_spending_trend numeric not null default 0,
  shopping_frequency integer not null default 0,
  recurring_payments jsonb not null default '[]'::jsonb,
  savings_rate numeric not null default 0,
  updated_at timestamptz not null default now()
);

alter table public.ml_user_profiles enable row level security;

do $$ begin
  if not exists (
    select 1 from pg_policies
    where schemaname = 'public' and tablename = 'ml_user_profiles'
      and policyname = 'ml_user_profiles: own row'
  ) then
    create policy "ml_user_profiles: own row"
      on public.ml_user_profiles for all
      using (auth.uid() = user_id)
      with check (auth.uid() = user_id);
  end if;
end $$;

-- 4. ML Model Versions (Controlled Registry)
create table if not exists public.ml_model_versions (
  id uuid primary key default gen_random_uuid(),
  model_name text not null,
  version text not null,
  metrics jsonb not null default '{}'::jsonb,
  status text not null check (status in ('candidate', 'active', 'archived', 'rejected')),
  is_active boolean not null default false,
  notes text,
  created_at timestamptz not null default now(),
  promoted_at timestamptz,
  unique(model_name, version)
);

alter table public.ml_model_versions enable row level security;

do $$ begin
  if not exists (
    select 1 from pg_policies
    where schemaname = 'public' and tablename = 'ml_model_versions'
      and policyname = 'ml_model_versions: authenticated read'
  ) then
    create policy "ml_model_versions: authenticated read"
      on public.ml_model_versions for select
      to authenticated
      using (true);
  end if;
end $$;

-- Seed baseline model versions idempotently
insert into public.ml_model_versions (model_name, version, metrics, status, is_active, notes, promoted_at)
values
  ('category_classifier', 'v1.0.0-render', '{"accuracy": null}'::jsonb, 'active', true, 'Initial production FastAPI model on Render', now()),
  ('expense_forecaster', 'v1.0.0-render', '{"mae": null}'::jsonb, 'active', true, 'Initial production FastAPI model on Render', now()),
  ('anomaly_detector', 'v1.0.0-render', '{"f1": null}'::jsonb, 'active', true, 'Initial production FastAPI model on Render', now())
on conflict (model_name, version) do nothing;

-- 5. ML Training & Evaluation Events
create table if not exists public.ml_training_events (
  id uuid primary key default gen_random_uuid(),
  model_name text not null,
  candidate_version text not null,
  baseline_version text,
  sample_count integer not null default 0,
  metrics_before jsonb not null default '{}'::jsonb,
  metrics_after jsonb not null default '{}'::jsonb,
  decision text not null check (decision in ('promoted', 'rejected', 'rolled_back')),
  reason text,
  triggered_by text not null default 'manual',
  created_at timestamptz not null default now()
);

alter table public.ml_training_events enable row level security;

do $$ begin
  if not exists (
    select 1 from pg_policies
    where schemaname = 'public' and tablename = 'ml_training_events'
      and policyname = 'ml_training_events: authenticated read'
  ) then
    create policy "ml_training_events: authenticated read"
      on public.ml_training_events for select
      to authenticated
      using (true);
  end if;
end $$;
