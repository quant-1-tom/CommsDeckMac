# Provider terms register (SCHED-05)

Record for board task **SCHED-05 · Record current terms, review date, and
restrictions for each enabled provider**.

- **Review date (all rows):** 2026-12-06. Re-review by 2027-03-06, or sooner
  when a provider changes its terms page.
- **Scope:** the six seats with code wired in Comms Deck: Claude, Codex, Grok,
  Vibe, Devin (all answer notes) and Gravity (sign-in only). See
  [PROVIDER_ROLES.md](PROVIDER_ROLES.md) and
  [CAPABILITY_MATRIX.md](CAPABILITY_MATRIX.md). Lumo is a catalog seat with no
  runner, so it is out of scope.
- **Method:** I read the providers' public docs and legal pages on the review
  date. Quoted text is copied from the page named in the same row. If a page
  could not be fetched, or did not say anything on a point, the cell says
  **Not verified** and gives the reason. Third-party news coverage is never
  used as a term. Where it is mentioned, it is marked *secondary, unverified*.
- **No code was changed.** The flows under "Flows that should be disabled"
  are recommendations only. None of them was disabled in this pass.

## Summary

| Provider | Supported interface (as Comms Deck uses it) | Comms Deck usage | Review date | Primary source |
| --- | --- | --- | --- | --- |
| Claude | **Supported, with conditions.** The owner signs in to the unmodified `claude` CLI with their own subscription, and the sign-in runs through Anthropic's own flow. | Answer, pilot, orbital, suborbital | 2026-12-06 | https://code.claude.com/docs/en/legal-and-compliance |
| Codex | **Supported.** Sign in with ChatGPT to the official `codex` CLI. API keys are the "recommended default for automation". | Answer, pilot, orbital, suborbital | 2026-12-06 | https://learn.chatgpt.com/docs/auth |
| Grok | **Supported interface. Consumer terms not verified.** The official `grok` CLI with browser or device-code sign-in. | Answer, pilot, orbital, suborbital | 2026-12-06 | https://docs.grok.com/build/overview |
| Vibe | **Supported.** The official `vibe` CLI with browser sign-in to a Mistral account. | Answer, orbital, suborbital | 2026-12-06 | https://docs.mistral.ai/vibe/code/cli/api-keys-profiles |
| Devin | **Supported interface. Plan eligibility not verified.** The official `devin` CLI with `devin auth login`. | Answer, orbital, suborbital | 2026-12-06 | https://docs.devin.ai/cli |
| Gravity (Google Antigravity) | **Supported for `agy` sign-in. Unsupported for the legacy `gravity` binary.** Antigravity's terms allow the unmodified harness to run headless or as a subagent. Comms Deck has no runner yet. | Sign-in only. Unsupported for every role. | 2026-12-06 | https://antigravity.google/terms |

## Claude (Anthropic)

- **Review date:** 2026-12-06
- **Sources:** https://code.claude.com/docs/en/legal-and-compliance (no
  last-updated date on the page); it links to
  https://www.anthropic.com/legal/consumer-terms,
  https://www.anthropic.com/legal/commercial-terms and
  https://www.anthropic.com/legal/aup. I did not fetch those three linked pages
  separately.
- **Supported interface:** **Supported, with conditions.** Comms Deck runs the
  owner's installed `claude` CLI. Sign-in uses `claude auth login` (from
  `ClaudeCLI.swift:97`). The page says the following "does not … prevent an end
  user from signing in to the unmodified Claude Code binary with their own
  Claude subscription."
- **Auth terms:** "OAuth authentication is intended exclusively for purchasers
  of Claude Free, Pro, Max, Ultra, Team, and Enterprise subscription plans and
  is designed to support ordinary use of Claude Code and other native Anthropic
  applications." "Developers building products or services that interact with
  Claude's capabilities, including those using the Agent SDK, should use API key
  authentication." "Anthropic does not permit third-party developers to offer
  Claude.ai login into their own applications, or to route requests through
  Free, Pro, Max, or Ultra plan credentials on behalf of their users. Moreover,
  developers may not collect, store, or intermediate Claude.ai credentials or
  session tokens — sign-in to a Claude account must complete through
  Anthropic's own flow."
- **Account-usage limits:** "Advertised usage limits for Pro, Max, and Ultra
  plans assume ordinary, individual usage of Claude Code and the Agent SDK."
  The page gives no figures.
- **Commercial restrictions:** "preinstalling or running Claude Code in your
  products or services … requires agreeing to our Commercial Terms of Service"
  plus these conditions:
  - The binary must not be modified.
  - No authentication method may be removed.
  - "Customers may not pay for, resell, or intermediate Claude usage on their
    end users' behalf."
  - The Claude Code or Anthropic name and logo may not be used "as part of your
    own product, feature, or company name … or in a way that suggests Anthropic
    built, endorses, or is partnered with your product". Plain-text "runs Claude
    Code" is allowed.
- **Enforcement:** "Anthropic reserves the right to take measures to enforce
  these restrictions and may do so without prior notice."

## Codex (OpenAI)

- **Review date:** 2026-12-06
- **Sources:** https://learn.chatgpt.com/docs/auth (the redirect target of
  https://developers.openai.com/codex/auth);
  https://help.openai.com/en/articles/11369540-using-codex-with-your-chatgpt-plan;
  https://help.openai.com/en/articles/11369540-codex-usage-limits.
- **Supported interface:** **Supported.** The docs list "Sign in with ChatGPT
  for subscription access" and "Sign in with an API key for usage-based
  access". Comms Deck uses the ChatGPT sign-in through `codex login`
  (`CodexCLI.swift`).
- **Auth terms:**
  - "Use API key authentication for programmatic Codex CLI workflows, such as
    CI/CD jobs." "API keys are still the recommended default for automation."
  - "treat `~/.codex/auth.json` like a password … Don't commit it, paste it into
    tickets, or share it in chat."
  - "Don't expose Codex execution in untrusted or public environments."
  - The auth page does not discuss third-party apps using the credentials.
- **Account-usage limits:**
  - "Codex is included across ChatGPT plans, including Free and Go." Codex
    Cloud is not included with Free or Go.
  - Codex uses "a shared allowance and credit pool". It has 5-hour and weekly
    windows. The help pages give no figures and point to Settings > Usage or
    `/status`.
  - Eligible Plus and Pro users can buy extra credits.
- **Commercial restrictions:** Signing in with a ChatGPT account means "the
  ChatGPT Terms of Use and Privacy Policy" apply. Business, Enterprise and
  Education accounts are covered by their own services agreement. For Plus and
  Pro, "Conversations may be used to improve models unless you turn off
  training." **Not verified:** any ChatGPT Terms of Use clause on scripted or
  automated use of a ChatGPT sign-in. I did not fetch the Terms of Use page.

## Grok (xAI)

- **Review date:** 2026-12-06
- **Sources:** https://docs.grok.com/build/overview;
  https://raw.githubusercontent.com/xai-org/grok-build/main/crates/codegen/xai-grok-pager/docs/user-guide/02-authentication.md;
  https://x.ai/legal/terms-of-service (**returned HTTP 403** to both WebFetch
  and curl on the review date, so it could not be read).
- **Supported interface:** **Supported (interface only).** The documented
  sign-in methods are browser login, `grok login --device-auth`, enterprise
  OIDC, an external auth provider, and an API key. Comms Deck uses
  `grok login --device-auth` (`GrokCLI.swift:16`). Headless `grok -p` is
  documented for "scripts, automation, and connecting Grok to other apps".
- **Auth terms:**
  - "For CI/CD, automation, or environments without browser access, use an API
    key from console.x.ai."
  - Tokens are stored in `~/.grok/auth.json` with "owner-only permissions
    (`0600` on Unix)".
- **Account-usage limits:** **Not verified.** The docs only say "`/usage` shows
  your credit usage". The docs page I read does not name the plans that include
  Grok Build. Its only requirement is "A SpaceXSI account to sign in with, or an
  API key."
- **Commercial restrictions:** **Not verified.** The consumer Terms of Service
  page was blocked (HTTP 403). Search snippets of older archived versions
  mention bans on bots and scraping (*secondary, unverified*). They are not
  recorded here as current terms.

## Vibe (Mistral AI)

- **Review date:** 2026-12-06
- **Sources:** https://docs.mistral.ai/vibe/code/cli/api-keys-profiles;
  https://legal.mistral.ai/terms (an index page only, with links to the
  EU/ROW consumer terms, Commercial Terms, Additional Product Terms and Usage
  Policy; I did not fetch those documents).
- **Supported interface:** **Supported.** "Browser-based sign-in is enabled by
  default" for Mistral-provider configs. Comms Deck runs `vibe --setup` and
  removes `MISTRAL_API_KEY` from the environment (`VibeCLI.swift:16,52,66`).
- **Auth terms:**
  - The API-key route stays useful for "non-Mistral providers, automation,
    troubleshooting". The page lists automation as an API-key use case but does
    not forbid account sign-in for it.
  - Credentials are kept in the OS keyring, or in `~/.vibe/.env` ("readable
    only by you").
- **Account-usage limits:**
  - "Pay-as-you-go is off by default."
  - With pay-as-you-go off, Vibe Code can stop once included monthly usage runs
    out, until the next billing period.
  - Free mode includes only the Vibe allowance. Pro, Education and Team plans
    include both the Vibe and API allowances.
  - Some Pro plans bought through partners cannot enable pay-as-you-go.
  - The page publishes no figures.
- **Commercial restrictions:** **Not verified.** The clause text of the
  consumer and commercial terms was not fetched. Third-party reports of a "fair
  usage" note on the pricing page are *secondary, unverified*.

## Devin (Cognition)

- **Review date:** 2026-12-06
- **Sources:** https://docs.devin.ai/cli;
  https://cognition.com/legal/platform-terms-of-service (last updated
  2026-11-16); https://cognition.com/aup (last updated 2026-06-30);
  https://docs.devin.ai/admin/billing/acu-limits.md.
- **Supported interface:** **Supported (interface).** Devin CLI is "a local
  coding agent that runs directly in your terminal". Automation is shown as
  `devin -- <prompt>`. Comms Deck uses `devin auth login` (`DevinCLI.swift:5,48`).
- **Auth terms:**
  - The CLI docs page does not describe auth.
  - Platform Terms §5.1: "You are solely responsible for maintaining the
    confidentiality of your account and password."
  - AUP: "You may not provide any other user access to your account or account
    credentials."
- **Account-usage limits:**
  - Budgets "control Agent Compute Unit (ACU) consumption". Limits apply at
    account, pool and per-user level.
  - AUP: "Users must adhere to any usage limits specified in their subscription
    or licensing agreement."
  - **Not verified:** which individual plans include the CLI. The docs page I
    read names only the Desktop-bundled install, for "Legacy Windsurf
    Enterprise and Devin Enterprise plans".
- **Commercial restrictions:**
  - Platform Terms §2.1: "for your internal business purposes only".
  - §2.3(iii): no use "to create or develop any competing products or services".
  - §2.3(iv): no making the Services available "to anyone other than Authorized
    Users".
  - §2.6: use is subject to the AUP.
  - AUP: "You must not use the Services to autonomously interact with systems or
    services in a manner that violates" those systems' terms. "You are
    responsible for all actions taken by the Services on your behalf." "Users
    must not … sell, or resell any portion of our Services."

## Gravity (Google Antigravity)

- **Review date:** 2026-12-06
- **Sources:** https://antigravity.google/terms (Additional Terms, clause 6; no
  last-updated date on the page); https://antigravity.google/docs/plans.
  https://antigravity.google/faq returned HTTP 404.
- **Identity:** Comms Deck labels this seat Google Antigravity
  (`OutboundDisclosure.swift:37`). It installs from
  `https://antigravity.google/cli/install.sh` (`CLIInstallCommands.swift:28`)
  and prefers the `agy` binary (`GravityCLI.swift:36-47`).
- **Supported interface:**
  - **`agy`: supported.** The terms permit "running the unmodified Antigravity
    harness through its supported interfaces", including "using the Antigravity
    CLI in headless mode" and "calling it as a tool or subagent from another
    harness".
  - **Legacy `gravity` binary: unsupported.** Comms Deck falls back to it when
    `agy` is absent, using `login --no-browser`, `GRAVITY_API_TOKEN` and the
    `gravity-cli` keychain entry (`GravityCLI.swift:5-14,62-64`). I found no
    public Google doc for that binary, command or variable.
  - **Comms Deck use today:** sign-in only, unsupported for every role
    (`SignInSeat.swift:12-22`).
- **Auth terms:**
  - Prohibited: "using entitlements or credentials (such as OAuth tokens)
    provided by the Antigravity service … directly within third-party software,
    tools, or services outside the official Antigravity runtime."
  - Comms Deck never asks for the token (`GravityCLI.swift:9-10`).
- **Account-usage limits:**
  - Google AI Ultra: "The highest, most generous quota, refreshed every five
    hours" and "The highest weekly rate limits".
  - Paid Google AI Pro: "A high, generous quota, refreshed every five hours until
    the weekly limit is reached".
  - Free and Google AI Plus: "A meaningful quota, refreshed weekly".
  - The page publishes no figures.
- **Commercial restrictions:**
  - Prohibited: "sharing, pooling, or reselling individual entitlements across
    multiple users".
  - "Violations may result in suspension of your Antigravity access with an
    appeal path for re-enablement." The page says this does not affect the
    broader Google account.
  - Individual accounts use "terms derived from Google's Terms of Service".
    Trials use the Google One Terms of Service.
  - *Secondary, unverified:* press quotes an FAQ line, "Wrapping agy inside
    third-party coding agents or applications … is not supported under consumer
    plans". The FAQ page returned 404, so I could not confirm it, and it
    conflicts with the subagent permission in the terms.

## Flows that should be disabled (NOT disabled in this pass)

These are recommendations only. No Swift was edited and no flow was turned off
in SCHED-05. Each one needs its own board task.

1. **Gravity legacy `gravity` binary fallback** (`GravityCLI.swift:44-46,62-64`).
   It runs `gravity login --no-browser` and handles `GRAVITY_API_TOKEN`, but no
   public Antigravity doc covers either. Recommendation: accept only `agy` until
   the binary is identified.
2. **Release builds that install or run Claude Code for other users**
   (REL-01 distribution plus `CLIInstallCommands`). The Claude page says that
   "running Claude Code in your products or services" requires the Commercial
   Terms. Recommendation: gate the public distribution of the Claude seat until
   the owner confirms which terms apply. Running it on the owner's own Mac,
   with their own sign-in, is allowed as written.
3. **Claude pilot plus orbital fan-out on a consumer subscription.** Advertised
   limits "assume ordinary, individual usage". Recommendation: cap or warn
   before unattended multi-orbital runs on the Claude seat, or offer an API-key
   mode. Not a prohibition, but a usage-limit risk.
4. **Codex orbital full-access flag** (`CodexFullAccess.swift:8-19`). OpenAI
   says "Don't expose Codex execution in untrusted or public environments".
   Recommendation: keep it off by default (it is today) and consider removing
   it.
5. **Devin orbitals with GitHub access.** The Cognition AUP holds the user
   responsible for autonomous actions and bars autonomous interaction that
   breaks the target system's terms. The Platform Terms are for "internal
   business purposes only". Recommendation: keep Devin's GitHub switch off by
   default until the owner confirms their Devin plan covers this use.
6. **Grok seat in any distributed release.** The xAI consumer terms could not
   be read (HTTP 403). Recommendation: hold public distribution of the Grok
   seat until the terms are reviewed by hand.

## Open items

- Read by hand the xAI consumer terms (blocked), the Mistral EU/ROW consumer
  and commercial terms, the ChatGPT Terms of Use and the Antigravity FAQ, then
  replace each **Not verified** cell.
- Confirm which Devin plans include the CLI, and which Grok plans include Grok
  Build.
