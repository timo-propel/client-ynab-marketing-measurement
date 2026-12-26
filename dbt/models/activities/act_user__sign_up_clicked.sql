-- Grain: one row per Amplitude "Clicked Sign Up" event. Sign-up step (D2); most come from visitors without a user ID yet.

{{ amplitude_event_activity('sign_up_clicked', 'Clicked Sign Up') }}
