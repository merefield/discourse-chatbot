import { click, render } from "@ember/test-helpers";
import { module, test } from "qunit";
import { setupRenderingTest } from "discourse/tests/helpers/component-test";
import pretender, { response } from "discourse/tests/helpers/create-pretender";
import formKit from "discourse/tests/helpers/form-kit-helper";
import { i18n } from "discourse-i18n";
import McpBindingForm from "discourse/plugins/discourse-chatbot/discourse/components/mcp-binding-form";
import McpEffective from "discourse/plugins/discourse-chatbot/discourse/components/mcp-effective";
import McpServerForm from "discourse/plugins/discourse-chatbot/discourse/components/mcp-server-form";
import McpTest from "discourse/plugins/discourse-chatbot/discourse/components/mcp-test";

function discoveredTool() {
  return {
    server: { id: 4, name: "Guides" },
    tool: {
      id: 12,
      remote_name: "locate",
      fingerprint: "current",
      input_schema: {
        type: "object",
        properties: {
          term: { type: "string" },
          groups: { type: "array", items: { type: "string" } },
          archived: { type: "boolean" },
        },
        required: ["term", "groups", "archived"],
      },
      annotations: {},
      tokens: 80,
    },
    channels: [],
    groups: [],
  };
}

module("Integration | Component | Chatbot MCP", function (hooks) {
  setupRenderingTest(hooks);

  test("preview sends typed fixed arguments and the reviewed projection without saving", async function (assert) {
    const model = discoveredTool();
    let body;
    pretender.post("/chatbot/admin/mcp/bindings/preview.json", (request) => {
      body = JSON.parse(request.requestBody);
      return response({
        tokens: 73,
        definition: {
          name: body.binding.local_name,
          parameters: { properties: { term: { type: "string" } } },
        },
      });
    });

    await render(<template><McpBindingForm @model={{model}} /></template>);
    const form = formKit();
    await form.field("local_name").fillIn("mcp_returns");
    await form.field("purpose").fillIn("Company returns");
    await form.field("exposed_inputs").select("term");
    await form.field("fixed_1").fillIn('["returns"]');
    await form.field("fixed_2").fillIn("false");
    await form.field("max_results").fillIn("2");
    await click(".chatbot-mcp__preview");

    assert.strictEqual(body.fingerprint, "current");
    assert.strictEqual(body.binding.max_results, 2);
    assert.deepEqual(body.binding.exposed_inputs, ["term"]);
    assert.deepEqual(body.binding.fixed_arguments, {
      groups: ["returns"],
      archived: false,
    });
    assert.dom(".chatbot-mcp__definition").includesText("73");
    assert.dom(".chatbot-mcp__definition pre").includesText("mcp_returns");
    assert.dom(".chatbot-mcp__definition pre").doesNotIncludeText("archived");
    await form.field("fixed_1").fillIn("[");
    await click(".chatbot-mcp__preview");
    assert.dom(".chatbot-mcp__definition").doesNotExist();
    assert.dom(".alert-error").hasText(i18n("chatbot.mcp.invalid_json"));
  });

  test("reapproval requires confirmation of a removed filter and preserves the other fixed values", async function (assert) {
    const model = discoveredTool();
    model.binding = {
      id: 5,
      local_name: "mcp_returns",
      purpose: "Company returns",
      exposed_inputs: ["term", "old_input"],
      fixed_arguments: { old_filter: ["returns"], archived: false },
    };
    let body;
    pretender.post("/chatbot/admin/mcp/bindings/preview.json", (request) => {
      body = JSON.parse(request.requestBody);
      return response({ tokens: 62, definition: { name: "mcp_returns" } });
    });

    await render(<template><McpBindingForm @model={{model}} /></template>);
    assert
      .dom("form")
      .includesText("old_filter", "the missing filter is named");
    const form = formKit();
    await form.field("fixed_1").fillIn('["returns"]');
    await form.field("reviewed").toggle();
    await click(".chatbot-mcp__preview");
    assert.strictEqual(
      body,
      undefined,
      "ordinary review cannot remove a filter"
    );
    assert
      .dom(".alert-error")
      .hasText(
        i18n("chatbot.mcp.confirm_removal"),
        "a separate review is required"
      );
    await form.field("discard_removed").toggle();
    await click(".chatbot-mcp__preview");
    assert.deepEqual(
      body.discarded_fixed_inputs,
      ["old_filter"],
      "approval names exactly the removed filter"
    );
    assert.deepEqual(
      body.binding.exposed_inputs,
      ["term"],
      "retired model inputs are omitted"
    );
    assert.deepEqual(
      body.binding.fixed_arguments,
      {
        groups: ["returns"],
        archived: false,
      },
      "the replacement and false value are preserved"
    );
  });

  test("eligibility names the first lookup and explains the private tool exclusion", async function (assert) {
    const model = { channels: [] };
    pretender.post("/chatbot/admin/mcp/effective.json", () =>
      response({
        band: "high",
        required: "mcp_manuals",
        selected: ["mcp_manuals"],
        local: ["calculate"],
        tokens: 81,
        selector: false,
        excluded: { mcp_policies: "audience" },
      })
    );
    await render(<template><McpEffective @model={{model}} /></template>);
    const form = formKit();
    await form.field("kind").select("pm");
    await form.submit();
    assert.dom(".chatbot-mcp__eligible").includesText("mcp_manuals");
    assert.dom(".chatbot-mcp__eligible").doesNotIncludeText("mcp_policies");
    assert
      .dom(".chatbot-mcp__excluded")
      .includesText(i18n("chatbot.mcp.exclusions.audience"));
    assert.dom(".chatbot-mcp__effective").includesText("calculate");
    assert.dom(".chatbot-mcp__effective").includesText("81");
    assert
      .dom(".chatbot-mcp__effective")
      .includesText(i18n("chatbot.mcp.selector_local"));
  });

  test("the saved secret is not displayed and clearing can be requested separately", async function (assert) {
    const model = {
      server: {
        id: 3,
        name: "Policies",
        endpoint: "https://b.example.org/tools/",
        auth_mode: "header",
        has_secret: true,
      },
    };
    await render(<template><McpServerForm @model={{model}} /></template>);
    assert.dom('input[type="password"]').hasValue("");
    assert.dom('[data-name="clear"] input').isNotChecked();
    await formKit().field("clear").toggle();
    assert.dom('[data-name="clear"] input').isChecked();
  });

  test("opening a test panel makes no request and running it displays bounded results", async function (assert) {
    const binding = { id: 9, exposed_inputs: ["number"] };
    let submitted;
    pretender.post("/chatbot/admin/mcp/bindings/9/test.json", (request) => {
      submitted = JSON.parse(request.requestBody);
      return response({ id: "sample" });
    });
    pretender.get("/chatbot/admin/mcp/tests/sample.json", () =>
      response({
        status: "complete",
        excerpt: "Ten",
        tokens: 11,
        sources: ["https://guides.example.org/ten"],
        raw_bytes: 1352,
        duration_ms: 82,
        results: 1,
        dropped: 2,
        truncated: true,
        truncation_reasons: ["result_tokens"],
      })
    );
    await render(<template><McpTest @binding={{binding}} /></template>);
    await click("details summary");
    assert.strictEqual(submitted, undefined);
    await formKit().field("sample").fillIn('{"number":10}');
    await formKit().submit();
    assert.deepEqual(submitted.sample_input, { number: 10 });
    assert.dom("details pre").includesText("Ten");
    assert.dom(".chatbot-mcp__call").includesText("11");
    assert.dom(".chatbot-mcp__call").includesText("1352");
    assert
      .dom(".chatbot-mcp__call")
      .includesText(i18n("chatbot.mcp.truncation.result_tokens"));
    assert.dom("details code").hasText("https://guides.example.org/ten");
  });

  test("a failed sample explains connection permissions without displaying a raw response", async function (assert) {
    const binding = { id: 10, exposed_inputs: [] };
    pretender.post("/chatbot/admin/mcp/bindings/10/test.json", () =>
      response({ id: "sample" })
    );
    pretender.get("/chatbot/admin/mcp/tests/sample.json", () =>
      response({ status: "failed", failure: "unauthorized" })
    );
    await render(<template><McpTest @binding={{binding}} /></template>);
    await click("details summary");
    await formKit().submit();
    assert
      .dom(".chatbot-mcp__call")
      .includesText(i18n("chatbot.mcp.failures.unauthorized"));
    assert.dom("details pre").doesNotExist();
  });
});
