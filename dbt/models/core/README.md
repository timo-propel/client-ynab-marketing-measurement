# Core

Entities, keyed by hashed IDs. Builds into `core`.

- `dim_users`: one row per YNAB user, deleted users included. Keys (`customer`, `amplitude_id`, `family_id`) and attributes fixed at sign-up only. Everything that changes is an activity in `user_stream`.
- `dim_subscriptions`: one row per subscription row (Apple: per billing period), with `period_kind` (`first_start`, `reactivation`, `continuation`) for paid rows. `act_user__subscription_started` and `act_user__subscription_renewed` read it; the rules are in `models/activities/README.md`.

There is no account entity in v1 (D4, D5).
