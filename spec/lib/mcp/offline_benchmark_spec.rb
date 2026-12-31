# frozen_string_literal: true

require_relative "../../plugin_helper"
require_relative "../../../script/mcp/offline_benchmark"

RSpec.describe DiscourseChatbot::Mcp::OfflineBenchmark do
  before { DiscourseChatbot::Tool.stubs(:descendants).returns([]) }

  described_class::MODES.each do |api, mode|
    it "keeps requests bounded and independent of unapproved tools on #{api} with #{mode}" do
      report =
        stub_const(described_class, :MODES, [[api, mode]]) do
          described_class.new(samples: 1, scales: [[1, 10], [1, 500]], sizes: [64.kilobytes]).run
        end

      expected_counts = { "jev" => 12, "openai_decisions" => 12 }
      expected_counts["none"] = 6 unless mode == "restrict_calls"
      expect(report.rows.pluck(:provider).tally).to eq(expected_counts)
      expect(report.rows.pluck(:warm_rediscoveries, :unexpected_charges).uniq).to eq([[0, 0]])
      expect(report.rows.pluck(:tool_recall).compact.uniq).to eq([1.0])
      expect(report.rows.pluck(:definition_tokens).max).to be <= 2000
      expect(report.rows.pluck(:retained_tokens).max).to be <= 3000
      report.rows.each do |row|
        if row[:provider] == "none"
          expect(row.values_at(:selector_bytes, :selector_calls, :selector_tokens)).to eq([0, 0, 0])
        end
        next if row[:approval] == "zero"
        expect(row[:eligible_tokens]).to be < row[:unprojected_eligible_tokens]
        expect(row[:unprojected_eligible_tokens]).to be < row[:naive_tokens]
      end
      expect(report.markdown).to include("Offline", "Median", "p95")
      expect(DiscourseChatbot::Mcp::Server.count).to eq(0)
    end
  end
end
