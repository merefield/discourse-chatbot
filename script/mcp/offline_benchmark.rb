# frozen_string_literal: true

require "webmock"
require_relative "../decisions/fixture"
require_relative "answer_stub"
require_relative "test_site"
require_relative "synthetic_servers"
require_relative "benchmark_report"

module DiscourseChatbot
  module Mcp
    class OfflineBenchmark
      SEED = 31_122_026
      SCALES = [1, 3].product([1, 10, 100, 500]).freeze
      SIZES = [128, 64.kilobytes, 1.megabyte].freeze
      MODES = [
        %w[chat remove_definitions],
        %w[responses remove_definitions],
        %w[responses restrict_calls],
      ].freeze
      PROVIDERS = %w[jev openai_decisions].freeze
      LOCAL = ["calculate"].freeze

      def initialize(samples: 30, scales: SCALES, sizes: SIZES)
        @samples = samples
        @scales = scales
        @sizes = sizes
        @checks = {}
        @report = BenchmarkReport.new(SEED)
      end

      def run
        TestSite.open do |site|
          @site = site
          SiteSetting.chatbot_quota_basis = "queries"
          SiteSetting.chatbot_open_ai_max_reasoning_output_tokens = 4096
          @site.question = SyntheticServers::QUERY
          @client = AnswerStub.new([], allowed: LOCAL)
          @quota =
            UserCustomField.create!(
              user_id: site.opts.fetch(:user_id),
              name: DiscourseChatbot::CHATBOT_REMAINING_QUOTA_QUERIES_CUSTOM_FIELD,
              value: "10000",
            )
          @report.environment!
          install_decisions
          # Exercise every scale without either key before any optional classification.
          @scales.each { |count, size| scale(count, size, baseline: true) }
          SiteSetting.chatbot_system_one_key = SecureRandom.hex
          SiteSetting.chatbot_openai_decisions_key = SecureRandom.hex
          @scales.each { |count, size| scale(count, size, baseline: false) }
          SiteSetting.chatbot_decision_provider = "none"
        end
        @report
      end

      private

      def scale(count, size, baseline:)
        ActiveRecord::Base.transaction(requires_new: true) do
          @scale = { servers: count, tools_per_server: size }
          @peers = SyntheticServers.new(@site, count, size, SEED)
          if baseline
            @report.timings << @scale.merge(stage: "cold_discovery", **measure { @peers.discover })
          end
          @peers.publish
          @scale[:discovery_bytes] = @peers.servers.sum(&:last_bytes)
          @scale[:protocols] = @peers.servers.map(&:protocol_version)
          @full = naive_costs
          @warm_start = @peers.lists
          cases = { "zero" => 0 }
          cases["two"] = 2 if count * size >= 2
          cases["all"] = count * size
          cases.each do |approval, n|
            @peers.approve(n)
            @case = @scale.merge(approval: approval, approved: n)
            local = Bot.new(@site.opts, true, answer_client: @client).callable_tool_names - LOCAL
            @eligible = costs(@peers.approved.keys)
            @unprojected =
              serialized_costs(
                @peers.approved.values.map do |binding|
                  {
                    "name" => binding.local_name,
                    "description" => binding.purpose,
                    "parameters" => binding.tool.input_schema,
                  }
                end,
              )
            @bounded = costs(local)
            if baseline
              @report.timings << @case.merge(
                stage: "warm_construction",
                **measure { Bot.new(@site.opts, true, answer_client: @client) },
              )
              time_results if n.positive? && !@formatted
            end
            exercise(local, baseline: baseline)
          end
          raise "Unexpected warm discovery" unless @peers.lists == @warm_start
          raise ActiveRecord::Rollback
        end
      end

      def exercise(local, baseline:)
        providers = baseline ? ["none"] : PROVIDERS
        providers.each do |provider|
          SiteSetting.chatbot_decision_provider = provider
          MODES.each do |api, mode|
            next if baseline && mode == "restrict_calls"
            SiteSetting.chatbot_open_ai_model_low_trust =
              api == "responses" ? "gpt-6-sol" : "gpt-4.1-mini"
            SiteSetting.chatbot_system_one_tool_selection_mode = mode
            (baseline ? [false] : [false, true]).each do |outage|
              @outage = outage
              @profile = { provider: provider, api: api, mode: mode, outage: outage }
              @sizes.each { |bytes| turn(local, bytes) }
            end
          end
        end
      end

      def measure(&operation)
        operation.call
        durations =
          Array
            .new(@samples) do
              start = Mcp.now
              operation.call
              (Mcp.now - start) * 1000
            end
            .sort
        middle = (durations[(@samples - 1) / 2] + durations[@samples / 2]) / 2
        {
          n: @samples,
          median_ms: middle.round(3),
          p95_ms: durations[(@samples * 0.95).ceil - 1].round(3),
        }
      end

      def time_results
        binding = @peers.expected.first
        @sizes.each do |bytes|
          result = @peers.result(binding.tool.server_id, bytes)
          timing =
            measure do
              Formatter.new(
                binding,
                tokens: SiteSetting.chatbot_mcp_result_tokens,
                strict: true,
              ).format(result)
            end
          @report.timings << { stage: "format", synthetic_bytes: bytes, **timing }
        end
        @formatted = true
      end

      def install_decisions
        @decisions = []
        endpoints = {
          "jev" => SiteSetting.chatbot_system_one_url,
          "openai_decisions" => OpenaiDecisionsClient::ENDPOINT,
        }
        endpoints.each do |provider, url|
          WebMock
            .stub_request(:post, url)
            .to_return do |request|
              raise "Unexpected provider" unless provider == @profile[:provider]
              body = JSON.parse(request.body)
              state = DecisionFixture.state(body)
              names = state.fetch("tools").pluck("name")
              @decisions << { body: request.body, names: names }
              if @outage
                { status: 503 }
              else
                choices =
                  names.each_with_index.to_h do |name, index|
                    # A negative judgment cannot remove the compulsory lookup.
                    choice =
                      (
                        if (LOCAL + [SyntheticServers::SECOND]).include?(name)
                          "relevant"
                        else
                          "irrelevant"
                        end
                      )
                    ["tool_#{index}", choice]
                  end
                { body: DecisionFixture.reply(provider, choices).to_json }
              end
            end
        end
      end

      def naive_costs
        definitions =
          @peers.catalogues.values.flat_map.with_index do |entries, index|
            entries.map do |tool|
              {
                "name" => "s#{index}_#{tool["name"]}",
                "description" => tool["description"],
                "parameters" => tool["inputSchema"],
              }
            end
          end
        serialized_costs(definitions)
      end

      def costs(names)
        projections = {}
        definitions =
          names.map do |name|
            binding = @peers.approved.fetch(name)
            projection = projections[binding.exposed_inputs] ||= binding.definition
            projection.merge("name" => name)
          end
        serialized_costs(definitions)
      end

      def serialized_costs(definitions)
        return { "chat" => 0, "responses" => 0 } if definitions.empty?
        {
          "chat" => Budget.tokens(definitions.map { |item| { type: "function", function: item } }),
          "responses" =>
            Budget.tokens(definitions.map { |item| item.merge(type: "function", strict: false) }),
        }
      end

      def turn(local, bytes)
        @peers.prepare(bytes)
        required = @peers.expected.map(&:local_name)
        source = @peers.top_source(@peers.servers.first)
        final = required.empty? ? "No lookup" : "#{SyntheticServers::PASSAGE} #{source}"
        client = AnswerStub.new(@peers.batch, allowed: LOCAL + local, answer: final)
        before = @quota.reload.value.to_i
        result = @site.ask(SyntheticServers::QUERY, client, account: true)
        unless @quota.reload.value.to_i == before - 1 && result[:total_tokens].zero?
          raise "Unexpected quota or usage"
        end
        raise "Answer was refused" unless result[:reply] == final
        raise "Unexpected list call" unless @peers.lists == @warm_start
        active = @profile[:provider] != "none"
        filtered = active && !@outage
        expected = filtered ? required : local
        names = @site.bot.callable_tool_names - LOCAL
        raise "Unexpected dispatch map" unless names.sort == expected.sort
        raise "Candidate cap" if local.size > SiteSetting.chatbot_mcp_candidate_limit
        if required.any?
          first = client.choices.first
          unless (first[:name] || first.dig(:function, :name)) == SyntheticServers::REQUIRED
            raise "Missing first lookup"
          end
        end
        definitions =
          client.definitions.reject do |tool|
            LOCAL.include?(tool[:name] || tool.dig(:function, "name"))
          end
        sent = definitions.map { |tool| tool[:name] || tool.dig(:function, "name") }
        offered = @profile[:mode] == "restrict_calls" ? local : expected
        raise "Unexpected definitions" unless sent.sort == offered.sort
        tokens = definitions.empty? ? 0 : Budget.tokens(definitions)
        raise "Definition cap" if tokens > SiteSetting.chatbot_mcp_definition_tokens
        if (active && @decisions.size != 1) || (!active && @decisions.any?)
          raise "Unexpected decision call"
        end
        decision = @decisions.shift
        raise "Selector saw unapproved names" if active && decision[:names] != LOCAL + local
        selection = result[:inner_thoughts].find { |record| record[:type] == "tool_selection" }
        raise "Unexpected decision state" unless active == !!selection
        if selection && selection[:request_bytes] != decision[:body].bytesize
          raise "Selector wire size mismatch"
        end
        if @case[:approval] == "two" && [10, 500].include?(@case[:tools_per_server])
          key = [@profile, @case[:servers], bytes]
          signature = Digest::SHA256.hexdigest(JSON.generate([definitions, decision&.fetch(:body)]))
          @checks[key] ||= signature
          raise "Unapproved tools changed a request" unless @checks[key] == signature
        end
        details = required.empty? ? {} : Event.where(action: "turn").last.details
        result_stats = check_results(client, details)
        usage = selection&.dig(:usage) || {}
        api = @profile.fetch(:api)
        naive_prompt =
          client.estimates.last + @full[api] - tokens + result_stats[:raw_tokens] -
            result_stats[:retained_tokens]
        @report.rows << @case.merge(
          @profile,
          result_stats,
          synthetic_bytes: bytes,
          naive_tokens: @full[api],
          unprojected_eligible_tokens: @unprojected[api],
          eligible_tokens: @eligible[api],
          locally_bounded_tokens: @bounded[api],
          locally_bounded_count: local.size,
          filtered_count: expected.size,
          filtered_tokens: costs(expected)[api],
          sent_count: sent.size,
          definition_tokens: tokens,
          definition_saved_pct: saved(@full[api], tokens),
          selector_calls: decision ? 1 : 0,
          selector_bytes: decision ? decision[:body].bytesize : 0,
          selector_tokens: usage.fetch("input_tokens", 0) + usage.fetch("output_tokens", 0),
          selector_estimate: decision ? Budget.tokens(decision[:body]) : 0,
          request_bytes: client.sizes,
          request_tokens: client.estimates,
          peak_tokens: client.estimates.max,
          total_input_tokens: client.estimates.sum,
          warm_rediscoveries: @peers.lists - @warm_start,
          unexpected_charges: 0,
          naive_followup_estimate: naive_prompt,
          unapproved_definitions: 0,
          unapproved_calls: 0,
          required_available: required.empty? ? nil : names.include?(SyntheticServers::REQUIRED),
          tool_recall: required.empty? ? nil : (names & required).size.to_f / required.size,
        )
      end

      def check_results(client, details)
        sources = []
        retained = client.outputs.pluck(:content)
        retained.each do |output|
          raise "Result cap" if Budget.tokens(output) > SiteSetting.chatbot_mcp_result_tokens
          rows = JSON.parse(output).fetch("passages", [])
          raise "Row cap" if rows.size > SiteSetting.chatbot_mcp_result_count
          sources.concat(rows.pluck("url"))
        end
        expected_calls =
          @peers.expected.map do |binding|
            server = @peers.servers.find { |item| item.id == binding.tool.server_id }
            source = @peers.top_source(server)
            unless sources.include?(source) && @site.bot.response_urls_valid?(source)
              raise "Top source lost"
            end
            if @site.bot.response_urls_valid?(@peers.top_source(server, 5))
              raise "Dropped source trusted"
            end
            server.name
          end
        raise "Unexpected call or retry" unless @peers.calls == expected_calls.tally
        raise "Remote call cap" if @peers.calls.values.sum > SiteSetting.chatbot_mcp_calls
        evidence = retained.sum { |item| Budget.tokens(item) }
        raise "Evidence cap" if evidence > SiteSetting.chatbot_mcp_evidence_tokens
        raw = @peers.raw_results.sum(&:bytesize)
        size = retained.sum(&:bytesize)
        raise "Oversized evidence retained" if raw >= 64.kilobytes && size >= raw
        if retained.any?
          raise "Duplicate call was replayed" unless details["cache_hits"] == 1
          raise "Inconsistent evidence" unless details["evidence_tokens"] == evidence
          raise "Peak occupancy mismatch" unless details["peak_input"] == client.estimates.max
        end
        {
          raw_bytes: raw,
          raw_tokens: @peers.raw_results.sum { |item| Budget.tokens(item) },
          retained_bytes: size,
          retained_tokens: evidence,
          result_saved_pct: saved(raw, size),
          calls_per_server: @peers.calls,
          cache_hits: details.fetch("cache_hits", 0),
          citations: sources.uniq.size,
          call_outputs: retained.size,
          dropped: details.fetch("calls", []).sum { |call| call.fetch("dropped", 0) },
        }
      end

      def saved(before, after)
        (100 * (1 - after.to_f / before)).round(2) if before.positive?
      end
    end
  end
end
