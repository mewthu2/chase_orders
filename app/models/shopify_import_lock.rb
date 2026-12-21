# frozen_string_literal: true

class ShopifyImportLock < ApplicationRecord
  def self.with_order(id, &block) = serialize("order:#{id}", &block)
  def self.with_customer(id, &block) = serialize("customer:#{id}", &block)

  # Each resource has a stable row. The unique key also protects the very
  # first insert. Always acquire an order before its customer, never vice versa.
  def self.serialize(key)
    transaction do
      insert_all([{ resource_key: key }])
      lock.find_by!(resource_key: key)
      yield
    end
  end
  private_class_method :serialize
end
