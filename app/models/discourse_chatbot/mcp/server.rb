# frozen_string_literal: true

module DiscourseChatbot
  module Mcp
    class Server < ActiveRecord::Base
      self.table_name = "chatbot_mcp_servers"
      self.filter_attributes += [:secret_ciphertext]

      has_many :tools, class_name: "DiscourseChatbot::Mcp::Tool", dependent: :destroy
      has_many :bindings, through: :tools

      validates :name,
                presence: true,
                length: {
                  maximum: 100,
                },
                uniqueness: {
                  case_sensitive: false,
                }
      validates :endpoint, length: { maximum: 2048 }
      validates :auth_mode, inclusion: { in: %w[none header] }
      validates :timeout_seconds, numericality: { only_integer: true, in: 1..15 }
      validates :scheme, format: { with: /\A[A-Za-z0-9_-]{0,32}\z/ }
      validate :connection_settings

      before_update :invalidate_connection, if: :connection_changed?
      after_update :suspend_approvals, if: :identity_changed?

      def secret=(value)
        if value.blank?
          self.secret_ciphertext = nil
        elsif value.is_a?(String) && value.match?(/\A[ -~]{1,4096}\z/)
          self.secret_ciphertext = encryptor.encrypt_and_sign(value)
        else
          raise Error, :invalid_secret
        end
      end

      def auth_headers
        return {} if auth_mode == "none"
        { header_name => [scheme.presence, credential].compact.join(" ") }
      end

      def check_response!(serialized)
        return if auth_mode == "none"
        raise Error, :invalid_response if serialized.include?(JSON.generate(credential)[1...-1])
      end

      def credential
        raise Error, :missing_secret if secret_ciphertext.blank?
        encryptor.decrypt_and_verify(secret_ciphertext)
      rescue ActiveSupport::MessageEncryptor::InvalidMessage
        raise Error.new(:invalid_secret), cause: nil
      end
      private :credential

      def status
        return "disabled" unless enabled
        return "backoff" if retry_at&.future?
        return "refreshing" if refreshing?
        return "expired" if expired?
        return "stale" if last_error.present?
        "ready"
      end

      def expired?
        !synced_at || synced_at < SiteSetting.chatbot_mcp_max_age_hours.hours.ago
      end

      def refreshing?
        refresh_started_at && refresh_started_at > 2.minutes.ago
      end

      def blocked?
        !enabled || expired? || (retry_at && retry_at.future?) ||
          %w[unauthorized invalid_secret missing_secret].include?(last_error)
      end

      def enqueue_refresh
        return false unless Mcp.active?
        with_lock do
          return false unless enabled && !refreshing? && !retry_at&.future?
          update!(refresh_started_at: Time.current, refresh_token: SecureRandom.hex(16))
        end
        Jobs.enqueue(
          :chatbot_mcp_refresh,
          server_id: id,
          generation: generation,
          token: refresh_token,
        )
        true
      end

      private

      IDENTITY_FIELDS = %w[endpoint auth_mode header_name scheme secret_ciphertext].freeze

      def connection_settings
        errors.add(:endpoint, :invalid) unless BoundedHttp.valid_endpoint?(endpoint)
        unless header_name.to_s.match?(
                 /\A(?:Authorization|(?:[A-Za-z][A-Za-z0-9]*-)+(?:[A-Za-z0-9]+))\z/i,
               ) && header_name.length <= 64 &&
                 !header_name.match?(
                   /\A(?:proxy-|forwarded|x-forwarded|x-real-|x-http-|host|cookie|set-cookie|content-|accept-|user-agent|transfer-|connection|upgrade|mcp-|sec-|access-control|if-|cache-|origin|te$)/i,
                 )
          errors.add(:header_name, :invalid)
        end
        self.secret_ciphertext = nil if auth_mode == "none"
        errors.add(:secret, :blank) if auth_mode == "header" && enabled && secret_ciphertext.blank?
        if !new_record? && will_save_change_to_endpoint? && secret_ciphertext.present? &&
             !will_save_change_to_secret_ciphertext?
          errors.add(:secret, :blank)
        end
      end

      def encryptor
        key =
          Rails.application.key_generator.generate_key(
            "discourse-chatbot/mcp/#{RailsMultisite::ConnectionManagement.current_db}",
            32,
          )
        ActiveSupport::MessageEncryptor.new(key, cipher: "aes-256-gcm", serializer: JSON)
      end

      def connection_changed?
        (IDENTITY_FIELDS + %w[enabled timeout_seconds]).any? do |field|
          will_save_change_to_attribute?(field)
        end
      end

      def identity_changed?
        IDENTITY_FIELDS.any? { |field| saved_change_to_attribute?(field) }
      end

      def invalidate_connection
        self.generation += 1
        self.refresh_started_at = self.refresh_token = nil
        self.next_refresh_at = nil
        if IDENTITY_FIELDS.any? { |field| will_save_change_to_attribute?(field) }
          self.synced_at = self.last_error = self.protocol_version = self.retry_at = nil
        end
      end

      def suspend_approvals
        bindings.update_all(approved_fingerprint: nil)
        tools.update_all(available: false)
      end
    end
  end
end

# == Schema Information
#
# Table name: chatbot_mcp_servers
#
#  id                 :bigint           not null, primary key
#  auth_mode          :string           default("none"), not null
#  enabled            :boolean          default(FALSE), not null
#  endpoint           :string(2048)     not null
#  generation         :integer          default(1), not null
#  header_name        :string           default("Authorization"), not null
#  last_bytes         :integer
#  last_duration_ms   :integer
#  last_error         :string
#  name               :string           not null
#  next_refresh_at    :datetime
#  protocol_version   :string
#  refresh_started_at :datetime
#  refresh_token      :string
#  retry_at           :datetime
#  revision           :integer          default(0), not null
#  scheme             :string           default("Bearer"), not null
#  secret_ciphertext  :text
#  synced_at          :datetime
#  timeout_seconds    :integer          default(15), not null
#  created_at         :datetime         not null
#  updated_at         :datetime         not null
#
# Indexes
#
#  idx_chatbot_mcp_server_name                   (lower((name)::text)) UNIQUE
#  index_chatbot_mcp_servers_on_next_refresh_at  (next_refresh_at) WHERE enabled
#
