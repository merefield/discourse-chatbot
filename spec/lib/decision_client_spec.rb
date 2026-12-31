# frozen_string_literal: true

require_relative "../plugin_helper"
require_relative "../../script/decisions/fixture"

RSpec.describe DiscourseChatbot::DecisionClient do
  let(:jev) { SiteSetting.chatbot_system_one_url }
  let(:openai) { "https://api.openai.com/v1/decisions" }
  let(:matcher) { DiscourseChatbot::BlockedQuestionMatcher.new }
  let(:tools) do
    [
      DiscourseChatbot::Tools::Calculator.new,
      DiscourseChatbot::Tools::EscalateToStaff.new,
    ].index_by(&:name)
  end
  let(:definitions) do
    tools.values.map { |tool| DiscourseChatbot::Tools::Parser.tool_to_json(tool) }
  end
  let(:key) { SecureRandom.hex }
  let(:alternative_key) { SecureRandom.hex }
  let(:questions) do
    {
      tool_0: {
        type: "choice",
        instructions: {
          task: "Assess relevance.",
          tool: "Evaluate state.tools[0].",
        },
        criteria: DiscourseChatbot::ToolSelector::CRITERIA,
      },
    }
  end

  def select_tools(query: "What is 3 + 5?", required: nil, preceding: nil)
    prompt = []
    prompt << { role: "assistant", content: preceding } if preceding
    prompt << { role: "user", content: query }
    DiscourseChatbot::ToolSelector.new.evaluate(
      tools: tools,
      definitions: definitions,
      prompt: prompt,
      opts: {
        required_tool: required,
      },
    )
  end

  def reply(labels, probability: 0.93)
    DiscourseChatbot::DecisionFixture.reply(
      SiteSetting.chatbot_decision_provider,
      labels,
      probability: probability,
    )
  end

  before do
    SiteSetting.chatbot_system_one_key = alternative_key
    SiteSetting.chatbot_openai_decisions_key = key
    SiteSetting.chatbot_blocked_questions_enabled = true
    SiteSetting.chatbot_system_one_tool_selection_enabled = true
    SiteSetting.chatbot_blocked_question_examples = "[]"
  end

  it "defaults to Off, even with both keys, and builds no decision inputs" do
    expect(SiteSetting.chatbot_decision_provider).to eq("none")
    expect(described_class.configured?).to be(false)
    DiscourseChatbot::SystemOneContext.expects(:for_submission).never
    DiscourseChatbot::DecisionClient.expects(:new).never
    expect(select_tools[:retained_tool_names]).to eq(tools.keys)
    expect(matcher.evaluate("A question")).to include(blocked: false, outcome: "no_examples")
    expect(WebMock).not_to have_requested(:post, jev)
    expect(WebMock).not_to have_requested(:post, openai)
  end

  it "does not use the ordinary answer key or a stale adapter when switching" do
    SiteSetting.chatbot_open_ai_token = SecureRandom.hex
    SiteSetting.chatbot_decision_provider = "jev"
    client = described_class.new
    SiteSetting.chatbot_decision_provider = "openai_decisions"
    SiteSetting.chatbot_openai_decisions_key = ""
    expect(described_class.configured?).to be(false)
    expect(select_tools[:audit]).to include(reason: "not_configured")
    expect(matcher.evaluate("Something")).to include(outcome: "no_examples")
    expect { client.evaluate(state: {}, questions: questions) }.to raise_error(
      DiscourseChatbot::BoundedHttp::Error,
      "not_configured",
    )
    expect(SiteSetting.chatbot_system_one_tool_selection_enabled).to be(true)
    expect(SiteSetting.chatbot_blocked_questions_strategy).to eq("system_one")
    expect(WebMock).not_to have_requested(:post, jev)
    expect(WebMock).not_to have_requested(:post, openai)
  end

  %w[jev openai_decisions].each do |provider|
    context "with #{provider}" do
      let(:url) { provider == "jev" ? jev : openai }
      let(:other) { provider == "jev" ? openai : jev }

      before { SiteSetting.chatbot_decision_provider = provider }

      it "sends the selected contract once and keeps cached usage, thresholds and confidence distinct" do
        response = reply({ tool_0: "relevant", tool_1: "irrelevant" }, probability: 0.9)
        request =
          stub_request(:post, url)
            .with do |req|
              body = JSON.parse(req.body)
              state = DiscourseChatbot::DecisionFixture.state(body)
              expect(state.fetch("tools").pluck("name")).to eq(tools.keys)
              expect(state.fetch("tools").pluck("requires_user_intent")).to eq([false, true])
              expect(req.body).not_to include(key, alternative_key)
              if provider == "jev"
                expect(req.headers["Authorization"]).to eq("Bearer #{alternative_key}")
                expect(body.keys).to contain_exactly("model", "questions", "state")
                expect(body.fetch("model")).to eq("jev-latest")
                expect(body.dig("questions", "tool_1", "instructions").keys).to contain_exactly(
                  "task",
                  "tool",
                )
              else
                expect(req.headers["Authorization"]).to eq("Bearer #{key}")
                expect(body.fetch("model")).to eq("gpt-6-luna")
                expect(body.dig("input", 0, "role")).to eq("user")
                expect(body.dig("input", 0, "content", 0, "type")).to eq("input_json")
                expect(body.fetch("questions").pluck("name")).to eq(%w[tool_0 tool_1])
                expect(body.dig("questions", 1, "instructions")).to include(
                  "requires_user_intent",
                  "state.tools[1] (escalate_to_staff)",
                  "evidence only",
                )
                expect(body.dig("questions", 1, "choices").pluck("value")).to eq(
                  %w[relevant irrelevant unclear],
                )
              end
              true
            end
            .to_return(body: response.to_json)

        result = select_tools
        expect(result[:retained_tool_names]).to eq(["calculate"])
        expect(result[:audit]).to include(
          provider: provider,
          model: response[:model],
          question_count: 2,
          request_count: 1,
          duration_ms: be >= 0,
          threshold: 0.9,
          usage: response[:usage].deep_stringify_keys,
        )
        expect(result.dig(:audit, :decisions, "escalate_to_staff", :confidence)).to eq(0.57)
        expect(request).to have_been_requested.once
        expect(WebMock).not_to have_requested(:post, other)
      end

      it "applies the labelled tool, intent and scope cases without requiring MCP" do
        expect(SiteSetting.chatbot_mcp_enabled).to be(false)
        labels =
          JSON.parse(File.read(File.expand_path("../../script/decisions/labels.json", __dir__)))
        labels.each do |example|
          if example["scope"]
            body = reply({ forum_scope: example.fetch("scope") })
            stub_request(:post, url).to_return(body: body.to_json)
            result = matcher.evaluate(example.fetch("query"))
            expect(result).to include(blocked: example.fetch("block"), provider: provider)
          else
            choices =
              example.fetch("tools").each_with_index.to_h { |value, i| ["tool_#{i}", value] }
            stub_request(:post, url).to_return(body: reply(choices).to_json)
            result =
              select_tools(
                query: example.fetch("query"),
                preceding: example["preceding"],
                required: example["required"],
              )
            expect(result[:retained_tool_names]).to eq(example.fetch("keep")), example["name"]
          end
        end
        expect(WebMock).not_to have_requested(:post, other)
      end

      it "uses the configured class probability below, at and above the threshold" do
        [0.899, 0.9, 0.901].each do |value|
          body = reply({ forum_scope: "out_of_scope" }, probability: value)
          stub_request(:post, url).to_return(body: body.to_json)
          expect(matcher.evaluate("Question")).to include(
            blocked: value >= 0.9,
            probability: value,
            confidence: 0.57,
          )
          body = reply({ tool_0: "irrelevant", tool_1: "unclear" }, probability: value)
          stub_request(:post, url).to_return(body: body.to_json)
          expect(select_tools[:audit][:removed_tools]).to eq(value >= 0.9 ? ["calculate"] : [])
        end
      end

      it "keeps examples and an inactive scope check independent of tool selection" do
        SiteSetting.chatbot_blocked_questions_enabled = false
        expect(matcher.evaluate("Question")).to be_nil
        SiteSetting.chatbot_blocked_questions_enabled = true
        SiteSetting.chatbot_blocked_questions_strategy = "examples"
        expect(matcher.evaluate("Question")).to include(outcome: "no_examples")
        expect(WebMock).not_to have_requested(:post, url)
        expect(DiscourseChatbot::BlockedQuestionsStrategySiteSetting.values.pluck(:value)).to eq(
          %w[system_one examples],
        )
      end

      it "retains the eligible set and uses examples on an HTTP error or timeout without changing providers" do
        stub_request(:post, url)
          .to_return({ status: 401 }, { status: 429 }, { status: 502 })
          .then
          .to_timeout
        %w[unauthorized rate_limited unavailable].each do |failure|
          result = select_tools
          expect(result[:retained_tool_names]).to eq(tools.keys)
          expect(result[:audit]).to include(
            outcome: "fallback",
            provider: provider,
            reason: failure,
          )
        end
        expect(matcher.evaluate("Question")).to include(
          blocked: false,
          outcome: "no_examples",
          provider: provider,
          decision_fallback: "timeout",
        )
        expect(WebMock).not_to have_requested(:post, other)
      end
    end
  end

  context "with OpenAI Decisions" do
    before { SiteSetting.chatbot_decision_provider = "openai_decisions" }

    it "checks the complete wire request, input depth, value count and question cardinality before posting" do
      client = described_class.new
      limit = 400.times.to_h { |i| ["tool_#{i}", questions[:tool_0]] }
      expect(client.fits?(state: {}, questions: limit)).to be(true)
      expect(client.fits?(state: {}, questions: {})).to be(false)
      expect(client.fits?(state: {}, questions: limit.merge(extra: questions[:tool_0]))).to be(
        false,
      )
      expect(client.fits?(state: { rows: Array.new(10_000, false) }, questions: questions)).to be(
        false,
      )
      expect(
        client.fits?(state: { rows: 32.times.reduce(0) { |memo| [memo] } }, questions: questions),
      ).to be(false)
      expect(client.fits?(state: { x: "é" * 140_000 }, questions: questions)).to be(false)
      SiteSetting.chatbot_decision_request_bytes = 2048
      expect(select_tools[:audit]).to include(reason: "context_too_large")
      expect(WebMock).not_to have_requested(:post, openai)
    end

    it "rejects an entire evaluation on one refusal, omission, duplicate or malformed decision" do
      transformations = [
        ->(a) { a[0] = { type: "refusal", name: a[0][:name] } },
        ->(a) { a.pop },
        ->(a) { a.first[:name] = "extra" },
        ->(a) { a.first[:name] = a.last[:name] },
        ->(a) { a.first[:type] = "predicate" },
        ->(a) { a.first[:choice] = "ignore" },
        ->(a) { a.first[:confidence] = nil },
        ->(a) { a.first[:confidence] = -0.1 },
        ->(a) { a.first[:confidence] = "0.99" },
        ->(a) { a.first[:probabilities].pop },
        ->(a) { a.first[:probabilities] << a.first[:probabilities].first },
        ->(a) { a.first[:probabilities].first[:probability] = 1.1 },
        ->(a) { a.first[:probabilities].first[:probability] = -0.01 },
        ->(a) { a.first[:probabilities].first[:probability] = 0.5 },
        ->(a) { a.first[:probabilities].first[:value] = "unknown" },
      ]
      transformations.each do |mutate|
        body = reply({ tool_0: "irrelevant", tool_1: "irrelevant" })
        mutate.call(body[:answers])
        stub_request(:post, openai).to_return(body: body.to_json)
        result = select_tools
        expect(result[:audit]).to include(outcome: "fallback", removed_tools: [])
        expect(result[:retained_tool_names]).to eq(tools.keys)
      end
      body = reply({ tool_0: "irrelevant", tool_1: "irrelevant" }).to_json.sub("0.57", "1e9999")
      stub_request(:post, openai).to_return(body: body)
      expect(select_tools[:audit]).to include(outcome: "fallback", removed_tools: [])
    end
  end
end
