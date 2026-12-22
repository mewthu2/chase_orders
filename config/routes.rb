require 'sidekiq/web'

Rails.application.routes.draw do
  devise_for :user, skip: [:registrations], controllers: { sessions: 'users/sessions' }
  # Segunda etapa do login (TwoFactorLogin): código de 6 dígitos enviado por e-mail.
  devise_scope :user do
    get 'user/two_factor', to: 'users/two_factor#show', as: :user_two_factor
    post 'user/two_factor', to: 'users/two_factor#verify'
    post 'user/two_factor/resend', to: 'users/two_factor#resend', as: :resend_user_two_factor
  end
  root to: 'home#index'
  # Painel de chamados (fora do menu; a tela inicial é a busca).
  get 'chamados', to: 'home#tickets', as: :tickets_dashboard

  namespace :whatsapp do
    get :health, to: "health#show"
    post 'webhooks/:instance_key', to: 'webhooks#create'
    resources :connections, only: [:index, :create, :update] do
      member do
        post :connect
        post :disconnect
        post :sync
        post :remove
      end
    end
    resources :automations, only: [:index, :show, :create, :update, :destroy] do
      patch :auto_close, on: :collection
      member do
        post :simulate
        post :rules, action: :create_rule
        patch 'rules/:rule_id', action: :update_rule, as: :rule
        delete 'rules/:rule_id', action: :destroy_rule
        post 'gaps/:gap_id/teach', action: :teach_gap, as: :teach_gap
        post 'gaps/:gap_id/dismiss', action: :dismiss_gap, as: :dismiss_gap
        patch 'capabilities/:key', action: :update_capability, as: :capability
      end
    end
    resources :conversations, only: [:index, :show, :create, :update] do
      patch :bulk_close, on: :collection
      member do
        post :read
        patch :link_customer
        match :customers, via: [:get, :post]
        get :shopify_context
      end
      resources :messages, only: [:index, :create, :update, :destroy] do
        member do
          get :attachment
          post :retry_send
        end
      end
    end
  end

  resource :impersonation, only: [:create, :destroy]

  resources :cashback_unifications, only: [:index, :new, :create, :show] do
    post :confirm, on: :member
  end

  authenticate :user do
    mount Sidekiq::Web => '/sidekiq'
  end

  namespace :api do
    post '/login', to: 'auth#login'
    post '/add_packaging', to: 'shopify_flow#add_packaging'
  end

  resources :order_pdvs do
    member do
      get    :generate_pdf
      post   :integrate
      post   :integrate_tiny
      patch  :mark_as_paid
      patch  :attach_client
      post   :add_product
      delete :remove_product
      get    :items
    end
  end

  resources :pos, only: [:index] do
    collection do
      post :search_product
      post :add_to_cart
      patch :update_cart_quantity
      post  :remove_from_cart
      post  :clear_cart
      post  :create_order
    end
  end

  resources :dashboard, only: [:index] do
    collection do
      get :ranking_sellers
      get :correios_pipeline
      get :order_correios_tracking
      get :order_correios_create
      post :run_order_correios_create_now
      get :order_correios_create_b2b
      get :order_correios_create_queue_b2b
      post :approve_honey_order_b2b
      post :ignore_honey_order_b2b
      post :run_honey_b2b_step
      post :run_create_correios_b2b
      get :order_correios_stock_errors
      get :order_correios_stock_errors_b2b
      get :send_xml
      post :run_send_xml
      post :run_send_xml_now
      get :send_xml_b2b
      post :run_send_xml_b2b
      post :complete_send_xml_b2b
      post :complete_honey_order_b2b
      get :push_tracking
      post :run_push_tracking
      post :run_push_tracking_now
      get :push_tracking_b2b
      post :run_push_tracking_b2b
      post :run_push_tracking_b2b_now
      get :invoice_emition
      post :run_invoice_emition
      post :run_invoice_emition_now
      get :invoice_emition_b2b
      get :order_correios_tracking_b2b
      get :pendencies
      get :pendencies_b2b
      get :api_correios
      get :api_correios_b2b
      get :tracking
      get :stockend
      get :stuck_orders
      get :search_product
      post :update_invoice_id
      post :delete_order_from_queue
      get :teste_embalagem
    end
  end

  # Pendências › O que falta: saldo no outro armazém e a transferência gerada com um clique.
  resource :shipping_restock, only: [:show, :create]

  resources :products, only: [:index] do
    collection do
      get :inventory
      post :search_inventory
      post :run_product_update
    end
  end

  resources :planner_orders, except: [:index] do
    member do
      post :transmit
      get :export_xlsx
    end
  end

  resources :customers, only: [:index, :show] do
    member do
      get :coupons
    end
  end
  
  resources :stock_corrections do
    member do
      post :execute_all
      post :execute_item
      post :update_shopify_stock
      post :sync_item_with_shopify
      post :integrate_item_correction
      post :save_item_correction
      get :finalize_correction
      get :debug_locations
      patch :reopen
      get :check_shopify_inventory
      patch :sync_with_shopify
      post :retry_shopify_sync
    end
  end
  
  resources :stock_correction_items, only: [:update, :destroy]

  resources :stock_withdrawals do
    resources :items, controller: 'stock_withdrawal_items', only: [] do
      member { post :revert }
    end
    member { post :complete }
    collection do
      get :search_product
      get :live_stock
    end
  end
  
  # Financeiro: recebimentos do atacado, consultores e comissões.
  namespace :finance, path: 'financeiro' do
    # Parcelas e consultor de um pedido, abertos da tela de Notas Fiscais (a lista de pedidos do Financeiro saiu).
    resources :orders, only: %i[edit update], path: 'notas_fiscais/pedidos' do
      member do
        patch :terms, path: 'prazos'
        patch :due, path: 'vencimento'
      end
    end
    resources :payments, only: [], path: 'parcelas' do
      member do
        patch :pay
        patch :unpay
      end
      collection { patch :pay_many }
    end
    # Downloads em lote de Todas as Notas Fiscais (um ZIP por mês, montado em segundo plano).
    resources :note_exports, only: %i[index create destroy], path: 'notas_fiscais/lotes'
    resources :consultants, path: 'consultores', except: :show do
      collection { post :link_name }
    end
    resources :commissions, only: :index, path: 'comissoes' do
      collection do
        post :rates
        get ':key', action: :show, as: :person
      end
    end
  end

  # Recursos Humanos: funcionários, registros de ponto e alertas de jornada.
  namespace :hr, path: 'rh' do
    resources :employees, path: 'funcionarios' do
      member { post :regenerate_link }
    end
    resources :punches, path: 'registros-de-ponto', only: %i[index create] do
      member { post :annul }
    end
    resources :alerts, path: 'alertas', only: :index
  end
  # Ponto pelo link de cada funcionário (sem login): câmera, foto e marcação.
  get 'ponto/:token', to: 'punch_clock#show', as: :punch_clock
  post 'ponto/:token', to: 'punch_clock#create'

  # Logística › Notas Fiscais de Entrada e Colocação de estoque (Log02 e Log03, com as notas de remessa).
  scope 'logistica' do
    resources :stock_entries, path: 'notas-de-entrada', only: %i[index show create destroy] do
      member { get :xml }
      resource :catalog_preview, path: 'vinculos', controller: 'stock_entry_previews', only: %i[show create] do
        post 'automaticos', action: :match_exact, as: :match_exact
        post 'confirmar', action: :confirm, as: :confirm
        patch 'itens/:item_id', action: :link, as: :item
        delete 'itens/:item_id', action: :unlink
      end
    end
    resource :stock_placement_config, path: 'colocacao-de-estoque/configuracoes', only: %i[edit update]
    resources :stock_placements, path: 'colocacao-de-estoque', only: %i[index show] do
      member do
        post 'csv/:side', action: :upload, as: :upload
        post 'tudo/:side', action: :fill_all, as: :fill_all
        delete 'csv/:side', action: :remove, as: :remove
        post 'nota/:side', action: :generate, as: :generate
        post 'nota/:note_id/emitir', action: :transmit, as: :transmit
        delete 'nota/:note_id', action: :discard_note, as: :discard_note
        get 'nota/:note_id/xml', action: :note_xml, as: :note_xml
        get 'nota/:note_id/danfe', action: :note_danfe, as: :note_danfe
        post 'agendamento', action: :send_schedule, as: :send_schedule
      end
    end
  end

  # Adm › Dashboards e relatórios.
  namespace :reports, path: 'relatorios' do
    get 'vendas-atacado', to: 'wholesale_sales#index', as: :wholesale_sales
    get 'produtos-atacado', to: 'wholesale_products#index', as: :wholesale_products
    get 'estoque-log02', to: 'log02_stocks#index', as: :log02_stocks
    post 'estoque-log02/atualizar', to: 'log02_stocks#refresh', as: :refresh_log02_stocks
  end

  # Ordem e colunas visíveis de cada tabela, por usuário (botão Colunas das listas).
  resource :table_columns, only: %i[update destroy], path: 'preferencias/colunas'
  resource :internal_transfer_config, only: [:edit, :update]
  resource :b2b_setting, only: [:edit, :update]
  resources :b2b_freight_rates, path: 'atacado/frete', except: [:show]
  # Notas fiscais por área, mês a mês, com o ZIP dos XML. As do atacado ficam no Financeiro (com as parcelas do boleto).
  { 'atacado' => ['financeiro', :wholesale_fiscal_notes], 'logistica' => ['logistica', :logistics_fiscal_notes] }.each do |list, (prefix, name)|
    get "#{prefix}/notas_fiscais", to: 'fiscal_note_lists#index', defaults: { list: list }, as: name
    get "#{prefix}/notas_fiscais/xmls", to: 'fiscal_note_lists#xmls', defaults: { list: list }, as: "xmls_#{name}"
    get "#{prefix}/notas_fiscais/planilha", to: 'fiscal_note_lists#export', defaults: { list: list }, as: "export_#{name}"
    get "#{prefix}/notas_fiscais/:id/xml", to: 'fiscal_note_lists#xml', defaults: { list: list }, as: "xml_#{name.to_s.singularize}"
    get "#{prefix}/notas_fiscais/:id/danfe", to: 'fiscal_note_lists#danfe', defaults: { list: list }, as: "danfe_#{name.to_s.singularize}"
  end
  get 'atacado/notas_fiscais', to: redirect { |_, req| "/financeiro/notas_fiscais#{"?#{req.query_string}" if req.query_string.present?}" }
  get 'financeiro/pedidos', to: redirect('/financeiro/notas_fiscais')
  # Aba Nota fiscal da edição dos pedidos B2B (atacado, abastecimento e transferência B2C).
  resources :b2b_order_fiscal_notes, path: 'b2b_orders/:b2b_order_id/notas', only: [:create, :destroy] do
    member { post :transmit }
    collection do
      patch :details
      patch :remessa_recipient
    end
  end
  resources :internal_transfers do
    member do
      post :approve
      post :reject
    end
    resources :shipments, controller: 'internal_transfer_shipments', only: [] do
      member do
        post :reserve
        post :ship
        post :receive
        post :cancel
        get :danfe
      end
      # Aba "Nota fiscal" da edição: NF-e de transferência da remessa, em homologação ou produção.
      resources :fiscal_notes, controller: 'internal_transfer_fiscal_notes', only: [:create, :destroy] do
        member { post :transmit }
      end
    end
    collection do
      get :search_product
      get :live_stock
    end
  end

  resources :available_locations

  resources :motors, only: [:index]

  resources :orders, only: [:index] do
    collection do
      get :export
      get :coupon_usage
    end
  end

  resources :clients do
    collection do
      get :search
    end
  end

  resources :attempts, only: [:index] do
    collection do
      get :reprocess
      get :verify_attempts
      get :download_xml
      get :bairro_lookup
      post :fix_bairro
      post :mark_tiny_fixed
    end
  end

  resources :stock_syncs, only: [:index, :show] do
    collection do
      post :execute_now
      patch :toggle_status
      patch :update_config
    end
  end

  resources :marketing_campaigns do
    member do
      patch :toggle_status
      post :add_user
      delete :remove_user
      get :statistics
      delete :delete_all_tasks
    end
  end
  
  resources :marketing_tasks, only: [:index, :show, :update] do
    collection do
      get :export
      get :dashboard
      get :my_tasks
    end
    member do
      post :start_work
      post :mark_converted
      post :mark_not_converted
      post :add_note
    end
  end

  resources :logs, only: [:index]
  
  resources :profiles
  resources :transfer_locations

  resources :carriers

  # Catálogos B2B (montagem e encomendas no Honey) e a página pública do catálogo.
  resources :b2b_catalogs, except: :destroy do
    collection do
      get :product_picker
      post :split_names
    end
    member do
      post :toggle_status
      post :regenerate_token
      post :refresh
      get :pdf
    end
    resources :catalog_orders, controller: 'b2b_catalog_orders', only: %i[show edit update]
  end
  get 'catalogo/:token', to: 'public_catalogs#show', as: :public_catalog
  post 'catalogo/:token/encomenda', to: 'public_catalogs#submit', as: :public_catalog_submit, defaults: { format: :json }
  post 'catalogo/:token/identificar', to: 'public_catalogs#identify', as: :public_catalog_identify, defaults: { format: :json }

  # Reservas de estoque: itens da fila do Tiny (B2B = Tiny2, B2C = Tiny3).
  resources :stock_reservations, only: [] do
    collection do
      get :b2b
      get :b2c
      post :refresh
    end
  end

  # Atacado e transferência de estoque são telas separadas sobre o mesmo
  # controller: o tipo do pedido vem do default da rota (order_kind), não do form.
  # Pedido de devolução do atacado: escolher as peças do pedido original e marcar a devolução na aba Nota fiscal.
  get 'b2b_orders/:id/devolucao', to: 'b2b_order_replacements#new', as: :new_replacement_b2b_order
  post 'b2b_orders/:id/devolucao', to: 'b2b_order_replacements#create', as: :replacement_b2b_order
  patch 'b2b_orders/:id/devolucao', to: 'b2b_order_replacements#update'

  resources :b2b_orders, defaults: { order_kind: 'sale' } do
    collection do
      post :parse_items_spreadsheet
      get :product_stock
      get :search_product
      get :product_picker
      get :search_client
      post :import_client
    end
    member do
      get :romaneio
    end
  end

  resources :companies, except: [:show] do
    member { patch :toggle_environment }
  end
  resources :operation_natures, except: [:show]

  # Melhorias Honey: sugestões do botão do cabeçalho (só admin vê todas e responde).
  resources :honey_suggestions, path: 'melhorias', only: %i[index create show update]

  # Agente de pedidos e logística (IA que destrava pedidos parados).
  resources :agents, only: [:index]
  # Motor de tarefas dos agentes: Tarefas (cada execução, passo a passo, com aprovar/recusar) e a configuração única.
  resources :ai_runs, path: 'agentes/tarefas', only: %i[index show] do
    member do
      post :approve
      post :reject
      post :cancel
    end
  end
  resource :ai_settings, path: 'agentes/configuracao', only: %i[show update]
  # Robô de tela do Tiny: a sessão colada por um admin (TinyWebRobot).
  resource :tiny_robot, path: 'agentes/robo_tiny', only: %i[update destroy] do
    post :test
  end
  resource :ai_chat, only: %i[show create destroy]
  resources :ai_alerts, only: [] do
    collection { post :read }
  end
  resource :ai_agent, only: [:show, :update]
  resource :ai_radar, only: [:show]
  resources :ai_rules, only: [:create, :update, :destroy]
  # Agente Especialista do Honey (estoque): Em ação e Parâmetros (só admins).
  resource :ai_stock_agent, path: 'agente_estoque', only: [:show]
  resources :ai_stock_rules, path: 'agente_estoque/parametros', only: [:index, :create, :update, :destroy]
  resources :ai_fixes, only: [:index] do
    member do
      post :feedback
      post :suggest
    end
    collection { post :run }
  end
  resources :fiscal_products, only: [:index, :update] do
    member { post :import_from_tiny }
    collection { post :import_all_from_tiny }
  end

  # Notas Fiscais avulsas: NF-e sem pedido de origem, inclusive a devolução a fornecedor.
  resources :standalone_notes, path: 'notas_avulsas', only: [:index, :new, :create, :destroy] do
    collection do
      get 'nota-de-entrada', action: :entry, as: :entry
      get 'produtos', action: :products, as: :products
      get 'destinatarios', action: :recipients, as: :recipients
      get 'cep', action: :zip, as: :zip
    end
  end

  resources :fiscal_notes, only: [:index, :show, :new, :create] do
    collection do
      patch 'empresas/:company_id/proximo-numero', action: :update_next_number, as: :update_next_number
      get :shopify
      post :create_from_shopify
    end
    member do
      get :xml
      get :danfe
      post :transmit
      post :consult
      post :cancel
      get :cancel_xml
      post :regenerate
      # Carta de correção (CC-e, evento 110110): registrar uma nova e baixar o XML/PDF de cada uma.
      post :correct
      get 'correcoes/:correction_id/xml', action: :correction_xml, as: :correction_xml
      get 'correcoes/:correction_id/pdf', action: :correction_pdf, as: :correction_pdf
    end
  end

  # Configurações da nota de cada tipo de transferência do Log02 (antes dos resources: /configuracoes não é um id).
  { 'stock_transfer' => 'stock_transfers', 'b2c_transfer' => 'b2c_transfers' }.each do |kind, path|
    get "#{path}/configuracoes", to: 'b2b_transfer_settings#edit', defaults: { order_kind: kind }, as: "#{kind}_settings"
    patch "#{path}/configuracoes", to: 'b2b_transfer_settings#update', defaults: { order_kind: kind }
  end

  resources :stock_transfers, controller: 'b2b_orders', defaults: { order_kind: 'stock_transfer' },
                              only: [:index, :new, :create, :edit, :update, :destroy]

  # A transferência B2C não passa mais pelo Tiny: sem enviar nem cancelar lá.
  resources :b2c_transfers, controller: 'b2b_orders', defaults: { order_kind: 'b2c_transfer' },
                            only: [:index, :new, :create, :edit, :update, :destroy] do
    member do
      get :romaneio
      post :complete
    end
  end

  resource :stock_reservation_priority, only: [:show, :update], path: 'priorizacao-reserva-estoque'

  resources :ticket_sectors, except: [:show]
  resources :ticket_responsabilities, except: [:show]
  resources :tickets, only: [:new, :create, :show, :destroy] do
    resources :ticket_messages, only: [:create], path: 'messages'
    resources :ticket_participants, only: [:create], path: 'participants'
  end

  resource :font_scale, only: [:update]

  resources :users do
    member do
      patch :toggle_admin
      patch :toggle_status
      post :send_password_reset
    end
  end
end
