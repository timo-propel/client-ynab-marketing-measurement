-- Grain: one row per YNAB user (YNAB's DIM_USERS), deleted users included.
-- Typed at the boundary: counts become INT64 and blank text NULL.

with

landing as (
    select * from {{ source('landing_snowflake', 'dim_users') }}
)

select
    user_id,
    amplitude_id,
    family_id,
    subscription_id as current_subscription_id,
    last_device_id,
    kustomer_user_id as support_user_id,
    created_at,
    {{ clean_text('signup_source') }} as signup_source,
    {{ clean_text('initial_utm_source') }} as initial_utm_source,
    {{ clean_text('initial_utm_medium') }} as initial_utm_medium,
    {{ clean_text('initial_utm_campaign') }} as initial_utm_campaign,
    {{ clean_text('self_reported_source') }} as self_reported_source,
    {{ clean_text('marketing_attribution_source') }} as marketing_attribution_source,
    first_subscribed_at,
    is_trial,
    has_ynab_access,
    is_subscribed,
    was_subscribed,
    {{ clean_text('last_subscription_source') }} as last_subscription_source,
    {{ clean_text('plan') }} as plan,
    is_auto_renew,
    {{ clean_text('onboarding_status') }} as onboarding_status,
    {{ clean_text('initial_budget_template') }} as initial_budget_template,
    {{ clean_text('family_role') }} as family_role,
    in_family_group,
    is_family_signup,
    cast(sent_family_invites as int64) as sent_family_invites,
    redeemed_college_key,
    cast(budgets as int64) as budget_count,
    {{ clean_text('billing_country') }} as billing_country,
    email_confirmed_at,
    is_email_verified,
    {{ clean_text('last_region') }} as last_region,
    {{ clean_text('last_country') }} as last_country,
    last_activity_at,
    {{ clean_text('last_device_type') }} as last_device_type,
    {{ clean_text('last_platform') }} as last_platform,
    {{ clean_text('last_language') }} as last_language,
    {{ clean_text('last_app_version') }} as last_app_version
from landing
