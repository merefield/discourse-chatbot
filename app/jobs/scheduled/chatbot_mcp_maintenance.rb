# frozen_string_literal: true

class ::Jobs::ChatbotMcpMaintenance < ::Jobs::Scheduled
  every 5.minutes

  def execute(_args)
    return unless DiscourseChatbot::Mcp.active?

    DiscourseChatbot::Mcp::Server
      .where(enabled: true)
      .where("next_refresh_at IS NULL OR next_refresh_at <= ?", Time.current)
      .find_each(&:enqueue_refresh)
    DiscourseChatbot::Mcp::Event.where("created_at < ?", 14.days.ago).in_batches.delete_all
  end
end
