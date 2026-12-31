import Component from "@glimmer/component";
import { tracked } from "@glimmer/tracking";
import { action } from "@ember/object";
import Form from "discourse/components/form";
import { extractError } from "discourse/lib/ajax-error";
import discourseLater from "discourse/lib/later";
import { i18n } from "discourse-i18n";
import {
  formatJson,
  request,
} from "discourse/plugins/discourse-chatbot/discourse/lib/chatbot-mcp";

export default class McpTest extends Component {
  @tracked busy = false;
  @tracked result;

  data = {
    sample: formatJson(
      Object.fromEntries(
        this.args.binding.exposed_inputs.map((name) => [name, ""])
      )
    ),
  };

  @action
  async run({ sample }) {
    this.busy = true;
    this.result = i18n("chatbot.mcp.wait");
    try {
      const { id } = await request(
        `bindings/${this.args.binding.id}/test`,
        "POST",
        {
          sample_input: JSON.parse(sample),
        }
      );
      for (let attempt = 0; attempt < 40; attempt++) {
        if (this.isDestroying || this.isDestroyed) {
          return;
        }
        const result = await request(`tests/${id}`);
        if (result.status !== "pending") {
          this.result = formatJson(result);
          return;
        }
        await new Promise((resolve) => discourseLater(resolve, 1000));
      }
      this.result = i18n("chatbot.mcp.timeout");
    } catch (error) {
      this.result =
        error instanceof SyntaxError
          ? i18n("chatbot.mcp.invalid_json")
          : extractError(error);
    } finally {
      this.busy = false;
    }
  }

  <template>
    <details>
      <summary>{{i18n "chatbot.mcp.test"}}</summary>
      <Form @data={{this.data}} @onSubmit={{this.run}} as |form|>
        <form.Field
          @name="sample"
          @title={{i18n "chatbot.mcp.sample"}}
          @type="textarea"
          @validation="required"
          @description={{i18n "chatbot.mcp.sample_help"}}
          as |field|
        >
          <field.Control />
        </form.Field>
        <form.Submit @disabled={{this.busy}} @label="chatbot.mcp.run" />
      </Form>
      {{#if this.result}}<pre aria-live="polite">{{this.result}}</pre>{{/if}}
    </details>
  </template>
}
