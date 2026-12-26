-- Grain: one row per Amplitude "Started Trial" event. Sign-up step (D2) as the app reports it. The trial_started conversion comes from account creation instead.

{{ amplitude_event_activity('app_trial_started', 'Started Trial') }}
