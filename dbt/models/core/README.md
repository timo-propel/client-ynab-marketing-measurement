# Core

Entities and the identity bridge, keyed by hashed IDs. Builds into `core`.

- `dim_users`: one row per YNAB user, deleted users included. Keys (`customer`, `amplitude_id`, `family_id`) and attributes fixed at sign-up only. Everything that changes is an activity in `user_stream`.
- `dim_subscriptions`: one row per subscription row (Apple: per billing period), with `period_kind` (`first_start`, `reactivation`, `continuation`) for paid rows. `act_user__subscription_started` and `act_user__subscription_renewed` read it; the rules are in `models/activities/README.md`.

There is no account entity in v1 (D4, D5).

## Identity (JOB-007)

The person is the YNAB user (D4). Every hashed identifier resolves to at most one user, or stays a visitor:

| Model | Grain | Holds |
|---|---|---|
| `id_identifier_evidence` | identifier × match method × candidate | every sighting of an identifier, rolled up by the user it names (`observed` when it names none) |
| `id_user_identifiers` | identifier per namespace | the identifier → user bridge: user or NULL, status, reason, method, strength, deciding evidence, `first_linked_at` |

Namespaces are `app_user_id` (the user itself), `amplitude_id` (web and app visitors) and `device_id`. No email is loaded, so there is no email namespace.

Match methods, their precedence (lower wins) and strength live in `seeds/ref_identity_match_methods.csv`:

| Namespace | Method | Precedence | Strength | Evidence |
|---|---|---:|---|---|
| `app_user_id` | `user_id` | 0 | deterministic | the user's own ID |
| `amplitude_id` | `ynab_user_record` | 10 | deterministic | `DIM_USERS.AMPLITUDE_ID` |
| `amplitude_id` | `amplitude_event_user` | 20 | deterministic | an event carries the Amplitude ID and a user ID |
| `amplitude_id` | `amplitude_merge` | 30 | strong | Amplitude merged it (`MERGE_IDS_211694`) into an ID that belongs to exactly one user |
| `amplitude_id` | `amplitude_shared_device` | 40 | weak | an anonymous event's device belongs to exactly one user |
| `device_id` | `amplitude_event_user` | 10 | strong | an event carries the device and a user ID |
| `device_id` | `ynab_user_last_device` | 20 | strong | `DIM_USERS.LAST_DEVICE_ID` |

Rules:

- An identifier takes the candidates of its best method with any evidence. Exactly one known user resolves it; two are a tie (`ambiguous`, no user), and weaker methods never break a tie. A candidate that is no known user (a user ID `DIM_USERS` lacks, a merge into an ID without a user) leaves it `unresolved` with `candidate_not_a_person`. Weaker evidence naming someone else sets `has_conflicting_evidence`. A method missing from the seed never links.
- A merge passes on the user of the ID it was merged into, by direct evidence only, so chains of merges resolve one step.
- `first_linked_at` is the earliest sighting of the deciding evidence: when the link became observable. The link applies to the identifier's earlier activity too, because Amplitude merges and sign-ups are what make a visitor known (measurement decisions, entity model).
- `activity_stream` gives every Amplitude activity without a user the user its `amplitude_<id>` resolves to, so pre-signup sessions and merged devices join the user's stream. `act_user__identifier_linked` records each resolved Amplitude or device ID as an activity at `first_linked_at`.
- `tests/assert_identity_bridge_is_consistent.sql` checks that a user is named exactly when resolved, every user is its own person, and the link activities match the bridge. `reporting.identity_resolution_monthly` reports how many conversions have a resolved pre-conversion touch and how many new users have a linked pre-signup visitor.


### What links on real data (dbt-build, 31 Dec 2026)

JOB-006's natural run on the image built from `bbf84b5` (data through 28 Dec 2026). Every JOB-007 model, unit test and data test passed, including `assert_identity_bridge_is_consistent`.

- **Amplitude IDs:** 24,801,152 of 27,714,529 resolve to a user (89%): 18,174,441 by an Amplitude merge, 6,506,057 by YNAB's user record, 120,571 by an event with a user ID and 83 by shared device. 2,913,099 stay visitors, 297,361 of them merged into an ID no known user has. 278 are ties.
- **Devices:** 11,390,279 of 14,529,856 resolve (78%); 90,046 are ties, mostly devices YNAB names as two users' last device.
- **Trial starts with a linked pre-signup visitor (AC4):** 20% to 23% a month from July to November 2026 (13,983 of 69,208 in July). Merges supply most of them, and a growing share: 50% in July, 85% in November. Shared devices add 1 to 6 a month.
- **Subscription starts with a resolved web session in their D6 window (AC3):** 40% to 43% a month. Almost every subscription start (99.8%) has some Amplitude activity in the window, because subscribers use the app.
