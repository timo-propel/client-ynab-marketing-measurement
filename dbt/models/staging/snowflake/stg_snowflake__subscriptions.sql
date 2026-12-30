-- Grain: one row per subscription row in YNAB's app database (ARTIE.PUBLIC.SUBSCRIPTIONS).
--
-- Web (source ynab) and Google keep one row per subscription and renew it in
-- place; Apple writes one row per billing period (docs/measurement-decisions.md,
-- Apple cancellation gap).
--
-- Rows deleted from the app database stay, flagged is_deleted_in_app: a
-- deleted account's subscriptions still happened, and deleted accounts stay
-- users for measurement (glossary). On 30 Dec 2026 that was 954,136 of
-- 2,785,272 rows, all deleted since May 2025.
--
-- is_paid_subscription follows D1: web, Apple paid and Google paid count; gift,
-- group and store-trial rows don't. Apple rows from 2017-2019 have no type and
-- count as paid, since store trials always carry type trial.

with

landing as (
    select * from {{ source('landing_snowflake', 'subscriptions') }}
),

renamed as (
    select
        id as subscription_id,
        user_id,
        lower(trim(source)) as source,
        lower(trim(type)) as type,
        cast(status as int64) as status_code,
        {{ clean_text('plan_code') }} as plan_code,
        {{ clean_text('pending_plan_code') }} as pending_plan_code,
        cast(unit_amount_in_cents as int64) as unit_amount_in_cents,
        {{ clean_text('currency') }} as currency,
        {{ clean_text('collection_method') }} as collection_method,
        {{ clean_text('country') }} as country,
        cast(coupon_qualification_id as int64) as coupon_qualification_id,
        activated_at,
        canceled_at,
        expires_at,
        current_period_started_at,
        current_period_ends_at,
        created_at,
        updated_at,
        coalesce(__artie_delete, false) as is_deleted_in_app,
        __artie_updated_at as replicated_at
    from landing
)

select
    *,
    case
        when source = 'ynab' then 'web'
        when source in ('apple', 'google') then source
        when source = 'group_user' then 'group'
        else 'other'
    end as platform,
    source = 'ynab' or (source in ('apple', 'google') and coalesce(type, 'paid') = 'paid') as is_paid_subscription,
    -- When the subscription (or, for Apple, the billing period) began.
    coalesce(activated_at, created_at) as started_at
from renamed
