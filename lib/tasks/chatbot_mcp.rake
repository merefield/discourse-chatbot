# frozen_string_literal: true

namespace :chatbot do
  namespace :mcp do
    next if Rake::Task.task_defined?("chatbot:mcp:smoke")

    desc "Measure the MCP tool loop with deterministic offline fixtures and no network"
    task benchmark: :environment do
      abort "Use a disposable test site" unless Rails.env.test?
      require_relative "../../script/mcp/offline_benchmark"
      require Rails.root.join("spec/support/final_destination_helper")
      WebMock.enable!
      WebMock.disable_net_connect!
      DiscourseChatbot::Mcp::OfflineBenchmark.new.run.write
    end

    desc "Exercise configured public read-only MCP tools in an isolated test site"
    task smoke: :environment do
      unless Rails.env.test? && ENV["CHATBOT_MCP_LIVE"] == "1"
        abort "Set CHATBOT_MCP_LIVE=1 in a disposable test site."
      end
      path = ENV["CHATBOT_MCP_CONFIG"]
      unless path.present? && File.file?(path)
        abort "Set CHATBOT_MCP_CONFIG to your local JSON file."
      end
      require_relative "../../script/mcp/smoke"
      # Replace the test environment's dummy DNS answer with the platform resolver and IP checks.
      begin
        FinalDestination::SSRFDetector.allow_ip_lookups_in_test!
        DiscourseChatbot::Mcp::Smoke.new(JSON.parse(File.read(path))).run
      ensure
        FinalDestination::SSRFDetector.disallow_ip_lookups_in_test!
      end
    end
  end
end
