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

  it "adjusts root property counts for fixed values and rejects impossible input choices" do
    schema = second_definition["inputSchema"]
    schema.merge!("required" => [], "minProperties" => 2, "maxProperties" => 2)
    exposed = %w[term collections]
    fixed = { "include_archived" => false }
    projected = described_class.new(schema, exposed, fixed)
    expect(projected.projection).to include("minProperties" => 1, "maxProperties" => 1)
    expect(projected.arguments("term" => "install")).to eq(fixed.merge("term" => "install"))

    expect { described_class.new(schema, ["term"], {}) }.to raise_error(
      DiscourseChatbot::Mcp::Error,
      "input_fields",
    )
    schema["required"] = ["term"]
    expect { described_class.new(schema, ["term"], filters) }.to raise_error(
      DiscourseChatbot::Mcp::Error,
      "input_fields",
    )
  end

  it "projects only compatible whole-object alternatives without revealing fixed values" do
    original = second_definition["inputSchema"]
    original["enum"] = [
      filters.merge("term" => "install"),
      filters.merge("term" => "support", "collections" => ["guides"]),
    ]
    schema = described_class.new(original, ["term"], filters)
    expect(schema.projection["enum"]).to eq([{ "term" => "install" }])
    expect(schema.arguments("term" => "install")).to eq(filters.merge("term" => "install"))
    original["const"] = original["enum"].last
    expect { described_class.new(original, ["term"], filters) }.to raise_error(
      DiscourseChatbot::Mcp::Error,
      "input_fields",
    )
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

  it "applies object constraints to an untyped enum for both exposed and fixed inputs" do
    allowed = { "scope" => "public" }
    denied = { "scope" => "private" }
    filter = {
      "enum" => [allowed, denied, {}],
      "properties" => {
        "scope" => {
          "const" => "public",
        },
      },
      "required" => ["scope"],
    }
    original = { "type" => "object", "properties" => { "filter" => filter } }
    schema = described_class.new(original, ["filter"], {})

    expect(schema.projection.dig("properties", "filter")).to include(filter)
    expect(schema.arguments("filter" => allowed)).to eq("filter" => allowed)
    [denied, {}].each do |value|
      expect { schema.arguments("filter" => value) }.to raise_error(
        DiscourseChatbot::Mcp::Error,
        "invalid_arguments",
      )
    end
    expect { described_class.new(original, [], { "filter" => denied }) }.to raise_error(
      DiscourseChatbot::Mcp::Error,
      "invalid_fixed",
    )
  end

  it "keeps item constraints on an untyped enum of arrays" do
    values = { "enum" => [[1], [-1]], "items" => { "type" => "integer", "minimum" => 0 } }
    original = { "type" => "object", "properties" => { "values" => values } }
    schema = described_class.new(original, ["values"], {})

    expect(schema.arguments("values" => [1])).to eq("values" => [1])
    expect { schema.arguments("values" => [-1]) }.to raise_error(
      DiscourseChatbot::Mcp::Error,
      "invalid_arguments",
    )
  end

  %w[oneOf anyOf].each do |keyword|
    it "accepts each nested #{keyword} object and restricts fields to the matching branch" do
      alternatives =
        %w[title author].map do |field|
          {
            "type" => "object",
            "properties" => {
              field => {
                "type" => "string",
              },
            },
            "required" => [field],
          }
        end
      filter = { "type" => "object", keyword => alternatives }
      original = { "type" => "object", "properties" => { "filter" => filter } }
      schema = described_class.new(original, ["filter"], {})

      [{ "title" => "Guide" }, { "author" => "Pat" }].each do |value|
        expect(schema.arguments("filter" => value)).to eq("filter" => value)
      end
      [{}, { "title" => 5 }, { "author" => "Pat", "hidden" => true }].each do |value|
        expect { schema.arguments("filter" => value) }.to raise_error(
          DiscourseChatbot::Mcp::Error,
          "invalid_arguments",
        )
      end

      filter["additionalProperties"] = false
      closed = described_class.new(original, ["filter"], {})
      expect { closed.arguments("filter" => { "title" => "Guide" }) }.to raise_error(
        DiscourseChatbot::Mcp::Error,
        "invalid_arguments",
      )
    end
  end

  it "keeps shared constraints on an untyped anyOf and allows fields in the matching branch" do
    filter = {
      "properties" => {
        "scope" => {
          "const" => "public",
        },
      },
      "required" => ["scope"],
      "anyOf" => [
        {
          "type" => "object",
          "properties" => {
            "title" => {
              "type" => "string",
            },
          },
          "required" => ["title"],
        },
        { "type" => "null" },
      ],
    }
    original = { "type" => "object", "properties" => { "filter" => filter } }
    schema = described_class.new(original, ["filter"], {})
    allowed = { "title" => "Guide", "scope" => "public" }

    expect(schema.arguments("filter" => allowed)).to eq("filter" => allowed)
    expect(schema.arguments("filter" => nil)).to eq("filter" => nil)
    [
      allowed.except("scope"),
      allowed.merge("scope" => "private"),
      allowed.merge("other" => 1),
    ].each do |value|
      expect { schema.arguments("filter" => value) }.to raise_error(
        DiscourseChatbot::Mcp::Error,
        "invalid_arguments",
      )
    end
  end

  it "rejects an input matching two oneOf branches even when one declares more fields" do
    title = { "title" => { "type" => "string" } }
    filter = {
      "type" => "object",
      "oneOf" => [
        { "properties" => title, "required" => ["title"] },
        {
          "properties" => title.merge("author" => { "type" => "string" }),
          "required" => ["author"],
        },
      ],
    }
    original = { "type" => "object", "properties" => { "filter" => filter } }
    schema = described_class.new(original, ["filter"], {})

    expect(schema.arguments("filter" => { "author" => "Pat" })).to eq(
      "filter" => {
        "author" => "Pat",
      },
    )
    expect {
      schema.arguments("filter" => { "title" => "Guide", "author" => "Pat" })
    }.to raise_error(DiscourseChatbot::Mcp::Error, "invalid_arguments")
  end

  it "checks the original oneOf even when closing a child object changes which branches match" do
    branches =
      [%w[title], %w[title author]].map do |fields|
        record = {
          "type" => "object",
          "properties" => fields.to_h { |name| [name, { "type" => "string" }] },
          "required" => fields,
        }
        { "type" => "object", "properties" => { "record" => record }, "required" => ["record"] }
      end
    filter = { "type" => "object", "oneOf" => branches }
    original = { "type" => "object", "properties" => { "filter" => filter } }
    schema = described_class.new(original, ["filter"], {})
    allowed = { "filter" => { "record" => { "title" => "Guide" } } }
    ambiguous = { "filter" => { "record" => { "title" => "Guide", "author" => "Pat" } } }

    expect(schema.arguments(allowed)).to eq(allowed)
    expect { schema.arguments(ambiguous) }.to raise_error(
      DiscourseChatbot::Mcp::Error,
      "invalid_arguments",
    )
    undeclared = { "filter" => { "record" => { "title" => "Guide", "other" => true } } }
    [ambiguous, undeclared].each do |fixed|
      expect { described_class.new(original, [], fixed) }.to raise_error(
        DiscourseChatbot::Mcp::Error,
        "invalid_fixed",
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
