# Read-only remote tools

Start with the [quickstart](../README.md#mcp-quickstart). Use each site’s existing answering model, with the decision provider **Off**. MCP uses ordinary function calls on both Chat Completions and Responses. The Discourse backend owns the connection, input validation and output processing. Remote tools do not require a local index.

## Configure two servers

These are synthetic examples. Substitute endpoints you control and the field names from **Manage tools → View schema and hints**. These settings are entered in the admin screen. There is no YAML file to edit.

| Display name | Example endpoint | Authentication | Discovered inputs |
| --- | --- | --- | --- |
| Server A | `https://a.example.org/mcp` | None | `search` takes a string `query`. A second tool, `fetch`, stays unbound. |
| Server B | `https://b.example.org/tools/mcp/` | Secret header with the default Bearer scheme | `search` needs a string `term`, string array `collections` and boolean `include_archived`. |

Give each connection an identity limited to material that can be disclosed to its readers. In this example both servers serve public information. To retrieve confidential documents, use a separate restricted identity with access only to the intended corpus. A filter is useful for selecting a collection. The remote service must enforce the identity’s permissions.

Create the following three bindings by selecting **Add binding** on the appropriate discovered tool. Use all three Chatbot bands, no PMs and no direct chat. Check the public-safe box only for the two public bindings. Restrict the third to the Support group and a category whose reader groups are limited to Support. Use the actual category and group pickers.

| Server and remote tool | Local alias | Purpose | Topic category | Expose | Fixed values entered as JSON |
| --- | --- | --- | --- | --- | --- |
| A, `search` | `mcp_help` | Search community help. | Help | `query` | None |
| B, `search` | `mcp_manuals` | Search product manuals and installation instructions. | Product Support | `term` | `collections` = `["manuals"]` and `include_archived` = `false` |
| B, `search` | `mcp_policies` | Search returns and warranty policies. | Staff Support | `term` | `collections` = `["policies"]` and `include_archived` = `false` |

The field picker controls the model-facing arguments. Leave unneeded fields blank. Every required argument must be exposed or pinned. A boolean `false` differs from a string `"false"`. Never put credentials in an argument or description. The server validates the projected input, rejects unknown and fixed keys, merges the fixed values last and checks the complete input against the discovered constraints. A URL argument cannot change the endpoint or headers.

When a refresh removes a fixed argument, the binding stays suspended. Its editor lists the missing names. Check what the connection can now read, set replacement filters where needed, and confirm the removal separately before previewing and saving. For example, if B stops accepting `collections`, keep the binding disabled until you can still limit it to the intended documents. A binding used by a strict rule must keep both excerpt and source paths.

Configure **Results and budgets** as follows. Start with four results and 1,500 estimated tokens on the manuals binding. Set the policies binding to two results and 600 tokens to keep the two uses independent.

| Binding | Collection | Title | Excerpt | Canonical source |
| --- | --- | --- | --- | --- |
| `mcp_help` | `matches` | `heading` | `excerpt` | `href` |
| `mcp_manuals` and `mcp_policies` | `data.items` | `label` | `passage` | `source.link` |

A can return a structured object and B can return JSON inside a text block. Paths use up to eight dot-separated keys or numeric indices. `$` names the current object or value. The collection path starts at the document root. Other paths start at each row. Compatible structured content takes precedence over a duplicate text representation. Plain-text fallback is optional. For an unrelated tool that takes a number and returns a plain sentence, expose the numeric field and leave all mapping fields empty. Test with a JSON number in the sample object. No scores, arrays or links are required for plain text.

Use **Preview** before saving. Inspect the name, purpose, schema and estimate. Confirm the read-only review, enable the binding and save. Use **Test tool** with a sample such as `{"term":"installation"}` for B. It runs a real lookup, shows a bounded excerpt and retained links, and reports size, timing, omissions and truncation. Do not supply fixed arguments in a sample. A connection test only negotiates and refreshes the catalogue. Opening an admin page never calls a remote tool.

### Check who can use each binding

* **Effective tools** accepts a band or a username, a destination and an optional sample question for ranking. A band alone has no additional groups. A username uses the member’s actual group-derived Chatbot band and category access. These bands differ from numeric Discourse trust levels. The preview explains local exclusions and whether further filtering is active. It never contacts a decision service.
* In Help, the low-band member should see `mcp_help`. A Support member in a public topic must never see `mcp_policies`. The same member in Staff Support should see it. To allow both searches in Help for Support, add another B binding scoped to Help and the Support group, with a **public-safe** corpus. Do not use the restricted identity in Help.
* Named categories and Chat channels are separate allowlists. Threads inherit the actual channel and its category. Existing Chatbot destination settings also apply. For a restricted binding, all reader groups of the restricted category must be among the configured groups. If that cannot be established, the binding is excluded. Operators must account for privileged site readers when choosing the upstream identity. PMs and direct chats require a separate opt-in for each binding and public-safe data.
* Try disabling B. A remains usable. Change the filter or result limit, save and ask again. Chatbot rechecks access, configuration and schema before calling a remote tool and before returning its results. It also rechecks the question, destination and effective lookup rule before replying, even when only local tools ran. If any of these change during generation, ask again to get an answer under the new conditions.

## Choose when a lookup is compulsory

Leave **Required lookups** empty to preserve `chatbot_tool_choice_first_iteration`. The existing options are `not_forced`, `force_a_tool` and `force_local_forum_search`. Forced local search still requires access to the local tool and embeddings.

In **Required lookups**, select Product Support and `mcp_manuals`. Choose **Required** and save. A rule for the exact category wins over a site-wide rule. A blank category means the site rule, including private destinations. Save over an existing rule to replace it. A conflicting forced local search is rejected. Check that the target is available to every intended band. A required tool that becomes unavailable causes a decline. There is no silent substitution.

* **Required** protects an authorised named tool through selection and forces it on the first eligible request. You can also choose an eligible built-in or extension by its stable tool name. An empty successful lookup fulfils an ordinary required lookup.
* **Strict documentation lookup** requires a remote binding with excerpt and canonical source paths. Each quotation must be followed by its own exact, bare HTTPS source URL. Chatbot checks every complete sentence against the retained passages from that source, treating line wraps as spaces. Each sentence must share at least two distinct terms with the question, or one if the question has only one term after filtering common English words. A missing or misplaced citation, unsupported claim or missing answer causes a decline. An outage produces a distinct service-unavailable reply. This conservative lexical check can reject useful paraphrases, languages with different word boundaries, and short follow-ups. It cannot establish that a source is true. Keep local experience and official documentation clearly distinguished in the purposes.
* When forcing is unavailable, including a one-iteration loop, a reviewed single-string tool can use **Allow a required lookup to send the current question directly**. This sends only the current question, up to 2,048 bytes. Chatbot skips direct lookup in PMs and direct chats and for questions containing Discourse quote tags or Markdown blockquotes, including indented quotes. Leave this unchecked if the question itself must not be shared. Unsupported or ignored requirements cause a decline. The final iteration has no tools.

## Bound cost and exposure

Chatbot ranks eligible bindings across all connections, with the required lookup first, then higher priority, greater word overlap with alias, purpose and keywords, then alias. The [optional selector](../README.md#request-aware-tool-selection) can narrow that set. Local tools retain their existing enablement, output and quota rules. The settings below have the `chatbot_mcp_` prefix.

| Settings | Defaults | Effect |
| --- | --- | --- |
| `pages`, `catalogue_tools`, `catalogue_bytes` | 50, 1,000, 5 MiB | One complete catalogue per server. Incomplete refreshes are rejected. |
| `response_bytes`, server timeout | 2 MiB, 15 s | Decoded response and absolute operation limits including streamed events and negotiation. Tighter platform limits still apply. |
| `max_age_hours` | 24 | A failed refresh can retain a prior complete snapshot only up to this age. |
| `candidate_limit`, `definition_tokens` | 8, 2,000 | Combined remote definitions including wrappers. Lowest-ranked optional definitions can be omitted. |
| `selector_characters` | 4,000 | Remote descriptors in the optional selector state. The full state has a separate 40,000-character ceiling. |
| `calls`, `seconds` | 3, 30 s | Cumulative remote execution across all servers. Per-binding caps and existing reply limits also apply. |
| `result_count`, `result_tokens` | 4, 1,500 | Per-result limits. A binding can set tighter caps. |
| `evidence_tokens` | 3,000 | All retained remote passages and statuses per turn. |
| `context_window`, `reserve_tokens`, `request_bytes` | 32,768, 4,096, 512 KiB | Complete serialised answer request including prior exchanges and cached input. Reserve at least the configured output limit plus 256 tokens. |

For a custom model, set the window to a conservative value no greater than the smallest model window in use. Check the output limits too. For example, a 25,000-token reasoning output limit leaves at most 7,512 estimated input tokens in a 32,768-token window. The estimator counts two printable ASCII bytes per token, rounding up, and one token per non-ASCII byte. It measures the answer client’s JSON encoding, including escaping and wrappers. This is an estimate and a byte guard. Tokenisation and provider-side overhead vary. Increase the reserve for uncertainty.

Each request is checked independently, including follow-ups and reviews. Optional definitions and remote outputs can be omitted to fit. Call IDs and compact status outputs stay paired. Before a direct lookup, Chatbot checks that the question and a minimal call and output pair fit. If the base request cannot fit, Chatbot uses the existing token-limit reply. Peak input occupancy differs from summed input over repeated requests and from `chatbot_open_ai_max_chain_tokens`, which guards reported cumulative usage. See the [measured examples](mcp-verification.md#offline-measurements).

Chatbot removes the leading bot mention when ranking tools, sending a direct lookup and checking evidence. It checks the original message and permissions again before sending retrieved passages to the answering model for another step. If access to those passages has changed, the turn stops. Link correction after a remote lookup uses only the evidence already retrieved.

The formatter preserves upstream order, drops duplicates and invalid rows, and shortens an oversized first passage at a UTF-8 boundary. Only canonical HTTPS source fields on retained rows are trusted. Links in text, omitted rows and local forum links cannot confer remote provenance. Forum search uses its own post checks. Binary content and embedded files are excluded. Remote descriptions and server instructions are never promoted to system instructions. Treat returned text as untrusted.

## Operate and troubleshoot

* **Discovery and review.** Enabling a connection queues a worker refresh. A scheduled worker checks for due servers every five minutes, with refresh due roughly hourly and up to five minutes of jitter. Use **Refresh catalogue** after a change. A successful refresh atomically replaces the snapshot. New tools start unbound. **Select all current** pins the reviewed names and fingerprints as disabled drafts. Empty selection grants nothing. If a tool disappears or its schema or hints change, review it again, adjust the fields, preview, confirm and save. Server labels can change without affecting aliases. To change a permanent alias or the underlying tool, make another binding and remove the old one.
* **Connectivity.** Use a public Streamable HTTP endpoint on HTTPS port 443 with no query, fragment or user information. Use the exact path, including a required trailing slash. Redirects are refused. DNS, address and TLS checks stay active. Check the worker queue, the last successful sync, status and retry time. A rate limit sets a backoff. Chatbot never retries without authentication. Timeout or protocol failure does not replay an ambiguous call. A lost classic session can reconnect once for a reviewed read.
* **Credentials.** Select **None** for anonymous access. For a custom secret header, specify its name, for example `X-Access-Key`, and leave the scheme empty to send just the secret. Reserved routing, content and session headers cannot be overridden. Credentials are encrypted with an authenticated, site-specific key derived from the Rails application key. Store that key securely with protected backups. Re-enter credentials after a key or database-identity change. Editing with a blank secret keeps it. Replace the secret when changing the endpoint. Use **Clear the stored secret and disable this connection** to remove it. Changing endpoint or identity invalidates previous approval.
* **Privacy and diagnostics.** The endpoint receives only its approved arguments. A model-generated argument can include sensitive information from the question. Only connect services permitted to receive it. The answering provider receives retained text. Decision services are separate and optional. Admin diagnostics include identifiers, counts, reasons, usage, bytes and timings. They exclude questions, fixed arguments, secrets and raw documents. Admin samples and excerpts use a two-minute site- and admin-scoped cache. The maintenance worker prunes events older than 14 days while active. Answer API body logging is suppressed while MCP is enabled. Existing optional Inner Thoughts output can show selection and usage, so review its visibility settings.
* **Schema errors.** Use typed object input schemas. Chatbot preserves nested objects, arrays, nullable values, enums, bounded local references and supported nested alternatives. For object alternatives, use fields declared by the wrapper or a matching branch. A `oneOf` input must match exactly one branch. An `anyOf` input can match several. Remote references, recursive expansion, unknown keywords and incompatible schemas fail closed. A server with an unsupported tool can still offer its other compatible tools.
* **Disable or remove.** Turn off `chatbot_mcp_enabled` to stop remote discovery, calls and named MCP rules while retaining the configuration. Ordinary Chatbot and the independent decision settings continue to work. To reset one server, review active scopes, remove dependent rules, then disable and delete it. Deletion removes its stored secret, tools and bindings. Revoke the credential at its issuer as well.
* **Rollback.** Take a database and application-key backup before upgrading. Prefer disabling the feature and retaining its tables when rolling back application code. Before returning to code that predates the provider switch, turn off tool selection and choose the examples strategy or disable blocking to prevent a saved Jev key becoming active. The provider migration preserves the selected value and credentials on reversal. Reversing the MCP table migration destroys the MCP configuration and events. Only do that in a disposable site or after a verified backup. Never roll back unrelated host migrations to remove this feature.

This release supports reviewed read-only tools only. It does not start local processes, accept server-initiated model or user requests, run scripts, or handle per-member OAuth.
