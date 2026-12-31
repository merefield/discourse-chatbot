# frozen_string_literal: true

class ::Jobs::ChatbotMcpTest < ::Jobs::Base
  sidekiq_options retry: false

  def execute(args)
    DiscourseChatbot::Mcp::Probe.new(args[:admin_id], args[:test_id]).run
  end
end
