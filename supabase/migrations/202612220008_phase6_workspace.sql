-- Foodieclicks Phase 6: Daily Post, AI usage/settings, plans/subscription
-- state (NO payment), profile/restaurant settings, recipe ingredients.
-- Apply AFTER 202612220007 (HR). Together 005+006+007+008 complete the
-- backend plan phases 3-7; payment provider and AI generation stay out.
-- Decisions enforced server-side:
--   * Plans: owner-only state changes, every change is a subscription
--     event with amount 0 (no payment taken, no card data stored anywhere;
--     the demo payment-method UI is disabled in real sessions).
--   * Daily Post: owner/manager write, members read; guests see the hero
--     only when the restaurant is published, the post is published, its
--     date has arrived in the restaurant timezone, and the plan includes
--     Daily Post (Menu plan upward).
--   * AI: metering only, photos only, NO video kind exists. Assistant = 1
--     unit, image = 5 units (approved UI). Monthly limit + on/off switches
--     are owner/manager settings; usage events store kind/units only,
--     never prompt or message text. Chat messages stay in the session.
--   * Profile: owner-only save (slug unique, logo/cover are storage paths
--     in restaurant-public; publicVisible maps to is_published so the
--     profile checkbox and the publish toggle can never disagree).
--   * Recipes: menu_items <-> stock_items qty-per-dish, synced atomically
--     inside sync_menu; guests and cashier/viewer/accountant payloads
--     never contain ingredients (recipe cost follows supplierCosts in UI);
--     a stock item used in a recipe cannot be archived. Order completion
--     deduction already flows through record_consumption (once per
--     order+item+kind, Phase 3).
--   * Branding/CMS/portfolio/billing-docs/support-request sections sync
--     as validated JSON sections (owner/manager), size-capped.

begin;

-- ------------------------------------------------------- profile columns
alter table public.restaurants
  add column if not exists slogan_ar      text check (slogan_ar is null or char_length(slogan_ar) <= 240),
  add column if not exists description_en text check (description_en is null or char_length(description_en) <= 2000),
  add column if not exists description_ar text check (description_ar is null or char_length(description_ar) <= 2000),
  add column if not exists whatsapp       text check (whatsapp is null or char_length(whatsapp) <= 32),
  add column if not exists email          text check (email is null or char_length(email) <= 200),
  add column if not exists address_ar     text check (address_ar is null or char_length(address_ar) <= 400),
  add column if not exists city_ar        text check (city_ar is null or char_length(city_ar) <= 120),
  add column if not exists opening_time   time,
  add column if not exists closing_time   time,
  add column if not exists open_days_en   text check (open_days_en is null or char_length(open_days_en) <= 120),
  add column if not exists open_days_ar   text check (open_days_ar is null or char_length(open_days_ar) <= 120);
grant update (slogan_ar, description_en, description_ar, whatsapp, email,
              address_ar, city_ar, opening_time, closing_time,
              open_days_en, open_days_ar)
  on public.restaurants to authenticated;

alter table public.profiles
  add column if not exists notifications_enabled boolean not null default true;
grant update (notifications_enabled) on public.profiles to authenticated;

-- ----------------------------------------------------------------- tables
create table if not exists public.subscriptions (
  restaurant_id       uuid primary key references public.restaurants(id) on delete cascade,
  plan_id             text not null default 'emenu'
                      check (plan_id in ('emenu','menu','growth','pro')),
  cycle               text not null default 'monthly'
                      check (cycle in ('monthly','yearly')),
  status              text not null default 'active'
                      check (status in ('active','trialing','past_due','cancelled')),
  current_period_start date not null default current_date,
  renewal_date        date,
  cancel_at_period_end boolean not null default false,
  updated_by          uuid references auth.users(id) on delete set null,
  created_at          timestamptz not null default now(),
  updated_at          timestamptz not null default now()
);

create table if not exists public.subscription_events (
  id            uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants(id) on delete cascade,
  event_type    text not null check (event_type in
                  ('created','plan_changed','cycle_changed','cancel_scheduled','resumed')),
  from_plan     text check (from_plan is null or from_plan in ('emenu','menu','growth','pro')),
  to_plan       text check (to_plan is null or to_plan in ('emenu','menu','growth','pro')),
  cycle         text check (cycle is null or cycle in ('monthly','yearly')),
  -- No payment provider is connected: amount is always 0, status is
  -- 'recorded', never 'paid'. Card data is never stored.
  amount        numeric(12,2) not null default 0 check (amount = 0),
  status        text not null default 'recorded' check (status = 'recorded'),
  created_by    uuid references auth.users(id) on delete set null,
  created_at    timestamptz not null default now()
);
create index if not exists subscription_events_restaurant_idx
  on public.subscription_events(restaurant_id, created_at desc);

create table if not exists public.daily_posts (
  id            uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants(id) on delete cascade,
  client_ref    text check (client_ref is null or char_length(client_ref) <= 120),
  is_current    boolean not null default false,
  menu_item_id  uuid,
  headline      text not null default 'item'
                check (headline in ('item','popular','offer','favourite')),
  caption_en    text not null default '' check (char_length(caption_en) <= 1000),
  caption_ar    text not null default '' check (char_length(caption_ar) <= 1000),
  image_url     text check (image_url is null or char_length(image_url) <= 2000000),
  post_date     date,
  post_time     time,
  channel       text not null default '' check (char_length(channel) <= 60),
  status        text not null default 'hidden'
                check (status in ('published','hidden','scheduled','posted')),
  is_published  boolean not null default false,
  created_by    uuid references auth.users(id) on delete set null,
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now(),
  unique (id, restaurant_id),
  foreign key (menu_item_id, restaurant_id)
    references public.menu_items(id, restaurant_id) on delete set null
);
create unique index if not exists daily_posts_one_current_uidx
  on public.daily_posts(restaurant_id) where is_current;
create unique index if not exists daily_posts_client_ref_uidx
  on public.daily_posts(restaurant_id, client_ref) where client_ref is not null;
create index if not exists daily_posts_restaurant_idx
  on public.daily_posts(restaurant_id, post_date desc);

create table if not exists public.ai_settings (
  restaurant_id       uuid primary key references public.restaurants(id) on delete cascade,
  assistant_enabled   boolean not null default true,
  image_studio_enabled boolean not null default true,
  monthly_limit       integer not null default 1000
                      check (monthly_limit between 0 and 100000),
  updated_by          uuid references auth.users(id) on delete set null,
  updated_at          timestamptz not null default now()
);

create table if not exists public.ai_usage_events (
  id            uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants(id) on delete cascade,
  user_id       uuid references auth.users(id) on delete set null,
  -- Photos only: there is deliberately no 'video' kind.
  kind          text not null check (kind in ('assistant','image')),
  units         integer not null check (units between 1 and 100),
  usage_month   date not null,
  created_at    timestamptz not null default now()
);
create index if not exists ai_usage_restaurant_month_idx
  on public.ai_usage_events(restaurant_id, usage_month);

create table if not exists public.ai_prompts (
  id            uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants(id) on delete cascade,
  client_ref    text check (client_ref is null or char_length(client_ref) <= 120),
  name_en text not null default '' check (char_length(name_en) <= 200),
  name_ar text not null default '' check (char_length(name_ar) <= 200),
  prompt_en text not null default '' check (char_length(prompt_en) <= 2000),
  prompt_ar text not null default '' check (char_length(prompt_ar) <= 2000),
  style_en text not null default '' check (char_length(style_en) <= 120),
  style_ar text not null default '' check (char_length(style_ar) <= 120),
  size text not null default '4:5' check (size in ('1:1','4:5','9:16','16:9')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (id, restaurant_id)
);
create unique index if not exists ai_prompts_client_ref_uidx
  on public.ai_prompts(restaurant_id, client_ref) where client_ref is not null;

create table if not exists public.ai_art_items (
  id            uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants(id) on delete cascade,
  client_ref    text check (client_ref is null or char_length(client_ref) <= 120),
  prompt_en text not null default '' check (char_length(prompt_en) <= 2000),
  prompt_ar text not null default '' check (char_length(prompt_ar) <= 2000),
  style_en text not null default '' check (char_length(style_en) <= 120),
  style_ar text not null default '' check (char_length(style_ar) <= 120),
  size text not null default '4:5' check (size in ('1:1','4:5','9:16','16:9')),
  image_url text check (image_url is null or char_length(image_url) <= 2000000),
  favorite boolean not null default false,
  source text not null default 'generated' check (source in ('generated','upload')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (id, restaurant_id)
);
create unique index if not exists ai_art_items_client_ref_uidx
  on public.ai_art_items(restaurant_id, client_ref) where client_ref is not null;

create table if not exists public.recipe_ingredients (
  restaurant_id uuid not null references public.restaurants(id) on delete cascade,
  menu_item_id  uuid not null,
  stock_item_id uuid not null,
  qty_per_dish  numeric(14,3) not null check (qty_per_dish > 0),
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now(),
  primary key (menu_item_id, stock_item_id),
  foreign key (menu_item_id, restaurant_id)
    references public.menu_items(id, restaurant_id) on delete cascade,
  foreign key (stock_item_id, restaurant_id)
    references public.stock_items(id, restaurant_id) on delete cascade
);
create index if not exists recipe_ingredients_stock_idx
  on public.recipe_ingredients(stock_item_id);

create table if not exists public.restaurant_settings (
  restaurant_id    uuid primary key references public.restaurants(id) on delete cascade,
  branding         jsonb not null default '{}'::jsonb,
  cms              jsonb not null default '[]'::jsonb,
  portfolio        jsonb not null default '[]'::jsonb,
  billing_docs     jsonb not null default '[]'::jsonb,
  support_requests jsonb not null default '[]'::jsonb,
  updated_by       uuid references auth.users(id) on delete set null,
  updated_at       timestamptz not null default now()
);

drop trigger if exists subscriptions_touch on public.subscriptions;
create trigger subscriptions_touch before update on public.subscriptions
  for each row execute function public.touch_updated_at();
drop trigger if exists daily_posts_touch on public.daily_posts;
create trigger daily_posts_touch before update on public.daily_posts
  for each row execute function public.touch_updated_at();
drop trigger if exists ai_settings_touch on public.ai_settings;
create trigger ai_settings_touch before update on public.ai_settings
  for each row execute function public.touch_updated_at();
drop trigger if exists ai_prompts_touch on public.ai_prompts;
create trigger ai_prompts_touch before update on public.ai_prompts
  for each row execute function public.touch_updated_at();
drop trigger if exists ai_art_items_touch on public.ai_art_items;
create trigger ai_art_items_touch before update on public.ai_art_items
  for each row execute function public.touch_updated_at();
drop trigger if exists recipe_ingredients_touch on public.recipe_ingredients;
create trigger recipe_ingredients_touch before update on public.recipe_ingredients
  for each row execute function public.touch_updated_at();
drop trigger if exists restaurant_settings_touch on public.restaurant_settings;
create trigger restaurant_settings_touch before update on public.restaurant_settings
  for each row execute function public.touch_updated_at();

-- ---------------------------------------------------------------- helpers
-- Plan entitlements mirror PLANS in the approved UI.
create or replace function public.plan_features(p_plan_id text)
returns jsonb language sql immutable set search_path = '' as $$
  select case p_plan_id
    when 'emenu' then '{"menu":true,"orders":false,"accounting":false,"hr":false,"stock":false,"dailyPost":false,"ai":false,"admin":false}'::jsonb
    when 'menu' then '{"menu":true,"orders":true,"accounting":false,"hr":false,"stock":false,"dailyPost":true,"ai":false,"admin":false}'::jsonb
    when 'growth' then '{"menu":true,"orders":true,"accounting":true,"hr":true,"stock":true,"dailyPost":true,"ai":true,"admin":false}'::jsonb
    when 'pro' then '{"menu":true,"orders":true,"accounting":true,"hr":true,"stock":true,"dailyPost":true,"ai":true,"admin":true}'::jsonb
    else '{"menu":true,"orders":false,"accounting":false,"hr":false,"stock":false,"dailyPost":false,"ai":false,"admin":false}'::jsonb
  end
$$;

create or replace function public.ensure_subscription(p_restaurant_id uuid)
returns public.subscriptions language plpgsql security definer
set search_path = '' as $$
declare v_row public.subscriptions;
begin
  insert into public.subscriptions
    (restaurant_id, plan_id, cycle, status, current_period_start, renewal_date)
  values (p_restaurant_id, 'emenu', 'monthly', 'active',
          public.restaurant_today(p_restaurant_id),
          public.restaurant_today(p_restaurant_id) + interval '1 month')
  on conflict (restaurant_id) do nothing;
  select * into v_row from public.subscriptions
   where restaurant_id = p_restaurant_id;
  return v_row;
end $$;

create or replace function public.plan_allows(
  p_restaurant_id uuid, p_feature text)
returns boolean language sql stable security definer set search_path = '' as $$
  select coalesce((public.plan_features(coalesce(
    (select plan_id from public.subscriptions
      where restaurant_id = p_restaurant_id), 'emenu'))
    ->> p_feature)::boolean, false)
$$;

create or replace function public.ai_used_this_month(p_restaurant_id uuid)
returns integer language sql stable security definer set search_path = '' as $$
  select coalesce(sum(units), 0)::integer from public.ai_usage_events
   where restaurant_id = p_restaurant_id
     and usage_month = date_trunc('month',
           public.restaurant_today(p_restaurant_id))::date
$$;

revoke all on function public.plan_features(text),
  public.ensure_subscription(uuid), public.plan_allows(uuid, text),
  public.ai_used_this_month(uuid)
  from public, anon, authenticated;

-- -------------------------------------------------------------------- RLS
alter table public.subscriptions       enable row level security;
alter table public.subscription_events enable row level security;
alter table public.daily_posts         enable row level security;
alter table public.ai_settings         enable row level security;
alter table public.ai_usage_events     enable row level security;
alter table public.ai_prompts          enable row level security;
alter table public.ai_art_items        enable row level security;
alter table public.recipe_ingredients  enable row level security;
alter table public.restaurant_settings enable row level security;

revoke all on public.subscriptions, public.subscription_events,
  public.daily_posts, public.ai_settings, public.ai_usage_events,
  public.ai_prompts, public.ai_art_items, public.recipe_ingredients,
  public.restaurant_settings from anon, authenticated;

-- Safe direct reads only; every write goes through the RPCs below.
-- restaurant_settings / subscription_events / ai_usage_events have no
-- client grant at all (billing docs and usage detail stay RPC-scoped).
grant select on public.subscriptions, public.daily_posts to authenticated;
grant select on public.ai_settings, public.ai_prompts, public.ai_art_items,
  public.recipe_ingredients to authenticated;

drop policy if exists subscriptions_select on public.subscriptions;
create policy subscriptions_select on public.subscriptions
  for select to authenticated using (public.is_member(restaurant_id));
drop policy if exists daily_posts_select on public.daily_posts;
create policy daily_posts_select on public.daily_posts
  for select to authenticated using (public.is_member(restaurant_id));
drop policy if exists ai_settings_select on public.ai_settings;
create policy ai_settings_select on public.ai_settings
  for select to authenticated
  using (public.member_role(restaurant_id) in ('owner','manager'));
drop policy if exists ai_prompts_select on public.ai_prompts;
create policy ai_prompts_select on public.ai_prompts
  for select to authenticated
  using (public.member_role(restaurant_id) in ('owner','manager'));
drop policy if exists ai_art_items_select on public.ai_art_items;
create policy ai_art_items_select on public.ai_art_items
  for select to authenticated
  using (public.member_role(restaurant_id) in ('owner','manager'));
drop policy if exists recipe_ingredients_select on public.recipe_ingredients;
create policy recipe_ingredients_select on public.recipe_ingredients
  for select to authenticated
  using (public.member_role(restaurant_id)
         in ('owner','manager','stock_manager'));

-- ------------------------------------------------------------- read model
-- One boot payload for the remaining sections, role-scoped server-side.
create or replace function public.get_workspace(p_restaurant_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_role public.app_role := public.member_role(p_restaurant_id);
  v_sub public.subscriptions;
  v_r public.restaurants;
  v_ai public.ai_settings;
  v_settings public.restaurant_settings;
  v_admin boolean := v_role in ('owner','manager');
begin
  if auth.uid() is null or not public.is_member(p_restaurant_id) then
    raise exception 'not a member of this restaurant' using errcode = '42501';
  end if;
  v_sub := public.ensure_subscription(p_restaurant_id);
  insert into public.ai_settings (restaurant_id) values (p_restaurant_id)
  on conflict do nothing;
  insert into public.restaurant_settings (restaurant_id)
  values (p_restaurant_id) on conflict do nothing;
  select * into v_r from public.restaurants where id = p_restaurant_id;
  select * into v_ai from public.ai_settings
   where restaurant_id = p_restaurant_id;
  select * into v_settings from public.restaurant_settings
   where restaurant_id = p_restaurant_id;

  return jsonb_build_object(
    'permissions', jsonb_build_object('role', v_role,
      'plan', v_sub.plan_id, 'features', public.plan_features(v_sub.plan_id)),
    'profile', jsonb_build_object(
      'nameEn', v_r.name, 'nameAr', coalesce(v_r.name_ar, v_r.name),
      'slug', v_r.slug,
      'tagline', jsonb_build_object('en', coalesce(v_r.slogan, ''),
                                    'ar', coalesce(v_r.slogan_ar, v_r.slogan, '')),
      'description', jsonb_build_object('en', coalesce(v_r.description_en, ''),
                                        'ar', coalesce(v_r.description_ar, '')),
      'phone', coalesce(v_r.phone, ''),
      'whatsapp', coalesce(v_r.whatsapp, v_r.phone, ''),
      'email', coalesce(v_r.email, ''),
      'address', jsonb_build_object('en', coalesce(v_r.address, ''),
                                    'ar', coalesce(v_r.address_ar, v_r.address, '')),
      'city', jsonb_build_object('en', coalesce(v_r.city, ''),
                                 'ar', coalesce(v_r.city_ar, v_r.city, '')),
      'logoPath', v_r.logo_path, 'coverPath', v_r.cover_path,
      'publicVisible', v_r.is_published,
      'opening', coalesce(to_char(v_r.opening_time, 'HH24:MI'), '11:00'),
      'closing', coalesce(to_char(v_r.closing_time, 'HH24:MI'), '23:30'),
      'openDays', jsonb_build_object(
        'en', coalesce(v_r.open_days_en, 'Mon–Sun'),
        'ar', coalesce(v_r.open_days_ar, 'من الاثنين إلى الأحد')),
      'timezone', v_r.timezone, 'currency', v_r.currency,
      'language', coalesce((select locale from public.profiles
                             where id = auth.uid()), 'en'),
      'notifications', coalesce((select notifications_enabled
                                  from public.profiles
                                  where id = auth.uid()), true)),
    'subscription', jsonb_build_object(
      'planId', v_sub.plan_id, 'cycle', v_sub.cycle,
      'status', v_sub.status, 'renewal', v_sub.renewal_date,
      'cancelAtPeriodEnd', v_sub.cancel_at_period_end),
    'billingHistory', case when v_role = 'owner' then coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', e.id,
        'date', (e.created_at at time zone v_r.timezone)::date,
        'title', jsonb_build_object(
          'en', coalesce(e.to_plan, e.from_plan, v_sub.plan_id)
                || ' plan — ' || coalesce(e.cycle, v_sub.cycle)
                || ' (no payment taken)',
          'ar', coalesce(e.to_plan, e.from_plan, v_sub.plan_id)
                || ' — ' || coalesce(e.cycle, v_sub.cycle)
                || ' (دون تحصيل أي مبلغ)'),
        'amount', e.amount, 'status', e.status)
        order by e.created_at desc)
      from public.subscription_events e
      where e.restaurant_id = p_restaurant_id
    ), '[]'::jsonb) else '[]'::jsonb end,
    'dailyPost', coalesce((
      select jsonb_build_object(
        'itemId', d.menu_item_id, 'headline', d.headline,
        'caption', jsonb_build_object('en', d.caption_en, 'ar', d.caption_ar),
        'image', coalesce(d.image_url, ''), 'date', d.post_date,
        'published', d.is_published)
      from public.daily_posts d
      where d.restaurant_id = p_restaurant_id and d.is_current
    ), jsonb_build_object('itemId', null, 'headline', 'item',
      'caption', jsonb_build_object('en', '', 'ar', ''),
      'image', '', 'date', null, 'published', false)),
    'posts', case when v_role in ('owner','manager','viewer') then coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', coalesce(d.client_ref, d.id::text),
        'date', d.post_date,
        'time', coalesce(to_char(d.post_time, 'HH24:MI'), ''),
        'channel', d.channel,
        'caption', jsonb_build_object('en', d.caption_en, 'ar', d.caption_ar),
        'image', coalesce(d.image_url, ''), 'status', d.status)
        order by d.post_date desc nulls last, d.created_at desc)
      from public.daily_posts d
      where d.restaurant_id = p_restaurant_id and not d.is_current
    ), '[]'::jsonb) else '[]'::jsonb end,
    'ai', jsonb_build_object(
      'used', public.ai_used_this_month(p_restaurant_id),
      'limit', case when public.plan_allows(p_restaurant_id, 'ai')
                    then v_ai.monthly_limit else 0 end,
      'settings', jsonb_build_object(
        'assistantEnabled', v_ai.assistant_enabled,
        'imageStudioEnabled', v_ai.image_studio_enabled,
        'monthlyLimit', v_ai.monthly_limit),
      'messages', '[]'::jsonb),
    'prompts', case when v_admin then coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', coalesce(p.client_ref, p.id::text),
        'name', jsonb_build_object('en', p.name_en, 'ar', p.name_ar),
        'prompt', jsonb_build_object('en', p.prompt_en, 'ar', p.prompt_ar),
        'style', jsonb_build_object('en', p.style_en, 'ar', p.style_ar),
        'size', p.size) order by p.created_at desc)
      from public.ai_prompts p where p.restaurant_id = p_restaurant_id
    ), '[]'::jsonb) else '[]'::jsonb end,
    'art', case when v_admin then coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', coalesce(a.client_ref, a.id::text),
        'prompt', jsonb_build_object('en', a.prompt_en, 'ar', a.prompt_ar),
        'style', jsonb_build_object('en', a.style_en, 'ar', a.style_ar),
        'size', a.size, 'image', coalesce(a.image_url, ''),
        'favorite', a.favorite, 'source', a.source)
        order by a.created_at desc)
      from public.ai_art_items a where a.restaurant_id = p_restaurant_id
    ), '[]'::jsonb) else '[]'::jsonb end,
    'settings', case when v_admin then jsonb_build_object(
        'branding', v_settings.branding, 'cms', v_settings.cms,
        'portfolio', v_settings.portfolio, 'docs', v_settings.billing_docs,
        'supportRequests', v_settings.support_requests)
      else jsonb_build_object('branding', '{}'::jsonb, 'cms', '[]'::jsonb,
        'portfolio', '[]'::jsonb, 'docs', '[]'::jsonb,
        'supportRequests', '[]'::jsonb) end,
    'members', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', m.id, 'userId', m.user_id,
        'name', coalesce(nullif(p.display_name, ''), u.email),
        'email', case when v_role = 'owner' then u.email else '' end,
        'role', case m.role when 'hr_manager' then 'hrManager'
                            when 'stock_manager' then 'stockManager'
                            else m.role::text end,
        'grants', m.grants,
        'status', case when m.status = 'active' then 'approved'
                       else 'blocked' end)
        order by (m.role = 'owner') desc, m.joined_at)
      from public.memberships m
      join auth.users u on u.id = m.user_id
      left join public.profiles p on p.id = m.user_id
      where m.restaurant_id = p_restaurant_id
    ), '[]'::jsonb),
    'audit', case when v_role = 'owner' then coalesce((
      select jsonb_agg(row_json order by created_at desc) from (
        select a.created_at, jsonb_build_object(
          'id', a.id,
          'date', to_char(a.created_at at time zone v_r.timezone,
                          'YYYY-MM-DD HH24:MI'),
          'actor', jsonb_build_object(
            'en', coalesce(nullif(p.display_name, ''), 'Member'),
            'ar', coalesce(nullif(p.display_name, ''), 'عضو')),
          'action', jsonb_build_object('en', a.action, 'ar', a.action)
        ) as row_json
        from public.audit_log a
        left join public.profiles p on p.id = a.actor_user_id
        where a.restaurant_id = p_restaurant_id
        order by a.created_at desc limit 50
      ) recent
    ), '[]'::jsonb) else '[]'::jsonb end);
end $$;

-- --------------------------------------------------------------- profile
create or replace function public.save_profile(
  p_restaurant_id uuid, p_payload jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_r public.restaurants;
  v_slug text := lower(trim(coalesce(p_payload ->> 'slug', '')));
begin
  if not public.is_owner(p_restaurant_id) then
    raise exception 'only the owner can save the restaurant profile'
      using errcode = '42501';
  end if;
  select * into v_r from public.restaurants where id = p_restaurant_id;
  if coalesce(trim(p_payload ->> 'nameEn'), '') = '' then
    raise exception 'restaurant name is required' using errcode = '22023';
  end if;
  if v_slug !~ '^[a-z0-9]+(-[a-z0-9]+)*$'
     or char_length(v_slug) not between 3 and 63 then
    raise exception 'restaurant link (slug) must be lowercase letters, numbers and dashes'
      using errcode = '22023';
  end if;
  update public.restaurants set
    name = trim(p_payload ->> 'nameEn'),
    name_ar = nullif(trim(coalesce(p_payload ->> 'nameAr', '')), ''),
    slug = v_slug,
    slogan = nullif(trim(coalesce(p_payload #>> '{tagline,en}', '')), ''),
    slogan_ar = nullif(trim(coalesce(p_payload #>> '{tagline,ar}', '')), ''),
    description_en = nullif(trim(coalesce(p_payload #>> '{description,en}', '')), ''),
    description_ar = nullif(trim(coalesce(p_payload #>> '{description,ar}', '')), ''),
    phone = nullif(trim(coalesce(p_payload ->> 'phone', '')), ''),
    whatsapp = nullif(trim(coalesce(p_payload ->> 'whatsapp', '')), ''),
    email = nullif(trim(coalesce(p_payload ->> 'email', '')), ''),
    address = nullif(trim(coalesce(p_payload #>> '{address,en}', '')), ''),
    address_ar = nullif(trim(coalesce(p_payload #>> '{address,ar}', '')), ''),
    city = nullif(trim(coalesce(p_payload #>> '{city,en}', '')), ''),
    city_ar = nullif(trim(coalesce(p_payload #>> '{city,ar}', '')), ''),
    opening_time = nullif(p_payload ->> 'opening', '')::time,
    closing_time = nullif(p_payload ->> 'closing', '')::time,
    open_days_en = nullif(trim(coalesce(p_payload #>> '{openDays,en}', '')), ''),
    open_days_ar = nullif(trim(coalesce(p_payload #>> '{openDays,ar}', '')), ''),
    timezone = coalesce(nullif(trim(p_payload ->> 'timezone'), ''), timezone),
    logo_path = case when p_payload ? 'logoPath'
                     then nullif(p_payload ->> 'logoPath', '')
                     else logo_path end,
    cover_path = case when p_payload ? 'coverPath'
                      then nullif(p_payload ->> 'coverPath', '')
                      else cover_path end,
    is_published = coalesce((p_payload ->> 'publicVisible')::boolean,
                            is_published)
  where id = p_restaurant_id
  returning * into v_r;
  -- Guest WhatsApp follows the profile number.
  insert into public.menu_settings (restaurant_id, whatsapp)
  values (p_restaurant_id, v_r.whatsapp)
  on conflict (restaurant_id) do update set whatsapp = excluded.whatsapp;
  if p_payload ? 'language' or p_payload ? 'notifications' then
    update public.profiles set
      locale = case when p_payload ->> 'language' in ('en','ar')
                    then p_payload ->> 'language' else locale end,
      notifications_enabled = coalesce(
        (p_payload ->> 'notifications')::boolean, notifications_enabled)
    where id = auth.uid();
  end if;
  perform public.write_audit(p_restaurant_id, 'profile.saved',
    'restaurant', p_restaurant_id::text,
    jsonb_build_object('slug', v_r.slug, 'published', v_r.is_published));
  return jsonb_build_object('saved', true, 'slug', v_r.slug,
    'isPublished', v_r.is_published);
exception when unique_violation then
  raise exception 'that restaurant link (slug) is already taken'
    using errcode = '23505';
end $$;

-- ----------------------------------------------------------- subscription
create or replace function public.set_subscription(
  p_restaurant_id uuid, p_payload jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_before public.subscriptions;
  v_after public.subscriptions;
  v_plan text := coalesce(nullif(p_payload ->> 'planId', ''), '');
  v_cycle text := coalesce(nullif(p_payload ->> 'cycle', ''), '');
  v_cancel boolean := coalesce((p_payload ->> 'cancelAtPeriodEnd')::boolean,
                               false);
  v_today date := public.restaurant_today(p_restaurant_id);
begin
  if not public.is_owner(p_restaurant_id) then
    raise exception 'only the owner can change the plan' using errcode = '42501';
  end if;
  v_before := public.ensure_subscription(p_restaurant_id);
  if v_plan = '' then v_plan := v_before.plan_id; end if;
  if v_cycle = '' then v_cycle := v_before.cycle; end if;
  if v_plan not in ('emenu','menu','growth','pro')
     or v_cycle not in ('monthly','yearly') then
    raise exception 'invalid plan or cycle' using errcode = '22023';
  end if;
  update public.subscriptions set
    plan_id = v_plan, cycle = v_cycle,
    status = 'active', cancel_at_period_end = v_cancel,
    current_period_start = case
      when v_plan <> v_before.plan_id or v_cycle <> v_before.cycle
      then v_today else current_period_start end,
    renewal_date = case
      when v_plan <> v_before.plan_id or v_cycle <> v_before.cycle
      then v_today + case when v_cycle = 'yearly'
                          then interval '1 year' else interval '1 month' end
      else renewal_date end,
    updated_by = auth.uid()
  where restaurant_id = p_restaurant_id
  returning * into v_after;
  insert into public.subscription_events
    (restaurant_id, event_type, from_plan, to_plan, cycle, created_by)
  values (p_restaurant_id,
    case when v_plan <> v_before.plan_id then 'plan_changed'
         when v_cycle <> v_before.cycle then 'cycle_changed'
         when v_cancel and not v_before.cancel_at_period_end
           then 'cancel_scheduled'
         when not v_cancel and v_before.cancel_at_period_end then 'resumed'
         else 'plan_changed' end,
    v_before.plan_id, v_plan, v_cycle, auth.uid());
  perform public.write_audit(p_restaurant_id, 'subscription.changed',
    'subscription', p_restaurant_id::text,
    jsonb_build_object('from', v_before.plan_id, 'to', v_plan,
                       'cycle', v_cycle, 'cancelAtPeriodEnd', v_cancel));
  return jsonb_build_object('planId', v_after.plan_id,
    'cycle', v_after.cycle, 'status', v_after.status,
    'renewal', v_after.renewal_date,
    'cancelAtPeriodEnd', v_after.cancel_at_period_end);
end $$;

-- -------------------------------------------------------------- daily post
create or replace function public.save_daily_post(
  p_restaurant_id uuid, p_payload jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_dp jsonb := coalesce(p_payload -> 'dailyPost', '{}'::jsonb);
  v_post jsonb;
  v_item uuid;
  v_published boolean := coalesce((v_dp ->> 'published')::boolean, false);
begin
  if public.member_role(p_restaurant_id) not in ('owner','manager') then
    raise exception 'Daily Post needs owner or manager' using errcode = '42501';
  end if;
  if v_published and not public.plan_allows(p_restaurant_id, 'dailyPost') then
    raise exception 'Daily Post is included from the Menu plan upward'
      using errcode = '42501';
  end if;
  if (v_dp ->> 'itemId') ~ '^[0-9a-fA-F-]{36}$' then
    select id into v_item from public.menu_items
     where id = (v_dp ->> 'itemId')::uuid
       and restaurant_id = p_restaurant_id;
  end if;
  insert into public.daily_posts as d (
    restaurant_id, is_current, menu_item_id, headline, caption_en,
    caption_ar, image_url, post_date, is_published, status, created_by)
  values (
    p_restaurant_id, true, v_item,
    case when v_dp ->> 'headline' in ('item','popular','offer','favourite')
         then v_dp ->> 'headline' else 'item' end,
    coalesce(v_dp #>> '{caption,en}', ''),
    coalesce(v_dp #>> '{caption,ar}', ''),
    nullif(v_dp ->> 'image', ''),
    nullif(v_dp ->> 'date', '')::date,
    v_published,
    case when v_published then 'published' else 'hidden' end,
    auth.uid())
  on conflict (restaurant_id) where is_current do update set
    menu_item_id = excluded.menu_item_id,
    headline = excluded.headline,
    caption_en = excluded.caption_en, caption_ar = excluded.caption_ar,
    image_url = excluded.image_url, post_date = excluded.post_date,
    is_published = excluded.is_published, status = excluded.status;
  -- Previous posts: replace the history set with the approved-UI list.
  if jsonb_typeof(coalesce(p_payload -> 'posts', '[]'::jsonb)) = 'array' then
    delete from public.daily_posts
     where restaurant_id = p_restaurant_id and not is_current;
    for v_post in select * from jsonb_array_elements(
                    coalesce(p_payload -> 'posts', '[]'::jsonb)) loop
      insert into public.daily_posts (
        restaurant_id, client_ref, is_current, caption_en, caption_ar,
        image_url, post_date, post_time, channel, status, is_published,
        created_by)
      values (
        p_restaurant_id,
        nullif(trim(coalesce(v_post ->> 'id', '')), ''), false,
        coalesce(v_post #>> '{caption,en}', ''),
        coalesce(v_post #>> '{caption,ar}', ''),
        nullif(v_post ->> 'image', ''),
        nullif(v_post ->> 'date', '')::date,
        nullif(v_post ->> 'time', '')::time,
        coalesce(v_post ->> 'channel', ''),
        case when v_post ->> 'status' in
                  ('published','hidden','scheduled','posted')
             then v_post ->> 'status' else 'scheduled' end,
        coalesce(v_post ->> 'status', '') in ('published','posted'),
        auth.uid())
      on conflict (restaurant_id, client_ref) where client_ref is not null
      do nothing;
    end loop;
  end if;
  perform public.write_audit(p_restaurant_id, 'daily_post.saved',
    'daily_post', p_restaurant_id::text,
    jsonb_build_object('published', v_published));
  return jsonb_build_object('saved', true, 'published', v_published);
end $$;

-- --------------------------------------------------------------------- AI
create or replace function public.save_ai_settings(
  p_restaurant_id uuid, p_payload jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_row public.ai_settings;
begin
  if public.member_role(p_restaurant_id) not in ('owner','manager') then
    raise exception 'AI settings need owner or manager' using errcode = '42501';
  end if;
  insert into public.ai_settings as s (
    restaurant_id, assistant_enabled, image_studio_enabled, monthly_limit,
    updated_by)
  values (p_restaurant_id,
    coalesce((p_payload ->> 'assistantEnabled')::boolean, true),
    coalesce((p_payload ->> 'imageStudioEnabled')::boolean, true),
    least(100000, greatest(0,
      coalesce((p_payload ->> 'monthlyLimit')::integer, 1000))),
    auth.uid())
  on conflict (restaurant_id) do update set
    assistant_enabled = excluded.assistant_enabled,
    image_studio_enabled = excluded.image_studio_enabled,
    monthly_limit = excluded.monthly_limit,
    updated_by = excluded.updated_by
  returning * into v_row;
  perform public.write_audit(p_restaurant_id, 'ai.settings_saved',
    'ai_settings', p_restaurant_id::text,
    jsonb_build_object('monthlyLimit', v_row.monthly_limit));
  return jsonb_build_object('assistantEnabled', v_row.assistant_enabled,
    'imageStudioEnabled', v_row.image_studio_enabled,
    'monthlyLimit', v_row.monthly_limit);
end $$;

-- Metering only: records kind + units, enforces plan, switches and the
-- monthly limit. No prompt/message text is accepted or stored.
create or replace function public.record_ai_usage(
  p_restaurant_id uuid, p_kind text, p_units integer)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_settings public.ai_settings;
  v_used integer;
begin
  if public.member_role(p_restaurant_id) not in ('owner','manager') then
    raise exception 'AI tools need owner or manager' using errcode = '42501';
  end if;
  if p_kind not in ('assistant','image') then
    raise exception 'AI generation is photos only; video is not available'
      using errcode = '22023';
  end if;
  if not public.plan_allows(p_restaurant_id, 'ai') then
    raise exception 'AI tools are included from the Growth plan upward'
      using errcode = '42501';
  end if;
  insert into public.ai_settings (restaurant_id) values (p_restaurant_id)
  on conflict do nothing;
  select * into v_settings from public.ai_settings
   where restaurant_id = p_restaurant_id for update;
  if (p_kind = 'assistant' and not v_settings.assistant_enabled)
     or (p_kind = 'image' and not v_settings.image_studio_enabled) then
    raise exception 'this AI tool is switched off in AI settings'
      using errcode = '42501';
  end if;
  v_used := public.ai_used_this_month(p_restaurant_id);
  if v_used + greatest(1, coalesce(p_units, 1)) > v_settings.monthly_limit then
    raise exception 'AI monthly limit reached' using errcode = 'P0001';
  end if;
  insert into public.ai_usage_events
    (restaurant_id, user_id, kind, units, usage_month)
  values (p_restaurant_id, auth.uid(), p_kind,
          greatest(1, coalesce(p_units, 1)),
          date_trunc('month', public.restaurant_today(p_restaurant_id))::date);
  return jsonb_build_object(
    'used', public.ai_used_this_month(p_restaurant_id),
    'limit', v_settings.monthly_limit);
end $$;

create or replace function public.save_ai_library(
  p_restaurant_id uuid, p_payload jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_row jsonb;
begin
  if public.member_role(p_restaurant_id) not in ('owner','manager') then
    raise exception 'AI library needs owner or manager' using errcode = '42501';
  end if;
  if jsonb_typeof(coalesce(p_payload -> 'prompts', '[]'::jsonb)) = 'array' then
    delete from public.ai_prompts where restaurant_id = p_restaurant_id;
    for v_row in select * from jsonb_array_elements(
                   coalesce(p_payload -> 'prompts', '[]'::jsonb)) loop
      insert into public.ai_prompts (
        restaurant_id, client_ref, name_en, name_ar, prompt_en, prompt_ar,
        style_en, style_ar, size)
      values (p_restaurant_id,
        nullif(trim(coalesce(v_row ->> 'id', '')), ''),
        coalesce(v_row #>> '{name,en}', ''), coalesce(v_row #>> '{name,ar}', ''),
        coalesce(v_row #>> '{prompt,en}', ''),
        coalesce(v_row #>> '{prompt,ar}', ''),
        coalesce(v_row #>> '{style,en}', ''),
        coalesce(v_row #>> '{style,ar}', ''),
        case when v_row ->> 'size' in ('1:1','4:5','9:16','16:9')
             then v_row ->> 'size' else '4:5' end)
      on conflict (restaurant_id, client_ref) where client_ref is not null
      do nothing;
    end loop;
  end if;
  if jsonb_typeof(coalesce(p_payload -> 'art', '[]'::jsonb)) = 'array' then
    delete from public.ai_art_items where restaurant_id = p_restaurant_id;
    for v_row in select * from jsonb_array_elements(
                   coalesce(p_payload -> 'art', '[]'::jsonb)) loop
      insert into public.ai_art_items (
        restaurant_id, client_ref, prompt_en, prompt_ar, style_en, style_ar,
        size, image_url, favorite, source)
      values (p_restaurant_id,
        nullif(trim(coalesce(v_row ->> 'id', '')), ''),
        coalesce(v_row #>> '{prompt,en}', ''),
        coalesce(v_row #>> '{prompt,ar}', ''),
        coalesce(v_row #>> '{style,en}', ''),
        coalesce(v_row #>> '{style,ar}', ''),
        case when v_row ->> 'size' in ('1:1','4:5','9:16','16:9')
             then v_row ->> 'size' else '4:5' end,
        nullif(v_row ->> 'image', ''),
        coalesce((v_row ->> 'favorite')::boolean, false),
        case when v_row ->> 'source' = 'upload' then 'upload'
             else 'generated' end)
      on conflict (restaurant_id, client_ref) where client_ref is not null
      do nothing;
    end loop;
  end if;
  return jsonb_build_object('saved', true);
end $$;

-- ------------------------------------------------------- restaurant settings
create or replace function public.save_restaurant_settings(
  p_restaurant_id uuid, p_payload jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
begin
  if public.member_role(p_restaurant_id) not in ('owner','manager') then
    raise exception 'restaurant settings need owner or manager'
      using errcode = '42501';
  end if;
  if length(coalesce(p_payload, '{}'::jsonb)::text) > 4000000 then
    raise exception 'settings payload is too large' using errcode = '22023';
  end if;
  insert into public.restaurant_settings as s (
    restaurant_id, branding, cms, portfolio, billing_docs,
    support_requests, updated_by)
  values (p_restaurant_id,
    coalesce(p_payload -> 'branding', '{}'::jsonb),
    coalesce(p_payload -> 'cms', '[]'::jsonb),
    coalesce(p_payload -> 'portfolio', '[]'::jsonb),
    coalesce(p_payload -> 'docs', '[]'::jsonb),
    coalesce(p_payload -> 'supportRequests', '[]'::jsonb),
    auth.uid())
  on conflict (restaurant_id) do update set
    branding = case when p_payload ? 'branding'
                    then excluded.branding else s.branding end,
    cms = case when p_payload ? 'cms' then excluded.cms else s.cms end,
    portfolio = case when p_payload ? 'portfolio'
                     then excluded.portfolio else s.portfolio end,
    billing_docs = case when p_payload ? 'docs'
                        then excluded.billing_docs else s.billing_docs end,
    support_requests = case when p_payload ? 'supportRequests'
                            then excluded.support_requests
                            else s.support_requests end,
    updated_by = excluded.updated_by;
  perform public.write_audit(p_restaurant_id, 'settings.saved',
    'restaurant_settings', p_restaurant_id::text, '{}'::jsonb);
  return jsonb_build_object('saved', true);
end $$;

-- ------------------------------------------- menu_json + recipe ingredients
-- Identical to Phase 2 except items gain recipe_ingredients for internal
-- roles only (owner/manager/stock manager, never guests).
create or replace function public.menu_json(p_restaurant_id uuid, p_public boolean)
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
    'settings', coalesce((
      select jsonb_build_object(
        'currency', s.currency, 'vat_rate', s.vat_rate,
        'vat_inclusive', s.vat_inclusive, 'service_rate', s.service_rate,
        'ordering_enabled', s.ordering_enabled,
        'table_ordering', s.table_ordering,
        'pickup_pay_first', s.pickup_pay_first, 'whatsapp', s.whatsapp)
      from public.menu_settings s where s.restaurant_id = p_restaurant_id
    ), jsonb_build_object(
        'currency', (select currency from public.restaurants where id = p_restaurant_id),
        'vat_rate', 5, 'vat_inclusive', true, 'service_rate', 0,
        'ordering_enabled', true, 'table_ordering', true,
        'pickup_pay_first', false, 'whatsapp', null)),
    'categories', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', c.id, 'name_en', c.name_en, 'name_ar', c.name_ar,
        'image_url', c.image_url, 'is_active', c.is_active,
        'sort_order', c.sort_order) order by c.sort_order, c.created_at)
      from public.menu_categories c
      where c.restaurant_id = p_restaurant_id
        and (not p_public or c.is_active)
    ), '[]'::jsonb),
    'items', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', i.id, 'category_id', i.category_id,
        'name_en', i.name_en, 'name_ar', i.name_ar,
        'desc_en', i.desc_en, 'desc_ar', i.desc_ar,
        'recipe_en', i.recipe_en, 'recipe_ar', i.recipe_ar,
        'price', i.price, 'image_url', i.image_url,
        'is_available', i.is_available, 'is_featured', i.is_featured,
        'allergens', i.allergens, 'spice_level', i.spice_level,
        'prep_minutes', i.prep_minutes, 'sort_order', i.sort_order,
        'options', coalesce((
          select jsonb_agg(jsonb_build_object(
            'id', o.id, 'name_en', o.name_en, 'name_ar', o.name_ar,
            'price_delta', o.price_delta, 'sort_order', o.sort_order)
            order by o.sort_order, o.created_at)
          from public.menu_item_options o where o.item_id = i.id
        ), '[]'::jsonb),
        'recipe_ingredients', case
          when p_public or public.member_role(p_restaurant_id)
               not in ('owner','manager','stock_manager')
          then '[]'::jsonb
          else coalesce((
            select jsonb_agg(jsonb_build_object(
              'stockId', coalesce(s.client_ref, s.id::text),
              'qty', ri.qty_per_dish) order by s.name)
            from public.recipe_ingredients ri
            join public.stock_items s on s.id = ri.stock_item_id
            where ri.menu_item_id = i.id
          ), '[]'::jsonb) end
      ) order by i.sort_order, i.created_at)
      from public.menu_items i
      join public.menu_categories c on c.id = i.category_id
      where i.restaurant_id = p_restaurant_id
        and (not p_public or c.is_active)
    ), '[]'::jsonb)
  )
$$;
revoke all on function public.menu_json(uuid, boolean) from public, anon, authenticated;

-- ---------------------------------------------- sync_menu + recipe sync
-- Identical to Phase 2 except each item's recipe_ingredients set is
-- replaced atomically in the same transaction.
create or replace function public.sync_menu(p_restaurant_id uuid, p_payload jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_settings jsonb := coalesce(p_payload -> 'settings', '{}'::jsonb);
  v_cat jsonb; v_item jsonb; v_opt jsonb;
  v_cat_ids uuid[] := '{}';
  v_item_ids uuid[] := '{}';
  v_cat_id uuid; v_item_id uuid; v_opt_id uuid;
  v_index integer;
  v_ing jsonb; v_stock_id uuid;
begin
  if auth.uid() is null or not public.can_edit_menu(p_restaurant_id) then
    raise exception 'only the owner or a manager can edit the menu'
      using errcode = '42501';
  end if;
  if jsonb_typeof(p_payload) <> 'object'
     or jsonb_typeof(coalesce(p_payload -> 'categories', '[]'::jsonb)) <> 'array'
     or jsonb_typeof(coalesce(p_payload -> 'items', '[]'::jsonb)) <> 'array' then
    raise exception 'invalid menu payload' using errcode = '22023';
  end if;
  if jsonb_array_length(coalesce(p_payload -> 'categories', '[]'::jsonb)) > 200
     or jsonb_array_length(coalesce(p_payload -> 'items', '[]'::jsonb)) > 2000 then
    raise exception 'menu is too large' using errcode = '22023';
  end if;

  insert into public.menu_settings as s (
    restaurant_id, currency, vat_rate, vat_inclusive, service_rate,
    ordering_enabled, table_ordering, pickup_pay_first, whatsapp)
  values (
    p_restaurant_id,
    upper(coalesce(nullif(trim(v_settings ->> 'currency'), ''), 'AED')),
    least(100, greatest(0, coalesce((v_settings ->> 'vat_rate')::numeric, 5))),
    coalesce((v_settings ->> 'vat_inclusive')::boolean, true),
    least(100, greatest(0, coalesce((v_settings ->> 'service_rate')::numeric, 0))),
    coalesce((v_settings ->> 'ordering_enabled')::boolean, true),
    coalesce((v_settings ->> 'table_ordering')::boolean, true),
    coalesce((v_settings ->> 'pickup_pay_first')::boolean, false),
    nullif(trim(coalesce(v_settings ->> 'whatsapp', '')), ''))
  on conflict (restaurant_id) do update set
    currency = excluded.currency, vat_rate = excluded.vat_rate,
    vat_inclusive = excluded.vat_inclusive, service_rate = excluded.service_rate,
    ordering_enabled = excluded.ordering_enabled,
    table_ordering = excluded.table_ordering,
    pickup_pay_first = excluded.pickup_pay_first,
    whatsapp = excluded.whatsapp;

  -- Categories first so items can reference them.
  v_index := 0;
  for v_cat in select * from jsonb_array_elements(
                 coalesce(p_payload -> 'categories', '[]'::jsonb)) loop
    v_cat_id := null;
    if (v_cat ->> 'id') ~ '^[0-9a-fA-F-]{36}$' then
      select id into v_cat_id from public.menu_categories
       where id = (v_cat ->> 'id')::uuid and restaurant_id = p_restaurant_id;
    end if;
    if v_cat_id is null then
      insert into public.menu_categories
        (restaurant_id, name_en, name_ar, image_url, is_active, sort_order)
      values (p_restaurant_id,
        trim(coalesce(v_cat ->> 'name_en', v_cat ->> 'name_ar', '')),
        coalesce(v_cat ->> 'name_ar', ''),
        nullif(v_cat ->> 'image_url', ''),
        coalesce((v_cat ->> 'is_active')::boolean, true),
        coalesce((v_cat ->> 'sort_order')::integer, v_index))
      returning id into v_cat_id;
    else
      update public.menu_categories set
        name_en = trim(coalesce(v_cat ->> 'name_en', name_en)),
        name_ar = coalesce(v_cat ->> 'name_ar', name_ar),
        image_url = nullif(v_cat ->> 'image_url', ''),
        is_active = coalesce((v_cat ->> 'is_active')::boolean, is_active),
        sort_order = coalesce((v_cat ->> 'sort_order')::integer, sort_order)
      where id = v_cat_id;
    end if;
    v_cat_ids := v_cat_ids || v_cat_id;
    v_index := v_index + 1;
  end loop;

  -- Items + options.
  v_index := 0;
  for v_item in select * from jsonb_array_elements(
                  coalesce(p_payload -> 'items', '[]'::jsonb)) loop
    v_cat_id := null;
    if (v_item ->> 'category_id') ~ '^[0-9a-fA-F-]{36}$' then
      select id into v_cat_id from public.menu_categories
       where id = (v_item ->> 'category_id')::uuid
         and restaurant_id = p_restaurant_id;
    end if;
    if v_cat_id is null and (v_item ->> 'category_index') ~ '^[0-9]+$' then
      v_cat_id := v_cat_ids[(v_item ->> 'category_index')::integer + 1];
    end if;
    if v_cat_id is null then
      raise exception 'every dish needs a category in this restaurant'
        using errcode = '22023';
    end if;

    v_item_id := null;
    if (v_item ->> 'id') ~ '^[0-9a-fA-F-]{36}$' then
      select id into v_item_id from public.menu_items
       where id = (v_item ->> 'id')::uuid and restaurant_id = p_restaurant_id;
    end if;
    if v_item_id is null then
      insert into public.menu_items (
        restaurant_id, category_id, name_en, name_ar, desc_en, desc_ar,
        recipe_en, recipe_ar, price, image_url, is_available, is_featured,
        allergens, spice_level, prep_minutes, sort_order)
      values (
        p_restaurant_id, v_cat_id,
        trim(coalesce(v_item ->> 'name_en', v_item ->> 'name_ar', '')),
        coalesce(v_item ->> 'name_ar', ''),
        coalesce(v_item ->> 'desc_en', ''), coalesce(v_item ->> 'desc_ar', ''),
        coalesce(v_item ->> 'recipe_en', ''), coalesce(v_item ->> 'recipe_ar', ''),
        greatest(0, coalesce((v_item ->> 'price')::numeric, 0)),
        nullif(v_item ->> 'image_url', ''),
        coalesce((v_item ->> 'is_available')::boolean, true),
        coalesce((v_item ->> 'is_featured')::boolean, false),
        coalesce((select array_agg(x) from jsonb_array_elements_text(
                    coalesce(v_item -> 'allergens', '[]'::jsonb)) x), '{}'),
        least(3, greatest(0, coalesce((v_item ->> 'spice_level')::integer, 0))),
        least(600, greatest(1, coalesce((v_item ->> 'prep_minutes')::integer, 15))),
        coalesce((v_item ->> 'sort_order')::integer, v_index))
      returning id into v_item_id;
    else
      update public.menu_items set
        category_id = v_cat_id,
        name_en = trim(coalesce(v_item ->> 'name_en', name_en)),
        name_ar = coalesce(v_item ->> 'name_ar', name_ar),
        desc_en = coalesce(v_item ->> 'desc_en', desc_en),
        desc_ar = coalesce(v_item ->> 'desc_ar', desc_ar),
        recipe_en = coalesce(v_item ->> 'recipe_en', recipe_en),
        recipe_ar = coalesce(v_item ->> 'recipe_ar', recipe_ar),
        price = greatest(0, coalesce((v_item ->> 'price')::numeric, price)),
        image_url = nullif(v_item ->> 'image_url', ''),
        is_available = coalesce((v_item ->> 'is_available')::boolean, is_available),
        is_featured = coalesce((v_item ->> 'is_featured')::boolean, is_featured),
        allergens = coalesce((select array_agg(x) from jsonb_array_elements_text(
                        coalesce(v_item -> 'allergens', '[]'::jsonb)) x), '{}'),
        spice_level = least(3, greatest(0,
                        coalesce((v_item ->> 'spice_level')::integer, spice_level))),
        prep_minutes = least(600, greatest(1,
                        coalesce((v_item ->> 'prep_minutes')::integer, prep_minutes))),
        sort_order = coalesce((v_item ->> 'sort_order')::integer, sort_order)
      where id = v_item_id;
    end if;
    v_item_ids := v_item_ids || v_item_id;

    -- Recipe ingredients: replace the set for this dish atomically.
    -- Stock refs are the UI client_ref (or uuid) of this restaurant only;
    -- unknown/archived refs are skipped, never cross-tenant.
    if jsonb_typeof(coalesce(v_item -> 'recipe_ingredients', '[]'::jsonb)) = 'array' then
      delete from public.recipe_ingredients where menu_item_id = v_item_id;
      for v_ing in select * from jsonb_array_elements(
                     v_item -> 'recipe_ingredients') loop
        v_stock_id := null;
        select id into v_stock_id from public.stock_items
         where restaurant_id = p_restaurant_id
           and archived_at is null
           and (client_ref = (v_ing ->> 'stockId')
                or id::text = (v_ing ->> 'stockId'))
         limit 1;
        if v_stock_id is not null
           and coalesce((v_ing ->> 'qty')::numeric, 0) > 0 then
          insert into public.recipe_ingredients
            (restaurant_id, menu_item_id, stock_item_id, qty_per_dish)
          values (p_restaurant_id, v_item_id, v_stock_id,
                  (v_ing ->> 'qty')::numeric)
          on conflict (menu_item_id, stock_item_id)
          do update set qty_per_dish = excluded.qty_per_dish;
        end if;
      end loop;
    end if;

    -- Options are small; replace the set for this item.
    delete from public.menu_item_options where item_id = v_item_id;
    if jsonb_typeof(coalesce(v_item -> 'options', '[]'::jsonb)) = 'array' then
      for v_opt in select * from jsonb_array_elements(v_item -> 'options') loop
        insert into public.menu_item_options
          (restaurant_id, item_id, name_en, name_ar, price_delta, sort_order)
        values (p_restaurant_id, v_item_id,
          trim(coalesce(v_opt ->> 'name_en', v_opt ->> 'name_ar', '')),
          coalesce(v_opt ->> 'name_ar', ''),
          coalesce((v_opt ->> 'price_delta')::numeric, 0),
          coalesce((v_opt ->> 'sort_order')::integer, 0));
      end loop;
    end if;
    v_index := v_index + 1;
  end loop;

  -- Snapshot semantics: rows the owner removed in the UI are deleted.
  delete from public.menu_items
   where restaurant_id = p_restaurant_id and not (id = any (v_item_ids));
  delete from public.menu_categories
   where restaurant_id = p_restaurant_id and not (id = any (v_cat_ids));

  perform public.write_audit(p_restaurant_id, 'menu.synced', 'menu',
    p_restaurant_id::text,
    jsonb_build_object('categories', coalesce(array_length(v_cat_ids, 1), 0),
                       'items', coalesce(array_length(v_item_ids, 1), 0)));
  return public.menu_json(p_restaurant_id, false);
end $$;
revoke all on function public.sync_menu(uuid, jsonb) from public, anon;
grant execute on function public.sync_menu(uuid, jsonb) to authenticated;

-- ------------------------------------- public menu + profile + Daily Post
create or replace function public.get_public_menu(p_slug text)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_restaurant public.restaurants;
begin
  select * into v_restaurant from public.restaurants
   where slug = lower(trim(coalesce(p_slug, '')))
     and is_published and archived_at is null;
  if not found then return null; end if;
  return jsonb_build_object(
    'restaurant', jsonb_build_object(
      'id', v_restaurant.id, 'slug', v_restaurant.slug,
      'name', v_restaurant.name, 'name_ar', v_restaurant.name_ar,
      'slogan', v_restaurant.slogan, 'phone', v_restaurant.phone,
      'address', v_restaurant.address, 'city', v_restaurant.city,
      'currency', v_restaurant.currency,
      'slogan_ar', v_restaurant.slogan_ar,
      'description_en', v_restaurant.description_en,
      'description_ar', v_restaurant.description_ar,
      'whatsapp', v_restaurant.whatsapp, 'email', v_restaurant.email,
      'address_ar', v_restaurant.address_ar, 'city_ar', v_restaurant.city_ar,
      'opening', to_char(v_restaurant.opening_time, 'HH24:MI'),
      'closing', to_char(v_restaurant.closing_time, 'HH24:MI'),
      'open_days_en', v_restaurant.open_days_en,
      'open_days_ar', v_restaurant.open_days_ar,
      'logo_path', v_restaurant.logo_path, 'cover_path', v_restaurant.cover_path),
    'menu', public.menu_json(v_restaurant.id, true),
    -- Daily Post hero for guests: published restaurant + published post +
    -- date arrived (restaurant timezone) + plan includes Daily Post.
    'daily_post', case
      when not public.plan_allows(v_restaurant.id, 'dailyPost') then null
      else (
        select jsonb_build_object(
          'item_id', d.menu_item_id, 'headline', d.headline,
          'caption_en', d.caption_en, 'caption_ar', d.caption_ar,
          'image_url', d.image_url, 'date', d.post_date)
        from public.daily_posts d
        where d.restaurant_id = v_restaurant.id and d.is_current
          and d.is_published
          and (d.post_date is null
               or d.post_date <= public.restaurant_today(v_restaurant.id))
          and d.menu_item_id is not null
      ) end
  );
end $$;
revoke all on function public.get_public_menu(text) from public;
grant execute on function public.get_public_menu(text) to anon, authenticated;

-- Archive guard: a stock item used in an active recipe cannot archive
-- (permissions-matrix.md). Same function as Phase 3 plus the recipe check.
create or replace function public.archive_stock_item(
  p_restaurant_id uuid, p_ref text, p_reason text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_row public.stock_items;
begin
  if not public.can_manage_stock(p_restaurant_id) then
    raise exception 'archiving needs owner, manager or stock manager'
      using errcode = '42501';
  end if;
  if coalesce(trim(p_reason), '') = '' then
    raise exception 'archive reason is required' using errcode = 'P0001';
  end if;
  v_row := public.stock_item_by_ref(p_restaurant_id, p_ref);
  if v_row.id is null then raise exception 'stock item not found' using errcode = 'P0002'; end if;
  if v_row.qty <> 0 then
    raise exception 'cannot archive: item still has a balance; settle it first'
      using errcode = 'P0001';
  end if;
  if exists (select 1 from public.recipe_ingredients
              where stock_item_id = v_row.id) then
    raise exception 'cannot archive: item is used in a dish recipe; remove it from the recipe first'
      using errcode = 'P0001';
  end if;
  update public.stock_items set archived_at = now(),
    archived_reason = trim(p_reason), archived_by = auth.uid()
   where id = v_row.id;
  perform public.write_audit(p_restaurant_id, 'stock.item_archived',
    'stock_item', v_row.id::text, jsonb_build_object('reason', trim(p_reason)));
  return jsonb_build_object('archived', true);
end $$;
revoke all on function public.archive_stock_item(uuid, text, text)
  from public, anon;
grant execute on function public.archive_stock_item(uuid, text, text)
  to authenticated;

revoke all on function public.get_workspace(uuid),
  public.save_profile(uuid, jsonb),
  public.set_subscription(uuid, jsonb),
  public.save_daily_post(uuid, jsonb),
  public.save_ai_settings(uuid, jsonb),
  public.record_ai_usage(uuid, text, integer),
  public.save_ai_library(uuid, jsonb),
  public.save_restaurant_settings(uuid, jsonb)
  from public, anon;
grant execute on function public.get_workspace(uuid),
  public.save_profile(uuid, jsonb),
  public.set_subscription(uuid, jsonb),
  public.save_daily_post(uuid, jsonb),
  public.save_ai_settings(uuid, jsonb),
  public.record_ai_usage(uuid, text, integer),
  public.save_ai_library(uuid, jsonb),
  public.save_restaurant_settings(uuid, jsonb)
  to authenticated;

commit;
