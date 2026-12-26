-- The Apple gap's per-user lead (docs/measurement-decisions.md): how many
-- "Lapsed Apple Subscription" and "Canceled Subscription" events the app sends
-- per month and platform, and from how many users. Compare the iOS rows with
-- Apple's own monthly Cancel events in that file's Apple gap table. If they
-- track it, these events can become the per-user Apple churn source (a change
-- to D1, which Timo decides).

select
    date_trunc(date(ts), month) as month,
    activity,
    json_value(feature_json, '$.platform') as platform,
    count(*) as events,
    count(distinct customer) as users
from {{ ref('user_stream') }}
where activity in ('app_apple_subscription_lapsed', 'app_subscription_canceled')
group by 1, 2, 3
order by 1, 2, 3
