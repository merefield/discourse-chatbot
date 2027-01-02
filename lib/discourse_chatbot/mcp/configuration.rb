# frozen_string_literal: true

module DiscourseChatbot
  module Mcp
    class Configuration
      SERVER_FIELDS = %i[name endpoint enabled auth_mode header_name scheme timeout_seconds].freeze
      BINDING_FIELDS = %i[
        tool_id
        local_name
        purpose
        keywords
        priority
        enabled
        bands
        group_ids
        category_ids
        channel_ids
        allow_prefetch
        allow_pm
        allow_dm
        public_data
        exposed_inputs
        fixed_arguments
        result_mapping
        max_result_tokens
        max_results
        max_calls
      ].freeze
      POLICY_FIELDS = %i[category_id binding_id local_name mode].freeze

      def initialize(admin)
        @admin = admin
      end

      def save(record, fields)
        new_record = record.new_record?
        record.class.transaction do
          record.lock! unless new_record
          record.assign_attributes(fields)
          record.binding&.lock! if record.is_a?(Policy)
          record.save!
          Event.record!(@admin, new_record ? "create" : "update", record)
        end
        if record.is_a?(Server) && (new_record || record.saved_change_to_generation?)
          record.enqueue_refresh
        end
        record
      end

      def remove(record)
        record.class.transaction do
          record.lock!
          record.destroy!
          Event.record!(@admin, "delete", record)
        end
      end

      def binding(
        record,
        attributes,
        fingerprint:,
        reviewed:,
        discarded_fixed_inputs: [],
        preview: false
      )
        tool = Tool.find(attributes.fetch(:tool_id, record.tool_id))
        tool.server.with_lock do
          tool.reload
          if record.persisted?
            record.lock!
            removed = record.fixed_arguments.keys - tool.input_schema.fetch("properties", {}).keys
            unless removed.to_set == discarded_fixed_inputs.to_set
              raise Error, :removed_fixed_inputs
            end
          end
          record.assign_attributes(attributes)
          record.tool = tool
          if preview
            record.approve!(tool.fingerprint)
            record.validate!
          else
            record.approve!(fingerprint) if reviewed
            raise Error, :review_required unless record.approved?
            created = record.new_record?
            record.save!
            Event.record!(@admin, created ? "approve" : "update", record)
          end
        end
        record
      end

      def approve(server, selected)
        if selected.empty? || selected.size > SiteSetting.chatbot_mcp_catalogue_tools
          raise Error, :review_required
        end
        server.with_lock do
          ids = selected.map { |item| item.fetch(:id).to_i }
          tools = server.tools.where(id: ids).index_by(&:id)
          raise Error, :review_required if tools.size != selected.size
          existing_ids = server.bindings.pluck(:tool_id)
          selected.each do |item|
            tool = tools.fetch(item[:id].to_i)
            next if existing_ids.include?(tool.id)
            draft =
              tool.bindings.new(
                local_name: "mcp_#{server.id}_#{tool.id}",
                purpose: tool.remote_name,
                exposed_inputs: tool.input_schema.fetch("required", []),
                enabled: false,
              )
            draft.approve!(item[:fingerprint])
            draft.save!
          end
          Event.record!(@admin, "approve_selection", server)
        end
      end

      def self.server_summaries(servers)
        tools = Tool.where(server_id: servers.map(&:id))
        counts = tools.group(:server_id, :available).count
        # Preload schemas only for tools with bindings, regardless of catalogue size.
        bindings =
          Binding
            .joins(:tool)
            .merge(tools)
            .preload(:tool)
            .group_by { |binding| binding.tool.server_id }
        servers.map { |server| server_details(server, bindings.fetch(server.id, []), counts) }
      end

      def self.server_details(server, bindings, counts)
        approved = bindings.select(&:approved?)
        {
          id: server.id,
          **server.slice(*SERVER_FIELDS),
          has_secret: server.secret_ciphertext.present?,
          status: server.status,
          **server.slice(
            :protocol_version,
            :synced_at,
            :next_refresh_at,
            :retry_at,
            :last_error,
            :last_duration_ms,
            :last_bytes,
            :revision,
          ),
          discovered: counts.fetch([server.id, true], 0),
          unavailable: counts.fetch([server.id, false], 0),
          approved: approved.map(&:tool_id).uniq.size,
          changed: bindings.count { |binding| binding.tool.available && !binding.approved? },
          schema_tokens: approved.sum { |binding| Budget.definition_cost(binding.definition) },
          bindings:
            bindings.map do |binding|
              binding.slice(*BINDING_FIELDS).merge(id: binding.id, approved: binding.approved?)
            end,
        }
      end
      private_class_method :server_details

      def self.catalogue(server)
        site = RailsMultisite::ConnectionManagement.current_db
        key = "chatbot-mcp:#{site}:#{server.id}:#{server.generation}:#{server.revision}"
        Discourse
          .cache
          .fetch(key, expires_in: 1.hour) do
            server
              .tools
              .order(:remote_name)
              .map do |tool|
                tool.slice(
                  :id,
                  :remote_name,
                  :description,
                  :input_schema,
                  :output_schema,
                  :annotations,
                  :fingerprint,
                  :last_seen_at,
                  :available,
                ).merge(reviewable: tool.reviewable?, tokens: Budget.tokens(tool.input_schema))
              end
          end
      end
    end
  end
end
