# frozen_string_literal: true

module DiscourseChatbot
  module Mcp
    class BindingsController < BaseController
      def create
        record_response(save_binding(Binding.new), created: true)
      end

      def update
        binding = Binding.find(params[:id])
        if params[:binding]&.keys == ["enabled"] && params[:binding][:enabled] == false
          binding.with_lock do
            binding.update_columns(enabled: false, updated_at: Time.current)
            Event.record!(current_user, "disable", binding)
          end
        else
          save_binding(binding)
        end
        record_response(binding, created: false)
      end

      def destroy
        configuration.remove(Binding.find(params[:id]))
        head :no_content
      end

      def preview
        binding = save_binding(params[:id] ? Binding.find(params[:id]) : Binding.new, preview: true)
        definition = binding.definition
        render json: { definition: definition, tokens: Budget.definition_cost(definition) }
      end

      def test
        require_active
        input = params.permit(sample_input: {}).fetch(:sample_input, {}).to_h
        id = Probe.new(current_user.id).schedule(Binding.find(params[:id]), input)
        render json: { id: id }, status: :accepted
      end

      def result
        render json: Probe.new(current_user.id, params[:id]).result
      end

      private

      def save_binding(record, preview: false)
        fields =
          params.require(:binding).permit(
            *Configuration::BINDING_FIELDS,
            bands: [],
            group_ids: [],
            category_ids: [],
            channel_ids: [],
            exposed_inputs: [],
            fixed_arguments: {
            },
            result_mapping: {
            },
          )
        configuration.binding(
          record,
          fields,
          fingerprint: params[:fingerprint],
          reviewed: params[:reviewed] == true,
          discarded_fixed_inputs:
            params.permit(discarded_fixed_inputs: []).fetch(:discarded_fixed_inputs, []),
          preview: preview,
        )
      end
    end
  end
end
