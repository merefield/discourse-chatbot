# frozen_string_literal: true

require_relative "../../plugin_helper"

RSpec.describe DiscourseChatbot::Mcp::Evidence do
  let(:source) { "https://references.example.org/installation" }
  let(:unrelated) { "https://references.example.org/contacts" }
  let(:sentence) { "Do not install the optional driver." }
  let(:evidence) do
    described_class.new(
      "Should I install the optional driver?",
      [
        { text: "Device setup. #{sentence} Use the default settings.", url: source },
        { text: "Office hours end at noon.", url: unrelated },
      ],
    )
  end

  it "accepts a relevant complete quotation with its own retained source" do
    expect(evidence.supports?("#{sentence} #{source}", [source])).to be(true)
  end

  it "declines unsupported claims even when the URL or words look relevant" do
    {
      missing: [sentence, []],
      discarded: ["#{sentence} https://other.example.org", ["https://other.example.org"]],
      mismatched: ["#{sentence} #{unrelated}", [unrelated]],
      irrelevant: ["Office hours end at noon. #{unrelated}", [unrelated]],
      link_only: [source, [source]],
      inverted: ["Install the optional driver. #{source}", [source]],
      added_claim: ["#{sentence} You must reformat the device. #{source}", [source]],
      added_link: ["#{sentence} #{source} #{unrelated}", [source, unrelated]],
    }.each do |label, (answer, urls)|
      expect(evidence.supports?(answer, urls)).to be(false), label.to_s
    end
  end

  it "never treats a partially retained sentence as complete" do
    rows = [{ text: "Install the new driver…", url: source, truncated: true }]
    truncated = described_class.new("Which driver?", rows)
    expect(truncated.supports?("Install the new driver… #{source}", [source])).to be(false)
  end

  it "checks the relevance of each claim even when both sentences occur on the same page" do
    expect(evidence.supports?("#{sentence} Use the default settings. #{source}", [source])).to be(
      false,
    )
    rows = [{ text: "The bus driver finishes work at noon.", url: source }]
    unrelated = described_class.new("Should I install the optional driver?", rows)
    expect(unrelated).not_to be_relevant
    lookup = described_class.new("Driver?", rows)
    expect(lookup.supports?("#{rows.first[:text]} #{source}", [source])).to be(true)
  end
end
