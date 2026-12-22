# This file is auto-generated from the current state of the database. Instead
# of editing this file, please use the migrations feature of Active Record to
# incrementally modify your database, and then regenerate this schema definition.
#
# This file is the source Rails uses to define your schema when running `bin/rails
# db:schema:load`. When creating a new database, `bin/rails db:schema:load` tends to
# be faster and is potentially less error prone than running all of your
# migrations from scratch. Old migrations may fail to apply correctly if those
# migrations use external dependencies or application code.
#
# It's strongly recommended that you check this file into your version control system.

ActiveRecord::Schema[8.1].define(version: 2026_12_22_180000) do
  create_table "active_storage_attachments", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.string "name", null: false
    t.string "record_type", null: false
    t.bigint "record_id", null: false
    t.bigint "blob_id", null: false
    t.datetime "created_at", null: false
    t.index ["blob_id"], name: "index_active_storage_attachments_on_blob_id"
    t.index ["record_type", "record_id", "name", "blob_id"], name: "index_active_storage_attachments_uniqueness", unique: true
  end

  create_table "active_storage_blobs", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.string "key", null: false
    t.string "filename", null: false
    t.string "content_type"
    t.text "metadata"
    t.string "service_name", null: false
    t.bigint "byte_size", null: false
    t.string "checksum"
    t.datetime "created_at", null: false
    t.index ["key"], name: "index_active_storage_blobs_on_key", unique: true
  end

  create_table "active_storage_variant_records", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.bigint "blob_id", null: false
    t.string "variation_digest", null: false
    t.index ["blob_id", "variation_digest"], name: "index_active_storage_variant_records_uniqueness", unique: true
  end

  create_table "address_corrections", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.string "tiny_order_id", null: false
    t.string "endereco"
    t.string "numero"
    t.string "complemento"
    t.string "bairro"
    t.string "cep"
    t.string "cidade"
    t.string "uf"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.datetime "awaiting_tiny_fix_at"
    t.text "awaiting_tiny_fix_message"
    t.datetime "tiny_fixed_at"
    t.index ["awaiting_tiny_fix_at"], name: "index_address_corrections_on_awaiting_tiny_fix_at"
    t.index ["tiny_order_id"], name: "index_address_corrections_on_tiny_order_id", unique: true
  end

  create_table "ai_agent_configs", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.string "agent", null: false
    t.boolean "enabled", default: true, null: false
    t.string "model"
    t.integer "max_steps", default: 8, null: false
    t.integer "max_tool_rounds", default: 8, null: false
    t.boolean "require_approval", default: true, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["agent"], name: "index_ai_agent_configs_on_agent", unique: true
  end

  create_table "ai_agent_settings", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.boolean "enabled", default: true, null: false
    t.boolean "ncm_enabled", default: true, null: false
    t.boolean "address_enabled", default: true, null: false
    t.boolean "note_enabled", default: true, null: false
    t.decimal "min_confidence", precision: 4, scale: 3, default: "0.0", null: false
    t.string "model"
    t.text "instructions"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.json "alert_user_ids"
    t.boolean "whatsapp_enabled", default: true, null: false
    t.bigint "whatsapp_connection_id"
    t.text "whatsapp_message"
    t.boolean "queue_enabled", default: true, null: false
  end

  create_table "ai_alerts", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.bigint "ai_fix_id", null: false
    t.datetime "read_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["ai_fix_id"], name: "index_ai_alerts_on_ai_fix_id"
    t.index ["user_id", "read_at"], name: "index_ai_alerts_on_user_id_and_read_at"
  end

  create_table "ai_chat_actions", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.string "agent", default: "completude", null: false
    t.string "tool", null: false
    t.json "args"
    t.boolean "ok", default: false, null: false
    t.text "result"
    t.string "tiny_order_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["tiny_order_id"], name: "index_ai_chat_actions_on_tiny_order_id"
    t.index ["user_id"], name: "index_ai_chat_actions_on_user_id"
  end

  create_table "ai_chat_messages", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.string "role", null: false
    t.text "content", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "agent", default: "completude", null: false
    t.index ["user_id", "agent", "id"], name: "index_ai_chat_messages_on_user_id_and_agent_and_id"
    t.index ["user_id", "id"], name: "index_ai_chat_messages_on_user_id_and_id"
  end

  create_table "ai_customer_contacts", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.string "tiny_order_id", null: false
    t.string "order_number"
    t.bigint "ai_fix_id"
    t.bigint "conversation_id"
    t.bigint "message_id"
    t.bigint "reply_message_id"
    t.string "customer_name"
    t.string "phone"
    t.json "address"
    t.string "status", null: false
    t.string "error"
    t.datetime "sent_at"
    t.datetime "replied_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.integer "send_tries", default: 0, null: false
    t.string "follow_stage"
    t.string "tracking_code"
    t.datetime "followed_at"
    t.index ["conversation_id"], name: "index_ai_customer_contacts_on_conversation_id"
    t.index ["status"], name: "index_ai_customer_contacts_on_status"
    t.index ["tiny_order_id"], name: "index_ai_customer_contacts_on_tiny_order_id", unique: true
  end

  create_table "ai_fixes", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.string "kind", null: false
    t.string "status", null: false
    t.string "subject", null: false
    t.string "record_type"
    t.bigint "record_id"
    t.string "source"
    t.text "summary"
    t.text "reasoning"
    t.decimal "confidence", precision: 4, scale: 3
    t.json "field_changes"
    t.json "payload"
    t.string "model"
    t.string "feedback"
    t.text "feedback_note"
    t.bigint "feedback_user_id"
    t.datetime "feedback_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["created_at"], name: "index_ai_fixes_on_created_at"
    t.index ["kind", "created_at"], name: "index_ai_fixes_on_kind_and_created_at"
    t.index ["record_type", "record_id"], name: "index_ai_fixes_on_record_type_and_record_id"
  end

  create_table "ai_rules", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.string "title", null: false
    t.text "body", null: false
    t.string "areas", default: "geral", null: false
    t.string "source", default: "equipe", null: false
    t.boolean "active", default: true, null: false
    t.integer "position", default: 0, null: false
    t.bigint "ai_fix_id"
    t.bigint "user_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["active", "position"], name: "index_ai_rules_on_active_and_position"
  end

  create_table "ai_run_steps", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.bigint "ai_run_id", null: false
    t.string "node", null: false
    t.string "title"
    t.string "status", default: "rodando", null: false
    t.text "detail"
    t.integer "duration_ms"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["ai_run_id"], name: "index_ai_run_steps_on_ai_run_id"
  end

  create_table "ai_runs", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.string "agent", null: false
    t.string "graph", null: false
    t.bigint "user_id"
    t.string "status", default: "rodando", null: false
    t.string "current_node"
    t.text "input"
    t.text "output", size: :medium
    t.json "state"
    t.integer "steps_count", default: 0, null: false
    t.text "error"
    t.string "subject_type"
    t.bigint "subject_id"
    t.datetime "finished_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["agent", "id"], name: "index_ai_runs_on_agent_and_id"
    t.index ["status", "updated_at"], name: "index_ai_runs_on_status_and_updated_at"
    t.index ["subject_type", "subject_id"], name: "index_ai_runs_on_subject_type_and_subject_id"
  end

  create_table "api_users", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.string "email"
    t.string "password_digest"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
  end

  create_table "attempts", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.bigint "kinds"
    t.bigint "status"
    t.text "requisition"
    t.text "params"
    t.string "error"
    t.string "status_code"
    t.text "message"
    t.string "exception"
    t.string "classification"
    t.string "cause"
    t.string "url"
    t.string "user"
    t.integer "tiny_order_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.integer "order_correios_id"
    t.integer "id_nota_fiscal"
    t.text "xml_nota", size: :long
    t.boolean "xml_sended", default: false
    t.string "tracking"
    t.integer "id_nota_tiny2"
    t.boolean "is_transportadora", default: false
    t.bigint "b2b_order_id"
    t.index ["b2b_order_id"], name: "index_attempts_on_b2b_order_id"
    t.index ["created_at"], name: "index_attempts_on_created_at"
    t.index ["kinds", "status", "created_at"], name: "index_attempts_on_kinds_and_status_and_created_at"
    t.index ["kinds", "status", "order_correios_id"], name: "index_attempts_on_kinds_status_order_correios_id"
    t.index ["kinds"], name: "index_attempts_on_kinds"
    t.index ["tiny_order_id"], name: "index_attempts_on_tiny_order_id"
  end

  create_table "b2b_catalog_order_items", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.bigint "b2b_catalog_order_id", null: false
    t.bigint "b2b_catalog_variant_id", null: false
    t.integer "quantity", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["b2b_catalog_order_id"], name: "index_b2b_catalog_order_items_on_b2b_catalog_order_id"
    t.index ["b2b_catalog_variant_id"], name: "index_b2b_catalog_order_items_on_b2b_catalog_variant_id"
  end

  create_table "b2b_catalog_orders", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.bigint "b2b_catalog_id", null: false
    t.string "customer_name", null: false
    t.string "customer_registration"
    t.bigint "client_id"
    t.integer "status", default: 0, null: false
    t.bigint "b2b_order_id"
    t.datetime "submitted_at"
    t.string "last_edited_by"
    t.string "edit_token", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["b2b_catalog_id", "customer_registration"], name: "index_b2b_catalog_orders_on_catalog_and_registration", unique: true
    t.index ["b2b_catalog_id"], name: "index_b2b_catalog_orders_on_b2b_catalog_id"
    t.index ["b2b_order_id"], name: "index_b2b_catalog_orders_on_b2b_order_id"
    t.index ["client_id"], name: "index_b2b_catalog_orders_on_client_id"
    t.index ["edit_token"], name: "index_b2b_catalog_orders_on_edit_token", unique: true
  end

  create_table "b2b_catalog_products", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.bigint "b2b_catalog_id", null: false
    t.string "shopify_product_id"
    t.string "style_name", null: false
    t.string "color_name", default: "", null: false
    t.integer "position", default: 0, null: false
    t.json "image_urls"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["b2b_catalog_id"], name: "index_b2b_catalog_products_on_b2b_catalog_id"
    t.index ["shopify_product_id"], name: "index_b2b_catalog_products_on_shopify_product_id"
  end

  create_table "b2b_catalog_variants", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.bigint "b2b_catalog_product_id", null: false
    t.string "sku", null: false
    t.string "size", null: false
    t.integer "position", default: 0, null: false
    t.integer "available", default: 0, null: false
    t.integer "availability", default: 2, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["b2b_catalog_product_id"], name: "index_b2b_catalog_variants_on_b2b_catalog_product_id"
    t.index ["sku"], name: "index_b2b_catalog_variants_on_sku"
  end

  create_table "b2b_catalogs", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.string "title", null: false
    t.integer "kind", default: 0, null: false
    t.bigint "client_id"
    t.integer "status", default: 0, null: false
    t.string "public_token", null: false
    t.text "notes"
    t.bigint "user_id", null: false
    t.datetime "stock_refreshed_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["client_id"], name: "index_b2b_catalogs_on_client_id"
    t.index ["public_token"], name: "index_b2b_catalogs_on_public_token", unique: true
    t.index ["user_id"], name: "index_b2b_catalogs_on_user_id"
  end

  create_table "b2b_freight_rates", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.decimal "min_value", precision: 12, scale: 2, default: "0.0", null: false
    t.decimal "max_value", precision: 12, scale: 2, null: false
    t.decimal "price", precision: 12, scale: 2, default: "0.0", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
  end

  create_table "b2b_order_items", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.bigint "b2b_order_id", null: false
    t.string "sku", null: false
    t.string "name"
    t.integer "quantity", null: false
    t.decimal "price", precision: 10, scale: 2, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.decimal "discount", precision: 10, scale: 2, default: "0.0", null: false
    t.index ["b2b_order_id"], name: "index_b2b_order_items_on_b2b_order_id"
  end

  create_table "b2b_order_payments", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.bigint "b2b_order_id", null: false
    t.integer "number", null: false
    t.date "due_date", null: false
    t.decimal "amount", precision: 12, scale: 2, null: false
    t.date "paid_at"
    t.bigint "paid_by_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["b2b_order_id", "number"], name: "index_b2b_order_payments_on_b2b_order_id_and_number", unique: true
    t.index ["b2b_order_id"], name: "index_b2b_order_payments_on_b2b_order_id"
    t.index ["paid_at"], name: "index_b2b_order_payments_on_paid_at"
    t.index ["paid_by_id"], name: "index_b2b_order_payments_on_paid_by_id"
  end

  create_table "b2b_orders", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.integer "kind", null: false
    t.integer "status", default: 0, null: false
    t.bigint "client_id"
    t.bigint "transfer_location_id"
    t.bigint "user_id", null: false
    t.string "carrier_name"
    t.string "carrier_shipping_method"
    t.integer "freight_paid_by"
    t.decimal "freight_value", precision: 10, scale: 2
    t.string "tiny_reference_id"
    t.string "tiny_reference_number"
    t.text "error_message"
    t.text "notes"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "carrier_id"
    t.string "salesperson_name"
    t.integer "price_list", default: 0, null: false
    t.boolean "different_shipping_address", default: false, null: false
    t.string "shipping_street"
    t.string "shipping_number"
    t.string "shipping_complement"
    t.string "shipping_neighbourhood"
    t.string "shipping_city"
    t.string "shipping_state"
    t.string "shipping_zip"
    t.string "tracking_code"
    t.string "freight_service"
    t.string "receiver_name"
    t.string "payment_method"
    t.decimal "order_discount", precision: 12, scale: 2, default: "0.0", null: false
    t.string "order_discount_type", default: "amount", null: false
    t.boolean "fixed_freight", default: false, null: false
    t.string "payment_terms"
    t.bigint "correios_order_id"
    t.datetime "xml_sent_at"
    t.boolean "log_ignored", default: false, null: false
    t.boolean "pickup", default: false, null: false
    t.text "nf_additional_info"
    t.string "nf_freight_mode", limit: 1
    t.bigint "nf_carrier_id"
    t.json "remessa_recipient"
    t.integer "transfer_direction", default: 0, null: false
    t.bigint "consultant_id"
    t.boolean "replacement", default: false, null: false
    t.bigint "replacement_of_id"
    t.string "original_nfe_key", limit: 44
    t.string "return_nfe_key", limit: 44
    t.index ["carrier_id"], name: "index_b2b_orders_on_carrier_id"
    t.index ["client_id"], name: "index_b2b_orders_on_client_id"
    t.index ["consultant_id"], name: "index_b2b_orders_on_consultant_id"
    t.index ["nf_carrier_id"], name: "index_b2b_orders_on_nf_carrier_id"
    t.index ["replacement_of_id"], name: "index_b2b_orders_on_replacement_of_id"
    t.index ["transfer_location_id"], name: "index_b2b_orders_on_transfer_location_id"
    t.index ["user_id"], name: "index_b2b_orders_on_user_id"
  end

  create_table "b2b_settings", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.decimal "fixed_freight_value", precision: 12, scale: 2, default: "0.0", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.decimal "seamless_discount_percent", precision: 5, scale: 2, default: "60.0", null: false
    t.decimal "default_discount_percent", precision: 5, scale: 2, default: "56.6", null: false
    t.bigint "issuer_company_id"
    t.bigint "sale_nature_id"
    t.bigint "transfer_nature_id"
    t.bigint "supply_issuer_company_id"
    t.bigint "b2c_issuer_company_id"
    t.bigint "supply_nature_id"
    t.bigint "b2c_nature_id"
    t.bigint "remessa_issuer_company_id"
    t.bigint "remessa_nature_id"
    t.json "remessa_recipient"
    t.bigint "b2c_to_b2b_issuer_company_id"
    t.bigint "b2c_to_b2b_nature_id"
    t.bigint "b2c_to_b2b_remessa_issuer_company_id"
    t.bigint "b2c_to_b2b_remessa_nature_id"
    t.json "b2c_to_b2b_remessa_recipient"
    t.bigint "b2b_to_b2c_remessa_issuer_company_id"
    t.bigint "b2b_to_b2c_remessa_nature_id"
    t.json "b2b_to_b2c_remessa_recipient"
    t.bigint "return_issuer_company_id"
    t.bigint "return_nature_id"
    t.index ["b2c_issuer_company_id"], name: "index_b2b_settings_on_b2c_issuer_company_id"
    t.index ["b2c_nature_id"], name: "index_b2b_settings_on_b2c_nature_id"
    t.index ["return_issuer_company_id"], name: "index_b2b_settings_on_return_issuer_company_id"
    t.index ["return_nature_id"], name: "index_b2b_settings_on_return_nature_id"
    t.index ["supply_issuer_company_id"], name: "index_b2b_settings_on_supply_issuer_company_id"
    t.index ["supply_nature_id"], name: "index_b2b_settings_on_supply_nature_id"
  end

  create_table "campaign_users", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.bigint "marketing_campaign_id", null: false
    t.bigint "user_id", null: false
    t.integer "tasks_assigned", default: 0
    t.integer "tasks_completed", default: 0
    t.integer "tasks_converted", default: 0
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["marketing_campaign_id", "user_id"], name: "index_campaign_users_on_campaign_and_user", unique: true
    t.index ["marketing_campaign_id"], name: "index_campaign_users_on_marketing_campaign_id"
    t.index ["user_id"], name: "index_campaign_users_on_user_id"
  end

  create_table "carriers", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.string "name", null: false
    t.string "registration", null: false
    t.string "state_registration"
    t.string "street", null: false
    t.string "number", null: false
    t.string "complement"
    t.string "neighbourhood", null: false
    t.string "city", null: false
    t.string "state", null: false
    t.string "zip", null: false
    t.string "phone"
    t.string "email"
    t.boolean "active", default: true, null: false
    t.string "tiny_contact_id"
    t.datetime "transmitted_at"
    t.text "tiny_error"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
  end

  create_table "cashback_unification_sources", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.bigint "cashback_unification_id", null: false
    t.string "shopify_node_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["cashback_unification_id"], name: "idx_cashback_sources_unification"
    t.index ["shopify_node_id"], name: "idx_cashback_sources_shopify_unique", unique: true
  end

  create_table "cashback_unifications", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.bigint "customer_id", null: false
    t.string "customer_gid", null: false
    t.string "code", null: false
    t.string "shopify_node_id"
    t.string "status", default: "draft", null: false
    t.json "source_snapshots", null: false
    t.decimal "amount", precision: 12, scale: 2, null: false
    t.decimal "minimum_purchase", precision: 12, scale: 2, null: false
    t.datetime "expires_at", null: false
    t.boolean "ownership_confirmed", default: false, null: false
    t.string "step"
    t.text "error_message"
    t.datetime "completed_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["code"], name: "index_cashback_unifications_on_code", unique: true
    t.index ["customer_id"], name: "index_cashback_unifications_on_customer_id"
    t.index ["user_id"], name: "index_cashback_unifications_on_user_id"
  end

  create_table "clients", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.string "responsible_name", null: false
    t.string "business_name"
    t.string "registration"
    t.string "state_registration"
    t.string "municipal_registration"
    t.string "street"
    t.string "neighbourhood"
    t.string "number"
    t.string "city"
    t.string "state"
    t.string "zip"
    t.string "email"
    t.string "phone"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "city_ibge_code"
    t.integer "ie_indicator", default: 9, null: false
    t.index ["registration"], name: "index_clients_on_registration"
    t.index ["responsible_name"], name: "index_clients_on_responsible_name"
  end

  create_table "commission_rates", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.date "month"
    t.string "beneficiary_type", null: false
    t.bigint "beneficiary_id", null: false
    t.decimal "percent", precision: 5, scale: 2, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["beneficiary_type", "beneficiary_id"], name: "index_commission_rates_on_beneficiary"
    t.index ["beneficiary_type", "beneficiary_id"], name: "index_commission_rates_unique_beneficiary", unique: true
  end

  create_table "companies", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.string "legal_name", null: false
    t.string "trade_name"
    t.string "cnpj", null: false
    t.string "state_registration"
    t.string "municipal_registration"
    t.string "cnae"
    t.integer "tax_regime", default: 1, null: false
    t.string "street", null: false
    t.string "number", null: false
    t.string "complement"
    t.string "neighbourhood", null: false
    t.string "city", null: false
    t.string "city_ibge_code", null: false
    t.string "state", null: false
    t.string "zip", null: false
    t.string "phone"
    t.string "email"
    t.integer "environment", default: 2, null: false
    t.integer "nfe_series", default: 1, null: false
    t.integer "next_nfe_number", default: 1, null: false
    t.string "cfop_sale_in_state", default: "5102", null: false
    t.string "cfop_sale_out_of_state", default: "6102", null: false
    t.string "cfop_transfer_in_state", default: "5152", null: false
    t.string "cfop_transfer_out_of_state", default: "6152", null: false
    t.string "operation_nature_sale", default: "Venda de mercadoria", null: false
    t.string "operation_nature_transfer", default: "Transferência de mercadoria", null: false
    t.string "icms_situation", default: "102", null: false
    t.string "pis_cst", default: "49", null: false
    t.string "cofins_cst", default: "49", null: false
    t.boolean "active", default: true, null: false
    t.text "certificate_password"
    t.datetime "certificate_expires_at"
    t.string "certificate_subject"
    t.string "certificate_cnpj"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.integer "next_nfe_number_homologation", default: 1, null: false
    t.bigint "internal_transfer_nature_id"
    t.index ["cnpj"], name: "index_companies_on_cnpj", unique: true
    t.index ["internal_transfer_nature_id"], name: "index_companies_on_internal_transfer_nature_id"
  end

  create_table "company_operation_natures", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.bigint "company_id", null: false
    t.bigint "operation_nature_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["company_id", "operation_nature_id"], name: "idx_company_operation_natures", unique: true
    t.index ["company_id"], name: "index_company_operation_natures_on_company_id"
    t.index ["operation_nature_id"], name: "index_company_operation_natures_on_operation_nature_id"
  end

  create_table "consultants", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.string "name", null: false
    t.string "document"
    t.string "phone"
    t.string "email"
    t.string "pix_key"
    t.boolean "active", default: true, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
  end

  create_table "customers", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.string "shopify_customer_id"
    t.string "name"
    t.string "email"
    t.string "phone"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "first_name"
    t.string "last_name"
    t.string "currency"
    t.string "tags"
    t.integer "orders_count"
    t.decimal "total_spent", precision: 15, scale: 2
    t.boolean "verified_email"
    t.boolean "tax_exempt"
    t.datetime "shopify_created_at"
    t.datetime "shopify_updated_at"
    t.string "default_address_name"
    t.string "default_address_company"
    t.string "default_address_phone"
    t.string "default_address_address1"
    t.string "default_address_address2"
    t.string "default_address_city"
    t.string "default_address_province"
    t.string "default_address_country"
    t.string "default_address_zip"
    t.string "default_address_country_code"
    t.string "default_address_province_code"
    t.json "addresses"
    t.index ["shopify_customer_id"], name: "index_customers_on_shopify_customer_id", unique: true
  end

  create_table "discounts", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.string "shopify_node_id", null: false
    t.string "shopify_price_rule_id"
    t.string "code", null: false
    t.string "title", null: false
    t.text "summary"
    t.boolean "is_active", default: true
    t.boolean "is_expired", default: false
    t.string "status", default: "ACTIVE"
    t.datetime "starts_at"
    t.datetime "ends_at"
    t.datetime "shopify_created_at"
    t.datetime "shopify_updated_at"
    t.string "discount_type"
    t.decimal "discount_value", precision: 10, scale: 4
    t.string "currency_code", default: "BRL"
    t.string "applies_to"
    t.decimal "min_purchase_amount", precision: 10, scale: 2
    t.integer "min_quantity"
    t.string "customer_eligibility", default: "Todos os clientes"
    t.integer "usage_limit"
    t.integer "usage_count", default: 0
    t.boolean "one_per_customer", default: false
    t.boolean "combines_with_product", default: false
    t.boolean "combines_with_shipping", default: false
    t.boolean "combines_with_order", default: false
    t.json "shopify_data"
    t.datetime "last_synced_at"
    t.boolean "needs_sync", default: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["code"], name: "index_discounts_on_code"
    t.index ["ends_at"], name: "index_discounts_on_ends_at"
    t.index ["is_active"], name: "index_discounts_on_is_active"
    t.index ["is_expired"], name: "index_discounts_on_is_expired"
    t.index ["last_synced_at"], name: "index_discounts_on_last_synced_at"
    t.index ["needs_sync"], name: "index_discounts_on_needs_sync"
    t.index ["shopify_node_id"], name: "index_discounts_on_shopify_node_id", unique: true
    t.index ["starts_at"], name: "index_discounts_on_starts_at"
  end

  create_table "fiscal_exports", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.string "status", limit: 12, default: "na_fila", null: false
    t.string "title", null: false
    t.json "filters"
    t.boolean "danfe", default: false, null: false
    t.integer "total", default: 0, null: false
    t.integer "done", default: 0, null: false
    t.integer "missing", default: 0, null: false
    t.string "error", limit: 500
    t.datetime "finished_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["user_id"], name: "index_fiscal_exports_on_user_id"
  end

  create_table "fiscal_note_corrections", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.bigint "fiscal_note_id", null: false
    t.integer "sequence", null: false
    t.text "correction", null: false
    t.string "protocol"
    t.datetime "registered_at"
    t.string "created_by"
    t.string "sefaz_status_code"
    t.text "sefaz_message"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["fiscal_note_id", "sequence"], name: "index_fiscal_note_corrections_on_fiscal_note_id_and_sequence", unique: true
    t.index ["fiscal_note_id"], name: "index_fiscal_note_corrections_on_fiscal_note_id"
  end

  create_table "fiscal_notes", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.bigint "company_id", null: false
    t.bigint "b2b_order_id"
    t.integer "number", null: false
    t.integer "series", null: false
    t.string "access_key", limit: 44
    t.integer "environment", default: 2, null: false
    t.string "operation_nature"
    t.string "cfop_summary"
    t.integer "status", default: 0, null: false
    t.string "protocol"
    t.decimal "total_value", precision: 12, scale: 2, default: "0.0", null: false
    t.text "error_message"
    t.datetime "issued_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "order_id"
    t.string "shopify_order_name"
    t.string "sefaz_status_code"
    t.text "sefaz_message"
    t.string "sefaz_receipt"
    t.datetime "authorized_at"
    t.bigint "operation_nature_id"
    t.bigint "internal_transfer_shipment_id"
    t.text "cancel_reason"
    t.string "cancel_protocol"
    t.datetime "canceled_at"
    t.string "canceled_by"
    t.string "role"
    t.string "payment_method", limit: 2
    t.bigint "stock_placement_id"
    t.boolean "standalone", default: false, null: false
    t.json "standalone_data"
    t.string "recipient_name"
    t.string "reference_key", limit: 44
    t.index ["access_key"], name: "index_fiscal_notes_on_access_key"
    t.index ["b2b_order_id", "role"], name: "index_fiscal_notes_on_b2b_order_id_and_role"
    t.index ["b2b_order_id"], name: "index_fiscal_notes_on_b2b_order_id"
    t.index ["company_id", "environment", "series", "number"], name: "index_fiscal_notes_on_company_env_series_number", unique: true
    t.index ["company_id"], name: "index_fiscal_notes_on_company_id"
    t.index ["internal_transfer_shipment_id"], name: "index_fiscal_notes_on_internal_transfer_shipment_id"
    t.index ["operation_nature_id"], name: "index_fiscal_notes_on_operation_nature_id"
    t.index ["order_id"], name: "index_fiscal_notes_on_order_id"
    t.index ["reference_key"], name: "index_fiscal_notes_on_reference_key"
    t.index ["status"], name: "index_fiscal_notes_on_status"
    t.index ["stock_placement_id"], name: "index_fiscal_notes_on_stock_placement_id"
  end

  create_table "honey_suggestions", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.string "link", limit: 1000
    t.text "notes"
    t.string "status", default: "nova", null: false
    t.text "response"
    t.bigint "responded_by_id"
    t.datetime "responded_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["responded_by_id"], name: "index_honey_suggestions_on_responded_by_id"
    t.index ["status"], name: "index_honey_suggestions_on_status"
    t.index ["user_id"], name: "index_honey_suggestions_on_user_id"
  end

  create_table "hr_alerts", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.bigint "hr_employee_id", null: false
    t.date "work_date", null: false
    t.string "kind", limit: 30, null: false
    t.integer "minutes"
    t.text "message"
    t.datetime "notified_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["hr_employee_id", "work_date", "kind"], name: "index_hr_alerts_on_hr_employee_id_and_work_date_and_kind", unique: true
    t.index ["hr_employee_id"], name: "index_hr_alerts_on_hr_employee_id"
    t.index ["work_date"], name: "index_hr_alerts_on_work_date"
  end

  create_table "hr_employees", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.string "name", null: false
    t.string "cpf", limit: 14
    t.string "role"
    t.string "email"
    t.string "phone", limit: 30
    t.bigint "company_id", null: false
    t.string "state", limit: 2, null: false
    t.date "admission_date"
    t.integer "weekly_minutes", default: 2640, null: false
    t.json "schedule"
    t.string "punch_token", null: false
    t.boolean "active", default: true, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "user_id"
    t.index ["company_id"], name: "index_hr_employees_on_company_id"
    t.index ["cpf"], name: "index_hr_employees_on_cpf"
    t.index ["punch_token"], name: "index_hr_employees_on_punch_token", unique: true
    t.index ["user_id"], name: "index_hr_employees_on_user_id", unique: true
  end

  create_table "hr_time_punches", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.bigint "hr_employee_id", null: false
    t.string "kind", limit: 20, null: false
    t.datetime "punched_at", null: false
    t.date "work_date", null: false
    t.bigint "nsr", null: false
    t.string "source", limit: 10, default: "link", null: false
    t.string "ip", limit: 64
    t.string "user_agent"
    t.bigint "created_by_id"
    t.text "note"
    t.datetime "annulled_at"
    t.bigint "annulled_by_id"
    t.text "annul_reason"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["annulled_by_id"], name: "index_hr_time_punches_on_annulled_by_id"
    t.index ["created_by_id"], name: "index_hr_time_punches_on_created_by_id"
    t.index ["hr_employee_id", "work_date"], name: "index_hr_time_punches_on_hr_employee_id_and_work_date"
    t.index ["hr_employee_id"], name: "index_hr_time_punches_on_hr_employee_id"
    t.index ["nsr"], name: "index_hr_time_punches_on_nsr", unique: true
  end

  create_table "internal_transfer_approvers", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["user_id"], name: "index_internal_transfer_approvers_on_user_id", unique: true
  end

  create_table "internal_transfer_events", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.bigint "internal_transfer_id", null: false
    t.bigint "internal_transfer_shipment_id"
    t.bigint "user_id"
    t.string "action", null: false
    t.text "message"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["internal_transfer_id"], name: "index_internal_transfer_events_on_internal_transfer_id"
    t.index ["internal_transfer_shipment_id"], name: "idx_on_internal_transfer_shipment_id_8854cee26a"
    t.index ["user_id"], name: "index_internal_transfer_events_on_user_id"
  end

  create_table "internal_transfer_items", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.bigint "internal_transfer_shipment_id", null: false
    t.bigint "product_id", null: false
    t.integer "quantity", null: false
    t.integer "status", default: 0, null: false
    t.integer "available_before"
    t.text "error_message"
    t.string "reserve_adjustment_id"
    t.string "receive_adjustment_id"
    t.datetime "reserved_at"
    t.datetime "received_at"
    t.datetime "cancelled_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["internal_transfer_shipment_id", "product_id"], name: "idx_transfer_items_unique_product", unique: true
    t.index ["internal_transfer_shipment_id"], name: "index_internal_transfer_items_on_internal_transfer_shipment_id"
    t.index ["product_id"], name: "index_internal_transfer_items_on_product_id"
  end

  create_table "internal_transfer_shipments", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.bigint "internal_transfer_id", null: false
    t.bigint "origin_location_id", null: false
    t.integer "status", default: 0, null: false
    t.string "tracking_code"
    t.bigint "reserved_by_id"
    t.bigint "sent_by_id"
    t.bigint "received_by_id"
    t.bigint "cancelled_by_id"
    t.datetime "reserved_at"
    t.datetime "sent_at"
    t.datetime "received_at"
    t.datetime "cancelled_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["cancelled_by_id"], name: "index_internal_transfer_shipments_on_cancelled_by_id"
    t.index ["internal_transfer_id", "origin_location_id"], name: "idx_transfer_shipments_unique_origin", unique: true
    t.index ["internal_transfer_id"], name: "index_internal_transfer_shipments_on_internal_transfer_id"
    t.index ["origin_location_id"], name: "index_internal_transfer_shipments_on_origin_location_id"
    t.index ["received_by_id"], name: "index_internal_transfer_shipments_on_received_by_id"
    t.index ["reserved_by_id"], name: "index_internal_transfer_shipments_on_reserved_by_id"
    t.index ["sent_by_id"], name: "index_internal_transfer_shipments_on_sent_by_id"
  end

  create_table "internal_transfers", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.bigint "destination_location_id", null: false
    t.bigint "requested_by_id", null: false
    t.text "notes"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.integer "approval_status", default: 0, null: false
    t.bigint "reviewed_by_id"
    t.datetime "reviewed_at"
    t.text "rejection_reason"
    t.index ["destination_location_id"], name: "index_internal_transfers_on_destination_location_id"
    t.index ["requested_by_id"], name: "index_internal_transfers_on_requested_by_id"
    t.index ["reviewed_by_id"], name: "index_internal_transfers_on_reviewed_by_id"
  end

  create_table "locations", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.string "slug", null: false
    t.string "name", null: false
    t.decimal "kpi_ratio", precision: 5, scale: 2
    t.datetime "kpi_updated_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "shopify_location_id"
    t.bigint "company_id"
    t.index ["company_id"], name: "index_locations_on_company_id"
    t.index ["kpi_ratio"], name: "index_locations_on_kpi_ratio"
    t.index ["shopify_location_id"], name: "index_locations_on_shopify_location_id", unique: true
    t.index ["slug"], name: "index_locations_on_slug", unique: true
  end

  create_table "log02_stock_items", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.string "sku", null: false
    t.bigint "product_id"
    t.integer "total"
    t.integer "reserved"
    t.integer "available"
    t.string "error"
    t.datetime "checked_at", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["product_id"], name: "index_log02_stock_items_on_product_id"
    t.index ["sku"], name: "index_log02_stock_items_on_sku", unique: true
  end

  create_table "log02_stock_refreshes", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.bigint "user_id"
    t.string "status", default: "running", null: false
    t.integer "total", default: 0, null: false
    t.integer "done", default: 0, null: false
    t.integer "failed", default: 0, null: false
    t.datetime "started_at"
    t.datetime "finished_at"
    t.string "error", limit: 500
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["user_id"], name: "index_log02_stock_refreshes_on_user_id"
  end

  create_table "logs", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.string "resource_type", null: false
    t.string "resource_id"
    t.string "action_type", null: false
    t.string "resource_name"
    t.text "details"
    t.text "old_values"
    t.text "new_values"
    t.string "ip_address"
    t.string "user_agent"
    t.text "error_message"
    t.boolean "success", default: true
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["action_type"], name: "index_logs_on_action_type"
    t.index ["created_at"], name: "index_logs_on_created_at"
    t.index ["resource_name"], name: "index_logs_on_resource_name"
    t.index ["resource_type", "resource_id"], name: "index_logs_on_resource_type_and_resource_id"
    t.index ["resource_type"], name: "index_logs_on_resource_type"
    t.index ["success"], name: "index_logs_on_success"
    t.index ["user_id", "resource_type"], name: "index_logs_on_user_id_and_resource_type"
    t.index ["user_id"], name: "index_logs_on_user_id"
  end

  create_table "marketing_campaigns", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.string "name", null: false
    t.text "objective"
    t.date "start_date", null: false
    t.date "end_date", null: false
    t.integer "users_per_week", default: 0
    t.integer "status", default: 0, null: false
    t.integer "campaign_type", default: 0, null: false
    t.integer "created_by_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.date "sync_from_date"
    t.integer "min_days_abandoned", default: 0
    t.index ["campaign_type"], name: "index_marketing_campaigns_on_campaign_type"
    t.index ["created_by_id"], name: "index_marketing_campaigns_on_created_by_id"
    t.index ["start_date", "end_date"], name: "index_marketing_campaigns_on_start_date_and_end_date"
    t.index ["status"], name: "index_marketing_campaigns_on_status"
    t.index ["sync_from_date"], name: "index_marketing_campaigns_on_sync_from_date"
  end

  create_table "marketing_tasks", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.bigint "marketing_campaign_id", null: false
    t.bigint "user_id"
    t.string "lead_email"
    t.string "lead_name"
    t.string "lead_phone"
    t.json "lead_data"
    t.integer "status", default: 0, null: false
    t.boolean "converted", default: false
    t.string "order_number"
    t.decimal "order_value", precision: 10, scale: 2
    t.datetime "started_at"
    t.datetime "completed_at"
    t.datetime "converted_at"
    t.text "notes"
    t.string "shopify_checkout_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.integer "task_type", default: 0, null: false
    t.date "due_date"
    t.index ["converted"], name: "index_marketing_tasks_on_converted"
    t.index ["due_date"], name: "index_marketing_tasks_on_due_date"
    t.index ["lead_email"], name: "index_marketing_tasks_on_lead_email"
    t.index ["marketing_campaign_id", "status"], name: "index_marketing_tasks_on_marketing_campaign_id_and_status"
    t.index ["marketing_campaign_id"], name: "index_marketing_tasks_on_marketing_campaign_id"
    t.index ["shopify_checkout_id"], name: "index_marketing_tasks_on_shopify_checkout_id"
    t.index ["status"], name: "index_marketing_tasks_on_status"
    t.index ["task_type"], name: "index_marketing_tasks_on_task_type"
    t.index ["user_id", "status"], name: "index_marketing_tasks_on_user_id_and_status"
    t.index ["user_id", "task_type"], name: "index_marketing_tasks_on_user_id_and_task_type"
    t.index ["user_id"], name: "index_marketing_tasks_on_user_id"
  end

  create_table "motors", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.string "job_name"
    t.datetime "start_time"
    t.datetime "end_time"
    t.integer "running_time"
    t.text "link"
    t.string "step"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
  end

  create_table "operation_nature_icms_exceptions", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.bigint "operation_nature_id", null: false
    t.json "destination_states", null: false
    t.json "origin_states"
    t.string "icms_situation", default: "00", null: false
    t.string "cfop"
    t.decimal "icms_rate", precision: 5, scale: 2, default: "0.0", null: false
    t.boolean "difal", default: false, null: false
    t.decimal "fcp_rate", precision: 5, scale: 2, default: "0.0", null: false
    t.text "notes"
    t.text "fisco_notes"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["operation_nature_id"], name: "index_operation_nature_icms_exceptions_on_operation_nature_id"
  end

  create_table "operation_natures", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.bigint "company_id", null: false
    t.string "description", null: false
    t.integer "kind", default: 0, null: false
    t.boolean "default_for_kind", default: false, null: false
    t.integer "purpose", default: 1, null: false
    t.boolean "final_consumer", default: true, null: false
    t.string "cfop", null: false
    t.string "cfop_interstate_non_contributor"
    t.string "icms_situation", default: "00", null: false
    t.decimal "icms_rate", precision: 5, scale: 2, default: "0.0", null: false
    t.boolean "difal", default: true, null: false
    t.json "uf_rates"
    t.string "pis_cst", default: "01", null: false
    t.decimal "pis_rate", precision: 6, scale: 4, default: "0.0", null: false
    t.string "cofins_cst", default: "01", null: false
    t.decimal "cofins_rate", precision: 6, scale: 4, default: "0.0", null: false
    t.boolean "exclude_icms_from_pis_cofins_base", default: true, null: false
    t.text "notes"
    t.text "fisco_notes"
    t.boolean "active", default: true, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "ibs_cbs_mode", default: "auto", null: false
    t.string "ibs_cbs_cst", default: "000", null: false
    t.string "ibs_cbs_class", default: "000001", null: false
    t.decimal "ibs_uf_rate", precision: 5, scale: 2, default: "0.1", null: false
    t.decimal "ibs_mun_rate", precision: 5, scale: 2, default: "0.0", null: false
    t.decimal "cbs_rate", precision: 5, scale: 2, default: "0.9", null: false
    t.date "next_pis_cofins_on"
    t.decimal "next_pis_rate", precision: 6, scale: 4
    t.decimal "next_cofins_rate", precision: 6, scale: 4
    t.index ["company_id"], name: "index_operation_natures_on_company_id"
  end

  create_table "order_items", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.bigint "order_id", null: false
    t.bigint "product_id"
    t.string "price"
    t.integer "quantity"
    t.integer "tiny_product_id"
    t.integer "order_tiny_id"
    t.string "sku"
    t.boolean "canceled", default: false
    t.date "order_date_bh_shopping"
    t.date "order_date_lagoa_seca"
    t.date "order_date_rj"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["order_id"], name: "index_order_items_on_order_id"
    t.index ["product_id"], name: "index_order_items_on_product_id"
  end

  create_table "order_parcels", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.bigint "order_pdv_id", null: false
    t.string "payment_method", null: false
    t.decimal "amount", precision: 10, scale: 2, null: false
    t.string "integration_id"
    t.string "status", default: "pending"
    t.text "notes"
    t.json "payment_data"
    t.datetime "paid_at"
    t.datetime "failed_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["integration_id"], name: "index_order_parcels_on_integration_id"
    t.index ["order_pdv_id", "status"], name: "index_order_parcels_on_order_pdv_id_and_status"
    t.index ["order_pdv_id"], name: "index_order_parcels_on_order_pdv_id"
    t.index ["status"], name: "index_order_parcels_on_status"
  end

  create_table "order_pdv_items", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.bigint "order_pdv_id", null: false
    t.bigint "product_id", null: false
    t.string "sku", null: false
    t.string "product_name", null: false
    t.decimal "price", precision: 10, scale: 2, null: false
    t.integer "quantity", null: false
    t.decimal "total", precision: 10, scale: 2, null: false
    t.string "option1"
    t.string "image_url"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["order_pdv_id", "product_id"], name: "index_order_pdv_items_on_order_pdv_id_and_product_id"
    t.index ["order_pdv_id"], name: "index_order_pdv_items_on_order_pdv_id"
    t.index ["product_id"], name: "index_order_pdv_items_on_product_id"
  end

  create_table "order_pdvs", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.string "customer_name"
    t.string "customer_email"
    t.string "customer_phone"
    t.string "customer_cpf"
    t.string "address1"
    t.string "city"
    t.string "state"
    t.string "zip"
    t.string "store_type", null: false
    t.string "payment_method"
    t.decimal "subtotal", precision: 10, scale: 2, null: false
    t.decimal "discount_amount", precision: 10, scale: 2, default: "0.0"
    t.string "discount_reason"
    t.decimal "total_price", precision: 10, scale: 2, null: false
    t.text "notes"
    t.text "order_note"
    t.string "status", limit: 20, default: "pending", null: false
    t.string "shopify_order_id"
    t.string "shopify_order_number"
    t.text "integration_error"
    t.datetime "integrated_at"
    t.integer "integration_attempts", default: 0
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "address2"
    t.string "reservation_status"
    t.string "coupon_code"
    t.decimal "coupon_discount_amount", precision: 10, scale: 2, default: "0.0"
    t.text "multi_payments"
    t.text "inventory_reservations"
    t.text "reservation_error"
    t.bigint "client_id"
    t.string "tiny_order_id"
    t.string "tiny_order_number"
    t.string "tiny_status"
    t.datetime "tiny_integrated_at"
    t.text "tiny_error"
    t.index ["client_id"], name: "index_order_pdvs_on_client_id"
    t.index ["coupon_code"], name: "index_order_pdvs_on_coupon_code"
    t.index ["created_at"], name: "index_order_pdvs_on_created_at"
    t.index ["payment_method"], name: "index_order_pdvs_on_payment_method"
    t.index ["reservation_status"], name: "index_order_pdvs_on_reservation_status"
    t.index ["shopify_order_id"], name: "index_order_pdvs_on_shopify_order_id"
    t.index ["status"], name: "index_order_pdvs_on_status"
    t.index ["tiny_order_id"], name: "index_order_pdvs_on_tiny_order_id"
    t.index ["user_id"], name: "index_order_pdvs_on_user_id"
  end

  create_table "orders", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.bigint "location_id"
    t.bigint "kinds"
    t.integer "tiny_order_id"
    t.string "shopify_order_id"
    t.string "tags"
    t.string "tiny_creation_date"
    t.string "staff_id"
    t.string "staff_name"
    t.datetime "shopify_creation_date"
    t.json "iglu_payments"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "customer_id"
    t.json "note_attributes"
    t.json "discount_codes"
    t.decimal "current_total_price", precision: 10, scale: 2
    t.decimal "current_total_discounts", precision: 10, scale: 2
    t.index ["customer_id"], name: "index_orders_on_customer_id"
    t.index ["location_id"], name: "index_orders_on_location_id"
  end

  create_table "planner_order_items", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.bigint "planner_order_id", null: false
    t.string "name", null: false
    t.string "sku", null: false
    t.integer "quantity", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["planner_order_id"], name: "index_planner_order_items_on_planner_order_id"
    t.index ["sku"], name: "index_planner_order_items_on_sku"
  end

  create_table "planner_orders", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.bigint "user_id"
    t.string "reference", null: false
    t.integer "status", default: 0, null: false
    t.text "error_message"
    t.datetime "transmitted_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "tiny_note_number"
    t.text "tiny_response"
    t.string "csv_filename"
    t.string "order_number"
    t.text "tags"
    t.index ["reference"], name: "index_planner_orders_on_reference", unique: true
    t.index ["status"], name: "index_planner_orders_on_status"
    t.index ["user_id"], name: "index_planner_orders_on_user_id"
  end

  create_table "product_updates", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.bigint "product_id", null: false
    t.bigint "user_id", null: false
    t.bigint "kinds"
    t.string "field"
    t.string "original_value"
    t.string "modified_value"
    t.string "json_return"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["product_id"], name: "index_product_updates_on_product_id"
    t.index ["user_id"], name: "index_product_updates_on_user_id"
  end

  create_table "products", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.string "sku"
    t.string "tiny_lagoa_seca_product_id"
    t.integer "tiny_bh_shopping_id"
    t.integer "tiny_rj_id"
    t.string "tiny_2_id"
    t.string "shopify_product_id"
    t.string "shopify_variant_id"
    t.string "shopify_inventory_item_id"
    t.string "shopify_product_name"
    t.string "cost"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "price"
    t.string "compare_at_price"
    t.string "vendor"
    t.string "option1"
    t.string "option2"
    t.string "option3"
    t.string "stock_lagoa_seca"
    t.string "stock_bh_shopping"
    t.integer "stock_rj"
    t.integer "stock_fortaleza_rio_mar", default: 0
    t.integer "stock_porto_alegre_bourbon", default: 0
    t.integer "stock_eldorado_sp", default: 0
    t.string "stock_tiny_2"
    t.string "tags"
    t.text "image_url"
    t.integer "stock_shopping_analia_franco"
    t.integer "stock_iguatemi_campinas"
    t.string "ncm"
    t.string "cest"
    t.integer "origin", default: 0, null: false
    t.string "commercial_unit", default: "UN", null: false
    t.index ["stock_eldorado_sp"], name: "index_products_on_stock_eldorado_sp"
    t.index ["stock_fortaleza_rio_mar"], name: "index_products_on_stock_fortaleza_rio_mar"
    t.index ["stock_porto_alegre_bourbon"], name: "index_products_on_stock_porto_alegre_bourbon"
  end

  create_table "profile_ticket_sectors", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.bigint "profile_id", null: false
    t.bigint "ticket_sector_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["profile_id", "ticket_sector_id"], name: "index_profile_ticket_sectors_on_profile_and_sector", unique: true
    t.index ["profile_id"], name: "index_profile_ticket_sectors_on_profile_id"
    t.index ["ticket_sector_id"], name: "index_profile_ticket_sectors_on_ticket_sector_id"
  end

  create_table "profiles", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.string "name", null: false
    t.string "description"
    t.boolean "active", default: true
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.json "allowed_locations"
    t.index ["name"], name: "index_profiles_on_name", unique: true
  end

  create_table "screen_permissions", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.bigint "profile_id", null: false
    t.string "screen_key", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "actions", default: "", null: false
    t.index ["profile_id", "screen_key"], name: "index_screen_permissions_on_profile_id_and_screen_key", unique: true
    t.index ["profile_id"], name: "index_screen_permissions_on_profile_id"
  end

  create_table "stock_correction_items", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.bigint "stock_correction_id", null: false
    t.bigint "product_id", null: false
    t.boolean "checked", default: false
    t.boolean "needs_correction", default: false
    t.integer "current_stock"
    t.integer "corrected_stock"
    t.string "correction_reason"
    t.boolean "executed", default: false
    t.datetime "executed_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.datetime "last_shopify_sync_at"
    t.string "shopify_sync_status", default: "pending"
    t.text "shopify_sync_error"
    t.integer "stock_before", default: 0
    t.index ["last_shopify_sync_at"], name: "index_stock_correction_items_on_last_shopify_sync_at"
    t.index ["needs_correction"], name: "index_stock_correction_items_on_needs_correction"
    t.index ["product_id"], name: "index_stock_correction_items_on_product_id"
    t.index ["shopify_sync_status"], name: "index_stock_correction_items_on_shopify_sync_status"
    t.index ["stock_before"], name: "index_stock_correction_items_on_stock_before"
    t.index ["stock_correction_id", "product_id"], name: "idx_on_stock_correction_id_product_id_f0f4e197f0", unique: true
    t.index ["stock_correction_id"], name: "index_stock_correction_items_on_stock_correction_id"
  end

  create_table "stock_corrections", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.date "correction_date", null: false
    t.string "reason", null: false
    t.string "location", null: false
    t.string "status", default: "pending"
    t.text "notes"
    t.datetime "executed_at"
    t.bigint "user_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.datetime "deleted_at"
    t.datetime "integration_started_at"
    t.string "integration_status"
    t.text "integration_error"
    t.bigint "location_id"
    t.index ["correction_date"], name: "index_stock_corrections_on_correction_date"
    t.index ["deleted_at"], name: "index_stock_corrections_on_deleted_at"
    t.index ["integration_status"], name: "index_stock_corrections_on_integration_status"
    t.index ["location", "status"], name: "index_stock_corrections_on_location_and_status"
    t.index ["location_id"], name: "index_stock_corrections_on_location_id"
    t.index ["user_id"], name: "index_stock_corrections_on_user_id"
  end

  create_table "stock_entries", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.bigint "company_id"
    t.string "access_key", limit: 44, null: false
    t.integer "number", null: false
    t.integer "series"
    t.string "supplier_name"
    t.string "supplier_cnpj", limit: 20
    t.string "supplier_state", limit: 2
    t.string "recipient_cnpj", limit: 20
    t.string "nature_text"
    t.datetime "issued_at"
    t.decimal "total_value", precision: 14, scale: 2, default: "0.0", null: false
    t.decimal "products_value", precision: 14, scale: 2, default: "0.0", null: false
    t.boolean "authorized", default: false, null: false
    t.bigint "created_by_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.datetime "scheduling_emailed_at"
    t.bigint "scheduling_emailed_by_id"
    t.index ["access_key"], name: "index_stock_entries_on_access_key", unique: true
    t.index ["company_id"], name: "index_stock_entries_on_company_id"
    t.index ["created_by_id"], name: "index_stock_entries_on_created_by_id"
  end

  create_table "stock_entry_confirmations", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.bigint "stock_entry_id", null: false
    t.bigint "user_id", null: false
    t.datetime "issued_at", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["stock_entry_id"], name: "index_stock_entry_confirmations_on_stock_entry_id", unique: true
    t.index ["user_id"], name: "index_stock_entry_confirmations_on_user_id"
  end

  create_table "stock_entry_item_links", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.bigint "stock_entry_item_id", null: false
    t.bigint "product_id"
    t.bigint "user_id"
    t.string "ignored_reason"
    t.boolean "remember", default: false, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.integer "match_kind", default: 0, null: false
    t.index ["product_id"], name: "index_stock_entry_item_links_on_product_id"
    t.index ["stock_entry_item_id"], name: "index_stock_entry_item_links_on_stock_entry_item_id", unique: true
    t.index ["user_id"], name: "index_stock_entry_item_links_on_user_id"
  end

  create_table "stock_entry_items", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.bigint "stock_entry_id", null: false
    t.integer "position", null: false
    t.string "sku", null: false
    t.string "ean"
    t.string "description"
    t.string "ncm", limit: 10
    t.string "cest", limit: 10
    t.integer "origin"
    t.string "cfop", limit: 4
    t.string "unit", limit: 10
    t.decimal "quantity", precision: 14, scale: 4, null: false
    t.decimal "unit_price", precision: 16, scale: 6, default: "0.0", null: false
    t.decimal "total", precision: 14, scale: 2, default: "0.0", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["stock_entry_id", "sku"], name: "index_stock_entry_items_on_stock_entry_id_and_sku"
    t.index ["stock_entry_id"], name: "index_stock_entry_items_on_stock_entry_id"
  end

  create_table "stock_entry_product_changes", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.bigint "stock_entry_confirmation_id", null: false
    t.bigint "product_id", null: false
    t.string "sku", null: false
    t.decimal "quantity", precision: 20, scale: 4, null: false
    t.decimal "invoice_cost", precision: 16, scale: 6, null: false
    t.string "previous_cost"
    t.string "resulting_cost"
    t.string "previous_ncm"
    t.string "resulting_ncm"
    t.string "ncm_note", null: false
    t.bigint "newer_entry_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["newer_entry_id"], name: "index_stock_entry_product_changes_on_newer_entry_id"
    t.index ["product_id"], name: "index_stock_entry_product_changes_on_product_id"
    t.index ["stock_entry_confirmation_id", "product_id"], name: "idx_entry_confirmation_product", unique: true
  end

  create_table "stock_entry_simulations", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.bigint "stock_entry_id", null: false
    t.bigint "user_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["stock_entry_id"], name: "index_stock_entry_simulations_on_stock_entry_id", unique: true
    t.index ["user_id"], name: "index_stock_entry_simulations_on_user_id"
  end

  create_table "stock_placement_configs", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.string "side", limit: 10, null: false
    t.bigint "company_id"
    t.bigint "operation_nature_id"
    t.json "recipient"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["company_id"], name: "index_stock_placement_configs_on_company_id"
    t.index ["operation_nature_id"], name: "index_stock_placement_configs_on_operation_nature_id"
    t.index ["side"], name: "index_stock_placement_configs_on_side", unique: true
  end

  create_table "stock_placements", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.bigint "stock_entry_id", null: false
    t.string "side", limit: 10, null: false
    t.json "items", null: false
    t.string "csv_filename"
    t.bigint "uploaded_by_id"
    t.bigint "divergence_acknowledged_by_id"
    t.datetime "divergence_acknowledged_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["divergence_acknowledged_by_id"], name: "index_stock_placements_on_divergence_acknowledged_by_id"
    t.index ["stock_entry_id", "side"], name: "index_stock_placements_on_stock_entry_id_and_side", unique: true
    t.index ["stock_entry_id"], name: "index_stock_placements_on_stock_entry_id"
    t.index ["uploaded_by_id"], name: "index_stock_placements_on_uploaded_by_id"
  end

  create_table "stock_reservation_priorities", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.string "source", null: false
    t.integer "level", default: 1, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["source"], name: "index_stock_reservation_priorities_on_source", unique: true
  end

  create_table "stock_reservation_refreshes", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.integer "account", null: false
    t.datetime "last_refreshed_at"
    t.string "status", default: "idle", null: false
    t.string "message"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["account"], name: "index_stock_reservation_refreshes_on_account", unique: true
  end

  create_table "stock_reservations", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.integer "account", null: false
    t.string "tiny_order_id", null: false
    t.string "tiny_order_number"
    t.string "customer_name"
    t.date "order_date"
    t.string "sku", null: false
    t.decimal "quantity", precision: 12, scale: 3, default: "0.0", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "ecommerce_number"
    t.string "invoice_id"
    t.string "source"
    t.index ["account", "sku"], name: "index_stock_reservations_on_account_and_sku"
    t.index ["account", "tiny_order_id"], name: "index_stock_reservations_on_account_and_tiny_order_id"
  end

  create_table "stock_sync_configs", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.boolean "enabled", default: false, null: false
    t.text "days_of_week", null: false
    t.text "hours", null: false
    t.datetime "last_execution"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
  end

  create_table "stock_sync_failures", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.bigint "attempt_id", null: false
    t.bigint "product_id"
    t.string "sku"
    t.string "stage"
    t.string "reason", limit: 500
    t.datetime "created_at", null: false
    t.index ["attempt_id"], name: "index_stock_sync_failures_on_attempt_id"
  end

  create_table "stock_withdrawal_items", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.bigint "stock_withdrawal_id", null: false
    t.bigint "product_id", null: false
    t.bigint "location_id", null: false
    t.integer "quantity", null: false
    t.integer "status", default: 0, null: false
    t.integer "available_before"
    t.text "error_message"
    t.string "shopify_adjustment_id"
    t.datetime "withdrawn_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.datetime "reverted_at"
    t.string "reversal_adjustment_id"
    t.bigint "reverted_by_id"
    t.index ["location_id"], name: "index_stock_withdrawal_items_on_location_id"
    t.index ["product_id"], name: "index_stock_withdrawal_items_on_product_id"
    t.index ["reverted_by_id"], name: "index_stock_withdrawal_items_on_reverted_by_id"
    t.index ["stock_withdrawal_id", "product_id", "location_id"], name: "idx_withdrawal_items_unique_product_location", unique: true
    t.index ["stock_withdrawal_id"], name: "index_stock_withdrawal_items_on_stock_withdrawal_id"
  end

  create_table "stock_withdrawals", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.date "withdrawal_date", null: false
    t.string "reason", default: "shrinkage", null: false
    t.text "notes"
    t.integer "status", default: 0, null: false
    t.bigint "user_id", null: false
    t.datetime "completed_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["status"], name: "index_stock_withdrawals_on_status"
    t.index ["user_id"], name: "index_stock_withdrawals_on_user_id"
  end

  create_table "table_column_preferences", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.string "table_key", limit: 191, null: false
    t.json "columns", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["user_id", "table_key"], name: "index_table_column_preferences_on_user_id_and_table_key", unique: true
    t.index ["user_id"], name: "index_table_column_preferences_on_user_id"
  end

  create_table "ticket_messages", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.bigint "ticket_id", null: false
    t.bigint "user_id"
    t.integer "kind", default: 0, null: false
    t.text "body"
    t.integer "status_from"
    t.integer "status_to"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["ticket_id"], name: "index_ticket_messages_on_ticket_id"
    t.index ["user_id"], name: "index_ticket_messages_on_user_id"
  end

  create_table "ticket_participants", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.bigint "ticket_id", null: false
    t.bigint "user_id", null: false
    t.integer "role", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["ticket_id", "user_id"], name: "index_ticket_participants_on_ticket_id_and_user_id", unique: true
    t.index ["ticket_id"], name: "index_ticket_participants_on_ticket_id"
    t.index ["user_id"], name: "index_ticket_participants_on_user_id"
  end

  create_table "ticket_responsabilities", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.string "name", null: false
    t.text "description"
    t.integer "response_time_hours", null: false
    t.boolean "active", default: true, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "ticket_sector_id"
    t.index ["name"], name: "index_ticket_responsabilities_on_name", unique: true
    t.index ["ticket_sector_id"], name: "index_ticket_responsabilities_on_ticket_sector_id"
  end

  create_table "ticket_responsability_users", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.bigint "ticket_responsability_id", null: false
    t.bigint "user_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["ticket_responsability_id", "user_id"], name: "index_ticket_resp_users_on_resp_and_user", unique: true
    t.index ["ticket_responsability_id"], name: "index_ticket_responsability_users_on_ticket_responsability_id"
    t.index ["user_id"], name: "index_ticket_responsability_users_on_user_id"
  end

  create_table "ticket_sectors", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.string "name", null: false
    t.text "description"
    t.boolean "active", default: true, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["name"], name: "index_ticket_sectors_on_name", unique: true
  end

  create_table "tickets", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.string "title", null: false
    t.text "description", null: false
    t.bigint "ticket_responsability_id", null: false
    t.bigint "requester_id", null: false
    t.integer "status", default: 0, null: false
    t.datetime "due_at"
    t.datetime "overdue_notified_at"
    t.text "solution"
    t.datetime "resolved_at"
    t.datetime "closed_at"
    t.datetime "last_activity_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["due_at"], name: "index_tickets_on_due_at"
    t.index ["requester_id"], name: "index_tickets_on_requester_id"
    t.index ["status"], name: "index_tickets_on_status"
    t.index ["ticket_responsability_id"], name: "index_tickets_on_ticket_responsability_id"
  end

  create_table "tiny2_order_reviews", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.string "tiny_order_id", null: false
    t.integer "status", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["tiny_order_id"], name: "index_tiny2_order_reviews_on_tiny_order_id", unique: true
  end

  create_table "tiny_note_months", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.string "account", limit: 4, null: false
    t.date "month", null: false
    t.integer "notes_count", default: 0, null: false
    t.datetime "listed_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["account", "month"], name: "index_tiny_note_months_on_account_and_month", unique: true
  end

  create_table "tiny_notes", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.string "account", limit: 4, null: false
    t.bigint "tiny_id", null: false
    t.bigint "company_id"
    t.integer "number", null: false
    t.integer "series", default: 1, null: false
    t.integer "status", null: false
    t.string "kind", limit: 20, null: false
    t.string "access_key", limit: 44
    t.string "order_number"
    t.string "customer_name"
    t.decimal "total_value", precision: 14, scale: 2, default: "0.0", null: false
    t.datetime "issued_at", null: false
    t.string "operation_nature"
    t.string "cfop_summary"
    t.string "protocol"
    t.string "payment_method", limit: 2
    t.string "xml_state", limit: 10, default: "pendente", null: false
    t.integer "xml_attempts", default: 0, null: false
    t.string "xml_error"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["access_key"], name: "index_tiny_notes_on_access_key"
    t.index ["account", "tiny_id"], name: "index_tiny_notes_on_account_and_tiny_id", unique: true
    t.index ["company_id"], name: "index_tiny_notes_on_company_id"
    t.index ["issued_at"], name: "index_tiny_notes_on_issued_at"
    t.index ["xml_state", "issued_at"], name: "index_tiny_notes_on_xml_state_and_issued_at"
  end

  create_table "transfer_locations", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.string "name", null: false
    t.string "registration", null: false
    t.string "state_registration"
    t.string "street", null: false
    t.string "number", null: false
    t.string "complement"
    t.string "neighbourhood", null: false
    t.string "city", null: false
    t.string "state", null: false
    t.string "zip", null: false
    t.boolean "active", default: true, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "city_ibge_code"
  end

  create_table "user_profiles", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.bigint "profile_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["profile_id"], name: "index_user_profiles_on_profile_id"
    t.index ["user_id", "profile_id"], name: "index_user_profiles_on_user_id_and_profile_id", unique: true
    t.index ["user_id"], name: "index_user_profiles_on_user_id"
  end

  create_table "users", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.string "name"
    t.string "phone"
    t.string "email", default: "", null: false
    t.string "encrypted_password", default: "", null: false
    t.string "reset_password_token"
    t.datetime "reset_password_sent_at"
    t.datetime "remember_created_at"
    t.integer "sign_in_count", default: 0, null: false
    t.datetime "current_sign_in_at"
    t.datetime "last_sign_in_at"
    t.string "current_sign_in_ip"
    t.string "last_sign_in_ip"
    t.string "confirmation_token"
    t.string "unlock_token"
    t.datetime "confirmed_at"
    t.datetime "confirmation_sent_at"
    t.string "unconfirmed_email"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.boolean "active", default: true, null: false
    t.json "allowed_locations"
    t.boolean "ticket_notifications_enabled", default: true, null: false
    t.integer "font_scale", default: 100, null: false
    t.string "login_code_digest"
    t.datetime "login_code_sent_at"
    t.integer "login_code_attempts", default: 0, null: false
    t.boolean "ai_super_powers", default: false, null: false
    t.index ["confirmation_token"], name: "index_users_on_confirmation_token", unique: true
    t.index ["email"], name: "index_users_on_email", unique: true
    t.index ["reset_password_token"], name: "index_users_on_reset_password_token", unique: true
    t.index ["unlock_token"], name: "index_users_on_unlock_token", unique: true
  end

  create_table "whatsapp_activities", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.bigint "conversation_id", null: false
    t.bigint "user_id", null: false
    t.string "action", null: false
    t.bigint "assignee_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["assignee_id"], name: "index_whatsapp_activities_on_assignee_id"
    t.index ["conversation_id"], name: "index_whatsapp_activities_on_conversation_id"
    t.index ["user_id"], name: "index_whatsapp_activities_on_user_id"
  end

  create_table "whatsapp_automation_capabilities", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.bigint "automation_id", null: false
    t.string "key", null: false
    t.boolean "enabled", default: false, null: false
    t.text "trigger"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["automation_id", "key"], name: "index_wa_capabilities_on_automation_and_key", unique: true
    t.index ["automation_id"], name: "index_whatsapp_automation_capabilities_on_automation_id"
  end

  create_table "whatsapp_automation_gaps", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.bigint "automation_id", null: false
    t.bigint "conversation_id", null: false
    t.bigint "message_id"
    t.bigint "rule_id"
    t.text "question", null: false
    t.string "state", default: "open", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["automation_id", "state"], name: "index_whatsapp_automation_gaps_on_automation_id_and_state"
    t.index ["automation_id"], name: "index_whatsapp_automation_gaps_on_automation_id"
    t.index ["conversation_id"], name: "index_whatsapp_automation_gaps_on_conversation_id"
    t.index ["rule_id"], name: "index_whatsapp_automation_gaps_on_rule_id"
  end

  create_table "whatsapp_automation_rules", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.bigint "automation_id", null: false
    t.text "trigger", null: false
    t.text "response", null: false
    t.integer "position", default: 0, null: false
    t.boolean "active", default: true, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["automation_id"], name: "index_whatsapp_automation_rules_on_automation_id"
  end

  create_table "whatsapp_automations", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.bigint "connection_id", null: false
    t.bigint "created_by_id"
    t.string "name", null: false
    t.boolean "enabled", default: false, null: false
    t.string "mode", default: "approve", null: false
    t.text "instructions"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.integer "conversation_mode_minutes", default: 10, null: false
    t.index ["connection_id"], name: "index_whatsapp_automations_on_connection_id"
    t.index ["created_by_id"], name: "index_whatsapp_automations_on_created_by_id"
  end

  create_table "whatsapp_connections", charset: "utf8mb4", collation: "utf8mb4_bin", force: :cascade do |t|
    t.string "name", null: false
    t.string "provider", default: "evolution", null: false
    t.string "instance_key", null: false
    t.text "webhook_token", null: false
    t.string "phone"
    t.string "state", default: "disconnected", null: false
    t.boolean "enabled", default: true, null: false
    t.text "qr_data"
    t.datetime "qr_expires_at"
    t.datetime "provider_updated_at"
    t.datetime "last_event_at"
    t.datetime "last_synced_at"
    t.datetime "sync_requested_at"
    t.string "control_action"
    t.integer "control_version", default: 0, null: false
    t.string "error_code"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.datetime "removed_at"
    t.index ["instance_key"], name: "index_whatsapp_connections_on_instance_key", unique: true
  end

  create_table "whatsapp_contact_aliases", charset: "utf8mb4", collation: "utf8mb4_bin", force: :cascade do |t|
    t.bigint "connection_id", null: false
    t.bigint "contact_id", null: false
    t.string "jid", limit: 191, null: false
    t.index ["connection_id", "jid"], name: "idx_wa_alias_unique", unique: true
    t.index ["connection_id"], name: "index_whatsapp_contact_aliases_on_connection_id"
    t.index ["contact_id"], name: "index_whatsapp_contact_aliases_on_contact_id"
  end

  create_table "whatsapp_contacts", charset: "utf8mb4", collation: "utf8mb4_bin", force: :cascade do |t|
    t.bigint "connection_id", null: false
    t.bigint "customer_id"
    t.string "provider_jid", limit: 191, null: false
    t.string "phone"
    t.string "name"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "confirmed_shopify_customer_id"
    t.index ["connection_id", "provider_jid"], name: "idx_wa_contact_unique", unique: true
    t.index ["connection_id"], name: "index_whatsapp_contacts_on_connection_id"
    t.index ["customer_id"], name: "index_whatsapp_contacts_on_customer_id"
    t.index ["phone"], name: "index_whatsapp_contacts_on_phone"
  end

  create_table "whatsapp_conversations", charset: "utf8mb4", collation: "utf8mb4_bin", force: :cascade do |t|
    t.bigint "connection_id", null: false
    t.bigint "contact_id", null: false
    t.bigint "assignee_id"
    t.string "state", default: "open", null: false
    t.datetime "last_message_at"
    t.string "last_message_preview"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "stage", default: "pending", null: false
    t.boolean "agent_paused", default: false, null: false
    t.datetime "agent_paused_at"
    t.boolean "needs_human", default: false, null: false
    t.string "agent_note", limit: 500
    t.text "agent_draft"
    t.boolean "agent_draft_finish", default: false, null: false
    t.bigint "agent_draft_for_id"
    t.datetime "auto_closed_at"
    t.index ["assignee_id"], name: "index_whatsapp_conversations_on_assignee_id"
    t.index ["connection_id", "contact_id"], name: "idx_wa_conversation_unique", unique: true
    t.index ["connection_id", "last_message_at"], name: "idx_wa_inbox"
    t.index ["connection_id", "state", "last_message_at"], name: "idx_wa_open_by_age"
    t.index ["connection_id"], name: "index_whatsapp_conversations_on_connection_id"
    t.index ["contact_id"], name: "index_whatsapp_conversations_on_contact_id"
    t.index ["stage"], name: "index_whatsapp_conversations_on_stage"
  end

  create_table "whatsapp_events", charset: "utf8mb4", collation: "utf8mb4_bin", force: :cascade do |t|
    t.bigint "connection_id", null: false
    t.string "digest", limit: 64, null: false
    t.string "kind", null: false
    t.text "payload", size: :long, null: false
    t.datetime "occurred_at", null: false
    t.datetime "processed_at"
    t.integer "attempts", default: 0, null: false
    t.string "error_code"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["connection_id", "digest"], name: "idx_wa_event_unique", unique: true
    t.index ["connection_id"], name: "index_whatsapp_events_on_connection_id"
    t.index ["processed_at", "attempts"], name: "idx_wa_pending_events"
  end

  create_table "whatsapp_media", charset: "utf8mb4", collation: "utf8mb4_bin", force: :cascade do |t|
    t.bigint "message_id", null: false
    t.string "storage_key", null: false
    t.string "service_name", null: false
    t.string "filename", null: false
    t.string "content_type", null: false
    t.bigint "byte_size", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["message_id"], name: "index_whatsapp_media_on_message_id", unique: true
    t.index ["storage_key"], name: "index_whatsapp_media_on_storage_key", unique: true
  end

  create_table "whatsapp_memberships", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.bigint "connection_id", null: false
    t.bigint "user_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["connection_id", "user_id"], name: "idx_wa_membership_unique", unique: true
    t.index ["connection_id"], name: "index_whatsapp_memberships_on_connection_id"
    t.index ["user_id"], name: "index_whatsapp_memberships_on_user_id"
  end

  create_table "whatsapp_messages", charset: "utf8mb4", collation: "utf8mb4_bin", force: :cascade do |t|
    t.bigint "connection_id", null: false
    t.bigint "conversation_id", null: false
    t.bigint "user_id"
    t.string "provider_id", limit: 191
    t.string "client_nonce", limit: 64
    t.string "direction", null: false
    t.string "kind", default: "text", null: false
    t.text "body"
    t.string "state", null: false
    t.integer "receipt_rank", default: 0, null: false
    t.boolean "historical", default: false, null: false
    t.datetime "sent_at", null: false
    t.datetime "attempted_at"
    t.string "error_code"
    t.string "media_state"
    t.integer "media_attempts", default: 0, null: false
    t.datetime "media_retry_at"
    t.json "provider_key"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.boolean "by_agent", default: false, null: false
    t.datetime "edited_at"
    t.datetime "deleted_at"
    t.string "sender_name", limit: 120
    t.index ["connection_id", "client_nonce"], name: "idx_wa_client_message", unique: true
    t.index ["connection_id", "provider_id"], name: "idx_wa_provider_message", unique: true
    t.index ["connection_id"], name: "index_whatsapp_messages_on_connection_id"
    t.index ["conversation_id", "sent_at", "id"], name: "idx_wa_history"
    t.index ["conversation_id"], name: "index_whatsapp_messages_on_conversation_id"
    t.index ["media_state", "media_retry_at"], name: "idx_wa_pending_media"
    t.index ["state", "attempted_at"], name: "idx_wa_pending_sends"
    t.index ["user_id"], name: "index_whatsapp_messages_on_user_id"
  end

  create_table "whatsapp_reads", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.bigint "conversation_id", null: false
    t.bigint "user_id", null: false
    t.bigint "last_message_id", default: 0, null: false
    t.index ["conversation_id", "user_id"], name: "idx_wa_read_unique", unique: true
    t.index ["conversation_id"], name: "index_whatsapp_reads_on_conversation_id"
    t.index ["user_id"], name: "index_whatsapp_reads_on_user_id"
  end

  create_table "whatsapp_receipts", charset: "utf8mb4", collation: "utf8mb4_bin", force: :cascade do |t|
    t.bigint "connection_id", null: false
    t.string "provider_id", limit: 191, null: false
    t.integer "rank", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["connection_id", "provider_id"], name: "idx_wa_receipt_unique", unique: true
    t.index ["connection_id"], name: "index_whatsapp_receipts_on_connection_id"
  end

  create_table "whatsapp_settings", charset: "utf8mb4", collation: "utf8mb4_0900_ai_ci", force: :cascade do |t|
    t.boolean "auto_close_enabled", default: true, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
  end

  add_foreign_key "active_storage_attachments", "active_storage_blobs", column: "blob_id"
  add_foreign_key "active_storage_variant_records", "active_storage_blobs", column: "blob_id"
  add_foreign_key "b2b_catalog_order_items", "b2b_catalog_orders"
  add_foreign_key "b2b_catalog_order_items", "b2b_catalog_variants"
  add_foreign_key "b2b_catalog_orders", "b2b_catalogs"
  add_foreign_key "b2b_catalog_orders", "b2b_orders"
  add_foreign_key "b2b_catalog_orders", "clients"
  add_foreign_key "b2b_catalog_products", "b2b_catalogs"
  add_foreign_key "b2b_catalog_variants", "b2b_catalog_products"
  add_foreign_key "b2b_catalogs", "clients"
  add_foreign_key "b2b_catalogs", "users"
  add_foreign_key "b2b_order_items", "b2b_orders"
  add_foreign_key "b2b_order_payments", "b2b_orders"
  add_foreign_key "b2b_order_payments", "users", column: "paid_by_id"
  add_foreign_key "b2b_orders", "b2b_orders", column: "replacement_of_id", on_delete: :nullify
  add_foreign_key "b2b_orders", "carriers"
  add_foreign_key "b2b_orders", "carriers", column: "nf_carrier_id", on_delete: :nullify
  add_foreign_key "b2b_orders", "clients"
  add_foreign_key "b2b_orders", "consultants"
  add_foreign_key "b2b_orders", "transfer_locations"
  add_foreign_key "b2b_orders", "users"
  add_foreign_key "b2b_settings", "companies", column: "b2c_issuer_company_id", on_delete: :nullify
  add_foreign_key "b2b_settings", "companies", column: "return_issuer_company_id", on_delete: :nullify
  add_foreign_key "b2b_settings", "companies", column: "supply_issuer_company_id", on_delete: :nullify
  add_foreign_key "b2b_settings", "operation_natures", column: "b2c_nature_id", on_delete: :nullify
  add_foreign_key "b2b_settings", "operation_natures", column: "return_nature_id", on_delete: :nullify
  add_foreign_key "b2b_settings", "operation_natures", column: "supply_nature_id", on_delete: :nullify
  add_foreign_key "campaign_users", "marketing_campaigns"
  add_foreign_key "campaign_users", "users"
  add_foreign_key "cashback_unification_sources", "cashback_unifications"
  add_foreign_key "cashback_unifications", "customers"
  add_foreign_key "cashback_unifications", "users"
  add_foreign_key "companies", "operation_natures", column: "internal_transfer_nature_id", on_delete: :nullify
  add_foreign_key "company_operation_natures", "companies"
  add_foreign_key "company_operation_natures", "operation_natures"
  add_foreign_key "fiscal_exports", "users"
  add_foreign_key "fiscal_note_corrections", "fiscal_notes"
  add_foreign_key "fiscal_notes", "b2b_orders"
  add_foreign_key "fiscal_notes", "companies"
  add_foreign_key "fiscal_notes", "internal_transfer_shipments"
  add_foreign_key "fiscal_notes", "operation_natures"
  add_foreign_key "fiscal_notes", "orders"
  add_foreign_key "fiscal_notes", "stock_placements"
  add_foreign_key "hr_alerts", "hr_employees"
  add_foreign_key "hr_employees", "companies"
  add_foreign_key "hr_employees", "users"
  add_foreign_key "hr_time_punches", "hr_employees"
  add_foreign_key "hr_time_punches", "users", column: "annulled_by_id"
  add_foreign_key "hr_time_punches", "users", column: "created_by_id"
  add_foreign_key "internal_transfer_approvers", "users"
  add_foreign_key "internal_transfer_events", "internal_transfer_shipments"
  add_foreign_key "internal_transfer_events", "internal_transfers"
  add_foreign_key "internal_transfer_events", "users"
  add_foreign_key "internal_transfer_items", "internal_transfer_shipments"
  add_foreign_key "internal_transfer_items", "products"
  add_foreign_key "internal_transfer_shipments", "internal_transfers"
  add_foreign_key "internal_transfer_shipments", "locations", column: "origin_location_id"
  add_foreign_key "internal_transfer_shipments", "users", column: "cancelled_by_id"
  add_foreign_key "internal_transfer_shipments", "users", column: "received_by_id"
  add_foreign_key "internal_transfer_shipments", "users", column: "reserved_by_id"
  add_foreign_key "internal_transfer_shipments", "users", column: "sent_by_id"
  add_foreign_key "internal_transfers", "locations", column: "destination_location_id"
  add_foreign_key "internal_transfers", "users", column: "requested_by_id"
  add_foreign_key "internal_transfers", "users", column: "reviewed_by_id"
  add_foreign_key "locations", "companies"
  add_foreign_key "logs", "users"
  add_foreign_key "marketing_tasks", "marketing_campaigns"
  add_foreign_key "marketing_tasks", "users"
  add_foreign_key "operation_nature_icms_exceptions", "operation_natures"
  add_foreign_key "operation_natures", "companies"
  add_foreign_key "order_items", "orders"
  add_foreign_key "order_items", "products"
  add_foreign_key "order_parcels", "order_pdvs"
  add_foreign_key "order_pdv_items", "order_pdvs"
  add_foreign_key "order_pdv_items", "products"
  add_foreign_key "order_pdvs", "clients"
  add_foreign_key "order_pdvs", "users"
  add_foreign_key "orders", "customers"
  add_foreign_key "orders", "locations"
  add_foreign_key "planner_order_items", "planner_orders"
  add_foreign_key "planner_orders", "users"
  add_foreign_key "product_updates", "products"
  add_foreign_key "product_updates", "users"
  add_foreign_key "profile_ticket_sectors", "profiles"
  add_foreign_key "profile_ticket_sectors", "ticket_sectors"
  add_foreign_key "screen_permissions", "profiles"
  add_foreign_key "stock_correction_items", "products"
  add_foreign_key "stock_correction_items", "stock_corrections"
  add_foreign_key "stock_corrections", "locations"
  add_foreign_key "stock_corrections", "users"
  add_foreign_key "stock_entries", "companies"
  add_foreign_key "stock_entries", "users", column: "created_by_id"
  add_foreign_key "stock_entry_confirmations", "stock_entries"
  add_foreign_key "stock_entry_confirmations", "users"
  add_foreign_key "stock_entry_item_links", "products"
  add_foreign_key "stock_entry_item_links", "stock_entry_items", on_delete: :cascade
  add_foreign_key "stock_entry_item_links", "users", on_delete: :nullify
  add_foreign_key "stock_entry_items", "stock_entries"
  add_foreign_key "stock_entry_product_changes", "products"
  add_foreign_key "stock_entry_product_changes", "stock_entries", column: "newer_entry_id"
  add_foreign_key "stock_entry_product_changes", "stock_entry_confirmations"
  add_foreign_key "stock_entry_simulations", "stock_entries", on_delete: :cascade
  add_foreign_key "stock_entry_simulations", "users", on_delete: :nullify
  add_foreign_key "stock_placement_configs", "companies"
  add_foreign_key "stock_placement_configs", "operation_natures"
  add_foreign_key "stock_placements", "stock_entries"
  add_foreign_key "stock_placements", "users", column: "divergence_acknowledged_by_id"
  add_foreign_key "stock_placements", "users", column: "uploaded_by_id"
  add_foreign_key "stock_withdrawal_items", "locations"
  add_foreign_key "stock_withdrawal_items", "products"
  add_foreign_key "stock_withdrawal_items", "stock_withdrawals"
  add_foreign_key "stock_withdrawal_items", "users", column: "reverted_by_id"
  add_foreign_key "stock_withdrawals", "users"
  add_foreign_key "table_column_preferences", "users"
  add_foreign_key "ticket_messages", "tickets"
  add_foreign_key "ticket_messages", "users"
  add_foreign_key "ticket_participants", "tickets"
  add_foreign_key "ticket_participants", "users"
  add_foreign_key "ticket_responsabilities", "ticket_sectors"
  add_foreign_key "ticket_responsability_users", "ticket_responsabilities"
  add_foreign_key "ticket_responsability_users", "users"
  add_foreign_key "tickets", "ticket_responsabilities"
  add_foreign_key "tickets", "users", column: "requester_id"
  add_foreign_key "tiny_notes", "companies"
  add_foreign_key "user_profiles", "profiles"
  add_foreign_key "user_profiles", "users"
  add_foreign_key "whatsapp_activities", "users"
  add_foreign_key "whatsapp_activities", "users", column: "assignee_id"
  add_foreign_key "whatsapp_activities", "whatsapp_conversations", column: "conversation_id"
  add_foreign_key "whatsapp_automation_capabilities", "whatsapp_automations", column: "automation_id"
  add_foreign_key "whatsapp_automation_gaps", "whatsapp_automation_rules", column: "rule_id"
  add_foreign_key "whatsapp_automation_gaps", "whatsapp_automations", column: "automation_id"
  add_foreign_key "whatsapp_automation_gaps", "whatsapp_conversations", column: "conversation_id"
  add_foreign_key "whatsapp_automation_rules", "whatsapp_automations", column: "automation_id"
  add_foreign_key "whatsapp_automations", "users", column: "created_by_id"
  add_foreign_key "whatsapp_automations", "whatsapp_connections", column: "connection_id"
  add_foreign_key "whatsapp_contact_aliases", "whatsapp_connections", column: "connection_id"
  add_foreign_key "whatsapp_contact_aliases", "whatsapp_contacts", column: "contact_id"
  add_foreign_key "whatsapp_contacts", "customers"
  add_foreign_key "whatsapp_contacts", "whatsapp_connections", column: "connection_id"
  add_foreign_key "whatsapp_conversations", "users", column: "assignee_id"
  add_foreign_key "whatsapp_conversations", "whatsapp_connections", column: "connection_id"
  add_foreign_key "whatsapp_conversations", "whatsapp_contacts", column: "contact_id"
  add_foreign_key "whatsapp_events", "whatsapp_connections", column: "connection_id"
  add_foreign_key "whatsapp_media", "whatsapp_messages", column: "message_id"
  add_foreign_key "whatsapp_memberships", "users"
  add_foreign_key "whatsapp_memberships", "whatsapp_connections", column: "connection_id"
  add_foreign_key "whatsapp_messages", "users"
  add_foreign_key "whatsapp_messages", "whatsapp_connections", column: "connection_id"
  add_foreign_key "whatsapp_messages", "whatsapp_conversations", column: "conversation_id"
  add_foreign_key "whatsapp_reads", "users"
  add_foreign_key "whatsapp_reads", "whatsapp_conversations", column: "conversation_id"
  add_foreign_key "whatsapp_receipts", "whatsapp_connections", column: "connection_id"
end
