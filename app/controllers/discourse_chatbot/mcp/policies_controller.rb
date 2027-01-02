# frozen_string_literal: true

module DiscourseChatbot
  module Mcp
    class PoliciesController < BaseController
      def create
        record_response(configuration.save(Policy.new, policy_params), created: true)
      end

      def update
        record_response(configuration.save(Policy.find(params[:id]), policy_params), created: false)
      end

      def destroy
        configuration.remove(Policy.find(params[:id]))
        head :no_content
      end

      private

      def policy_params
        params.require(:policy).permit(*Configuration::POLICY_FIELDS)
      end
    end
  end
end
