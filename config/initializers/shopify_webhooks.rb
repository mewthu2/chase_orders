require Rails.root.join('lib/shopify_webhook_ingress')

# Executor already surrounds this middleware; no controller or POST parameter
# parsing is allowed to see Shopify customer/order bodies, including bad JSON.
Rails.application.config.middleware.insert_before Rack::MethodOverride, ShopifyWebhookIngress
