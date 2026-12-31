# frozen_string_literal: true

require_relative "../../plugin_helper"
require_relative "../../../script/mcp/offline_benchmark"

RSpec.describe DiscourseChatbot::Mcp::OfflineBenchmark do
  before { DiscourseChatbot::Tool.stubs(:descendants).returns([]) }

  it "keeps approved tools and selector input constant as discovery grows, with bounded evidence and no extra charges" do
    report = described_class.new(samples: 1, scales: [[1, 10], [1, 500]], sizes: [64.kilobytes]).run
    off = report.rows.select { |row| row[:provider] == "none" }
    expect(off.size).to eq(12)
    expect(off.pluck(:selector_bytes, :selector_calls, :selector_tokens).uniq).to eq([[0, 0, 0]])
    expect(report.rows.pluck(:warm_rediscoveries, :unexpected_charges).uniq).to eq([[0, 0]])
    expect(report.rows.pluck(:tool_recall).compact.uniq).to eq([1.0])
    expect(report.rows.pluck(:definition_tokens).max).to be <= 2000
    expect(report.rows.pluck(:retained_tokens).max).to be <= 3000
    off.each do |row|
      next if row[:approval] == "zero"
      expect(row[:eligible_tokens]).to be < row[:unprojected_eligible_tokens]
      expect(row[:unprojected_eligible_tokens]).to be < row[:naive_tokens]
    end
    expect(report.markdown).to include("Offline", "Median", "p95")
    expect(DiscourseChatbot::Mcp::Server.count).to eq(0)
  end
end
