# frozen_string_literal: true

module DiscourseChatbot
  module Mcp
    class ServersController < BaseController
      def index
        render json: {
                 enabled: Mcp.active?,
                 servers: Server.order(:name).map { |server| Configuration.server_details(server) },
                 policies:
                   Policy
                     .order(:category_id)
                     .map { |policy| policy.slice(:id, *Configuration::POLICY_FIELDS) },
                 local_tools: Binding.reserved_names,
                 **pickers,
                 events:
                   Event
                     .order(id: :desc)
                     .limit(20)
                     .map { |event| event.slice(:action, :admin_id, :created_at, :details) },
               }
      end

      def show
        server = Server.find(params[:id])
        render json: {
                 server: Configuration.server_details(server),
                 tools: Configuration.catalogue(server),
                 **pickers,
               }
      end

      def create
        record_response(configuration.save(Server.new, server_params), created: true)
      end

      def update
        record_response(configuration.save(Server.find(params[:id]), server_params), created: false)
      end

      def destroy
        configuration.remove(Server.find(params[:id]))
        head :no_content
      end

      def refresh
        require_active
        server = Server.find(params[:id])
        raise Error, :disabled unless server.enabled
        raise Error, :rate_limited if server.retry_at&.future?
        server.enqueue_refresh
        render json: { revision: server.revision, updated_at: server.updated_at }, status: :accepted
      end

      def approve
        raise Error, :review_required unless params[:reviewed] == true
        selected = params.permit(selection: %i[id fingerprint]).fetch(:selection, [])
        configuration.approve(Server.find(params[:id]), selected)
        head :no_content
      end

      def effective
        opts = params.permit(:user_id, :band, :kind, :category_id, :channel_id, :query)
        actor = User.find_by(id: opts[:user_id])
        actor = User.find_by(username_lower: params[:username].to_s.downcase) if params[
          :username
        ].present?
        raise Error, :invalid_audience if params[:username].present? && !actor
        channel = ::Chat::Channel.find(opts[:channel_id]) if opts[:kind] == "channel"
        category = channel ? channel.chatable : Category.find_by(id: opts[:category_id])
        audience =
          Audience.new(
            user: actor,
            band: actor ? EventEvaluation.new.trust_level(actor.id) : opts[:band],
            kind: opts[:kind],
            category: category,
            target: channel&.id,
            query: opts[:query].to_s.first(4000),
          )
        list = CandidateList.new(audience, Binding.reserved_names)
        render json: {
                 band: audience.band,
                 selected: list.selected.map(&:local_name),
                 excluded: list.reasons,
                 required: list.required_name,
                 missing_requirement: list.missing_requirement?,
                 tokens: list.definition_tokens,
               }
      end

      private

      def pickers
        {
          groups:
            Group
              .where("id > 0")
              .order(:name)
              .pluck(:id, :name)
              .map { |id, name| { id: id, name: name } },
          channels:
            ::Chat::Channel
              .where(chatable_type: "Category")
              .order(:id)
              .includes(:chatable)
              .map do |channel|
                {
                  id: channel.id,
                  name: channel.name.presence || channel.chatable&.name || channel.id.to_s,
                }
              end,
        }
      end

      def server_params
        params.require(:server).permit(*Configuration::SERVER_FIELDS, :secret)
      end
    end
  end
end
