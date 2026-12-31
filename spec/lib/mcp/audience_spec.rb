# frozen_string_literal: true

require_relative "../../plugin_helper"
require_relative "../../support/mcp_helpers"

RSpec.describe DiscourseChatbot::Mcp::Audience do
  include DiscourseChatbot::McpHelpers

  fab!(:member, :user)
  fab!(:bot, :user)
  fab!(:readers, :group)
  fab!(:category)
  let(:tool) { publish_server.tools.first }
  let(:binding) { bind_tool(tool, category_ids: [category.id]) }
  let(:opts) { { user_id: member.id, trust_level: "low", bot_user_id: bot.id } }

  before do
    enable_mcp
    readers.add(member)
    SiteSetting.chatbot_low_trust_groups = readers.id.to_s
    SiteSetting.chat_enabled = true
    SiteSetting.chat_allowed_groups = readers.id.to_s
  end

  def from_message(message, **changes)
    described_class.resolve(
      opts.merge(
        type: DiscourseChatbot::MESSAGE,
        topic_or_channel_id: message.chat_channel_id,
        thread_id: message.thread_id,
        reply_to_message_or_post_id: message.id,
        **changes,
      ),
    )
  end

  it "derives Chat area and thread from trusted records, even with no category option" do
    channel = Fabricate(:chat_channel, chatable: category)
    thread = Fabricate(:chat_thread, channel: channel)
    message = Fabricate(:chat_message, chat_channel: channel, thread: thread, user: member)
    audience = from_message(message)
    expect(audience.category_id).to eq(category.id)
    expect(audience.exclusion(binding)).to eq("destination")
    binding.update!(channel_ids: [channel.id])
    expect(audience.exclusion(binding)).to be_nil
    expect(from_message(message, thread_id: nil)).to be_nil
    expect(from_message(message, topic_or_channel_id: -1)).to be_nil
    expect(from_message(message, trust_level: "high")).to be_nil
    expect(from_message(message, user_id: bot.id)).to be_nil
    expect(from_message(message, over_quota: true)).to be_nil
    expect(from_message(message, blocked_question: true)).to be_nil
    readers.remove(member)
    expect(from_message(message)).to be_nil
    denied =
      described_class.for_decline(
        opts.merge(type: DiscourseChatbot::MESSAGE, reply_to_message_or_post_id: message.id),
      )
    expect(denied.category_id).to eq(category.id)
    expect(denied.exclusion(binding)).to eq("trust_band")
  end

  it "requires separate PM and DM consent and honours the existing private switches" do
    topic = Fabricate(:private_message_topic, user: member, recipient: bot)
    post = Fabricate(:post, topic: topic, user: member)
    pm =
      described_class.resolve(
        opts.merge(
          type: DiscourseChatbot::POST,
          topic_or_channel_id: topic.id,
          reply_to_message_or_post_id: post.id,
          category_id: category.id,
        ),
      )
    channel = Fabricate(:direct_message_channel, users: [member, bot])
    dm = from_message(Fabricate(:chat_message, chat_channel: channel, user: member))
    expect(pm.exclusion(binding)).to eq("destination")
    expect(dm.exclusion(binding)).to eq("destination")
    binding.update!(allow_pm: true)
    expect(pm.exclusion(binding)).to be_nil
    expect(dm.exclusion(binding)).to eq("destination")
    binding.update!(allow_dm: true)
    expect(dm.exclusion(binding)).to be_nil
    SiteSetting.chatbot_permitted_in_private_messages = false
    SiteSetting.chatbot_permitted_in_chat = false
    expect(pm.exclusion(binding)).to eq("destination")
    expect(dm.exclusion(binding)).to eq("destination")
  end

  it "never infers confidentiality from the author alone or a subset of reader groups" do
    restricted = Fabricate(:private_category, group: readers)
    binding.update!(
      group_ids: [readers.id],
      public_data: false,
      category_ids: [category.id, restricted.id],
    )
    audience = ->(area) do
      described_class.new(user: member, kind: "topic", category: area, band: "low")
    end
    expect(audience.call(category).exclusion(binding)).to eq("audience")
    expect(audience.call(restricted).exclusion(binding)).to be_nil
    restricted.set_permissions(readers => :full, Fabricate(:group) => :readonly)
    restricted.save!
    expect(audience.call(restricted.reload).exclusion(binding)).to eq("audience")
  end
end
