# frozen_string_literal: true

require_relative "../../plugin_helper"
require_relative "../../support/mcp_helpers"

RSpec.describe DiscourseChatbot::Mcp::Schema do
  include DiscourseChatbot::McpHelpers

  let(:filters) { { "collections" => ["manuals"], "include_archived" => false } }

  it "projects a strict subset and validates all pinned inputs including false" do
    schema = described_class.new(second_definition["inputSchema"], ["term"], filters)
    expect(schema.projection["properties"].keys).to eq(["term"])
    expect(schema.projection["required"]).to eq(["term"])
    expect(schema.arguments("term" => "install")).to eq(filters.merge("term" => "install"))
    [
      {},
      { "term" => 4 },
      { "term" => "ok", "collections" => [] },
      { "term" => "ok", "more" => false },
    ].each do |input|
      expect { schema.arguments(input) }.to raise_error(
        DiscourseChatbot::Mcp::Error,
        "invalid_arguments",
      )
    end
  end

  it "resolves bounded local references and preserves typed alternatives" do
    schema = {
      "type" => "object",
      "$defs" => {
        "choice" => {
          "oneOf" => [{ "type" => "number" }, { "type" => %w[string null], "enum" => ["ok", nil] }],
        },
      },
      "properties" => {
        "fields" => {
          "type" => "array",
          "items" => {
            "type" => "object",
            "properties" => {
              "option" => {
                "$ref" => "#/$defs/choice",
              },
            },
          },
        },
      },
    }
    projection = described_class.new(schema, ["fields"], {})
    input = { "fields" => [1.5, "ok", nil].map { |value| { "option" => value } } }
    expect(projection.arguments(input)).to eq(input)
    expect { projection.arguments("fields" => [{ "option" => "bad" }]) }.to raise_error(
      DiscourseChatbot::Mcp::Error,
    )
    %w[https://remote.example.org/schema #/$defs/choice].each do |reference|
      schema["$defs"]["choice"] = { "$ref" => reference }
      expect { described_class.new(schema, ["fields"], {}) }.to raise_error(
        DiscourseChatbot::Mcp::Error,
        "unsupported_schema",
      )
    end
  end

  it "rejects over-nested arguments and does not use a remote reference resolver" do
    schema = described_class.new(definition["inputSchema"], ["query"], {})
    input = 17.times.reduce("query") { |item| [item] }
    expect { schema.arguments("query" => input) }.to raise_error(
      DiscourseChatbot::Mcp::Error,
      "invalid_arguments",
    )
    document = {
      "type" => "object",
      "properties" => {
        "entry" => {
          "$ref" => "https://example.org/schema",
        },
      },
    }
    expect(described_class.valid_output?(document, { "entry" => 1 })).to be(false)
    expect(a_request(:any, "https://example.org/schema")).not_to have_been_made
  end

  it "respects the original output schema when a compatible result contains extra metadata" do
    schema = { "type" => "object", "properties" => { "name" => { "type" => "string" } } }
    data = { "name" => "guide", "version" => 2 }
    expect(described_class.valid_output?(schema, data)).to be(true)
    schema["additionalProperties"] = false
    expect(described_class.valid_output?(schema, data)).to be(false)
  end
end
