-- Grain: one row per YNAB user, deleted users included (glossary: User).
--
-- Keys and attributes fixed at sign-up only. Anything that changes, such as
-- subscribing, is an activity in user_stream.

select
    user_id as customer,
    amplitude_id,
    family_id,
    created_at as trial_started_at,
    signup_source,
    initial_utm_source,
    initial_utm_medium,
    initial_utm_campaign,
    self_reported_source,
    marketing_attribution_source,
    is_family_signup,
    first_subscribed_at as ynab_first_subscribed_at
from {{ ref('stg_snowflake__users') }}
