# frozen_string_literal: true

module DiscourseChatbot
  module Mcp
    class Discovery
      def initialize(server)
        @server = server
        @generation = server.generation
      end

      def refresh(token = nil)
        return unless Mcp.active?
        @lease = SecureRandom.hex(16)
        @server.with_lock do
          return unless current?
          return if token ? token != @server.refresh_token : @server.refreshing?
          return if @server.retry_at&.future?
          @server.update!(refresh_started_at: Time.current, refresh_token: @lease)
        end
        @started = Mcp.now
        @connection = Connection.new(@server)
        checked = {}
        snapshot =
          @connection.catalogue.map do |entry|
            raise Error, :timeout if Mcp.now - @started > @server.timeout_seconds
            Tool.snapshot(entry, checked: checked)
          end
        names = snapshot.pluck(:remote_name)
        raise Error, :duplicate_tool if names.uniq.length != names.length
        finish { publish(snapshot, names) }
      rescue ActiveRecord::RecordNotFound
        nil
      rescue BoundedHttp::Error => error
        finish do
          @server.last_error = error.code
          @server.retry_at = error.retry_after&.seconds&.from_now
        end
      ensure
        @connection&.close
      end

      private

      def current?
        @server.generation == @generation && @server.enabled && Mcp.active?
      end

      def finish
        @server.with_lock do
          return unless current? && @server.refresh_token == @lease
          yield
          @server.update!(
            refresh_started_at: nil,
            refresh_token: nil,
            next_refresh_at: 1.hour.from_now + rand(-300..300).seconds,
            last_duration_ms: ((Mcp.now - @started) * 1000).round,
            last_bytes: @connection&.http&.bytes,
          )
        end
        @server
      rescue ActiveRecord::RecordNotFound
        nil
      end

      def publish(snapshot, names)
        now = Time.current
        removed = @server.tools.where.not(remote_name: names)
        removed.where.missing(:bindings).delete_all
        removed.update_all(available: false)
        # A reappearing tool needs fresh approval even if it returns with the same schema.
        Binding.where(tool_id: removed.select(:id)).update_all(approved_fingerprint: nil)
        if snapshot.any?
          Tool.upsert_all(
            snapshot.map do |fields|
              fields.merge(server_id: @server.id, last_seen_at: now, available: true)
            end,
            unique_by: %i[server_id remote_name],
          )
          @server
            .bindings
            .joins(:tool)
            .where("chatbot_mcp_bindings.approved_fingerprint <> chatbot_mcp_tools.fingerprint")
            .update_all(approved_fingerprint: nil)
        end
        @server.assign_attributes(
          revision: @server.revision + 1,
          synced_at: now,
          protocol_version: @connection.protocol_version,
          last_error: nil,
          retry_at: nil,
        )
      end
    end
  end
end
