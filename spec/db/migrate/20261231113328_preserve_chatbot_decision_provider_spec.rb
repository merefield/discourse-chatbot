# frozen_string_literal: true

require_relative "../../../db/migrate/20261231113328_preserve_chatbot_decision_provider"

RSpec.describe PreserveChatbotDecisionProvider do
  subject(:migration) { described_class.new }

  def save_setting(name, value, type = 1)
    DB.exec(<<~SQL, name: "chatbot_#{name}", value: value, type: type)
      INSERT INTO site_settings (name, value, data_type, created_at, updated_at)
      VALUES (:name, :value, :type, NOW(), NOW())
      ON CONFLICT (name) DO UPDATE SET value = EXCLUDED.value, data_type = EXCLUDED.data_type
    SQL
  end

  def stored_provider
    DB.query_single(
      "SELECT value FROM site_settings WHERE name = 'chatbot_decision_provider'",
    ).first
  end

  before do
    Migration::Helpers.stubs(:existing_site?).returns(true)
    DB.exec(<<~SQL)
      DELETE FROM site_settings WHERE name IN (
        'chatbot_decision_provider', 'chatbot_system_one_key', 'chatbot_system_one_model',
        'chatbot_system_one_url', 'chatbot_system_one_tool_selection_enabled',
        'chatbot_blocked_questions_enabled', 'chatbot_blocked_questions_strategy'
      )
    SQL
    save_setting("system_one_key", SecureRandom.hex)
  end

  it "leaves fresh sites off even when provisioned with a key" do
    Migration::Helpers.stubs(:existing_site?).returns(false)
    save_setting("system_one_tool_selection_enabled", "t", 5)
    migration.up
    expect(stored_provider).to be_nil
  end

  it "leaves unused accounts and examples-only sites off" do
    migration.up
    expect(stored_provider).to be_nil
    save_setting("blocked_questions_enabled", "t", 5)
    save_setting("blocked_questions_strategy", "examples", 7)
    migration.up
    expect(stored_provider).to be_nil
  end

  it "preserves the implicit legacy scope strategy with only blocking enabled" do
    save_setting("blocked_questions_enabled", "true", 5)
    migration.up
    expect(stored_provider).to eq("jev")
  end

  it "preserves a selection-only site and respects a later explicit Off even on re-upgrade" do
    save_setting("system_one_tool_selection_enabled", "t", 5)
    migration.up
    expect(stored_provider).to eq("jev")
    save_setting("decision_provider", "none", 7)
    migration.down
    migration.up
    expect(stored_provider).to eq("none")
  end

  %w[key url model].each do |part|
    it "does not enable incomplete configurations with blank #{part}" do
      save_setting("blocked_questions_enabled", "t", 5)
      save_setting("system_one_tool_selection_enabled", "t", 5)
      save_setting("system_one_#{part}", " ")
      migration.up
      expect(stored_provider).to be_nil
    end
  end
end
