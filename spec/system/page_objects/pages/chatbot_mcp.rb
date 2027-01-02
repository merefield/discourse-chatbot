# frozen_string_literal: true

module PageObjects
  module Pages
    class ChatbotMcp < PageObjects::Pages::Base
      def open
        visit("/admin/plugins/discourse-chatbot/mcp")
        self
      end

      def add_server
        find(".chatbot-mcp__new").click
      end

      def edit_server
        click_link(I18n.t("js.chatbot.mcp.edit"))
      end

      def server_form
        PageObjects::Components::FormKit.new(".chatbot-mcp__server-form")
      end

      def has_server?(name)
        page.has_css?(".chatbot-mcp__server", text: name)
      end

      def has_server_action?(action)
        page.has_button?(I18n.t("js.chatbot.mcp.#{action}"))
      end

      def server_action(action)
        click_button(I18n.t("js.chatbot.mcp.#{action}"))
      end

      def has_discovery_notice?(name)
        page.has_css?("[role='status']", text: I18n.t("js.chatbot.mcp.queued", name: name))
      end

      def manage_tools(server = nil)
        container = server ? find(".chatbot-mcp__server", text: server.name) : page
        container.click_link(I18n.t("js.chatbot.mcp.tools"))
      end

      def back_to_servers
        click_link(I18n.t("js.chatbot.mcp.back"))
      end

      def add_binding(name = nil)
        container = name ? find("tbody .d-table__row", text: name) : page
        container.find(".chatbot-mcp__add").click
      end

      def policy_form
        PageObjects::Components::FormKit.new(".chatbot-mcp__policy")
      end

      def has_lookup_rule?(category, target, mode)
        page.has_css?(
          ".chatbot-mcp__actions",
          text:
            I18n.t(
              "js.chatbot.mcp.rule",
              area: category.name,
              target: target,
              mode: I18n.t("js.chatbot.mcp.#{mode}"),
            ),
        )
      end

      def audience_form
        PageObjects::Components::FormKit.new(".chatbot-mcp__audience")
      end

      def choose_category(form, category)
        field = form.field("category_id")
        within(form.component) { field.select(category.id) }
      end

      def has_eligible_tool?(name)
        page.has_css?(".chatbot-mcp__eligible code", text: name)
      end

      def has_excluded_tool?(name)
        page.has_css?(".chatbot-mcp__excluded code", text: name)
      end

      def has_first_lookup?(name)
        page.has_css?(
          ".chatbot-mcp__effective",
          text: I18n.t("js.chatbot.mcp.first_lookup", name: name),
        )
      end

      def binding_form
        PageObjects::Components::FormKit.new(".chatbot-mcp__binding-form")
      end

      def choose_binding_value(name, value)
        field = binding_form.field(name)
        return field.select(value) if field.component["data-control-type"] != "custom"

        # The legacy custom FormKit helper selects by label. Our model stores stable IDs.
        id = field.component.find(".multi-select")["id"]
        picker = PageObjects::Components::SelectKit.new("##{id}")
        picker.expand
        picker.select_row_by_value(value)
        picker.collapse
      end

      def preview
        find(".chatbot-mcp__preview").click
      end

      def has_preview?(name)
        page.has_css?(".chatbot-mcp__definition pre", text: name)
      end

      def has_binding?(name)
        page.has_css?(".chatbot-mcp__binding a", text: name)
      end

      def edit_binding(name)
        click_link(name)
      end

      def toggle_binding(action)
        within(".chatbot-mcp__binding") { click_button(I18n.t("js.chatbot.mcp.#{action}")) }
      end
    end
  end
end
