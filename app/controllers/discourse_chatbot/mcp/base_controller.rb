# frozen_string_literal: true

module DiscourseChatbot
  module Mcp
    class BaseController < ::Admin::AdminController
      requires_plugin PLUGIN_NAME

      rescue_from BoundedHttp::Error do |error|
        render_json_error I18n.t(
                            "chatbot.mcp.errors.#{error.code}",
                            default: I18n.t("chatbot.mcp.invalid"),
                          ),
                          status: 422
      end
      rescue_from ActiveRecord::RecordNotUnique, ActiveRecord::RecordNotDestroyed do
        render_json_error I18n.t("chatbot.mcp.conflict"), status: 422
      end
      rescue_from ActiveRecord::RecordInvalid do |error|
        render_json_error error.record.errors.full_messages, status: 422
      end

      private

      def configuration
        @configuration ||= Configuration.new(current_user)
      end

      def require_active
        raise Error, :disabled unless Mcp.active?
      end

      def record_response(record, created:)
        render json: {
                 id: record.id,
               },
               status: created ? :created : :ok,
               location: request.path.delete_suffix(".json") + (created ? "/#{record.id}" : "")
      end
    end
  end
end
