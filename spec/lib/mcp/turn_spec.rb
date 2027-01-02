# frozen_string_literal: true

require_relative "../../plugin_helper"
require_relative "../../support/mcp_helpers"
require_relative "../../../script/decisions/fixture"

RSpec.describe DiscourseChatbot::Bot, "#get_response" do
  include DiscourseChatbot::McpHelpers

  fab!(:member, :user)
  fab!(:bot, :user)
  fab!(:access, :group)
  fab!(:support, :group)
  fab!(:area, :category)
  fab!(:topic) { Fabricate(:topic, category: area) }
  fab!(:post) { Fabricate(:post, user: member, topic: topic, raw: "How do I install the product?") }

  let(:opts) do
    {
      type: DiscourseChatbot::POST,
      user_id: member.id,
      bot_user_id: bot.id,
      trust_level: "low",
      topic_or_channel_id: topic.id,
      reply_to_message_or_post_id: post.id,
    }
  end
  let(:requests) { [] }
  let(:wire_sizes) { [] }
  let(:provider_items) { [] }
  let(:source) { "https://docs.example.org/setup" }
  let(:passage) { "Install the product with the setup wizard." }
  let(:reply_text) { "#{passage} #{source}" }
  let(:first) { publish_server(tools: [definition, definition("fetch")]) }
  let(:second) do
    publish_server(
      name: "B",
      endpoint: "https://b.example.org/tools/mcp/",
      tools: [second_definition],
    )
  end
  let(:help) { bind_tool(first.tools.find_by!(remote_name: "search"), category_ids: [area.id]) }
  let(:manuals) do
    bind_tool(
      second.tools.first,
      local_name: "mcp_manuals",
      category_ids: [area.id],
      exposed_inputs: ["term"],
      fixed_arguments: {
        "collections" => ["manuals"],
        "include_archived" => false,
      },
      result_mapping: {
        "collection" => "data.items",
        "title" => "label",
        "text" => "passage",
        "url" => "source.link",
      },
      group_ids: [support.id],
    )
  end

  before do
    enable_mcp
    access.add(member)
    SiteSetting.chatbot_low_trust_groups = access.id.to_s
    SiteSetting.chatbot_open_ai_token = SecureRandom.hex
    SiteSetting.chatbot_tools_low_trust = "calculate"
    SiteSetting.chatbot_open_ai_model_low_trust = "gpt-4.1-mini"
    SiteSetting.chatbot_system_one_tool_selection_enabled = true
    help
    manuals
  end

  def answer
    described_class.new(opts).get_response([{ role: "user", content: post.raw }], opts)
  end

  def model(*steps, &hook)
    stub_request(
      :post,
      %r{\Ahttps://api.openai.com/v1/(chat/completions|responses)\z},
    ).to_return do |request|
      wire_sizes << request.body.bytesize
      requests << JSON.parse(request.body)
      hook&.call(requests.size)
      step = steps.shift
      raise "Unexpected answering request" if step.nil?
      calls =
        if step.is_a?(Hash)
          step.map.with_index do |(name, arguments), index|
            {
              id: "call_#{requests.length}_#{index}",
              type: "function",
              function: {
                name: name,
                arguments: arguments.to_json,
              },
            }
          end
        end
      response =
        if request.uri.path.end_with?("responses")
          output =
            if calls
              calls.map { |call| call[:function].merge(type: "function_call", call_id: call[:id]) }
            else
              [
                {
                  type: "message",
                  role: "assistant",
                  content: [{ type: "output_text", text: step }],
                },
              ]
            end
          { status: "completed", output: provider_items + output }
        else
          message =
            calls ? { role: "assistant", tool_calls: calls } : { role: "assistant", content: step }
          { choices: [{ finish_reason: calls ? "tool_calls" : "stop", message: message }] }
        end
      response[:usage] = { total_tokens: 12 }
      { headers: { "Content-Type" => "application/json" }, body: response.to_json }
    end
  end

  def names(request)
    request.fetch("tools", []).map { |tool| tool.fetch("function", tool).fetch("name") }
  end

  def serve_help(rows = nil, &block)
    rows ||= [{ heading: "Setup", excerpt: passage, href: source }]
    serve_catalogue(first.endpoint, tools: []) do |request, params|
      block&.call(params)
      rpc_reply(request, { structuredContent: { matches: rows }, content: [] })
    end
  end

  def require_help(mode = "strict")
    DiscourseChatbot::Mcp::Policy.create!(category_id: area.id, binding: help, mode: mode)
  end

  %w[gpt-4.1-mini gpt-6-sol].each do |model_name|
    it "rejects an oversized #{model_name} prefetch before sending the question" do
      SiteSetting.chatbot_open_ai_model_low_trust = model_name
      SiteSetting.chatbot_mcp_request_bytes = 1024
      SiteSetting.chatbot_chain_of_thought_max_iterations = 1
      require_help
      help.update!(allow_prefetch: true)
      serve_help
      expect { answer }.to raise_error(DiscourseChatbot::Bot::TokenBudgetError)
      expect(requests).to be_empty
      expect(a_request(:post, first.endpoint)).to have_been_made.twice
    end

    it "repairs links on #{model_name} without offering tools or rerunning a changed lookup" do
      SiteSetting.chatbot_open_ai_model_low_trust = model_name
      serve_help
      model(
        { "mcp_help" => { query: "setup" } },
        "See https://other.example.org/guide",
        { "mcp_help" => { query: "setup guide" } },
        reply_text,
      )
      expect { answer }.to raise_error(
        DiscourseChatbot::Bot::ChainLimitError,
        /tools were disabled/,
      )
      expect(requests.size).to eq(3)
      expect(names(requests.last)).to be_empty
      expect(a_request(:post, first.endpoint)).to have_been_made.times(4)
    end

    it "measures the escaped #{model_name} payload and keeps a response per omitted call" do
      SiteSetting.chatbot_open_ai_model_low_trust = model_name
      help.update!(purpose: "Help & <guidance>")
      serve_help([{ excerpt: "Safety & setup. " * 3_000, href: source }])
      model({ "mcp_help" => { query: "A & B" } }, "No details.")
      answer
      details = DiscourseChatbot::Mcp::Event.last.details
      expect(details["peak_bytes"]).to eq(wire_sizes.max)
      expect(details["peak_input"]).to eq(
        requests.map { |request| DiscourseChatbot::Mcp::Budget.tokens(request.to_json) }.max,
      )
      expect(details["sent_definition_tokens"]).to eq(
        DiscourseChatbot::Mcp::Budget.tokens(requests.first.fetch("tools").to_json),
      )
      SiteSetting.chatbot_mcp_request_bytes = wire_sizes.first + 400
      model({ "mcp_help" => { query: "A & B" } }, "No details.")
      expect(answer[:reply]).to eq("No details.")
      outputs = requests.last["input"] || requests.last["messages"]
      output =
        outputs.select { |item| item["type"] == "function_call_output" || item["role"] == "tool" }
      expect(output.size).to eq(1)
      expect(output.first["call_id"] || output.first["tool_call_id"]).to eq("call_3_0")
      expect(JSON.parse(output.first["output"] || output.first["content"])).to eq(
        "status" => "omitted",
      )
      expect(wire_sizes.last).to be <= SiteSetting.chatbot_mcp_request_bytes
    end

    it "runs a bounded two-server batch on #{model_name} with no external decision dependency" do
      SiteSetting.chatbot_open_ai_model_low_trust = model_name
      DiscourseChatbot::DecisionClient.expects(:new).never
      DiscourseChatbot::SystemOneClient.any_instance.expects(:evaluate).never
      DiscourseChatbot::OpenaiDecisionsClient.any_instance.expects(:evaluate).never
      support.add(member)
      serve_help { |params| expect(params["arguments"]).to eq("query" => "setup") }
      serve_catalogue(second.endpoint, tools: []) do |request, params|
        expect(params["name"]).to eq("search")
        expect(params["arguments"]).to eq(manuals.fixed_arguments.merge("term" => "product"))
        row = { label: "Guide", passage: "Product manual. " * 4000, source: { link: source } }
        rpc_reply(
          request,
          { content: [{ type: "text", text: { data: { items: [row, row] } }.to_json }] },
        )
      end
      model({ "mcp_help" => { query: "setup" }, "mcp_manuals" => { term: "product" } }, reply_text)
      result = answer
      expect(names(requests.first)).to contain_exactly("calculate", "mcp_help", "mcp_manuals")
      if requests.first.key?("input")
        remote, local =
          requests.first["tools"].partition { |item| item["name"].start_with?("mcp_") }
        expect(remote.pluck("strict")).to eq([false, false])
        expect(local.first).not_to have_key("strict")
      end
      expect(requests.first["tools"].to_json).not_to include(
        "include_archived",
        "collections",
        "fetch",
      )
      outputs =
        (requests.last["messages"] || requests.last["input"]).select do |item|
          item["role"] == "tool" || item["type"] == "function_call_output"
        end
      expect(outputs.map { |item| item["tool_call_id"] || item["call_id"] }).to eq(
        %w[call_1_0 call_1_1],
      )
      expect(outputs.to_json).to include(source, "truncated")
      expect(outputs.to_json.bytesize).to be < 5000
      expect(result).to include(reply: reply_text, total_tokens: 24)
      expect(result[:inner_thoughts].to_json).not_to include(passage)
      expect(DiscourseChatbot::Mcp::Event.last.details.to_json).not_to include(
        passage,
        post.raw,
        "include_archived",
      )
      expect(a_request(:post, SiteSetting.chatbot_system_one_url)).not_to have_been_made
      expect(a_request(:post, "https://api.openai.com/v1/decisions")).not_to have_been_made
    end

    it "forces the approved tool once on #{model_name} and requires relevant retained evidence" do
      SiteSetting.chatbot_open_ai_model_low_trust = model_name
      require_help
      serve_help
      model({ "mcp_help" => { query: "setup" } }, reply_text)
      expect(answer[:reply]).to eq(reply_text)
      choice = requests.first.fetch("tool_choice")
      expect(choice.fetch("function", choice)["name"]).to eq(help.local_name)
      expect(requests.last["tool_choice"]).to be_nil
      expect(names(requests.first)).to contain_exactly("calculate", "mcp_help")
    end
  end

  it "keeps a strict citation ending in balanced parentheses without repairing the answer" do
    require_help
    url = "#{source}_(advanced)"
    serve_help([{ excerpt: passage, href: url }])
    cited = "#{passage} #{url}"
    model({ "mcp_help" => { query: "install" } }, cited)

    expect(answer[:reply]).to eq(cited)
    expect(requests.size).to eq(2)
  end

  it "ignores the triggering bot mention when matching a short question to evidence" do
    SiteSetting.chatbot_bot_user = bot.username
    post.update!(raw: "@#{bot.username.upcase}, warranty?")
    require_help
    sentence = "The warranty lasts one year."
    serve_help([{ excerpt: sentence, href: source }])
    cited = "#{sentence} #{source}"
    model({ "mcp_help" => { query: "warranty" } }, cited)
    expect(answer[:reply]).to eq(cited)
  end

  it "declines a strict answer when both retained sources are cited against the wrong claims" do
    require_help
    other = "https://docs.example.org/offline"
    alternative = "Install the product offline with the archive."
    serve_help([{ excerpt: passage, href: source }, { excerpt: alternative, href: other }])
    tool = { "mcp_help" => { query: "install" } }
    model(tool, "#{passage} #{other}\n#{alternative} #{source}")
    expect(answer[:reply]).to eq(I18n.t("chatbot.mcp.empty"))

    quoted = "#{passage} #{source}\n#{alternative} #{other}"
    model(tool, quoted)
    expect(answer[:reply]).to eq(quoted)
  end

  it "separates missing evidence, irrelevant claims, ignored instructions and an outage" do
    require_help
    tool = { "mcp_help" => { query: "setup" } }
    serve_help([])
    model(tool)
    expect(answer[:reply]).to eq(I18n.t("chatbot.mcp.empty"))
    serve_help
    model(tool, "Install the product in an oven. #{source}")
    expect(answer[:reply]).to eq(I18n.t("chatbot.mcp.empty"))
    model("The model skipped the lookup.")
    expect(answer[:reply]).to eq(I18n.t("chatbot.mcp.unavailable"))
    stub_request(:post, first.endpoint).to_timeout
    model(tool)
    expect(answer[:reply]).to eq(I18n.t("chatbot.mcp.unavailable"))
  end

  it "rechecks permissions after selection and ignores unapproved calls" do
    support.add(member)
    model(
      { "mcp_help" => { query: "setup" }, "mcp_manuals" => { term: "how" }, "fetch" => {} },
      "No documentation.",
    ) do |index|
      if index == 1
        help.update!(enabled: false)
        support.remove(member)
      end
    end
    expect(answer[:reply]).to eq("No documentation.")
    expect(names(requests.first)).to contain_exactly("calculate", "mcp_help", "mcp_manuals")
    expect(names(requests.last)).to eq(["calculate"])
    expect(requests.last["messages"].count { |message| message["role"] == "tool" }).to eq(3)
    [first, second].each do |server|
      expect(a_request(:post, server.endpoint)).to have_been_made.twice
    end
  end

  it "preserves a category requirement after the member loses access while the reply is queued" do
    require_help
    access.remove(member)
    SiteSetting.chatbot_system_one_key = SecureRandom.hex
    SiteSetting.chatbot_decision_provider = "jev"
    DiscourseChatbot::DecisionClient.expects(:new).never
    DiscourseChatbot::Mcp::Connection.expects(:new).never
    model("Ungrounded answer")
    expect(answer[:reply]).to eq(I18n.t("chatbot.mcp.unavailable"))
    expect(requests).to be_empty
  end

  it "stops a previously approved lookup after its fixed arguments or shared cap change" do
    support.add(member)
    model({ "mcp_manuals" => { term: "product" } }, "No details.") do |index|
      if index == 1
        manuals.update!(fixed_arguments: manuals.fixed_arguments.merge("collections" => ["guides"]))
      end
    end
    answer
    expect(requests.last.to_json).to include("revoked")
    model({ "mcp_manuals" => { term: "product" } }, "No details.") do |index|
      SiteSetting.chatbot_mcp_candidate_limit = 1 if index == 3
    end
    answer
    expect(requests.last.to_json).to include("revoked")
    expect(names(requests.last)).to eq(%w[calculate mcp_help])
    expect(a_request(:post, second.endpoint)).to have_been_made.twice
  end

  it "withdraws a result when its audience changes during answer generation" do
    serve_help
    model({ "mcp_help" => { query: "setup" } }, reply_text) do |index|
      topic.update!(category: Fabricate(:category)) if index == 2
    end
    expect(answer[:reply]).to eq(I18n.t("chatbot.mcp.unavailable"))
    expect(DiscourseChatbot::Mcp::Event.last.details["failure"]).to eq("unavailable")
  end

  it "stops before sending revoked evidence to a comparison or review" do
    SiteSetting.chatbot_advanced_local_reasoning = "best_of_two"
    serve_help
    model({ "mcp_help" => { query: "setup" } }, reply_text, "Another answer", "A") do |index|
      help.update!(enabled: false) if index == 2
    end
    expect(answer[:reply]).to eq(I18n.t("chatbot.mcp.unavailable"))
    expect(requests.length).to eq(2)
  end

  it "declines a local answer when a strict lookup replaces the fulfilled requirement" do
    policy =
      DiscourseChatbot::Mcp::Policy.create!(
        category_id: area.id,
        local_name: "calculate",
        mode: "required",
      )
    model({ "calculate" => { input: "1+1" } }, "Two.") do |index|
      policy.update!(local_name: nil, binding: help, mode: "strict") if index == 2
    end

    expect(answer[:reply]).to eq(I18n.t("chatbot.mcp.unavailable"))
    expect(requests.first.dig("tool_choice", "function", "name")).to eq("calculate")
    expect(requests.size).to eq(2)
    expect(DiscourseChatbot::Mcp::Event.last.details["failure"]).to eq("unavailable")
  end

  it "rejects a direct answer if the question changes during generation" do
    model("Answer to the old question.") { post.update!(raw: "How do I remove the product?") }

    expect(answer[:reply]).to eq(I18n.t("chatbot.mcp.unavailable"))
  end

  it "keeps Responses reasoning references and valid call pairs without unrelated file or image output" do
    SiteSetting.chatbot_open_ai_model_low_trust = "gpt-6-sol"
    provider_items.concat(
      [
        { type: "reasoning", id: "rs_1", summary: [], encrypted_content: "binary reasoning" },
        { type: "image_generation_call", id: "img_1", result: "binary image" },
        {
          type: "message",
          role: "assistant",
          content: [{ type: "output_file", file_id: "file_1" }],
        },
      ],
    )
    serve_help
    model({ "mcp_help" => { query: "setup" } }, reply_text)
    expect(answer[:reply]).to eq(reply_text)
    input = requests.last.fetch("input")
    expect(input.last(3).pluck("type")).to eq(%w[reasoning function_call function_call_output])
    expect(input[-3]["id"]).to eq("rs_1")
    expect(input.last(2).pluck("call_id")).to eq(%w[call_1_0 call_1_0])
    expect(input.to_json).not_to include("binary image", "binary reasoning", "file_1")
  end

  it "does not trust a discarded section that shares a path with a retained source" do
    retained = "#{source}#setup"
    dropped = "#{source}#other"
    help.update!(max_results: 1)
    serve_help([{ excerpt: passage, href: retained }, { excerpt: "Other", href: dropped }])
    model({ "mcp_help" => { query: "setup" } }, dropped, retained)
    expect(answer[:reply]).to eq(retained)
    expect(requests.length).to eq(3)
  end

  it "keeps an offline optional service isolated and refuses model overrides of fixed filters" do
    support.add(member)
    stub_request(:post, first.endpoint).to_timeout
    model(
      {
        "mcp_help" => {
          query: "setup",
        },
        "mcp_manuals" => {
          term: "all",
          include_archived: true,
        },
      },
      "Local answer.",
    )
    expect(answer[:reply]).to eq("Local answer.")
    expect(requests.last.to_json).to include("invalid_arguments")
    expect(a_request(:post, second.endpoint)).to have_been_made.twice
  end

  it "uses no MCP tables or changed answer payloads when disabled or without configured servers" do
    first.destroy!
    second.destroy!
    model("Local answer.", "Local answer.")
    SiteSetting.chatbot_mcp_enabled = false
    sql = track_sql_queries { expect(answer[:total_tokens]).to eq(12) }
    expect(sql.grep(/chatbot_mcp/)).to be_empty
    SiteSetting.chatbot_mcp_enabled = true
    expect(answer[:total_tokens]).to eq(12)
    expect(requests.first).to eq(requests.last)
    expect(names(requests.first)).to eq(["calculate"])
  end

  it "protects the first lookup, ranks locally, and applies changed budgets on the next turn" do
    SiteSetting.chatbot_mcp_candidate_limit = 2
    help.update!(priority: -20)
    require_help("required")
    %w[other guide install].each do |name|
      bind_tool(help.tool, category_ids: [area.id], local_name: "mcp_#{name}", purpose: name)
    end
    serve_help([])
    model({ "mcp_help" => { query: "setup" } }, "No matches.")
    expect(answer[:reply]).to eq("No matches.")
    expect(names(requests.first)).to eq(%w[calculate mcp_help mcp_install])
    SiteSetting.chatbot_mcp_candidate_limit = 1
    model({ "mcp_help" => { query: "setup" } }, "No matches.")
    expect(answer[:reply]).to eq("No matches.")
    expect(names(requests.last)).to eq(%w[calculate mcp_help])
    SiteSetting.chatbot_mcp_definition_tokens = 64
    expect(answer[:reply]).to eq(I18n.t("chatbot.mcp.unavailable"))
    expect(requests.length).to eq(4)
  end

  it "honours a local first tool and rejects a conflict with forced local search" do
    policy =
      DiscourseChatbot::Mcp::Policy.create!(
        category_id: 0,
        local_name: "calculate",
        mode: "required",
      )
    model({ "calculate" => { input: "1+1" } }, "Two.")
    expect(answer[:reply]).to eq("Two.")
    expect(requests.first.dig("tool_choice", "function", "name")).to eq("calculate")
    local = require_help
    expect(DiscourseChatbot::Mcp::Policy.for(area.id)).to eq(local)
    expect(DiscourseChatbot::Mcp::Policy.for(nil)).to eq(policy)
    SiteSetting.chatbot_tool_choice_first_iteration = "force_local_forum_search"
    expect { local.save! }.to raise_error(DiscourseChatbot::Mcp::Error, "conflict")
    expect(answer[:reply]).to eq(I18n.t("chatbot.mcp.unavailable"))
    expect(requests.size).to eq(2)
  end

  it "uses a single-query prefetch for the last available iteration and never offers another tool" do
    SiteSetting.chatbot_chain_of_thought_max_iterations = 1
    require_help
    expect(answer[:reply]).to eq(I18n.t("chatbot.mcp.unavailable"))
    expect(a_request(:post, first.endpoint)).to have_been_made.twice
    help.update!(allow_prefetch: true)
    serve_help { |params| expect(params.fetch("arguments")).to eq("query" => post.raw) }
    model(reply_text)
    expect(answer[:reply]).to eq(reply_text)
    expect(requests.one?).to eq(true)
    expect(names(requests.first)).to be_empty
    expect(requests.first.fetch("messages").last["role"]).to eq("tool")
  end

  it "declines direct prefetch before sending indented Markdown quotes to a server" do
    SiteSetting.chatbot_chain_of_thought_max_iterations = 1
    require_help
    help.update!(allow_prefetch: true)
    serve_help
    model(reply_text)
    ["  ", "\t"].each do |indent|
      post.update!(raw: "How do I install the product?\n#{indent}> Earlier conversation")
      expect(answer[:reply]).to eq(I18n.t("chatbot.mcp.unavailable"))
    end

    expect(requests).to be_empty
    expect(
      a_request(:post, first.endpoint).with do |request|
        JSON.parse(request.body)["method"] == "tools/call"
      end,
    ).not_to have_been_made
  end

  it "refuses oversized base requests before an answering or tool call" do
    SiteSetting.chatbot_mcp_request_bytes = 1024
    expect { answer }.to raise_error(DiscourseChatbot::Bot::TokenBudgetError)
    expect(a_request(:post, first.endpoint)).to have_been_made.twice
  end

  it "uses only retained source fields and never replays retrieval during URL repair and comparison" do
    SiteSetting.chatbot_url_integrity_check = false
    SiteSetting.chatbot_advanced_local_reasoning = "best_of_two"
    help.update!(max_results: 1)
    incidental = "https://extra.example.org/docs"
    serve_help(
      [
        { excerpt: "#{passage} #{incidental}", href: source },
        { excerpt: "Dropped", href: "https://other.example.org" },
      ],
    )
    tool = { "mcp_help" => { query: "setup" } }
    model(tool, tool, "See #{incidental}", reply_text, "An alternative #{source}", "A")
    expect(answer[:reply]).to eq(reply_text)
    expect(requests.size).to eq(6)
    expect(requests.last(3).all? { |request| request["tools"].nil? }).to eq(true)
    expect(requests[3].to_json).to include("already_retrieved")
    expect(a_request(:post, first.endpoint)).to have_been_made.times(4)
    expect(DiscourseChatbot::Mcp::Event.last.details["cache_hits"]).to eq(1)
  end

  it "requests a correction for unsupported and unretained links after retrieval" do
    SiteSetting.chatbot_url_integrity_check = false
    serve_help
    [
      "See ftp://other.example.org/manual",
      "See HTTPS://other.example.org/manual",
      "[Manual](//other.example.org/manual)",
      "[Manual](file:///manual)",
    ].each do |link|
      model({ "mcp_help" => { query: "setup" } }, link, reply_text)
      expect(answer[:reply]).to eq(reply_text)
    end
  end

  it "keeps a bespoke extension callable and prevents a colliding remote binding" do
    extension =
      Class.new(DiscourseChatbot::Tool) do
        def name
          "reference"
        end

        def description
          "Read a public reference"
        end

        def parameters
          []
        end

        def required
          []
        end

        def process(args)
          super(args)
          { answer: Faraday.get("https://records.example.org/reference").body, token_usage: 5 }
        end
      end
    DiscourseChatbot::Tool.stubs(:descendants).returns([extension])
    expect { bind_tool(help.tool, local_name: "Reference") }.to raise_error(
      DiscourseChatbot::Mcp::Error,
      "name_collision",
    )
    stub_request(:get, "https://records.example.org/reference").to_return(body: "Example reference")
    serve_help
    model({ "reference" => {}, "mcp_help" => { query: "setup" } }, reply_text)
    expect(answer).to include(reply: reply_text, total_tokens: 29)
    expect(names(requests.first)).to contain_exactly("reference", "mcp_help", "calculate")
    expect(requests.last.to_json).to include("Example reference")
  ensure
    extension&.define_singleton_method(:available?) { |_opts| false }
  end

  it "stops the turn without another model request after the destination moves" do
    model({ "mcp_help" => { query: "how" } }) do |count|
      topic.update!(category: Fabricate(:category)) if count == 1
    end
    expect(answer[:reply]).to eq(I18n.t("chatbot.mcp.unavailable"))
    expect(requests.size).to eq(1)
    expect(DiscourseChatbot::Mcp::Event.last.details.dig("calls", 0, "failure")).to eq("revoked")
    expect(a_request(:post, first.endpoint)).to have_been_made.twice
  end

  it "rejects a deleted server's tool and removes its definition from the next request" do
    model({ "mcp_help" => { query: "how" } }, "Unavailable.") do |count|
      first.destroy! if count == 1
    end
    expect(answer[:reply]).to eq("Unavailable.")
    expect(requests.last.to_json).to include("revoked")
    expect(names(requests.last)).to eq(["calculate"])
    expect(a_request(:post, first.endpoint)).to have_been_made.twice
  end

  context "with both decision keys stored" do
    let(:jev) { SiteSetting.chatbot_system_one_url }
    let(:openai) { "https://api.openai.com/v1/decisions" }

    before do
      SiteSetting.chatbot_system_one_key = SecureRandom.hex
      SiteSetting.chatbot_openai_decisions_key = SecureRandom.hex
    end

    def stub_decisions(provider, url, captures)
      stub_request(:post, url).to_return do |request|
        state = DiscourseChatbot::DecisionFixture.state(JSON.parse(request.body))
        captures << state
        labels =
          if state.key?("question")
            { forum_scope: "in_scope" }
          else
            state.fetch("tools").each_index.to_h { |index| ["tool_#{index}", "irrelevant"] }
          end
        { body: DiscourseChatbot::DecisionFixture.reply(provider, labels).to_json }
      end
    end

    %w[gpt-4.1-mini gpt-6-sol].each do |model_name|
      it "enforces strict results and local caps on #{model_name} with no selector payload or charges when Off" do
        SiteSetting.chatbot_open_ai_model_low_trust = model_name
        SiteSetting.chatbot_mcp_candidate_limit = 2
        SiteSetting.chatbot_system_one_tool_selection_mode = "restrict_calls"
        DiscourseChatbot::DecisionClient.expects(:new).never
        DiscourseChatbot::SystemOneClient.any_instance.expects(:evaluate).never
        DiscourseChatbot::OpenaiDecisionsClient.any_instance.expects(:evaluate).never
        DiscourseChatbot::ToolSelector.expects(:new).never
        12.times { |i| bind_tool(help.tool, local_name: "optional_#{i}", category_ids: [area.id]) }
        require_help
        serve_help([])
        model({ "mcp_help" => { query: "setup" } })
        expect(answer).to include(reply: I18n.t("chatbot.mcp.empty"), total_tokens: 12)
        expect(names(requests.first)).to contain_exactly("calculate", "mcp_help", "optional_0")
        expect(DiscourseChatbot::Mcp::Event.last.details).not_to have_key("decision")
        expect(WebMock).not_to have_requested(:post, jev)
        expect(WebMock).not_to have_requested(:post, openai)
      end
    end

    it "switches the provider on a single conversation and preserves required lookups and independent accounting" do
      jev_payloads = []
      openai_payloads = []
      stub_decisions("jev", jev, jev_payloads)
      stub_decisions("openai_decisions", openai, openai_payloads)
      require_help
      serve_help
      support.add(member)
      SiteSetting.chatbot_open_ai_model_low_trust = "gpt-6-sol"
      %w[none jev openai_decisions none].each do |provider|
        SiteSetting.chatbot_decision_provider = provider
        model({ "mcp_help" => { query: "setup" } }, reply_text)
        result = answer
        expect(result).to include(reply: reply_text, total_tokens: 24)
        expect(requests[-2].dig("tool_choice", "name")).to eq("mcp_help")
        expect(requests[-2]["model"]).to eq("gpt-6-sol")
        details = DiscourseChatbot::Mcp::Event.last.details
        if provider == "none"
          expect(names(requests[-2])).to contain_exactly("calculate", "mcp_manuals", "mcp_help")
          expect(details).not_to have_key("decision")
        else
          expect(names(requests[-2])).to eq(["mcp_help"])
          expect(details.dig("decision", "provider")).to eq(provider)
          expect(details.dig("decision", "usage", "input_tokens")).to eq(96)
          expect(details.dig("decision", "request_count")).to eq(1)
        end
      end
      expect(jev_payloads.size).to eq(1)
      expect(openai_payloads).to eq(jev_payloads)
      expect(jev_payloads.first["query"]).to eq(post.raw)
      remote = jev_payloads.first["tools"].select { |entry| entry["name"].start_with?("mcp_") }
      expect(remote.pluck("name")).to eq(%w[mcp_help mcp_manuals])
      expect(remote.to_json).not_to include(
        "parameters",
        "include_archived",
        "collections",
        "endpoint",
      )
      expect(SiteSetting.chatbot_system_one_key).to be_present
      expect(SiteSetting.chatbot_openai_decisions_key).to be_present
    end

    %w[jev openai_decisions].each do |provider|
      it "runs either, both or neither #{provider} check with MCP disabled" do
        url = provider == "jev" ? jev : openai
        SiteSetting.chatbot_decision_provider = provider
        SiteSetting.chatbot_mcp_enabled = false
        SiteSetting.chatbot_blocked_question_examples = "[]"
        [true, false].product([true, false])
          .each do |scope, filter|
            captures = []
            stub_decisions(provider, url, captures)
            SiteSetting.chatbot_system_one_tool_selection_enabled = filter
            SiteSetting.chatbot_blocked_questions_enabled = scope
            DiscourseChatbot::BlockedQuestionMatcher.new.evaluate(post.raw, submission: post)
            model("Local answer.")
            expect(answer[:reply]).to eq("Local answer.")
            expect(names(requests.last)).to eq(filter ? [] : ["calculate"])
            expect(captures.count { |state| state.key?("tools") }).to eq(filter ? 1 : 0)
            expect(captures.count { |state| state.key?("question") }).to eq(scope ? 1 : 0)
          end
      end

      it "limits selector state before #{provider} and prevents restricted names from executing" do
        url = provider == "jev" ? jev : openai
        captures = []
        stub_decisions(provider, url, captures)
        support.add(member)
        SiteSetting.chatbot_decision_provider = provider
        SiteSetting.chatbot_open_ai_model_low_trust = "gpt-6-sol"
        SiteSetting.chatbot_system_one_tool_selection_mode = "restrict_calls"
        SiteSetting.chatbot_mcp_selector_characters = 128
        %w[other_lookup second_lookup].each do |name|
          bind_tool(help.tool, local_name: name, category_ids: [area.id], purpose: "Retrieve " * 18)
        end
        model(
          { "mcp_help" => { query: "setup" }, "mcp_manuals" => { term: "setup" } },
          "Local answer.",
        )
        expect(answer[:reply]).to eq("Local answer.")
        expect(captures.size).to eq(1)
        sent = captures.first.fetch("tools")
        expect(sent.reject { |tool| tool["name"] == "calculate" }.to_json.length).to be <= 128
        expect(names(requests.first)).to eq(sent.pluck("name"))
        expect(requests.first["tool_choice"]).to eq("none")
        [first, second].each do |server|
          expect(a_request(:post, server.endpoint)).to have_been_made.twice
        end
        expect(
          DiscourseChatbot::Mcp::Event.last.details.dig("excluded", "selector_limit"),
        ).to be_positive
      end
    end

    it "retains only bounded candidates after selector failure, with the required tool first" do
      SiteSetting.chatbot_decision_provider = "openai_decisions"
      SiteSetting.chatbot_mcp_candidate_limit = 1
      SiteSetting.chatbot_system_one_tool_selection_mode = "restrict_calls"
      SiteSetting.chatbot_open_ai_model_low_trust = "gpt-6-sol"
      support.add(member)
      help.update!(priority: -10)
      require_help
      serve_help
      request = stub_request(:post, openai).to_return(status: 503)
      model({ "mcp_help" => { query: "setup" } }, reply_text)
      expect(answer[:reply]).to eq(reply_text)
      expect(request).to have_been_requested.once
      expect(names(requests.first)).to contain_exactly("calculate", "mcp_help")
      expect(requests.first.dig("tool_choice", "name")).to eq("mcp_help")
      expect(DiscourseChatbot::Mcp::Event.last.details.dig("decision", "reason")).to eq(
        "unavailable",
      )
    end
  end
end
