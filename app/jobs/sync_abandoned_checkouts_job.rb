class SyncAbandonedCheckoutsJob < ApplicationJob
  include SingleRun
  runs_one_at_a_time

  queue_as :default

  class SyncFailed < StandardError; end

  def perform
    Rails.logger.info("Starting abandoned checkouts sync at #{Time.current}")

    campaigns = MarketingCampaign.status_active
                                 .where(campaign_type: :abandoned_cart)

    if campaigns.empty?
      Rails.logger.info("No active abandoned cart campaigns found")
      return
    end

    failed = []
    campaigns.each do |campaign|
      sync_campaign(campaign)
    rescue StandardError => e
      Rails.logger.error("Falha ao sincronizar carrinhos da campanha #{campaign.id} (#{e.class.name})")
      failed << campaign.id
    end
    # Não ocultar falhas do agendador. A distribuição ignora carrinhos já
    # registrados na campanha ao repetir a janela na próxima rodada.
    raise SyncFailed, "Falha na sincronização de carrinhos das campanhas #{failed.join(', ')}" if failed.any?

    Rails.logger.info("Finished abandoned checkouts sync at #{Time.current}")
  end

  private

  def sync_campaign(campaign)
    Rails.logger.info("Syncing campaign: #{campaign.name} (ID: #{campaign.id})")

    sync_date = campaign.sync_from_date || campaign.start_date
    checkouts = ShopifyAbandonedCheckoutService.new.fetch_abandoned_checkouts(since: sync_date.to_time)

    distributor = MarketingTaskDistributorService.new(campaign)
    distributor.redistribute_pending_tasks
    distributor.distribute_tasks(checkouts)

    Rails.logger.info("Successfully synced campaign #{campaign.id}")
  end
end
