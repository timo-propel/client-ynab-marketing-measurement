-- Grain: one row per subscription row (web and Google: a subscription; Apple: a billing period).
--
-- period_kind says what a paid row means for its user (D1, D10):
--   first_start   the user's first paid row on any platform;
--   reactivation  a paid row that begins more than subscription_lapse_grace_days
--                 after every earlier paid row of the user had ended;
--   continuation  a paid row that begins while an earlier one still covers it:
--                 an Apple renewal, a plan change or a platform switch.
-- Gift, group and store-trial rows are not paid (D1) and have no period_kind.
--
-- A row without an end date covers everything after it. Since January 2026 most
-- new Apple rows have none, so an Apple lapse and return can't be seen and
-- counts as a continuation: Apple reactivations are undercounted, first starts
-- are not (docs/measurement-decisions.md, Apple cancellation gap).

with

map_subscriptions as (
    select
        subscription_id,
        user_id,
        platform,
        source,
        type,
        is_paid_subscription,
        plan_code,
        status_code,
        started_at,
        expires_at,
        canceled_at,
        current_period_started_at
    from {{ ref('stg_snowflake__subscriptions') }}
    -- One row is dated 2123; a start in the future hasn't happened.
    where started_at <= current_timestamp()
),

biz_paid_coverage as (
    select
        subscription_id,
        -- The latest end of the user's earlier paid rows; an open row covers forever.
        max(coalesce(expires_at, timestamp '9999-12-31 00:00:00')) over (
            partition by user_id
            order by started_at, subscription_id
            rows between unbounded preceding and 1 preceding
        ) as previous_covered_until
    from map_subscriptions
    where is_paid_subscription
        and user_id is not null
),

biz_subscriptions as (
    select
        s.*,
        case
            when not s.is_paid_subscription or s.user_id is null then null
            when c.previous_covered_until is null then 'first_start'
            when timestamp_sub(s.started_at, interval {{ var('subscription_lapse_grace_days') }} day) > c.previous_covered_until
                then 'reactivation'
            else 'continuation'
        end as period_kind,
        if(c.previous_covered_until < timestamp '9999-12-31 00:00:00', c.previous_covered_until, null) as previous_period_ended_at
    from map_subscriptions as s
    left join biz_paid_coverage as c
        on s.subscription_id = c.subscription_id
)

select
    subscription_id,
    user_id as customer,
    platform,
    source,
    type,
    is_paid_subscription,
    period_kind,
    plan_code,
    status_code,
    started_at,
    expires_at,
    canceled_at,
    current_period_started_at,
    previous_period_ended_at
from biz_subscriptions
