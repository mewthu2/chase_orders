require 'test_helper'
require 'webmock/minitest'
require 'active_support/testing/constant_stubbing'
require_relative '../../support/whatsapp_factory'

class WhatsappAutoCloseTest < ActionDispatch::IntegrationTest
  include WhatsappFactory
  include ActiveSupport::Testing::ConstantStubbing
  include ActiveJob::TestHelper
  self.fixture_table_names = []

  setup do
    WebMock.reset_executed_requests!
    freeze_time
    @original_flag = ENV.delete('WHATSAPP_AUTO_CLOSE_ENABLED')
    setup_whatsapp
    sign_in @agent
    @message.update!(sent_at: 3.days.ago)
    @conversation.update!(last_message_at: @message.sent_at)
  end

  teardown { ENV['WHATSAPP_AUTO_CLOSE_ENABLED'] = @original_flag }

  test 'strictly more than 24 hours after the last team message, with no changes to history or reads' do
    sent = reply(at: 24.hours.ago)
    @conversation.update!(assignee: @other, agent_draft: 'Resposta', agent_draft_for_id: @message.id)
    @conversation.mark_read!(@agent, @message.id)
    assert_equal 0, sweep
    travel 1.second
    assert_no_difference ['Whatsapp::Message.count', 'Whatsapp::Read.count', 'Whatsapp::Activity.count'] do
      assert_no_enqueued_jobs do
        assert_equal 1, sweep
        assert_equal 0, sweep
      end
    end
    assert_finished
    assert_equal Time.current, @conversation.auto_closed_at
    assert_equal @other.id, @conversation.assignee_id
    assert_nil @conversation.agent_draft
    assert_equal sent.sent_at, @conversation.last_message_at
    assert_equal 0, @conversation.unread_count(@agent)
    assert_equal 1, @conversation.unread_count(@other)
    assert_not_requested :any, %r{\Ahttps?://}
  end

  test 'confirmed sends from app, phone and automation count, and failed or deleted sends never count' do
    last = reply
    %w[queued sending uncertain failed].each do |state|
      last.update!(state: state)
      assert_equal 0, sweep, state
    end
    last.update!(state: 'sent', deleted_at: Time.current)
    assert_equal 0, sweep
    last.update!(deleted_at: nil, state: 'delivered', user: nil, by_agent: true)
    assert_equal 1, sweep
    assert_finished
  end

  test 'customer last, pending outgoing, recent reply and empty conversations are left open' do
    assert_equal 0, sweep
    reply(at: 48.hours.ago)
    ingest('customer-last', at: 26.hours.ago)
    assert_equal 0, sweep
    latest = reply(state: 'queued', at: 25.hours.ago)
    assert_equal 0, sweep
    latest.update!(state: 'sent')
    reply(at: 20.hours.ago)
    empty = another(@a, '5511910000000@s.whatsapp.net')
    empty.update!(last_message_at: 2.days.ago)
    assert_equal 0, sweep
    assert_equal 'open', empty.reload.state
    assert_equal 'open', @conversation.reload.state
  end

  test 'uses sent time then message ID including media history and same second ties' do
    reply
    ingest('later-id', at: 25.hours.ago)
    assert_equal 0, sweep
    last = reply(state: 'read')
    last.update!(kind: 'image', body: nil)
    ingest('late-backfill', at: 27.hours.ago, historical: true)
    assert_equal 1, sweep
    assert_finished
  end

  test 'all listed numbers participate, groups and removed connections stay intact' do
    other = another(@b, @jid)
    group = another(@a, '120363401234567890@g.us')
    removed = Whatsapp::Connection.create!(name: 'Removido', removed_at: Time.current)
    archived = another(removed, @jid)
    [@conversation, other, group, archived].each { |conversation| reply(conversation: conversation) }
    assert_equal 2, sweep
    assert_finished
    assert_equal 'closed', other.reload.state
    assert_equal 'open', group.reload.state
    assert_equal 'open', archived.reload.state
  end

  test 'a reply between selection and lock prevents closure even if the cached preview is stale' do
    reply
    service = Whatsapp::AutoClose.new(@a)
    assert_includes service.candidates, @conversation.id
    ingest('arrived', at: 1.minute.ago)
    @conversation.reload.update!(last_message_at: 25.hours.ago)
    refute service.close_if_due(@conversation.id)
    assert_equal 'open', @conversation.reload.state
    assert_equal 0, sweep
  end

  test 'a customer reply reopens as pending but acknowledgements, old history, echoes and automation do not' do
    last = reply
    assert_equal 1, sweep
    last.apply_receipt!(3)
    ingest(last.provider_id, from_me: true)
    ingest('old', at: 26.hours.ago)
    ingest('history', historical: true)
    ingest('phone', from_me: true)
    assert_finished
    assert @conversation.messages.find_by!(provider_id: 'old').historical?
    contact = Struct.new(:conversation).new(@conversation)
    Ai::CustomerContact.send_text!(@a, contact, 'Atualização de rastreio', 'auto-test-123')
    assert_finished
    travel 2.seconds
    ingest('new')
    assert_equal %w[open pending], @conversation.reload.values_at(:state, :stage)
    assert_nil @conversation.auto_closed_at
    assert_equal 0, sweep
  end

  test 'an actual reply delayed in transit reopens a just closed chat' do
    reply
    assert_equal 1, sweep
    ingest('late-reply', at: 10.minutes.ago)
    assert_equal %w[open pending], @conversation.reload.values_at(:state, :stage)
    assert_nil @conversation.auto_closed_at
  end

  test 'a manual reopening survives the next sweep for a full day without a new message' do
    reply
    assert_equal 1, sweep
    patch whatsapp_conversation_path(@conversation), params: { operation: 'reopen' }, as: :json
    assert_response :success
    assert_nil response.parsed_body['auto_closed_at']
    assert_equal %w[open responding], @conversation.reload.values_at(:state, :stage)
    assert_equal 'reopen', @conversation.activities.sole.action
    assert_equal 0, sweep
    travel 24.hours
    assert_equal 0, sweep
    travel 1.second
    assert_equal 1, sweep
    assert_finished
  end

  test 'explicit reopening is required before a new send, even in a stale browser tab' do
    reply
    assert_equal 1, sweep
    params = { body: 'Atendimento retomado', client_nonce: SecureRandom.uuid }
    assert_no_difference 'Whatsapp::Message.count' do
      post whatsapp_conversation_messages_path(@conversation), params: params, as: :json
      assert_response :unprocessable_entity
      assert_includes response.parsed_body['error'], 'Reabrir'
    end
    assert_finished
    get whatsapp_conversation_path(@conversation, format: :json)
    assert response.parsed_body['auto_closed_at']
    patch whatsapp_conversation_path(@conversation), params: { operation: 'reopen' }, as: :json
    assert_response :success
    post whatsapp_conversation_messages_path(@conversation), params: params, as: :json
    assert_response :accepted
    assert_equal 'open', @conversation.reload.state
    assert_equal 0, sweep
  end

  test 'an outgoing replay during contact deduplication does not undo closure' do
    reply
    assert_equal 1, sweep
    duplicate = another(@a, '123456789123456@lid')
    reply(conversation: duplicate, at: 1.hour.ago)
    @a.with_lock { @conversation.reload.absorb!(duplicate) }
    assert_finished
    assert_equal 3, @conversation.messages.count
  end

  test 'a new answer after the manual reopening starts its own 24 hours' do
    reply
    assert_equal 1, sweep
    patch whatsapp_conversation_path(@conversation), params: { operation: 'reopen' }, as: :json
    travel 6.hours
    ingest('phone-send', from_me: true)
    travel 19.hours
    assert_equal 0, sweep
    travel 5.hours + 1.second
    assert_equal 1, sweep
    assert_finished
  end

  test 'a batch renews the selection and drains the backlog without skipping another number' do
    reply
    first = another(@a, '5511910000001@s.whatsapp.net')
    reply(conversation: first, at: 3.days.ago)
    other = another(@b, @jid)
    reply(conversation: other)
    stub_const(Whatsapp::AutoClose, :BATCH_SIZE, 1) do
      assert_equal 2, sweep
      assert_equal 'closed', first.reload.state
      assert_equal 'closed', other.reload.state
      assert_equal 'open', @conversation.reload.state
      assert_equal 1, sweep
      assert_finished
    end
  end

  test 'a pause skips queued checks for all numbers and resuming includes overdue conversations' do
    reply
    other = another(@b, @jid)
    reply(conversation: other)
    Whatsapp::AutoCloseJob.perform_later
    Whatsapp::Setting.set_auto_close!(false)
    perform_enqueued_jobs(only: Whatsapp::AutoCloseJob)
    assert_equal 'open', @conversation.reload.state
    assert_equal 'open', other.reload.state
    Whatsapp::Setting.set_auto_close!(true)
    Whatsapp::AutoCloseJob.perform_now
    assert_finished
    assert_equal 'closed', other.reload.state
    Whatsapp::Setting.set_auto_close!(false)
    assert_finished
    assert_not_requested :any, %r{\Ahttps?://}
  end

  test 'a pause after selection prevents a close already in the current batch' do
    reply
    service = Whatsapp::AutoClose.new(@a)
    assert_includes service.candidates, @conversation.id
    Whatsapp::Setting.set_auto_close!(false)
    refute service.close_if_due(@conversation.id)
    assert_equal 'open', @conversation.reload.state
    assert_nil @conversation.auto_closed_at
  end

  test 'the job honors the emergency pause and can resume' do
    reply
    ENV['WHATSAPP_AUTO_CLOSE_ENABLED'] = 'false'
    Whatsapp::AutoCloseJob.perform_now
    assert_equal 'open', @conversation.reload.state
    ENV.delete('WHATSAPP_AUTO_CLOSE_ENABLED')
    Whatsapp::AutoCloseJob.perform_now
    assert_finished
  end

  private

  def sweep = Whatsapp::AutoClose.call

  def assert_finished
    assert_equal %w[closed finished], @conversation.reload.values_at(:state, :stage)
    assert @conversation.auto_closed_at
  end

  def ingest(id, at: Time.current, from_me: false, historical: false)
    @a.with_lock do
      Whatsapp::Ingest.new(@a).message!(wa_message(id, at: at, from_me: from_me), historical: historical)
    end
  end

  def another(connection, jid)
    connection.conversations.create!(contact: connection.contacts.create!(provider_jid: jid))
  end

  def reply(conversation: @conversation, at: 25.hours.ago, state: 'sent')
    message = conversation.messages.create!(connection: conversation.connection, direction: 'outgoing', state: state,
      sent_at: at, body: 'Resolvido', provider_id: SecureRandom.hex(8), user: @agent)
    conversation.update!(last_message_at: at, last_message_preview: message.preview, stage: 'responding')
    message
  end
end
