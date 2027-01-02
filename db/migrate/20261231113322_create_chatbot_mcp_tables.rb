# frozen_string_literal: true

class CreateChatbotMcpTables < ActiveRecord::Migration[7.2]
  def change
    create_table :chatbot_mcp_servers do |t|
      t.string :name, null: false
      t.string :endpoint, null: false, limit: 2048
      t.boolean :enabled, null: false, default: false
      t.string :auth_mode, null: false, default: "none"
      t.string :header_name, null: false, default: "Authorization"
      t.string :scheme, null: false, default: "Bearer"
      t.text :secret_ciphertext
      t.integer :timeout_seconds, null: false, default: 15
      t.integer :generation, null: false, default: 1
      t.integer :revision, null: false, default: 0
      t.string :protocol_version
      t.datetime :synced_at
      t.datetime :next_refresh_at
      t.datetime :retry_at
      t.datetime :refresh_started_at
      t.string :refresh_token
      t.string :last_error
      t.integer :last_duration_ms
      t.integer :last_bytes
      t.timestamps
      t.index "lower(name)", unique: true, name: "idx_chatbot_mcp_server_name"
      t.index :next_refresh_at, where: "enabled"
      t.check_constraint "timeout_seconds BETWEEN 1 AND 15"
      t.check_constraint "auth_mode IN ('none', 'header')"
    end

    create_table :chatbot_mcp_tools do |t|
      t.bigint :server_id, null: false
      t.string :remote_name, null: false
      t.text :description, null: false, default: ""
      t.jsonb :input_schema, null: false
      t.jsonb :output_schema
      t.jsonb :annotations, null: false, default: {}
      t.string :fingerprint, null: false
      t.datetime :last_seen_at, null: false
      t.boolean :available, null: false, default: true
      t.timestamps
      t.index %i[server_id remote_name], unique: true
    end

    create_table :chatbot_mcp_bindings do |t|
      t.bigint :tool_id, null: false, index: true
      t.string :local_name, null: false
      t.string :purpose, null: false, limit: 512
      t.string :keywords, null: false, default: ""
      t.boolean :enabled, null: false, default: false
      t.string :approved_fingerprint
      t.integer :priority, null: false, default: 0
      t.jsonb :bands, null: false, default: []
      t.jsonb :group_ids, null: false, default: []
      t.jsonb :category_ids, null: false, default: []
      t.jsonb :channel_ids, null: false, default: []
      t.boolean :allow_prefetch, null: false, default: false
      t.boolean :allow_pm, null: false, default: false
      t.boolean :allow_dm, null: false, default: false
      t.boolean :public_data, null: false, default: false
      t.jsonb :exposed_inputs, null: false, default: []
      t.jsonb :fixed_arguments, null: false, default: {}
      t.jsonb :result_mapping, null: false, default: {}
      t.integer :max_results, null: false, default: 4
      t.integer :max_result_tokens, null: false, default: 1500
      t.integer :max_calls, null: false, default: 3
      t.timestamps
      t.index "lower(local_name)", unique: true, name: "idx_chatbot_mcp_binding_name"
      t.check_constraint "max_results > 0 AND max_calls > 0 AND max_result_tokens > 0"
    end

    create_table :chatbot_mcp_policies do |t|
      t.integer :category_id, null: false, default: 0
      t.bigint :binding_id, index: true
      t.string :local_name
      t.string :mode, null: false
      t.timestamps
      t.index :category_id, unique: true
      t.check_constraint "(binding_id IS NULL) <> (local_name IS NULL)"
      t.check_constraint "mode IN ('required', 'strict')"
    end

    create_table :chatbot_mcp_events do |t|
      t.integer :admin_id
      t.string :action, null: false
      t.jsonb :details, null: false, default: {}
      t.datetime :created_at, null: false
      t.index :created_at
    end
  end
end
