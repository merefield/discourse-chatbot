# frozen_string_literal: true

module DiscourseChatbot
  module Mcp
    class BenchmarkReport
      attr_reader :timings, :rows, :environment

      def initialize(seed)
        @timings = []
        @rows = []
        @environment = {
          seed: seed,
          command: "RAILS_ENV=test LOAD_PLUGINS=1 bin/rails chatbot:mcp:benchmark",
          estimator: "ceil(ASCII bytes / 2) plus non-ASCII bytes, including JSON wrappers",
          mode: "offline fixtures only",
        }
      end

      def environment!
        plugin = Discourse.plugins_by_name.fetch(PLUGIN_NAME)
        budgets =
          %w[
            candidate_limit
            definition_tokens
            selector_characters
            result_tokens
            result_count
            evidence_tokens
            calls
            seconds
            context_window
            reserve_tokens
            request_bytes
            response_bytes
            pages
            catalogue_tools
            catalogue_bytes
          ].to_h { |name| [name, SiteSetting.public_send("chatbot_mcp_#{name}")] }
        @environment.merge!(
          revision: plugin.commit_hash,
          plugin: plugin.metadata.version,
          core: Discourse.git_version,
          discourse: Discourse::VERSION::STRING,
          ruby: RUBY_DESCRIPTION,
          rails: Rails.version,
          mcp: Gem.loaded_specs["mcp"]&.version&.to_s,
          budgets:
            budgets.merge(
              decision_request_bytes: SiteSetting.chatbot_decision_request_bytes,
              reasoning_output_tokens: SiteSetting.chatbot_open_ai_max_reasoning_output_tokens,
            ),
        )
      end

      def write
        path = File.expand_path("../../tmp/mcp", __dir__)
        FileUtils.mkdir_p(path)
        File.write(
          File.join(path, "benchmark.json"),
          JSON.pretty_generate(environment: environment, timings: timings, rows: rows),
        )
        File.write(File.join(path, "benchmark.md"), markdown)
        puts "#{rows.size} offline cases passed. Reports in #{path}"
      end

      def markdown
        text = [
          "# Offline Chatbot MCP measurements",
          "",
          "`#{environment[:command]}`",
          "",
          "Revision `#{environment[:revision]}` on Discourse #{environment[:discourse]} `#{environment[:core]}`",
          "",
          "#{environment[:ruby]} · Rails #{environment[:rails]} · MCP #{environment[:mcp]} · Seed #{environment[:seed]}",
          "",
          "Token estimates use #{environment[:estimator]}. Fixture usage is synthetic. No model or network latency is measured.",
          "",
          "Budgets in effect `#{environment[:budgets].to_json}`",
          "",
          "## Timing in milliseconds",
          "",
          "One warm-up precedes each timing. Cold discovery includes negotiation, pages, parsing and fingerprinting. Warm construction loads approved records, checks access, ranks and builds tools. Formatting uses one decoded result.",
          "",
          "| Stage | Servers | Tools each | Approval | Result bytes | Samples | Median | p95 |",
          "|---|---:|---:|---|---:|---:|---:|---:|",
        ]
        timings.each do |row|
          text << line(
            row.values_at(
              :stage,
              :servers,
              :tools_per_server,
              :approval,
              :synthetic_bytes,
              :n,
              :median_ms,
              :p95_ms,
            ),
          )
        end
        text.concat(
          [
            "",
            "## Serialised turns",
            "",
            "Definition estimates exclude the existing local function. Prompt estimates include it. Full fields and projected use the same approved aliases and purposes before and after pinning filters and hiding unused inputs. Each batch repeats one lookup with a new call ID and checks the paired status. Savings compare bytes of results and estimated definition tokens. The JSON report includes the full breakdown.",
            "",
            "| Servers | Tools each | Approval | API | Selector | Mode | Input bytes per result | Naïve | Full fields | Projected | Bounded | Callable | Sent | Definition saving % | Selector calls | Selector bytes | Raw bytes | Kept bytes | Result saving % | Peak tokens | Total tokens | Sources |",
            "|---:|---:|---|---|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|",
          ],
        )
        rows.each do |row|
          provider = row[:provider] + (row[:outage] ? " fallback" : "")
          text << line(
            [
              *row.values_at(:servers, :tools_per_server, :approval, :api),
              provider,
              *row.values_at(
                :mode,
                :synthetic_bytes,
                :naive_tokens,
                :unprojected_eligible_tokens,
                :eligible_tokens,
                :locally_bounded_tokens,
                :filtered_tokens,
                :definition_tokens,
                :definition_saved_pct,
                :selector_calls,
                :selector_bytes,
                :raw_bytes,
                :retained_bytes,
                :result_saved_pct,
                :peak_tokens,
                :total_input_tokens,
                :citations,
              ),
            ],
          )
        end
        text.join("\n") + "\n"
      end

      private

      def line(fields)
        "| #{fields.map { |field| field || "–" }.join(" | ")} |"
      end
    end
  end
end
