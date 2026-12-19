require 'test_helper'
require_relative '../../support/whatsapp_factory'

class WhatsappBulkCloseTest < ActionDispatch::IntegrationTest
  include WhatsappFactory
  include ActiveJob::TestHelper
  self.fixture_table_names = []

  setup do
    setup_whatsapp
    sign_in @agent
  end

  test 'only selected conversations close, with normal callbacks and one activity each' do
    @conversation.update!(assignee: @other, agent_draft: 'Sugestão', agent_draft_finish: true, agent_draft_for_id: @message.id)
    empty = new_conversation('5511911111001')
    unselected = new_conversation('5511911111002')
    rows = selection(empty, @conversation)

    assert_no_enqueued_jobs do
      assert_no_difference ['Whatsapp::Message.count', 'Whatsapp::Read.count'] do
        assert_difference 'Whatsapp::Activity.count', 2 do
          assert_equal [@conversation.id, empty.id].sort, close_rows(rows).sort
          assert_empty close_rows(rows)
          patch whatsapp_conversation_path(@conversation), params: { operation: 'close' }, as: :json
          assert_response :success
        end
      end
    end

    [@conversation, empty].each do |conversation|
      assert_equal 'closed', conversation.reload.state
      assert_equal 'finished', conversation.stage
      assert_nil conversation.agent_draft
      assert_nil conversation.agent_draft_for_id
      assert_not conversation.agent_draft_finish?
      activity = conversation.activities.sole
      assert_equal 'close', activity.action
      assert_equal [@agent.id, conversation.assignee_id], [activity.user_id, activity.assignee_id]
    end
    assert_equal @other.id, @conversation.assignee_id
    assert_equal 1, @conversation.unread_count(@agent)
    assert_equal 'open', unselected.reload.state
    assert_empty unselected.activities
  end

  test 'a message with identical text and time or an older timestamp invalidates the selection' do
    [@message.sent_at, @message.sent_at - 1.hour].each_with_index do |at, i|
      before = @conversation.reload.updated_at
      rows = selection(@conversation, q: 'Cliente', unread: '1')
      @a.with_lock { Whatsapp::Ingest.new(@a).message!(wa_message("again-#{i}", text: @message.body, at: at)) }
      assert_equal before, @conversation.reload.updated_at
      assert_not_equal rows, selection(@conversation)
      assert_empty close_rows(rows)
      assert_equal 'open', @conversation.reload.state
    end
    assert_empty @conversation.activities
  end

  test 'merging contacts invalidates the selection even when the conversation timestamp stays unchanged' do
    rows = selection(@conversation)
    before = @conversation.reload.updated_at
    destination = @a.contacts.create!(provider_jid: '5511911111001@s.whatsapp.net')
    @a.with_lock { destination.absorb!(@conversation.contact) }
    assert_equal destination.id, @conversation.reload.contact_id
    assert_equal before, @conversation.updated_at
    assert_empty close_rows(rows)
    assert_equal 'open', @conversation.reload.state
    assert_empty @conversation.activities
  end

  test 'taking, closing and reopening in another session invalidate only the affected rows' do
    finished = new_conversation('5511911111001')
    reopened = new_conversation('5511911111002')
    unchanged = new_conversation('5511911111003')
    rows = selection(@conversation, finished, reopened, unchanged)
    sign_out @agent
    sign_in @other
    patch whatsapp_conversation_path(@conversation), params: { operation: 'take' }, as: :json
    assert_response :success
    [finished, reopened].each do |conversation|
      patch whatsapp_conversation_path(conversation), params: { operation: 'close' }, as: :json
      assert_response :success
    end
    patch whatsapp_conversation_path(reopened), params: { operation: 'reopen' }, as: :json
    assert_response :success
    sign_out @other
    sign_in @agent

    assert_equal [unchanged.id], close_rows(rows)
    assert_equal 'open', @conversation.reload.state
    assert_equal @other.id, @conversation.assignee_id
    assert_equal 'open', reopened.reload.state
    assert_equal 'closed', finished.reload.state
    assert_equal @other.id, finished.activities.sole.user_id
  end

  test 'connection scope, missing records, revoked membership and removed numbers are silently skipped' do
    other = Whatsapp::Ingest.new(@b).message!(wa_message('other')).conversation
    sign_out @agent
    sign_in @other
    rows = selection(@conversation, other)
    missing = { id: Whatsapp::Conversation.maximum(:id) + 1, version: 'unknown' }
    assert_equal [@conversation.id], close_rows(rows + [missing])
    assert_equal 'open', other.reload.state

    sign_out @other
    sign_in @agent
    assert_empty close_rows([rows.last], connection: @b)
    @b.memberships.create!(user: @agent)
    rows = selection(other)
    @b.memberships.where(user: @agent).delete_all
    assert_empty close_rows(rows, connection: @b)
    @b.memberships.create!(user: @agent)
    @b.update!(removed_at: Time.current)
    assert_empty close_rows(rows, connection: @b)
    assert_equal 'open', other.reload.state
    assert_empty other.activities
  end

  test 'the button and the endpoint require edit access' do
    get whatsapp_conversations_path
    assert_select '#wa-bulk-start', 1
    rows = selection(@conversation)
    @profile.update!(screen_actions: { 'whatsapp_attend' => 'V' })
    get whatsapp_conversations_path
    assert_response :success
    assert_select '#wa-bulk-start', 0
    patch bulk_close_whatsapp_conversations_path, params: { connection_id: @a.id, conversations: rows }, as: :json
    assert_response :forbidden
    assert_equal 'open', @conversation.reload.state
    assert_empty @conversation.activities
  end

  test 'rejects the entire selection on malformed, duplicate or excessive entries and accepts 100' do
    row = selection(@conversation).sole
    others = (1..100).map { |n| { id: @conversation.id + n, version: 'unknown' } }
    invalid = [nil, {}, [], row, [row, row], [row, nil], [row, 'bad'], [row.merge(operation: 'reopen')], [row, *others]]
    bad_ids = [nil, 0, -1, 2**63, '1', 1.5, true, []]
    bad_ids.each { |id| invalid << [row, { id: id, version: 'invalid' }] }
    [nil, '', ' ', 1, [], {}].each { |version| invalid << [row, { id: others.first[:id], version: version }] }
    assert_no_difference 'Whatsapp::Activity.count' do
      patch bulk_close_whatsapp_conversations_path, params: { connection_id: @a.id, conversations: [row], operation: 'reopen' }, as: :json
      assert_response :unprocessable_entity
      invalid.each do |items|
        patch bulk_close_whatsapp_conversations_path, params: { connection_id: @a.id, conversations: items }, as: :json
        assert_response :unprocessable_entity
      end
      bad_ids.each do |connection_id|
        patch bulk_close_whatsapp_conversations_path, params: { connection_id: connection_id, conversations: [row] }, as: :json
        assert_response :unprocessable_entity
      end
    end
    assert_equal 'open', @conversation.reload.state
    assert_equal [@conversation.id], close_rows([row, *others.take(99)])
  end

  private

  def new_conversation(phone)
    contact = @a.contacts.create!(provider_jid: "#{phone}@s.whatsapp.net")
    @a.conversations.create!(contact: contact)
  end

  def selection(*conversations, **filters)
    get whatsapp_conversations_path(format: :json), params: filters
    assert_response :success
    rows = response.parsed_body.fetch('conversations').index_by { |row| row.fetch('id') }
    conversations.map do |conversation|
      version = rows.fetch(conversation.id).fetch('close_version')
      assert_kind_of String, version
      assert_predicate version, :present?
      { id: conversation.id, version: version }
    end
  end

  def close_rows(rows, connection: @a)
    patch bulk_close_whatsapp_conversations_path, params: { connection_id: connection.id, conversations: rows }, as: :json
    assert_response :success
    assert_equal ['closed_ids'], response.parsed_body.keys
    response.parsed_body.fetch('closed_ids')
  end
end
