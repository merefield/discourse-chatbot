# frozen_string_literal: true

module ::DiscourseChatbot
  class Bot
    ResponsesApiError = LlmClient::ResponsesApiError

    class NonRetryableError < StandardError
    end

    class TokenBudgetError < NonRetryableError
    end

    class ChainLimitError < NonRetryableError
    end

    attr_reader :cache_write_tokens, :cached_tokens, :client, :model_name, :total_tokens

    BUILT_IN_TOOL_CLASSES = %w[
      DiscourseChatbot::Tools::StockData
      DiscourseChatbot::Tools::ForumSearch
      DiscourseChatbot::Tools::Paint
      DiscourseChatbot::Tools::PaintEdit
      DiscourseChatbot::Tools::Vision
      DiscourseChatbot::Tools::Wikipedia
      DiscourseChatbot::Tools::WebSearch
      DiscourseChatbot::Tools::WebCrawler
      DiscourseChatbot::Tools::News
      DiscourseChatbot::Tools::UserInformation
      DiscourseChatbot::Tools::EscalateToStaff
      DiscourseChatbot::Tools::Calculator
      DiscourseChatbot::Tools::FunctionPlot
      DiscourseChatbot::Tools::RemainingQuota
    ]

    NOT_FORCED = "not_forced"
    FORCE_A_TOOL_VALUES = %w[force_a_tool force_a_function].freeze
    FORCE_LOCAL_SEARCH_TOOL = "force_local_forum_search"
    SIMPLE_LOCAL_REASONING = "simple"
    VERIFY_AND_REVISE = "verify_and_revise"
    BEST_OF_TWO = "best_of_two"
    UNCERTAINTY_GUIDED = "uncertainty_guided"
    REVIEW_TOKEN_LIMIT = 96
    JUDGE_TOKEN_LIMIT = 8

    def initialize(opts = nil, tools = true, answer_client: nil, **options)
      opts = (opts || {}).merge(options)
      @llm_client = LlmClient.new(opts)
      @client = answer_client || @llm_client.client
      @model_name = @llm_client.model_name
      @total_tokens = 0
      @chain_tokens = 0
      @tool_quota_tokens = 0
      @cached_tokens = 0
      @cache_write_tokens = 0
      @usage_totals = Hash.new(0)
      @reported_usage_fields = {}
      @enabled_tool_names = configured_tool_names(opts[:trust_level])
      if tools
        merge_tools(opts)
      else
        @tool_definitions = []
        @tools = nil
        @tool_mapping = {}
        @chat_history = []
      end
    end

    def tool_enabled?(tool_name)
      return @tool_mapping.key?(tool_name) if @mcp&.remote?(tool_name)
      if @tool_selection_applied
        if tool_name == "user_information"
          return @tool_mapping.values.any? { |tool| tool.is_a?(Tools::UserInformation) }
        end
        return @tool_mapping.key?(tool_name)
      end
      @enabled_tool_names.include?(tool_name)
    end

    def callable_tool_names
      @tool_mapping.keys
    end

    def remote_lookup_attempted?
      @mcp && @mcp.execution.calls.any?
    end

    def inner_thoughts
      entries = Array(@initial_inner_thoughts) + Array(@inner_thoughts)
      return entries unless @mcp
      entries.reject do |entry|
        entry[:tool_calls] || entry[:role] == "tool" ||
          %w[reasoning_summary advanced_local_reasoning_review].include?(entry[:type])
      end
    end

    def usage_statistics
      return if @reported_usage_fields.empty?

      statistics = { type: "usage_statistics", model: @model_name }
      statistics[:input_tokens] = @usage_totals[:input_tokens] if usage_field_reported?(
        :input_tokens,
      )
      if usage_field_reported?(:cached_input_tokens)
        statistics[:cached_input_tokens] = @usage_totals[:cached_input_tokens]
        if @usage_totals[:input_tokens].positive?
          statistics[:cached_input_percentage] = (
            @usage_totals[:cached_input_tokens].to_f / @usage_totals[:input_tokens] * 100
          ).round(1)
        end
      end
      if usage_field_reported?(:cache_write_tokens)
        statistics[:cache_write_tokens] = @usage_totals[:cache_write_tokens]
      end
      statistics[:output_tokens] = @usage_totals[:output_tokens] if usage_field_reported?(
        :output_tokens,
      )
      if usage_field_reported?(:reasoning_tokens)
        statistics[:reasoning_tokens] = @usage_totals[:reasoning_tokens]
      end
      statistics[:total_tokens] = @usage_totals[:total_tokens] if usage_field_reported?(
        :total_tokens,
      )
      if @tool_quota_tokens.positive?
        statistics[:tool_quota_tokens] = @tool_quota_tokens
        statistics[:quota_tokens] = @total_tokens
        statistics[:chain_tokens] = @chain_tokens
      end
      statistics
    end

    def ask(opts)
      content =
        if opts[:type] == POST
          Post::PostPromptUtils.create_prompt(opts)
        else
          Message::MessagePromptUtils.create_prompt(opts)
        end

      get_response(content, opts)
    ensure
      QuotaManager.new.consume(opts[:user_id], total_tokens)
    end

    def reasoning_model?
      @llm_client.reasoning_model?
    end

    def responses_parameters(messages, include_reasoning_summary: false)
      @llm_client.responses_parameters(
        messages,
        include_reasoning_summary: include_reasoning_summary,
      )
    end

    def chat_completions_parameters(messages)
      @llm_client.chat_completions_parameters(messages)
    end

    def chat_completions_generation_parameters
      @llm_client.chat_completions_generation_parameters
    end

    def responses_tools
      projected = @mcp ? @mcp.candidates.selected.map(&:local_name) : []
      @llm_client.responses_tools(@tool_definitions, non_strict: projected)
    end

    def normalize_responses_response(response)
      @llm_client.normalize_responses_response(response)
    end

    def responses_text(response)
      @llm_client.responses_text(response)
    end

    def completion_token_limit_parameters
      @llm_client.completion_token_limit_parameters
    end

    def ensure_chain_token_budget!
      chain_tokens = SiteSetting.chatbot_open_ai_max_chain_tokens
      return if !chain_tokens.positive? || @chain_tokens < chain_tokens

      raise TokenBudgetError,
            "OpenAI response exceeded the configured chatbot_open_ai_max_chain_tokens budget"
    end

    def get_response(prompt, opts)
      @initial_inner_thoughts = Array(opts[:initial_inner_thoughts]).deep_dup
      @inner_thoughts = []
      if !@mcp&.failure && SiteSetting.chatbot_system_one_tool_selection_enabled &&
           DecisionClient.configured?
        select_tools(prompt, opts)
      end

      private_discussion = opts[:private] || false
      system_message = {
        role: "developer",
        content: I18n.t("chatbot.prompt.system.rag.#{private_discussion ? "private" : "open"}"),
      }
      system_message[:prompt_cache_breakpoint] = true if @llm_client.explicit_prompt_caching?
      prompt.unshift(system_message)

      dynamic_system_message_parts = []
      dynamic_system_message_parts << @mcp.instruction if @mcp&.instruction
      if !tool_enabled?("calculate")
        dynamic_system_message_parts << I18n.t(
          "chatbot.prompt.system.rag.current_date",
          current_date: Date.current.iso8601,
        )
      end
      if private_discussion && (system_message_suffix = get_system_message_suffix(opts)).present?
        dynamic_system_message_parts << system_message_suffix
      end
      if dynamic_system_message_parts.present?
        prompt.insert(1, { role: "developer", content: dynamic_system_message_parts.join("  ") })
      end

      @responses_context = []
      @posts_ids_found = []
      @topic_ids_found = []
      @non_post_urls_found = []
      @trusted_url_provenance_collected = false

      @chat_history += prompt

      begin
        res = generate_response(opts)
        @mcp&.revalidate!
      rescue Mcp::Error => error
        raise unless @mcp && error.code == "revoked"
        res = mcp_refusal
      end

      {
        reply: res["choices"][0]["message"]["content"],
        inner_thoughts: inner_thoughts,
        usage_statistics: usage_statistics,
        total_tokens: @total_tokens,
        cached_tokens: @cached_tokens,
        cache_write_tokens: @cache_write_tokens,
      }
    ensure
      @mcp&.finish(usage_statistics, @tool_mapping.keys, @decision_audit)
    end

    def select_tools(prompt, opts)
      selection =
        ToolSelector.new.evaluate(
          tools: @tool_mapping,
          definitions: @tool_definitions,
          prompt: prompt,
          opts: @mcp ? opts.merge(required_tool: @mcp.required_name) : opts,
        )
      retained = selection.fetch(:retained_tool_names)
      @tool_mapping = @tool_mapping.slice(*retained)
      audit = selection.fetch(:audit)
      excluded = Array(audit[:budget_excluded])
      if @mcp
        excluded.each { |name| @mcp.candidates.reasons[name] = "selector_limit" }
        audit[:removed_tools].each do |name|
          @mcp.candidates.reasons[name] = "selection" if @mcp.remote?(name)
        end
      end
      requested_mode = SiteSetting.chatbot_system_one_tool_selection_mode
      @restrict_tool_calls =
        requested_mode == "restrict_calls" && @llm_client.supports_allowed_tools?
      if !@restrict_tool_calls || excluded.any?
        @tool_definitions =
          @tool_definitions.select do |definition|
            name = definition.fetch("name")
            @restrict_tool_calls ? excluded.exclude?(name) : retained.include?(name)
          end
        @tools = @tool_definitions.map { |tool| { type: "function", function: tool } }.presence
      end
      @tool_selection_applied = true
      @decision_audit = audit
      effective_mode = @restrict_tool_calls ? "restrict_calls" : "remove_definitions"
      audit.merge!(requested_mode: requested_mode, effective_mode: effective_mode)
      audit[:mode_fallback_reason] = "unsupported_configuration" if requested_mode != effective_mode
      if @restrict_tool_calls
        disabled = audit.fetch(:removed_tools)
        audit.merge!(removed_tools: [], disabled_tools: disabled)
        if disabled.present?
          audit[:outcome] = "restricted"
          audit[:content] = I18n.t(
            "chatbot.inner_thoughts.tool_selection.restricted",
            tools: disabled.join(", "),
          )
        end
      end
      @initial_inner_thoughts << audit
    end

    def has_empty_user_fields?(opts)
      UserField
        .where(editable: true)
        .order(:id)
        .each do |user_field|
          user_field_type = user_field.field_type_enum
          next if %w[dropdown confirm text].exclude?(user_field_type)
          if !::UserCustomField.where(
               user_id: opts[:user_id],
               name: "user_field_#{UserField.find_by(name: user_field.name).id}",
             ).exists? ||
               ::UserCustomField
                 .where(
                   user_id: opts[:user_id],
                   name: "user_field_#{UserField.find_by(name: user_field.name).id}",
                 )
                 .first
                 .value
                 .blank?
            return true
          end
        end
      false
    end

    def get_system_message_suffix(opts)
      system_message_suffixes = []

      if tool_enabled?("user_information") && has_empty_user_fields?(opts)
        user_field_suffixes = []
        UserField
          .where(editable: true)
          .order(:id)
          .each do |user_field|
            if @tool_selection_applied &&
                 !@tool_mapping.values.any? { |tool|
                   tool.is_a?(Tools::UserInformation) && tool.user_field == user_field.name
                 }
              next
            end
            user_field_options = []
            user_field_id = user_field.id
            user_field_type = user_field.field_type_enum
            next if %w[dropdown confirm text].exclude?(user_field_type)

            if user_field_type == "dropdown"
              UserFieldOption
                .where(user_field_id: user_field_id)
                .each { |option| user_field_options << option.value }
            end
            if !::UserCustomField.where(
                 user_id: opts[:user_id],
                 name: "user_field_#{UserField.find_by(name: user_field.name).id}",
               ).exists? ||
                 ::UserCustomField
                   .where(
                     user_id: opts[:user_id],
                     name: "user_field_#{UserField.find_by(name: user_field.name).id}",
                   )
                   .first
                   .value
                   .blank?
              user_field_suffixes << case user_field_type
              when "confirm"
                I18n.t(
                  "chatbot.prompt.function.user_information.system_message.confirmation",
                  name: user_field.name,
                  description: user_field.description,
                )
              when "dropdown"
                I18n.t(
                  "chatbot.prompt.function.user_information.system_message.dropdown",
                  name: user_field.name,
                  options: user_field_options.to_sentence,
                )
              else
                I18n.t(
                  "chatbot.prompt.function.user_information.system_message.general",
                  name: user_field.name,
                  description: user_field.description,
                )
              end
            end
            break if user_field_suffixes.length > 1
          end

        if user_field_suffixes.any?
          user_field_suffix = user_field_suffixes.reverse.join("  ")
          user_field_suffix +=
            "  " +
              I18n.t("chatbot.prompt.function.user_information.system_message.closing_statement")
          system_message_suffixes << user_field_suffix
        end
      end

      if SiteSetting.chatbot_include_custom_field_prompts
        custom_field =
          ::UserCustomField.find_by(user_id: opts[:user_id], name: "chatbot_additional_prompt")
        custom_field_prompt = custom_field&.value&.strip
        system_message_suffixes << custom_field_prompt if custom_field_prompt.present?
      end

      system_message_suffixes.join("  ")
    end

    def self.local_tools(opts, enabled_names = configured_tool_names(opts[:trust_level]))
      tools = []
      tools << ::DiscourseChatbot::Tools::Calculator.new if enabled_names.include?("calculate")
      if enabled_names.include?("plot_function") && SiteSetting.chatbot_function_plot_enabled
        tools << ::DiscourseChatbot::Tools::FunctionPlot.new
      end
      tools << ::DiscourseChatbot::Tools::Wikipedia.new if enabled_names.include?("wikipedia")

      if opts[:private] && enabled_names.include?("user_information")
        start_length = tools.length
        UserField
          .where(editable: true)
          .order(:id)
          .each do |user_field|
            user_field_type = user_field.field_type_enum
            next if %w[dropdown confirm text].exclude?(user_field_type)
            if !::UserCustomField.where(
                 user_id: opts[:user_id],
                 name: "user_field_#{UserField.find_by(name: user_field.name).id}",
               ).exists? ||
                 ::UserCustomField
                   .where(
                     user_id: opts[:user_id],
                     name: "user_field_#{UserField.find_by(name: user_field.name).id}",
                   )
                   .first
                   .value
                   .blank?
              tools << ::DiscourseChatbot::Tools::UserInformation.new(
                user_field.name,
                opts[:user_id],
              )
            end
            break if tools.length > start_length + 1
          end
      end

      if enabled_names.include?("remaining_bot_quota")
        tools << ::DiscourseChatbot::Tools::RemainingQuota.new
      end
      if enabled_names.include?("local_forum_search") && SiteSetting.chatbot_embeddings_enabled
        tools << ::DiscourseChatbot::Tools::ForumSearch.new
      end
      tools << ::DiscourseChatbot::Tools::Vision.new if enabled_names.include?("vision")
      tools << ::DiscourseChatbot::Tools::Paint.new if enabled_names.include?("paint_picture")
      if enabled_names.include?("paint_edit_picture") &&
           ::DiscourseChatbot::Tools::Paint.image_edit_supported?
        tools << ::DiscourseChatbot::Tools::PaintEdit.new
      end

      if enabled_names.include?("escalate_to_staff") && opts[:private] &&
           opts[:type] == ::DiscourseChatbot::MESSAGE
        tools << ::DiscourseChatbot::Tools::EscalateToStaff.new
      end
      if enabled_names.include?("news") && SiteSetting.chatbot_news_api_token.present?
        tools << ::DiscourseChatbot::Tools::News.new
      end
      if enabled_names.include?("web_crawler") &&
           !(
             SiteSetting.chatbot_firecrawl_api_token.blank? &&
               SiteSetting.chatbot_jina_api_token.blank?
           )
        tools << ::DiscourseChatbot::Tools::WebCrawler.new
      end
      if enabled_names.include?("web_search") &&
           !(SiteSetting.chatbot_serp_api_key.blank? && SiteSetting.chatbot_jina_api_token.blank?)
        tools << ::DiscourseChatbot::Tools::WebSearch.new
      end
      if enabled_names.include?("stock_data") && SiteSetting.chatbot_marketstack_key.present?
        tools << ::DiscourseChatbot::Tools::StockData.new
      end

      extension_tools = []
      ::DiscourseChatbot::Tool.descendants.each do |tool_class|
        next if BUILT_IN_TOOL_CLASSES.include?(tool_class.to_s)

        begin
          next if tool_class.respond_to?(:available?) && !tool_class.available?(opts)

          extension_tools << tool_class.new
        rescue StandardError => error
          Rails.logger.warn("Chatbot: unable to load extension tool #{tool_class}: #{error.class}")
        end
      end
      tools.concat(extension_tools.sort_by(&:name))
    end

    def merge_tools(opts)
      tools = self.class.local_tools(opts, @enabled_tool_names)
      @mcp = Mcp::Turn.build(opts, tools.map(&:name))
      tools.concat(@mcp.tools) if @mcp
      @tool_definitions = parse_tools(tools)
      @tools = @tool_definitions.map { |tool| { type: "function", function: tool } }.presence
      @tool_mapping = create_tool_mapping(tools)
      @chat_history = []
    end

    def configured_tool_names(trust_level)
      self.class.configured_tool_names(trust_level)
    end

    def self.configured_tool_names(trust_level)
      trust_level = TRUST_LEVELS.first if TRUST_LEVELS.exclude?(trust_level)
      SiteSetting.send("chatbot_tools_#{trust_level}_trust").split("|")
    end

    def parse_tools(tools)
      return nil if tools.nil?
      tools.map { |tool| ::DiscourseChatbot::Tools::Parser.tool_to_json(tool) }
    end

    def create_tool_mapping(tools)
      return {} if tools.nil?
      tools.index_by(&:name)
    end

    def completion_parameters(messages, parameter_overrides: {}, include_logprobs: nil)
      if reasoning_model?
        return(
          responses_parameters(
            messages,
            include_reasoning_summary: SiteSetting.chatbot_open_ai_include_reasoning_summaries,
          )
        )
      end

      parameters =
        chat_completions_parameters(messages).merge(
          chat_completions_generation_parameters,
          completion_token_limit_parameters,
        )
      include_logprobs = uncertainty_guided_reasoning? if include_logprobs.nil?
      parameters[:logprobs] = true if include_logprobs && @logprobs_supported != false
      parameters.merge!(parameter_overrides)
    end

    def create_chat_completion(
      messages,
      use_tools = true,
      iteration = 1,
      parameter_overrides: {},
      include_logprobs: nil
    )
      begin
        ::DiscourseChatbot.progress_debug_message <<~EOS unless @mcp
          I called the LLM to help me
          ------------------------------
          value of messages is: #{JSON.pretty_generate(messages)}
          +++++++++++++++++++++++++++++++
        EOS

        if @mcp && (iteration > 1 || @tool_selection_applied || remote_lookup_attempted?)
          remove_mcp_tools(@mcp.revalidate!(offer_tools: use_tools))
        end
        force_local_search =
          iteration == 1 &&
            SiteSetting.chatbot_tool_choice_first_iteration == FORCE_LOCAL_SEARCH_TOOL &&
            @tool_mapping.key?("local_forum_search") &&
            @tool_definitions.any? { |tool| tool["name"] == "local_forum_search" }

        parameters =
          completion_parameters(
            messages,
            parameter_overrides: parameter_overrides,
            include_logprobs: include_logprobs,
          )
        if reasoning_model?
          if @tools
            parameters[:tools] = responses_tools
            if !use_tools || (@restrict_tool_calls && @tool_mapping.empty?)
              parameters[:tool_choice] = "none"
            elsif @restrict_tool_calls
              forced_choice = SiteSetting.chatbot_tool_choice_first_iteration
              if force_local_search
                parameters[:tool_choice] = { type: "function", name: "local_forum_search" }
              else
                parameters[:tool_choice] = {
                  type: "allowed_tools",
                  mode:
                    (
                      if iteration == 1 && FORCE_A_TOOL_VALUES.include?(forced_choice)
                        "required"
                      else
                        "auto"
                      end
                    ),
                  tools: @tool_mapping.keys.map { |name| { type: "function", name: name } },
                }
              end
            elsif iteration == 1
              if FORCE_A_TOOL_VALUES.include?(SiteSetting.chatbot_tool_choice_first_iteration)
                parameters[:tool_choice] = "required"
              elsif force_local_search
                parameters[:tool_choice] = { type: "function", name: "local_forum_search" }
              end
            end
          end

          prepare_mcp_request(parameters, use_tools, iteration) if @mcp
          raw_response = @client.responses.create(parameters: parameters)
          track_token_usage(raw_response["usage"])
          res = normalize_responses_response(raw_response)
        else
          if @tools
            parameters.merge!(tools: @tools)
            if !use_tools
              parameters[:tool_choice] = "none"
            elsif iteration == 1
              if FORCE_A_TOOL_VALUES.include?(SiteSetting.chatbot_tool_choice_first_iteration)
                parameters.merge!(tool_choice: "required")
              elsif force_local_search
                parameters.merge!(
                  tool_choice: {
                    type: "function",
                    function: {
                      name: "local_forum_search",
                    },
                  },
                )
              end
            end
          end

          prepare_mcp_request(parameters, use_tools, iteration) if @mcp
          begin
            res = @client.chat(parameters: parameters)
          rescue => e
            raise if !parameters[:logprobs] || !unsupported_logprobs_parameter?(e)

            @logprobs_supported = false
            parameters.delete(:logprobs)
            @mcp&.execution&.budget&.record!(parameters)
            Rails.logger.warn(
              "Chatbot: Chat Completions provider rejected logprobs; continuing without confidence data",
            )
            res = @client.chat(parameters: parameters)
          end
          track_token_usage(res["usage"])
        end

        ::DiscourseChatbot.progress_debug_message <<~EOS unless @mcp
          +++++++++++++++++++++++++++++++++++++++
          The llm responded with
          #{JSON.pretty_generate(res)}
          +++++++++++++++++++++++++++++++++++++++
        EOS
        res
      rescue => e
        if !@mcp && e.respond_to?(:response)
          status = e.response[:status]
          message = provider_error_message(e)
          Rails.logger.error(
            "Chatbot: There was a problem with Chat Completion: status: #{status}, message: #{message}",
          )
        end
        raise e
      end
    end

    def prepare_mcp_request(parameters, use_tools, iteration)
      if use_tools && iteration == 1 && @mcp.pending?
        name = @mcp.required_name
        parameters[:tool_choice] = if reasoning_model?
          { type: "function", name: name }
        else
          { type: "function", function: { name: name } }
        end
      end
      remove_mcp_tools(@mcp.fit!(parameters, use_tools: use_tools))
    end

    def remove_mcp_tools(removed)
      return if removed.empty?
      @tool_mapping.except!(*removed)
      @tool_definitions.reject! { |tool| removed.include?(tool["name"]) }
      @tools = @tool_definitions.map { |tool| { type: "function", function: tool } }.presence
    end

    def mcp_refusal
      { "choices" => [{ "message" => { "content" => @mcp.refusal } }] }
    end

    def generate_response(opts)
      iteration = 1
      tool_call_count = 0
      url_validation_retries = 0
      max_iterations = SiteSetting.chatbot_chain_of_thought_max_iterations
      max_tool_calls = SiteSetting.chatbot_chain_of_thought_max_tool_calls
      max_url_repair_attempts = SiteSetting.chatbot_chain_of_thought_max_url_repair_attempts
      return mcp_refusal if @mcp&.failure
      if @mcp&.pending? && (@llm_client.provider == "anthropic" || max_iterations == 1)
        prefetch = @mcp.prefetch_call
        return mcp_refusal unless prefetch && max_tool_calls.positive?
        # The final request must at least fit the question and a complete call/output pair.
        minimum =
          @chat_history +
            [
              { role: "assistant", content: "", tool_calls: [prefetch] },
              { role: "tool", tool_call_id: prefetch["id"], content: "{}" },
            ]
        @mcp.execution.budget.check!(completion_parameters(minimum))
        synthetic = { "choices" => [{ "message" => { "tool_calls" => [prefetch] } }] }
        if reasoning_model?
          @responses_context.concat(@llm_client.responses_input([{ tool_calls: [prefetch] }]))
        end
        handle_tool_calls(synthetic, opts)
        tool_call_count += 1
        return mcp_refusal if @mcp.pending? || @mcp.failure
      end
      ::DiscourseChatbot.progress_debug_message <<~EOS
        ===============================
        # New Query
        -------------------------------
      EOS
      loop do
        ensure_chain_token_budget!

        if iteration > max_iterations
          raise ChainLimitError, "Chatbot response exceeded the maximum number of iterations"
        end

        ::DiscourseChatbot.progress_debug_message <<~EOS
          # Iteration: #{iteration}
          -------------------------------
        EOS
        messages = @chat_history + (reasoning_model? ? @responses_context : @inner_thoughts)
        use_tools =
          iteration < max_iterations &&
            !(url_validation_retries.positive? && remote_lookup_attempted?)
        res = create_chat_completion(messages, use_tools, iteration)
        if @mcp
          calls = Array(res.dig("choices", 0, "message", "tool_calls"))
          @mcp.validate_calls!(calls)
          if @mcp.pending? && calls.first&.dig("function", "name") != @mcp.required_name
            return mcp_refusal
          end
          if (res["response_output"] || calls).to_json.bytesize >
               SiteSetting.chatbot_mcp_request_bytes
            raise TokenBudgetError, "Tool exchange exceeds the request budget"
          end
        end
        append_responses_output(res) if reasoning_model?
        append_reasoning_summaries(res) if reasoning_model? && !@mcp

        if res.dig("error")
          error_text =
            "ERROR when trying to perform chat completion: #{res.dig("error", "message")}"

          Rails.logger.error(@mcp ? "Chatbot: Answer provider error" : "Chatbot: #{error_text}")
        end

        finish_reason = res["choices"][0]["finish_reason"]
        tools_calls = res["choices"][0]["message"]["tool_calls"]
        tool_results = []

        content = res["choices"][0]["message"]["content"]
        if finish_reason == "length" && (content.blank? || tools_calls.present?)
          raise TokenBudgetError,
                "OpenAI response reached its token limit before producing usable content"
        end

        if reasoning_model? && finish_reason.nil? && tools_calls.nil? &&
             res["response_output"].present?
          iteration += 1
          next
        end

        if %w[stop length].include?(finish_reason) && tools_calls.nil?
          if @mcp&.strict? && !@mcp.grounded?(content.to_s, extract_http_urls(content))
            return mcp_refusal
          end
          if response_urls_valid?(content)
            if finish_reason == "length"
              Rails.logger.warn(
                "Chatbot: Returning a partial response after reaching its token limit",
              )
              return res
            end
            reviewed = apply_advanced_local_reasoning(res, messages, iteration, max_iterations)
            if @mcp&.strict?
              answer = response_content(reviewed)
              return mcp_refusal unless @mcp.grounded?(answer, extract_http_urls(answer))
            end
            return reviewed
          end

          url_validation_retries += 1
          if url_validation_retries > max_url_repair_attempts || iteration >= max_iterations
            raise ChainLimitError, "Chatbot response repeatedly contained unsupported URLs"
          end

          append_url_validation_feedback
        elsif finish_reason == "tool_calls" || !tools_calls.nil?
          raise ChainLimitError, "Chatbot requested a tool after tools were disabled" if !use_tools
          raise "Chatbot returned a tool finish reason without tool calls" if tools_calls.blank?

          tool_call_count += tools_calls.length
          if tool_call_count > max_tool_calls
            raise ChainLimitError, "Chatbot response exceeded the maximum number of tool calls"
          end

          ensure_chain_token_budget!
          tool_results = handle_tool_calls(res, opts)
          return mcp_refusal if @mcp && (@mcp.failure || @mcp.pending?)
        else
          raise "Unexpected finish reason: #{finish_reason}"
        end

        if (image_content = direct_image_tool_result(tool_results))
          return mcp_refusal if @mcp&.strict?
          return({ "choices" => [{ "message" => { "content" => image_content } }] })
        end

        iteration += 1
      end
    end

    def track_token_usage(usage)
      usage = usage.to_h.with_indifferent_access
      input_tokens = usage[:input_tokens] || usage[:prompt_tokens]
      output_tokens = usage[:output_tokens] || usage[:completion_tokens]
      total_tokens = usage[:total_tokens]
      cache_details = usage[:input_tokens_details] || usage[:prompt_tokens_details] || {}
      cache_details = cache_details.with_indifferent_access
      output_details = usage[:output_tokens_details] || usage[:completion_tokens_details] || {}
      output_details = output_details.with_indifferent_access
      cached_tokens = cache_details[:cached_tokens]
      cache_write_tokens = cache_details[:cache_write_tokens]

      record_usage_stat(:input_tokens, input_tokens)
      record_usage_stat(:cached_input_tokens, cached_tokens)
      record_usage_stat(:cache_write_tokens, cache_write_tokens)
      record_usage_stat(:output_tokens, output_tokens)
      record_usage_stat(:reasoning_tokens, output_details[:reasoning_tokens])
      record_usage_stat(:total_tokens, total_tokens)

      @total_tokens += total_tokens.to_i
      @chain_tokens += total_tokens.to_i
      @cached_tokens += cached_tokens.to_i
      @cache_write_tokens += cache_write_tokens.to_i

      ::DiscourseChatbot.progress_debug_message(
        "Prompt cache usage: cached #{cached_tokens.to_i} tokens, wrote #{cache_write_tokens.to_i} tokens",
      )
    end

    def apply_advanced_local_reasoning(res, messages, iteration, max_iterations)
      strategy = advanced_local_reasoning_strategy
      return res if strategy == SIMPLE_LOCAL_REASONING

      append_advanced_local_reasoning_outcome("strategy_started", strategy: strategy)

      case strategy
      when VERIFY_AND_REVISE
        verify_and_revise(res, messages, iteration, max_iterations)
      when BEST_OF_TWO
        choose_best_of_two(res, messages, iteration, max_iterations)
      when UNCERTAINTY_GUIDED
        uncertainty_guided_search(res, messages, iteration, max_iterations)
      else
        res
      end
    rescue Mcp::Error
      raise
    rescue => e
      append_advanced_local_reasoning_outcome("strategy_failed", strategy: strategy || "advanced")
      Rails.logger.warn(
        "Chatbot: Advanced local reasoning failed; returning the initial answer: #{e.class}#{": #{e.message}" unless @mcp}",
      )
      res
    end

    def verify_and_revise(res, messages, iteration, max_iterations)
      if !advanced_calls_available?(iteration, max_iterations, 2)
        append_advanced_local_reasoning_outcome("review_skipped_iteration_limit")
        return res
      end

      answer = response_content(res)
      review_messages =
        messages +
          [
            { role: "assistant", content: answer },
            {
              role: "developer",
              content: I18n.t("chatbot.prompt.system.rag.advanced_local_reasoning.review"),
            },
          ]
      review_res =
        create_advanced_local_reasoning_completion(
          review_messages,
          iteration + 1,
          token_limit: REVIEW_TOKEN_LIMIT,
        )
      review = usable_advanced_response_content(review_res)&.strip
      if review.blank?
        append_advanced_local_reasoning_outcome("review_unusable")
        return res
      end

      @inner_thoughts << { type: "advanced_local_reasoning_review", content: review }
      if review.match?(/\APASS\z/i)
        append_advanced_local_reasoning_outcome("review_passed")
        return res
      end

      findings = review[/\AREVISE:\s*(.+)\z/im, 1]&.strip
      if findings.blank?
        append_advanced_local_reasoning_outcome("review_unrecognized")
        return res
      end

      revision_messages =
        messages +
          [
            { role: "assistant", content: answer },
            {
              role: "developer",
              content:
                I18n.t(
                  "chatbot.prompt.system.rag.advanced_local_reasoning.revise",
                  findings: JSON.generate(findings),
                ),
            },
          ]
      revision_res = create_advanced_local_reasoning_completion(revision_messages, iteration + 2)
      revision = usable_advanced_response_content(revision_res)

      if revision.blank?
        append_advanced_local_reasoning_outcome("revision_unusable")
        res
      elsif !response_urls_valid?(revision)
        append_advanced_local_reasoning_outcome("revision_url_rejected")
        res
      else
        append_advanced_local_reasoning_outcome("revision_adopted")
        revision_res
      end
    end

    def uncertainty_guided_search(res, messages, iteration, max_iterations)
      confidence = response_confidence(res)
      threshold = SiteSetting.chatbot_advanced_local_reasoning_min_confidence

      if confidence && confidence >= threshold
        append_confidence_trace(confidence, "confidence_accepted")
        return res
      end

      append_confidence_trace(confidence, "confidence_not_accepted")
      choose_best_of_two(res, messages, iteration, max_iterations)
    end

    def choose_best_of_two(res, messages, iteration, max_iterations)
      if !advanced_calls_available?(iteration, max_iterations, 2)
        append_advanced_local_reasoning_outcome("comparison_skipped_iteration_limit")
        return res
      end

      alternative_messages =
        messages +
          [
            {
              role: "developer",
              content: I18n.t("chatbot.prompt.system.rag.advanced_local_reasoning.alternative"),
            },
          ]
      alternative_res =
        create_advanced_local_reasoning_completion(alternative_messages, iteration + 1)
      alternative = usable_advanced_response_content(alternative_res)
      if alternative.blank?
        append_advanced_local_reasoning_outcome("alternative_unusable")
        return res
      elsif !response_urls_valid?(alternative)
        append_advanced_local_reasoning_outcome("alternative_url_rejected")
        return res
      end

      candidates = JSON.generate(A: response_content(res), B: alternative)
      judge_messages =
        messages +
          [
            {
              role: "developer",
              content:
                I18n.t(
                  "chatbot.prompt.system.rag.advanced_local_reasoning.judge",
                  candidates: candidates,
                ),
            },
          ]
      judge_res =
        create_advanced_local_reasoning_completion(
          judge_messages,
          iteration + 2,
          token_limit: JUDGE_TOKEN_LIMIT,
        )
      selection = usable_advanced_response_content(judge_res)&.strip&.upcase
      if %w[A B].exclude?(selection)
        append_advanced_local_reasoning_outcome("judge_unusable")
        return res
      end

      @inner_thoughts << {
        type: "advanced_local_reasoning_selection",
        content:
          I18n.t(
            "chatbot.prompt.system.rag.advanced_local_reasoning.selection",
            candidate: selection,
          ),
      }
      selection == "B" ? alternative_res : res
    end

    def append_advanced_local_reasoning_outcome(key, **options)
      @inner_thoughts << {
        type: "advanced_local_reasoning_outcome",
        content:
          I18n.t("chatbot.prompt.system.rag.advanced_local_reasoning.outcomes.#{key}", **options),
      }
    end

    def create_advanced_local_reasoning_completion(messages, iteration, token_limit: nil)
      ensure_chain_token_budget!
      parameter_overrides = {}
      if token_limit
        configured_limit = SiteSetting.chatbot_max_response_tokens
        parameter_overrides[:max_completion_tokens] = (
          if configured_limit.positive?
            [configured_limit, token_limit].min
          else
            token_limit
          end
        )
      end

      create_chat_completion(
        messages,
        false,
        iteration,
        parameter_overrides: parameter_overrides,
        include_logprobs: false,
      )
    end

    def response_content(res)
      res.dig("choices", 0, "message", "content").to_s
    end

    def usable_advanced_response_content(res)
      return if res.dig("choices", 0, "finish_reason") != "stop"

      content = response_content(res)
      content.presence
    end

    def response_confidence(res)
      logprobs =
        Array(res.dig("choices", 0, "logprobs", "content")).filter_map do |token|
          value = Float(token["logprob"], exception: false)
          value if value&.finite?
        end
      return if logprobs.empty?

      Math.exp(logprobs.sum / logprobs.length) * 100
    end

    def append_confidence_trace(confidence, decision_key)
      confidence_text =
        if confidence
          "#{confidence.round(1)}%"
        else
          I18n.t("chatbot.prompt.system.rag.advanced_local_reasoning.confidence_unavailable")
        end
      @inner_thoughts << {
        type: "advanced_local_reasoning_confidence",
        content:
          I18n.t(
            "chatbot.prompt.system.rag.advanced_local_reasoning.confidence",
            confidence: confidence_text,
            decision: I18n.t("chatbot.prompt.system.rag.advanced_local_reasoning.#{decision_key}"),
          ),
      }
    end

    def advanced_calls_available?(iteration, max_iterations, required_calls)
      iteration + required_calls <= max_iterations
    end

    def advanced_local_reasoning_strategy
      return SIMPLE_LOCAL_REASONING if reasoning_model?

      SiteSetting.chatbot_advanced_local_reasoning
    end

    def uncertainty_guided_reasoning?
      advanced_local_reasoning_strategy == UNCERTAINTY_GUIDED
    end

    def unsupported_logprobs_parameter?(error)
      return false if !error.respond_to?(:response)

      response = error.response
      status = response[:status] || response["status"]
      body = response[:body] || response["body"]
      message =
        if body.is_a?(Hash)
          body.dig("error", "message") || body.dig(:error, :message)
        else
          body
        end

      [400, 422].include?(status.to_i) && message.to_s.match?(/logprobs?/i)
    end

    def provider_error_message(error)
      body = error.response[:body] || error.response["body"]
      body = body.first if body.is_a?(Array)
      return error.message if !body.is_a?(Hash)

      body.dig("error", "message") || body.dig(:error, :message) || error.message
    end

    def append_responses_output(res)
      items = Array(res["response_output"])
      items = items.filter_map { |item| text_response_item(item) } if @mcp
      @responses_context.concat(items.map(&:deep_symbolize_keys))
    end

    def text_response_item(item)
      base = item.slice("id", "type", "status")
      case item["type"]
      when "function_call"
        base.merge(item.slice("name", "arguments"), "call_id" => item["call_id"] || item["id"])
      when "reasoning"
        base.merge("summary" => [])
      when "message"
        content =
          Array(item["content"]).filter_map do |part|
            if part["type"] != "output_text" || !part["text"].is_a?(String) ||
                 Mcp.binary_text?(part["text"])
              next
            end
            part.slice("type", "text")
          end
        base.merge("role" => "assistant", "content" => content) if content.present?
      end
    end

    def append_reasoning_summaries(res)
      Array(res["response_output"]).each do |output_item|
        next if output_item["type"] != "reasoning"

        Array(output_item["summary"]).each do |summary|
          next if summary["text"].blank?

          @inner_thoughts << { type: "reasoning_summary", content: summary["text"] }
        end
      end
    end

    def append_url_validation_feedback
      feedback = { role: "developer", content: I18n.t("chatbot.prompt.system.rag.illegal_urls") }

      if reasoning_model?
        @responses_context << feedback
      else
        @inner_thoughts << feedback
      end
    end

    def direct_image_tool_result(tool_results)
      return if !tool_results.one?

      tool_result = tool_results.first
      return if %w[paint_picture paint_edit_picture].exclude?(tool_result[:name])

      content = tool_result[:content]
      return if !content.start_with?("!") || !content.end_with?(")")
      return if !content.match?(%r{(upload://)?([a-zA-Z0-9]+)(\..*)?})

      content if response_urls_valid?(content, direct_image: true)
    end

    def handle_tool_calls(res, opts)
      assistant_message = res["choices"][0]["message"]

      tools_called = assistant_message["tool_calls"]

      # Convert the semi-JSON string to Ruby objects so we can make tests pass otherwise
      # format of tools_called is generated won't match what is expected in the tests
      # even though without it the code works fine

      ruby_object_array = []

      tools_called.each do |tool_called|
        json_str = tool_called.to_json
        ruby_objects = JSON.parse(json_str, symbolize_names: true)
        ruby_object_array << ruby_objects
      end

      # end of section of code to make tests pass

      tools_thought = { role: "assistant", content: "", tool_calls: ruby_object_array }

      @inner_thoughts << tools_thought
      tool_results = []

      tools_called.each do |tool_call|
        ensure_chain_token_budget!

        tool_name = tool_call["function"]["name"]
        args_str = tool_call["function"]["arguments"]
        tool_call_id = tool_call["id"]
        tool_result = normalize_tool_result(call_tool(tool_name, args_str, opts))
        @mcp&.called(tool_name, tool_call_id, tool_result[:non_post_urls_found])
        collect_trusted_url_provenance(tool_result)
        result = tool_result[:content].to_s
        tool_results << { name: tool_name, content: result }
        @inner_thoughts << { role: "tool", tool_call_id: tool_call_id, content: result }
        if reasoning_model?
          @responses_context << {
            type: "function_call_output",
            call_id: tool_call_id,
            output: result,
          }
        end
      end
      tool_results
    end

    def normalize_tool_result(result)
      result_hash = result.with_indifferent_access if result.is_a?(Hash)
      result_hash = nil if result_hash && !result_hash.key?(:result)

      if result_hash
        {
          content: result_hash[:result],
          post_ids_found: Array(result_hash[:post_ids_found]),
          topic_ids_found: Array(result_hash[:topic_ids_found]),
          non_post_urls_found: Array(result_hash[:non_post_urls_found]),
          provenance_declared: true,
          explicit_sources: result_hash[:explicit_sources],
        }
      else
        {
          content: result,
          post_ids_found: [],
          topic_ids_found: [],
          non_post_urls_found: [],
          provenance_declared: false,
        }
      end
    end

    def collect_trusted_url_provenance(tool_result)
      if tool_result[:explicit_sources]
        @trusted_url_provenance_collected = true
        return
      end
      content = tool_result[:content].to_s
      absolute_urls = extract_http_urls(content)
      relative_forum_paths = extract_relative_forum_paths(content)

      post_ids_found = tool_result[:post_ids_found]
      topic_ids_found = tool_result[:topic_ids_found]
      non_post_urls_found = tool_result[:non_post_urls_found]

      absolute_urls.each do |url|
        uri = URI.parse(url)
        if uri.host&.casecmp?(Discourse.current_hostname) && legal_forum_path?(uri.path)
          collect_forum_path_provenance(uri.path, post_ids_found, topic_ids_found)
        else
          normalized_url = normalize_url(url)
          non_post_urls_found << normalized_url if normalized_url
        end
      rescue URI::Error
        next
      end

      relative_forum_paths.each do |path|
        uri = URI.parse(path)
        if legal_forum_path?(uri.path)
          collect_forum_path_provenance(uri.path, post_ids_found, topic_ids_found)
        end
      rescue URI::Error
        next
      end

      @trusted_url_provenance_collected ||=
        tool_result[:provenance_declared] || absolute_urls.present? || relative_forum_paths.present?
      @posts_ids_found = (@posts_ids_found.to_set | post_ids_found.to_set).to_a
      @topic_ids_found = (@topic_ids_found.to_set | topic_ids_found.to_set).to_a
      normalized_non_post_urls = non_post_urls_found.filter_map { |url| normalize_url(url) }
      @non_post_urls_found = (@non_post_urls_found.to_set | normalized_non_post_urls.to_set).to_a
    end

    def collect_forum_path_provenance(path, post_ids_found, topic_ids_found)
      match = path.match(%r{\A/t/[^/]+/(\d+)(?:/(\d+))?/?\z})
      return if !match

      topic_id = match[1].to_i
      post_number = match[2]
      if post_number
        post = ::Post.find_by(topic_id: topic_id, post_number: post_number.to_i)
        if post
          post_ids_found << post.id
          topic_ids_found << post.topic_id
        end
      else
        topic_ids_found << topic_id
      end
    end

    def call_tool(tool_name, args_str, opts)
      begin
        args = JSON.parse(args_str)
        ::DiscourseChatbot.progress_debug_message <<~EOS unless @mcp
          +++++++++++++++++++++++++++++++++++++++
          I used '#{tool_name}' to help me
          args_str was '#{JSON.pretty_generate(args)}'
          opts was '#{JSON.pretty_generate(opts)}'
          +++++++++++++++++++++++++++++++++++++++
        EOS
        tool = @tool_mapping[tool_name]
        return I18n.t("chatbot.prompt.rag.call_function.error") unless tool
        if %w[escalate_to_staff remaining_bot_quota].include?(tool_name)
          tool_result = tool.process(args, opts)
        elsif ["vision"].include?(tool_name)
          tool_result = tool.process(args, opts, @client)
        elsif ["paint_edit_picture"].include?(tool_name)
          tool_result = tool.process(args, opts)
        else
          tool_result = tool.process(args)
        end
        # Legacy token_usage is a quota charge; only explicit model usage belongs in the chain budget.
        quota_tokens = tool_result[:token_usage].to_i
        @total_tokens += quota_tokens
        @tool_quota_tokens += quota_tokens
        @chain_tokens += tool_result[:model_token_usage].to_i
        @mcp&.local_success(tool_name) if tool_result[:answer].present?
        tool_result[:answer]
      rescue NonRetryableError
        raise
      rescue => e
        Rails.logger.error(
          "Chatbot: There was a problem with local tool arguments, message: #{@mcp ? e.class : e}",
        )
        I18n.t("chatbot.prompt.rag.call_function.error")
      end
    end

    def legal_post_urls?(res, post_ids_found, topic_ids_found)
      return true if res.blank?

      absolute_forum_urls =
        extract_http_urls(res).select do |url|
          uri = URI.parse(url)
          uri.host&.casecmp?(Discourse.current_hostname) && uri.path.include?("/t/")
        rescue URI::Error
          false
        end

      forum_paths =
        absolute_forum_urls.map { |url| URI.parse(url).path } + extract_relative_forum_paths(res)
      forum_paths.each do |path|
        match = path.match(%r{\A/t/[^/]+/(\d+)(?:/(\d+))?/?\z})
        return false if !match

        topic_id = match[1].to_i
        post_number = match[2]
        if post_number
          post = ::Post.find_by(topic_id: topic_id, post_number: post_number.to_i)
          return false if post.nil? || !post_ids_found.include?(post.id)
        elsif !topic_ids_found.include?(topic_id)
          return false
        end
      end

      true
    end

    def legal_forum_path?(path)
      path.match?(%r{\A/t/[^/]+/\d+(?:/\d+)?/?\z})
    end

    def legal_non_post_urls?(res, non_post_urls_found)
      return true if res.blank?

      remote_sources = Array(@mcp&.sources).to_set
      normalized_allowed_urls = non_post_urls_found.filter_map { |url| normalize_url(url) }.to_set
      extract_http_urls(res)
        .reject { |url| local_forum_url?(url) }
        .all? do |url|
          normalized_allowed_urls.include?(normalize_url(url)) || remote_sources.include?(url)
        end
    end

    def extract_http_urls(content)
      pattern = remote_lookup_attempted? ? %r{\bhttps?://[^\s<>]+}i : %r{\bhttps?://[^\s<>]+}
      content.to_s.scan(pattern).map { |url| strip_url_delimiters(url) }
    end

    def extract_relative_forum_paths(content)
      content
        .to_s
        .scan(%r{(?<![[:alnum:]])(/t/[^\s<>]+)})
        .flatten
        .filter_map do |path|
          URI.parse(strip_url_delimiters(path)).path
        rescue URI::Error
          nil
        end
    end

    def normalize_url(url)
      uri = URI.parse(url)
      return if !uri.is_a?(URI::HTTP) || uri.host.blank?

      uri.scheme = uri.scheme.downcase
      uri.host = uri.host.downcase
      uri.fragment = nil
      uri.port = nil if uri.default_port == uri.port
      uri.path = "" if uri.path == "/"
      uri.path = uri.path.delete_suffix("/") if uri.path.length > 1
      uri.to_s
    rescue URI::Error
      nil
    end

    def local_forum_url?(url)
      uri = URI.parse(url)
      uri.host&.casecmp?(Discourse.current_hostname) && uri.path.start_with?("/t/")
    rescue URI::Error
      false
    end

    def response_urls_valid?(content, direct_image: false)
      return true unless @trusted_url_provenance_collected
      return true unless SiteSetting.chatbot_url_integrity_check || remote_lookup_attempted?
      if remote_lookup_attempted? && !direct_image
        # These destinations would otherwise escape both HTTP and forum provenance checks.
        return false if content.to_s.match?(%r{\b(?!https?://)[a-z][a-z0-9.+-]*://}i)
        if content.to_s.match?(%r{(?:\]\(\s*|<)(?!https?://)(?://|[a-z][a-z0-9.+-]*:)}i)
          return false
        end
      end

      legal_post_urls?(content, @posts_ids_found, @topic_ids_found) &&
        legal_non_post_urls?(content, @non_post_urls_found)
    end

    private

    def strip_url_delimiters(url)
      # Markdown can wrap a link whose path itself ends in balanced parentheses.
      excess = url.count(")") - url.count("(")
      while url.end_with?(")", "]", "[", "}", ",", ".", ";", ":", "!", "?", '"', "'")
        if url.end_with?(")")
          break unless excess.positive?
          excess -= 1
        end
        url.chop!
      end
      url
    end

    def record_usage_stat(name, value)
      return if value.nil?

      @reported_usage_fields[name] = true
      @usage_totals[name] += value.to_i
    end

    def usage_field_reported?(name)
      @reported_usage_fields[name]
    end

    def image_url?(string)
      # Regular expression to find URLs
      url_regex = %r{\bhttps?://[^\s]+}

      # Check if the string contains more than one URL or other text
      urls = string.scan(url_regex)
      return false unless urls.length == 1 && string.strip == urls[0]

      # Proceed with the existing logic if only one URL is found
      url = urls[0]
      image_extensions = %w[.jpg .jpeg .png .gif .bmp .tiff .webp]

      uri = URI.parse(url)
      path = uri.path

      # Check the file extension
      return true if image_extensions.any? { |ext| path.downcase.end_with?(ext) }
      false
    end
  end
end
