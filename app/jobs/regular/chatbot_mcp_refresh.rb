# frozen_string_literal: true

class ::Jobs::ChatbotMcpRefresh < ::Jobs::Base
  sidekiq_options retry: false

  def execute(args)
    return unless DiscourseChatbot::Mcp.active?
    server =
      DiscourseChatbot::Mcp::Server.find_by(
        id: args[:server_id],
        generation: args[:generation],
        enabled: true,
      )
    DiscourseChatbot::Mcp::Discovery.new(server).refresh(args[:token]) if server
  end
end
