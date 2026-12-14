# frozen_string_literal: true

module PageObjects
  module Components
    class FunctionPlots < PageObjects::Components::Base
      PLOT_AREA = ".chatbot-function-plot__canvas .zoom-and-drag"

      def has_rendered_graphs?(count:)
        page.has_css?(".chatbot-function-plot__canvas svg", count: count) &&
          page.has_css?(".chatbot-function-plot__canvas .graph", minimum: count)
      end

      def has_error?
        page.has_css?(
          ".chatbot-function-plot__error",
          text: I18n.t("js.chatbot.function_plot.error"),
        )
      end

      def has_no_error?
        page.has_no_css?(".chatbot-function-plot__error")
      end

      def has_separate_domain_segments?
        page.has_css?(".chatbot-function-plot__canvas .graph path.line-0", count: 2)
      end

      def move_over_2d_plot(relative_x:)
        canvas = find(PLOT_AREA, match: :first).native
        canvas.scroll_into_view_if_needed
        box = canvas.bounding_box
        browser_mouse.move(box["x"] + box["width"] * relative_x, box["y"] + box["height"] / 2)
      end

      def leave_plot
        browser_mouse.move(page.evaluate_script("window.innerWidth") - 40, 500)
      end

      def has_trace_points?(count:)
        page.has_css?(".chatbot-function-plot__trace-point", count: count)
      end

      def has_trace_values?(count:)
        page.has_css?(".chatbot-function-plot__coordinates:not(:empty)", count: count)
      end

      def trace_coordinates
        all(".chatbot-function-plot__coordinates", visible: :all).map do |readout|
          readout
            .text
            .match(/x = ([+-]?\d+(?:\.\d+)?), y = ([+-]?\d+(?:\.\d+)?)/)
            &.captures
            &.map(&:to_f)
        end
      end

      def trace_point_positions
        all(".chatbot-function-plot__trace-point").map { |point| [point[:cx], point[:cy]] }
      end

      def has_implicit_curve?
        page.has_css?("[data-plot-type='implicit'] .graph path", minimum: 1)
      end

      def has_scatter_points?(count:)
        page.has_css?("[data-plot-type='points'] .graph circle", count: count)
      end

      def has_vector_arrows?(count:)
        page.has_css?("[data-plot-type='vector'] .graph path[marker-end^='url']", count: count)
      end

      def has_finite_paths?
        all(".chatbot-function-plot__canvas .graph path").all? do |path|
          path[:d].present? && !path[:d].match?(/NaN|Infinity/)
        end
      end

      def has_no_visible_canvas?
        page.has_no_css?(".chatbot-function-plot__canvas")
      end

      def pan_plot
        drag_with_pointer(from: PLOT_AREA, by: { x: 80, y: 40 })
      end

      def curve_path
        find(".chatbot-function-plot__canvas .graph path.line", match: :first)[:d]
      end

      def zoom_plot(delta_y: -300)
        move_over_2d_plot(relative_x: 0.5)
        browser_mouse.wheel(0, delta_y)
      end

      def page_scroll_position
        page.evaluate_async_script(<<~JS)
          const done = arguments[0];
          requestAnimationFrame(() => requestAnimationFrame(() => done(window.scrollY)));
        JS
      end

      def scroll_outside_plot
        leave_plot
        browser_mouse.wheel(0, 300)
      end

      private

      def browser_mouse
        return page.driver.with_browser_page(&:mouse) if page.driver.respond_to?(:with_browser_page)

        page.driver.with_playwright_page(&:mouse)
      end
    end
  end
end
