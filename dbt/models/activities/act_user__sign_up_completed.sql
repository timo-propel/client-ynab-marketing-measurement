-- Grain: one row per Amplitude "Completed Sign Up" event. Sign-up step (D2): ties the visitor's Amplitude ID to the new account.

{{ amplitude_event_activity('sign_up_completed', 'Completed Sign Up') }}
