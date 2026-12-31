# Verifying remote tools and optional decisions

Run the commands below from the root of a Discourse checkout that includes this plugin. Use a disposable test database and Redis instance. Both tasks require test mode, a site with no saved MCP servers, the decision provider Off and both decision keys empty. They create a synthetic member, topic and access group inside a rolled-back database transaction. They use the real refresh job, binding schema, Bot prompt builder, tool loop and formatter. The answer client is a deterministic stub. No paid model credentials are needed.

```bash
RAILS_ENV=test LOAD_PLUGINS=1 bin/rails db:migrate
RAILS_ENV=test LOAD_PLUGINS=1 CI=1 bin/qunit --standalone plugins/discourse-chatbot/test/javascripts
RAILS_ENV=test LOAD_PLUGINS=1 CI=1 bin/rspec plugins/discourse-chatbot/spec --seed 35163
```

The ordinary test suite uses local HTTP fixtures. It checks the same 10-to-500 tool comparison separately for Chat Completions and both Responses selection modes. The 84 turns verify deterministic limits and request contents. Timings are reported separately and have no pass threshold. Desktop and narrow-screen system examples need the host’s browser and Ember assets. The provider fixtures and labelled examples under `script/decisions` test names, thresholds, intent, mandatory lookups, refusals and fallback behaviour. They provide no evidence about paid model accuracy, calibration or latency.

If Chrome reports `ERR_NETWORK_CHANGED` during the first page load, check the locale script requests. On the test machine, an interface change dropped all four and the initial page failed while configuring the locale. Running the browser, test server and Redis on the same isolated loopback network with PostgreSQL on a local socket resolved this. The ordinary suite can run entirely offline once dependencies and assets are present. The public smoke task needs outbound HTTPS.

## Opt-in interoperability check

Use an **external** JSON file. Keep it and all service-specific details out of version control. Only use public read-only services that allow testing. The live task does not accept site credentials. It uses the platform’s real DNS resolver and outbound address checks in the test environment.

```bash
RAILS_ENV=test LOAD_PLUGINS=1 CHATBOT_MCP_LIVE=1 CHATBOT_MCP_CONFIG=/absolute/path/to/local.json bin/rails chatbot:mcp:smoke
```

First set `"discover_only": true` and supply two named endpoints in `servers`. Inspect the negotiated versions, tool names, required fields and types. Confirm the service contract and read-only behaviour before adding reviewed tools. For the full run, substitute real public inputs for every placeholder in this illustrative configuration. The keys in `inputs` become the exposed fields and their values supply the synthetic arguments. `$source` passes the first verified source URL to the fetch. Use exact approved hostnames, paths from the actual returned data, and relevance terms that do not depend on rank or exact wording.

```json
{
  "discover_only": false,
  "servers": [
    {
      "name": "A",
      "endpoint": "https://a.example.org/mcp",
      "source_domains": ["manuals.example.org"],
      "search": {
        "tool": "search",
        "alias": "mcp_help",
        "reviewed": true,
        "purpose": "Search the public help centre.",
        "inputs": { "query": "How do I install the device?" },
        "terms": ["installation", "install"],
        "mapping": {
          "collection": "matches",
          "title": "heading",
          "text": "excerpt",
          "url": "href"
        }
      },
      "fetch": {
        "tool": "fetch",
        "alias": "mcp_read",
        "reviewed": true,
        "purpose": "Read the selected public document.",
        "inputs": { "url": "$source" }
      }
    },
    {
      "name": "B",
      "endpoint": "https://b.example.org/tools/mcp/",
      "source_domains": ["guides.example.org"],
      "search": {
        "tool": "search",
        "alias": "mcp_manuals",
        "reviewed": true,
        "purpose": "Find the public warranty terms.",
        "inputs": { "term": "What is the device warranty period?" },
        "fixed": { "collections": ["manuals"], "include_archived": false },
        "terms": ["warranty"],
        "mapping": {
          "collection": "data.items",
          "title": "label",
          "text": "passage",
          "url": "source.link"
        }
      }
    }
  ]
}
```

The runner checks unapproved definitions and dispatch names locally. It searches A, enables the fetch, reads one long result from a validated domain and disables that binding. It searches B with both servers enabled, disables A, then checks B again. A decision request fails the exercise. The task stops on rate limiting. A failed stage is unverified and exits nonzero. Inspect its bounded error before retrying. Do not run this task on CI or a production site.

### Observed live run

On 31 December 2026, revision `11795dca` connected to two public services. Both negotiated `2026-07-28`. Both searches found relevant excerpts and passed the configured source checks. The fetch used A’s retained link. Search A used a single text field. B’s discovery also advertised integer, array and boolean fields. Neither matching names nor identical result layouts were required. Discovery and each lookup used the actual transport. The table lists one sequential run with **zero decision requests**. Raw bytes include protocol traffic. Prompt bytes are from the stub’s captured answer requests.

| Stage | Time, ms | Raw bytes | Tools or retained rows | Estimated result tokens | Prompt bytes |
| --- | ---: | ---: | ---: | ---: | ---: |
| A discovery | 724 | 7,169 | 3 tools | — | — |
| B discovery | 559 | 3,601 | 5 tools | — | — |
| A search | 1,515 | 57,223 | 1 row | 983 | 3,029 / 5,265 |
| A document | 1,052 | 72,601 | 1 row | 1,496 | 3,241 / 6,621 |
| B search | 1,109 | 108,015 | 2 rows | 1,175 | 3,265 / 5,928 |
| B after disabling A | 929 | 108,015 | 2 rows | 1,175 | 3,051 / 5,714 |

## Offline measurements

```bash
RAILS_ENV=test LOAD_PLUGINS=1 bin/rails chatbot:mcp:benchmark
```

The task blocks network access and writes `tmp/mcp/benchmark.json` and `tmp/mcp/benchmark.md` under the plugin. Both are ignored by Git. A fixed seed, 31,122,026, drives synthetic results. Use the JSON for comparisons and the Markdown table for human review.

The first pass uses Off without keys for every scale. The second uses synthetic Jev and OpenAI decision replies including outages. The harness exercises Chat Completions and Responses, both selection modes where supported, 1 and 3 servers, 1, 10, 100 and 500 tools each, and zero, two where available or all approvals. In cases with approvals the required target appears last in its catalogue. Bodies contain small, 64 KiB or 1 MiB synthetic passages. Batches include a repeated input with a different call ID. A repeated success returns a status and never issues a second remote call.

The naïve baseline sizes all raw definitions and complete results locally. It is never submitted to a model. Eligible definitions use the same aliases and local purposes before and after field projection. Prompt totals use the complete serialised requests, including the local calculator, messages, calls and outputs. The estimator and configured limits are recorded in each report. Offline timings measure local work only. Each timing case has a warm-up and 30 measured samples using a monotonic clock.

### Worked example

On revision `f7499c13`, 966 offline cases passed. All 138 Off cases used zero selector calls, bytes and tokens. Across the matrix there were no unapproved definitions or calls, warm discoveries, unexpected quota changes, dropped call IDs or cap violations. The required lookup was available in every applicable case. Increasing each unapproved catalogue from 10 to 500 entries left the two approved definitions and the entire selector request unchanged.

For three servers with 500 tools each and 1 MiB passages, choose only the two sources you intend to search. With decisions Off on Chat Completions, the raw catalogue would cost an estimated 1,083,993 definition tokens. Approving all with short local purposes and projected fields leaves 178,745 tokens before ranking, or 950 for eight locally selected tools. Approving just the two useful tools with local purposes costs 403 tokens with all input fields. Pinning the list and boolean and exposing just the query reduces that to **233**. The two complete results used 2,098,808 bytes. Keeping each within 1,500 estimated tokens and sharing 3,000 across the turn left **5,967 bytes**, 2,987 estimated tokens including a duplicate-call status. Both top sources survived. Ten lower-ranked rows were omitted, so a less relevant first hit can hide a better passage farther down the list.

| Three servers, 500 tools each | API | Callable / sent | Selector bytes | Estimated definition tokens | Peak / summed input tokens |
| --- | --- | ---: | ---: | ---: | ---: |
| Off, two approved | Chat | 2 / 2 | 0 | 233 | 5,018 / 6,765 |
| Off, all approved | Chat | 8 / 8 | 0 | 950 | 5,735 / 8,199 |
| Off, all approved | Responses | 8 / 8 | 0 | 958 | 5,839 / 8,415 |
| Jev fixture, remove | Responses | 2 / 2 | 16,043 | 235 | 5,116 / 6,969 |
| OpenAI fixture, remove | Responses | 2 / 2 | 17,236 | 235 | 5,116 / 6,969 |
| OpenAI fixture, restrict | Responses | 2 / 8 | 17,236 | 958 | 5,927 / 8,503 |
| Jev fixture, outage and remove | Responses | 8 / 8 | 16,043 | 958 | 5,839 / 8,415 |

The fixture rows start with all tools approved. Restriction retained every bounded definition in the request. Only two names could execute. The full matrix includes both adapters, both Responses modes and fallback for each.

| Offline stage | Conditions | Median ms | p95 ms |
| --- | --- | ---: | ---: |
| Cold discovery | 3 × 10 | 40.141 | 41.516 |
| Cold discovery | 3 × 500 | 155.056 | 179.274 |
| Warm construction | 3 × 10, two approved | 12.185 | 16.957 |
| Warm construction | 3 × 500, two approved | 11.827 | 13.207 |
| Warm construction | 3 × 500, all approved | 188.664 | 443.316 |
| Format one decoded result | 128 bytes of filler | 0.146 | 0.196 |
| Format one decoded result | 64 KiB of filler | 3.379 | 4.171 |
| Format one decoded result | 1 MiB of filler | 48.926 | 51.888 |

Cold timing covers fixture negotiation, pages, parsing, validation and fingerprinting. It excludes snapshot publication. Warm timing includes database reads, audience checks, ranking and definition construction. Approving hundreds of tools increased local work even though eight reached the model. Absolute timings vary by machine. The benchmark sets reasoning output to 4,096 tokens so the two API shapes use comparable headroom.

## Transport and upgrade checks

Chatbot pins `mcp` 1.15.0 on hosts with compatible dependencies. Its gemspec supports Ruby 2.7 and later and requires `json_schemer` 2.4 or newer. It uses the [Ruby HTTP transport](https://ruby.sdk.modelcontextprotocol.io/client/transports/) and [automatic lifecycle](https://ruby.sdk.modelcontextprotocol.io/client/lifecycle/). Each participating server gets a single lazy client for the turn. Classic sessions are closed in an ensure path. For both transports the [Discourse Faraday adapter](https://github.com/discourse/discourse/blob/main/lib/final_destination/faraday_adapter.rb) and [host Faraday configuration](https://github.com/discourse/discourse/blob/main/config/initializers/100-faraday.rb) retain platform protections. A separate guard counts streamed bytes, checks the endpoint and status, and enforces a wall-clock deadline.

* Chatbot started at `35a97066` (3.2.3). A disposable copy of Discourse `46f6a274` (2026.12.0-latest) passed 439 backend and browser examples and 17 QUnit tests. This version needs FormKit’s yielded options and the existing multi-select control. The newer host uses FormKit’s built-in choice and category fields. Both paths save stable IDs.
* Discourse `c03bc369` (2027.1.0-latest) ran with Ruby 4.0.10, Rails 8.1.4.1 and `json_schemer` 2.5.0. Both transports exercised JSON and chunked SSE, modern negotiation and classic initialise, notification, session and expiry handling.
* A relative `mcp/client` autoload resolved to a different file on a host with multiple plugins. Loading the client from the activated gem directory avoids that ambiguity. A worker refresh before and after a Rails reload kept the approval and advanced the catalogue revision without replacing the SDK.
* The older compatibility boundary, `v3.4.0.beta3` (`bc4ab613`), ran with Ruby 3.2.3, Rails 7.2.2.1, Faraday 2.12.2 and `json_schemer` 2.3.0. Three earlier migrations now declare Rails 7.2 compatibility so this host can load them. Their migration bodies are unchanged. The locked validator cannot satisfy the SDK dependency. This host uses the small HTTP compatibility transport and the plugin’s existing `event_stream_parser` 1.0.0. Both lifecycle paths were checked in the refresh worker and in transport tests. The legacy check covers the backend. The admin UI was exercised on current Discourse.
* The installed `ruby-openai` 8.1.0 does not provide a Decisions method. Both decision adapters use the bounded server-side HTTPS client and separate credentials. The Jev adapter retains its original state and questions format.

The baseline on `35a97066` passed all 169 focused examples. In the full baseline, 347 of 348 passed. The whisper edit example used a topic’s first post, which the host disallows. It now uses a reply. The private message presence test also opens the reply composer explicitly so it can run without unrelated interface plugins.

With all 50 plugins loaded, `c03bc369` passed 441 RSpec examples and 17 QUnit tests using the isolated loopback network and the standard CI timeout. A second configuration with just Chatbot, Chat, Automation, Details, Local Dates and Presence also passed 441 RSpec examples and 17 QUnit tests. The oldest host passed 49 focused examples covering transport, worker discovery, execution, schemas, formatting, evidence and the decision clients. These counts include fixture-based decision tests. No paid evaluation was performed.

Both new migrations were reversed and reapplied in a disposable database. To repeat that destructive test only on a fresh test site, use `RAILS_ENV=test LOAD_PLUGINS=1 bin/rake db:migrate:down VERSION=20261231113328`, then the same command with `VERSION=20261231113322`. Run `db:migrate:up` with the versions in the opposite order and rerun the tests. See [rollback guidance](mcp.md#operate-and-troubleshoot) before changing an existing site.
