# frozen_string_literal: true

class ShopifyReconciliationCursor < ApplicationRecord
  # Pagination cursors can contain opaque provider metadata.
  encrypts :page_info
end
