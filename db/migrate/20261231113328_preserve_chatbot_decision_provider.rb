# frozen_string_literal: true

class PreserveChatbotDecisionProvider < ActiveRecord::Migration[7.2]
  def up
    return unless Migration::Helpers.existing_site?

    DB.exec <<~SQL
      INSERT INTO site_settings (name, data_type, value, created_at, updated_at)
      SELECT 'chatbot_decision_provider', 7, 'jev', NOW(), NOW()
      WHERE EXISTS (
        SELECT 1 FROM site_settings
        WHERE name = 'chatbot_system_one_key' AND BTRIM(value) <> ''
      ) AND NOT EXISTS (
        SELECT 1 FROM site_settings
        WHERE name IN ('chatbot_system_one_url', 'chatbot_system_one_model')
          AND NULLIF(BTRIM(value), '') IS NULL
      ) AND (
        EXISTS (
          SELECT 1 FROM site_settings
          WHERE name = 'chatbot_system_one_tool_selection_enabled' AND value IN ('t', 'true')
        )
        OR (
          EXISTS (
            SELECT 1 FROM site_settings
            WHERE name = 'chatbot_blocked_questions_enabled' AND value IN ('t', 'true')
          ) AND NOT EXISTS (
            SELECT 1 FROM site_settings
            WHERE name = 'chatbot_blocked_questions_strategy' AND value <> 'system_one'
          )
        )
      )
      ON CONFLICT (name) DO NOTHING
    SQL
  end

  def down
    # Preserve explicit Off, provider preferences and credentials across rollback and re-upgrade.
  end
end
