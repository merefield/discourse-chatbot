# frozen_string_literal: true

require_relative "../../plugin_helper"
require_relative "../../support/mcp_helpers"

RSpec.describe DiscourseChatbot::Mcp::Formatter do
  include DiscourseChatbot::McpHelpers

  let(:binding) { bind_tool(publish_server.tools.first, max_results: 2) }
  let(:url) { "https://docs.example.org/one" }
  let(:row) { { "excerpt" => "Public guide https://incidental.example.org", "href" => url } }

  before { enable_mcp }

  def format_result(result, strict: false, tokens: 512)
    described_class.new(binding, tokens: tokens, strict: strict).format(result)
  end

  it "prefers valid structured output, deduplicates, and trusts only canonical fields of retained rows" do
    rows = [
      row,
      row.merge("href" => "https://duplicate.example.org"),
      { "heading" => "Missing passage" },
      { "excerpt" => "Community experience" },
      { "excerpt" => "Discarded", "href" => "https://discarded.example.org" },
    ]
    result =
      format_result(
        {
          "structuredContent" => {
            "matches" => rows,
          },
          "content" => [{ "type" => "text", "text" => "redundant" }],
        },
      )
    expect(result.sources).to eq([url])
    expect(result.rows.size).to eq(2)
    expect(result.content).not_to include("redundant", "Discarded")
    expect(result.dropped).to eq(3)
    expect(result.summary[:truncation_reasons]).to contain_exactly(
      "duplicate",
      "missing_text",
      "result_count",
    )
  end

  it "rejects local and unsafe sources, unrelated binary blocks, invalid mapping and empty data distinctly" do
    rows =
      [
        "ftp://example.org/file",
        "/t/abc/1",
        "#{Discourse.base_url}/t/example/2",
        "https://user@example.org/doc",
      ].map { |href| row.merge("href" => href) }
    expect(format_result({ "structuredContent" => { "matches" => rows } }).sources).to be_empty
    expect {
      format_result({ "structuredContent" => { "matches" => rows } }, strict: true)
    }.to raise_error(DiscourseChatbot::Mcp::Error, "invalid_mapping")
    expect {
      format_result({ "content" => [{ "type" => "image", "data" => "x" }] })
    }.to raise_error(DiscourseChatbot::Mcp::Error, "unsupported_content")
    expect { format_result({ "structuredContent" => { "matches" => [] } }) }.to raise_error(
      DiscourseChatbot::Mcp::Error,
      "empty",
    )
  end

  it "distinguishes a successful blank text response from unsupported content" do
    blank = { "type" => "text", "text" => "  \n\t" }
    expect { format_result({ "content" => [blank] }, strict: true) }.to raise_error(
      DiscourseChatbot::Mcp::Error,
      "empty",
    )
    expect {
      format_result({ "content" => [blank, { "type" => "image", "data" => "x" }] })
    }.to raise_error(DiscourseChatbot::Mcp::Error, "unsupported_content")
  end

  it "keeps mapped rows across text blocks without falling back to introductory text or raw JSON" do
    binding.update!(result_mapping: binding.result_mapping.merge("fallback" => true))
    other = row.merge("excerpt" => "Another guide", "href" => "#{url}/two")
    blocks = [
      "Introduction",
      { matches: [row] }.to_json,
      { unrelated: "Metadata" }.to_json,
      { matches: [row, other] }.to_json,
    ]
    payload = { "content" => blocks.map { |text| { "type" => "text", "text" => text } } }

    [true, false].each do |strict|
      result = format_result(payload, strict: strict)
      expect(result.sources).to eq([url, other["href"]])
      expect(result.rows.pluck(:text)).to eq([row["excerpt"], other["excerpt"]])
      expect(result.dropped).to eq(1)
    end
  end

  it "preserves an explicitly empty mapped collection alongside informational text" do
    blocks = ["No matches", { matches: [] }.to_json]
    payload = { "content" => blocks.map { |text| { "type" => "text", "text" => text } } }
    expect { format_result(payload, strict: true) }.to raise_error(
      DiscourseChatbot::Mcp::Error,
      "empty",
    )
  end

  it "shortens UTF-8 at a safe boundary without dropping its title or canonical source" do
    long = row.merge("heading" => "Guide", "excerpt" => "é🍐 guide. " * 20_000)
    result = format_result({ "structuredContent" => { "matches" => [long] } }, tokens: 128)
    expect(result.sources).to eq([url])
    expect(result.summary[:tokens]).to be <= 128
    expect(result.summary[:truncation_reasons]).to eq(["result_tokens"])
    expect(result.content).to be_valid_encoding
    expect(JSON.parse(result.content).fetch("passages").first).to include(
      "title" => "Guide",
      "truncated" => true,
    )
  end

  it "uses multiple text blocks as plain content only when permitted" do
    binding.update!(result_mapping: binding.result_mapping.merge("fallback" => true))
    payload = {
      "content" =>
        ["**Table**", "Value", "Z" * 810].map { |text| { "type" => "text", "text" => text } },
    }
    result = format_result(payload)
    expect(result.rows.pluck(:text)).to eq(%w[**Table** Value])
    expect(result.sources).to be_empty
    expect { format_result(payload, strict: true) }.to raise_error(
      DiscourseChatbot::Mcp::Error,
      "invalid_mapping",
    )
  end

  it "keeps binary data out of optional titles and links as well as text blocks" do
    binary = "x" * 600
    rows = [row.merge("heading" => binary, "href" => "https://docs.example.org/#{binary}")]
    result = format_result({ "structuredContent" => { "matches" => rows } })
    expect(result.sources).to be_empty
    expect(result.content).not_to include(binary)
  end
end
