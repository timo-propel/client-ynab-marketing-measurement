-- Grain: one row per Amplitude "Purchased Subscription" event. As the app reports it (D2). The subscription_started conversion comes from billing rows instead.

{{ amplitude_event_activity('app_subscription_purchased', 'Purchased Subscription') }}
