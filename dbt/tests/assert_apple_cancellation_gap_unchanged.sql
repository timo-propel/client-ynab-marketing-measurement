{{ config(severity='warn') }}

-- Warns when YNAB's Apple cancellation gap changes, so we notice if YNAB fixes
-- or widens it (docs/measurement-decisions.md, Apple cancellation gap).
--
-- Known state on 18 Dec 2026: no Apple row has ever carried canceled_at; the
-- share of Apple paid subscriptions open at a month start with no end date
-- has risen every month since January 2026 (55% on 1 Nov, 69% on 1 Dec 2026);
-- 21,000 to 35,000 Apple paid rows start each month. Each row returned is one
-- change from that:
--   apple_cancellations_recorded  Apple rows now carry canceled_at: YNAB may
--                                 record Apple churn per user, so D1's "no
--                                 cancellation activity" can be revisited;
--   apple_no_end_date_share_fell  the no-end-date share fell from last month
--                                 start to this one: end dates may be back;
--   apple_paid_rows_stopped       no Apple paid row started last month: the
--                                 gap now reaches starts too.

with

apple_paid as (
    select started_at, expires_at, canceled_at
    from {{ ref('stg_snowflake__subscriptions') }}
    where platform = 'apple'
        and is_paid_subscription
        and started_at <= current_timestamp()
),

month_starts as (
    select month_start
    from unnest([
        date_sub(date_trunc(current_date(), month), interval 1 month),
        date_trunc(current_date(), month)
    ]) as month_start
),

shares as (
    select
        m.month_start,
        safe_divide(
            countif(timestamp(a.started_at) < timestamp(m.month_start) and a.expires_at is null),
            countif(
                timestamp(a.started_at) < timestamp(m.month_start)
                and (a.expires_at is null or a.expires_at >= timestamp(m.month_start))
            )
        ) as no_end_date_share
    from month_starts as m
    cross join apple_paid as a
    group by 1
),

changes as (
    select 'apple_cancellations_recorded' as change, count(*) as row_count
    from {{ ref('stg_snowflake__subscriptions') }}
    where platform = 'apple'
        and canceled_at is not null
    having count(*) > 0

    union all

    select 'apple_no_end_date_share_fell', 1
    from shares as this_month
    inner join shares as last_month
        on last_month.month_start = date_sub(this_month.month_start, interval 1 month)
    where this_month.no_end_date_share < last_month.no_end_date_share

    union all

    select 'apple_paid_rows_stopped', 0
    from (select 1)
    where not exists (
        select 1
        from apple_paid
        where date(started_at) >= date_sub(date_trunc(current_date(), month), interval 1 month)
            and date(started_at) < date_trunc(current_date(), month)
    )
)

select * from changes
