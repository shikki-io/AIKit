# Changelog

## 3.1.0 (2027-01-02): the loaded model, a bounded download

### Added

- **An LM Studio entry with no model uses the model LM Studio has loaded.**
  `LMStudioProvider` asks the host which chat model is resident and sends
  requests to it, so a caller no longer probes LM Studio itself to fill in the
  model name.
- **`URLSessionWeightFetcher.boundedSession()`**, the session
  `ModelWeightLoader` now uses by default: a weights download has a deadline
  instead of hanging forever.

### Fixed

- **AIKitVision no longer hangs** on a stalled weights download.
- **Two tests measured the machine, not the code**: they take an injected
  clock and no longer fail on a busy host.

### Changed

- The last lock primitive in the tests moves to CoreKit's `LockedState`.
- AIKit is wired to the fleet lint.
- CI proves the dependency floors with a fresh resolve, and clones the private
  shi-qa fallback over SSH.

## 3.0.0 (2026-12-31): the provider doors

### Added

- **Streaming is a declared capability**. `AICapabilities`
  gains `.streamingOutput` and `.streamingInput` — two flags, because reading a
  stream back says nothing about writing one in. `HTTPAIProvider` DERIVES
  `.streamingOutput` from its codec's wire rather than asserting it.
- **Warm-up is a declared capability with a public door**.
  `.warmUp`, `AIProvider.warmUp(model:ttl:)` and `WarmingProvider`: a caller
  asks AIKit to hold a model resident instead of wrapping a provider in a
  decorator of its own. A provider that cannot warm says so.
- **Provider health is a door**. `AIProviderHealth` (actor) and
  `AIProviderProbe` (value): multi-provider status WITH the instant each was
  read. A provider nobody probed reports no date rather than a red — unknown is
  not unhealthy.
- **The facade answers which declared providers can actually serve**.
  `AIModelInventory`, `AIProviderInventory` and
  `ProviderRouter.availableProviders(...)`, asked over the OpenAI-compatible
  `/v1/models` every local host serves. `nil` means the question does not apply
  and the provider is KEPT. Ollama's implicit `:latest` matches on either side
  and nowhere else: `llama3:70b-q4` is a different quantisation, not a
  near-enough match.
- **AIKit owns the provider-catalogue vocabulary, not its storage**
  (`ProvidersConfigDocument`, `AgentDriverKind`, `ProviderCatalogueRepository`).
  The document still resolves a stage's provider, a base URL and a server root;
  where the catalogue LIVES is the app's choice, expressed by implementing
  `ProviderCatalogueRepository` — a `RepositoryProtocol` over a `Codable` model.
- **A CLI provider's prompt may go in argv**, and its id need not be a routing
  one.

### Changed (behaviour)

- **A provider that does not declare `.streamingOutput` now refuses
  `stream(request:)`** instead of fabricating a one-chunk stream from
  `complete()`. Migration: declare the flag on any provider of your own that
  streams; the buffered single-chunk default still serves a provider that
  declares it. The audited shipped providers are `HTTPAIProvider` (derived),
  `MLXVideoProvider` and `MLXInProcessProvider` (native, declared);
  `AgentProviderAdapter`, `WhisperCLIProvider` and both Core ML providers do
  not stream and now say so.
- **A backend that ran out of time is not asked twice**, and the ceiling
  interrupts a call in flight rather than only the walk between calls.
- **Provider answers and logs carry no app name.** `CLISubprocessProvider`'s
  errors name the provider by its typed `AIProviderID` rather than a `String`,
  and every logger label is now `aikit.*`. AIKit declares no app-prefixed
  environment key either: a consumer injects its own.

### Removed (source break)

- **`ProviderProfileStore` and the TOML provider file are gone.** The provider
  catalogue is read through `ProviderCatalogueRepository`, which the app
  implements; AIKit carries the model and the protocol, never the store.

  **Migration:** implement `ProviderCatalogueRepository` (`get`/`list`/`save`/
  `delete` plus `document()`) over wherever your catalogue actually lives, and
  pass it where `ProviderProfileStore` used to be constructed. The resolution
  vocabulary is unchanged — it moved onto `ProvidersConfigDocument` itself.
- **`CLISubprocessProvider.Error.budgetExhausted(providerID:spent:cap:)`**, a
  case nothing ever threw. The real one is
  `BudgetLedger.LedgerError.budgetExhausted(provider:spent:cap:)`, which is
  typed by `AIProviderID`.

### Fixed

- **A tool error now states what failed and the remedy, and nothing else.**
  `ToolLoopError`'s descriptions reach the model as a tool result, so they no
  longer carry a product name, a model name or a measurement; an unknown tool
  names the tools that ARE available, or says to answer without one.
- **An inventory probe uses a short bound of its own** rather than a chat
  provider's timeout: liveness is a different question from an answer.
- **The Linux build failed in a dependency, not in AIKit.** SwiftMCP 0.16.0
  through 0.19.0 import CryptoKit unconditionally in `SwiftMCPCore`, and
  CryptoKit does not exist on Linux, so AIKit's Linux build failed whatever its own sources said. The floor is SwiftMCP 0.20.0.

## 2.0.1 (2026-12-28): AIKit builds again for consumers

### Fixed

- **AIKit 2.0.0 did not compile for an app that resolves ShellKit 0.20.0** (#81).
  ShellKit 0.20.0 added an error case that AIKit's `ShellRunner` did not handle,
  and AIKit's own lock file pinned ShellKit 0.19.0, so AIKit's checks stayed
  green while every consumer resolving the newer ShellKit failed to build.
  `ShellRunner` now handles the new case, and the ShellKit floor is 0.20.0.

## 2.0.0 (2026-12-27): prettyJson follows CoreKit

**Source break.** Callers using `prettyJson` or `lessPrettyJson` on an AIKit
type will not compile until they move to CoreKit's `prettyJSON()`.

### Removed (source break)

- **`prettyJson` and `lessPrettyJson` are no longer re-exported** (#78). They
  were inherited from CoreKit's `Encodable` extension, which **CoreKit 0.25.0
  removes**; AIKit re-exported it, so all 50 of its `Codable` types lost both
  members at once — 100 public symbols, among them `AIRequest`, `AIResponse`,
  `AIMessage`, `AITool`, `TokenUsage` and `ModelDescriptor`.

  **Migration:** use CoreKit's `prettyJSON()`. The call sites most affected are
  logging and debugging, where `request.prettyJson` was the common idiom, so the
  number of touched lines is usually larger than the number of types involved.

  AIKit's own source is unchanged by this release: the surface moved because the
  dependency floor did.


## 1.4.0 (2026-12-26): tvOS and visionOS

**Additive.** Two platforms join the declaration; existing callers compile unchanged.

### Added

- **tvOS and visionOS are declared** (#75). A client embedding AIKit next to shikki-chat-mcp no longer has to raise its own floor or drop a platform. `AIKitConsumer` links the public surface for each platform, and the macOS pipeline builds both destinations with `generic/platform=` (no simulator runtime needed). Scope `AIKitApplePlatforms` (4 tests) proves the declaration.

### Dependencies

- NetKit `from: "3.5.0"` (#76), the latest release; the fleet-manifest test table moves with it.

## 1.3.0 (2026-12-24): a journal entry a consumer can construct

**Additive.** The public surface grows by one initialiser; existing callers compile unchanged.

### Added

- **`ToolJournalEntry`'s memberwise initialiser is public** (#72). A public type whose memberwise init is internal cannot be built by anyone outside AIKit, so the type was readable and not writable — `init(from:)` was already public, so a consumer could decode one and never construct one.

  This is why the release is **1.3.0 and not 1.2.1**: adding a public initialiser is new public API, and under semver a patch adds none. It was first cut as a patch and corrected before tagging.

### Changed

- **The MLX load path stays internal.** `MLXHubDownloader` and `TransformersTokenizerLoader`, with their `FileIndex` / `FileTransfer` / `HashProgress` typealiases, inits and methods, were briefly promoted to public on this branch and are reverted. `AIKitPublicSurface` pins `AIKitMLX` to exactly three exports — `AIKitMLX`, `register(into:store:device:downloadPlanner:downloadConsent:)` and `family` — as a deliberate boundary under BR-AIL-21, not a budget to spend.

  The promotion answered a real report: `shikki-client` could not satisfy MLXLMCommon 3.33, which requires a `TokenizerLoader` on *every* `loadModelContainer` overload, and `#hubDownloader()` is no escape because it imports a `HuggingFace` module swift-transformers 1.4.0 does not ship. But the client did not solve it by consuming these types — `ShikkiAppKit/Engine/MLXHubBridge.swift` re-implements the path locally against MLXLMCommon. A sweep of shikki, shikki-client, shikki-chat-mcp and the workspaces found **zero** compile-time consumers; every match is inside a doc comment.

  Whether a later release should expose the load path so that duplicate can be deleted, or whether the local bridge is the sanctioned shape, is an open design question filed as backlog `8656cd2f`. It is deliberately not settled by this release.

### Evidence

Gated at `164b15cf9`: `AIKitPublicSurface` 4/4, `AIKitAll` 853/853, 0 failed, 0 build failures.

## 1.2.0 (2026-12-24): the agent loop budgets its prompt and trims its tool results

**Additive.** The public surface only grows; existing callers compile unchanged.

> **Read before adopting: `ToolLoop.bind` binds only ONE MCP client in a RELEASE build.**
> In a debug build it binds many (measured: 62 tools across three clients = 49 shikki-mcp
> + 7 `shi mcp-serve` + 6 `moto mcp-serve`). In `-c release` every multi-client
> combination fails, and `discover` loses every task-group answer after the first, then
> blames a client with "the client was never asked" — so the client it names is not the
> one that failed. **This is NOT introduced here:** it reproduces against the released
> **1.1.0** tag with two trivial `InProcessMCPToolClient` structs and none of this
> release's code, and #69 does not touch `discover`. The mechanism inside the optimised
> build is not identified. 1.2.0 is simply the first release to ADVERTISE the loop, which
> is why it is called out here rather than left in the issue tracker. A host binding a
> single MCP client is unaffected.

- **A prompt budget and trimmed tool results in `ToolLoop` (PR #69).** The tool prefix is
  budgeted and tool results are trimmed, so a long tool output can no longer crowd out the
  conversation it was fetched for.
- **The W12 budget symbols enter the public allowlist** with their documented shapes;
  `AIKitPublicAPI.txt` is updated.
- **SwiftMCP floor -> 0.15.0**, which ships the stdio tool client.
- **A regression test pins multi-client binding when discovery suspends** — it passes in
  debug, which is the configuration every kagami scope runs.
- **Version.** This is 1.2.0, a minor, because the public surface only grows.

### A gate gap this release exposes, worth more than the bug

Every kagami scope runs **debug**; every shipped artefact is **release**. AIKit has 22
green multi-client binding tests and a shipped loop that cannot bind two clients in the
configuration users get. This class of defect is invisible to the gate by construction,
and the gap is fleet-wide rather than AIKit's. Whatever fixes the binding defect should
bring at least one release-configuration test with it.

## 1.1.0 (2026-12-21): the on-device model uses tools

**Additive.** The public surface only grows; existing callers compile unchanged.

- **Tool specs and tool calls (PR #66).** `AIKitMLX` now passes the request's tools to the model as OpenAI-shaped tool specs (`toolSpecs(for:)`), and returns the model's tool calls: streamed as `AIChunk` values carrying `toolCalls`, and collected into `AIResponse.toolCalls` by `complete()`. Before, MLX dropped tools and tool calls, so a local model could not use tools.
- **`AIChunk.toolCalls`** — an optional `[AIToolCall]`, the last `init` parameter, defaulting to `nil`. `AIKitPublicAPI.txt` is updated.
- **JSON types.** AIKit's JSON type is CoreKit's `JSONValue`; `MLXLMCommon.JSONValue` appears only where MLX hands a tool call's arguments to AIKit.
- **Version.** This is 1.1.0, a minor, because the public surface only grows.

## 1.0.0 (2026-12-19): the hard-coded model catalog is gone

**Breaking.** `ProviderModelCatalog`, `AnthropicFamily` and `HistoricalAnthropicId` are deleted. AIKit now declares no model id and no alias anywhere: a model is data the operator writes, and `AIModelRegistry` resolves it (BR-MD-01, BR-MD-08).

- **Migration.** Replace `ProviderModelCatalog.default.canonical(for: .sonnet5)` with `registry.resolve("sonnet").id`, where the registry is built from the `[models]` and `[aliases]` tables of `providers.toml`. shikki does this through `ShikkiModelRegistry`; a host with no table of its own builds `AIModelRegistry(models:aliases:)` directly. No id the catalog carried is lost — they are declarations now, retired ones included, so a stored cost row still prices.
- **`ModelAliasMap(registry:)`** — a CLI-subprocess provider takes its aliases from the declared models instead of a list travelling beside them. `ProviderConfig.CLISubprocess(binary:argsTemplate:defaultModel:registry:env:cwd:)` is the registry-fed path; the dictionary-fed init stays for a settings row that still carries `model_aliases`.
- **The literal ratchet now walks the whole of `Sources/AIKit`**, not the three registry files, and it strips the declared `AIProviderID` raw values first — so `claude-code` stays a provider kind while `claude-opus-5-5` is a model id that may not be written here.
- **Version.** This is 1.0.0, not 0.14.0: a consumer pinned `from: "0.13.0"` must not absorb a deletion silently, and on a 0.x that pin would have done exactly that.
- **CI.** The macOS jobs take one of the Mac's build slots and skip scopes already green at the same commit; the public-surface test allows 30 minutes for a cold build.

## 0.13.0 (2026-12-18): AIKitAgentRunner, the loop a host runs an agent with

**Additive.** A new product; nothing existing changes for a caller.

- **`AIKitAgentRunner`** — a new library product with its own test target. `AgentLoopRunner.run(prompt:provider:clients:configuration:)` runs a prompt through any `AIProvider` and the tools of any MCP clients under `ToolLoop`, and returns an `AgentLoopOutcome` that is always complete: `terminalReason` (`ToolLoopTerminalReason`), `status` (`completed`, `incomplete`, `failed`), the final text, the transcript entries, the tool-call count and the failure text. A failure is an outcome, never a throw that loses the evidence. `AgentLoopConfiguration` carries the system prompt, sampling, limits and tool grant; `AgentLoopOutcome.configurationFailure(prompt:detail:)` records a run the host could not form.
- **`AgentTranscriptEntry`** — the six entry kinds (`prompt`, `assistant`, `toolCall`, `toolResult`, `toolError`, `error`) with the 8000-character cap announced in the entry, in the JSON shape shikki records today, so a host such as shikki or shikki-client keeps its own workspace tools, seat limits and transcript location and no longer copies the loop.
- **Fleet floor raised:** BackendKit 0.3.0, the release that fixes the 0.2.0 build break.

## 0.12.0 (2026-12-17): the run vocabulary lives here, and an entry that names no model leaves the choice to the server

**Additive.** No API is removed or changed in a way that breaks a caller.

- **`ToolLoopTerminalReason`** — why a tool-loop run ended, as one closed vocabulary (`init(classifying:)` maps a `ToolLoopError`), so a host no longer keeps its own copy of the strings. Public surface regenerated in `AIKitPublicAPI.txt`.
- **An entry that names no model leaves the choice to the server.** `ChatCompletionRequest.model` is optional and `OpenAIChatCodec` omits it when the entry's model is empty, so a single-model server (LM Studio, llama.cpp) answers with the model it has loaded instead of refusing an empty name.
- **The skill and lint gates now run on this repository.** `.shikki/skills-declared.json` declares the four fleet skills and `.swiftlint-ratchet.yml` carries the fleet's six rules with a shrink-only baseline (10 existing sites in 7 files); before this, `shi pre-pr` skipped both here.
- **Fleet floors raised to the latest releases:** CoreKit 0.23.0, ShellKit 0.15.0, SwiftMCP 0.11.0. BackendKit stays at 0.2.0 until 0.3.0 is released.

## 0.11.0 (2026-12-16): model ids live in data, and a real DINOv2 backend

**Additive.** Nothing is removed yet — `ProviderModelCatalog`, `AnthropicFamily` and `HistoricalAnthropicId` still ship and still work. They go in a major, after no consumer names them (BR-MD-08, W5 of the same spec).

- **`AIModelDeclaration` / `AIModelPrice`** — one model as the operator declared it: id, provider, typed capabilities, context window, output budget, price (USD per million tokens, optional) and `retired`. Its initializers are the one validation seam, and `init(from:)` runs the same path, so a decoded declaration cannot be one the typed seam would refuse. The wire keys are snake_case, as a `[models.<id>]` table in `providers.toml` is written.
- **`AIModelCapability`** — the closed vocabulary a caller asks by (`completion`, `embedding`, `transcription`, `tools`, `reasoning`), so nothing matches a model-name prefix to guess what a model does.
- **`AIModelRegistry`** — single-hop resolution of an id or an alias. Injected, never a `static let default`: a default would be a model list living in AIKit again, which is the failure this spec removes (the `fable` alias pointed at a superseded id for weeks because the kit was the thing that had to be edited).
- **`AIModelRegistryError`** — every refusal names the entry and states the remedy, and an unknown name carries the closest declared ids. Nothing ever falls back to another model. Its own type rather than cases on `AIKitError`, because `FallbackEligibility` switches over `AIKitError` to decide whether to ask the next provider, and a misspelt model id has no next provider.
- A source ratchet keeps the three registry files free of any `claude-`, `gpt-` or `gemini-` literal.

### A real DINOv2 backend

#### Added: a real DINOv2 backend, and vision models declared as data

- **`MLXDINOv2Backend`** runs the Hugging Face `Dinov2Model` ViT-S/14 (22M parameters, 384-d) on MLX from `model.safetensors`, with the position embeddings resampled bicubically to the input grid. It conforms to the new **`DINOv2PatchTokenBackend`**, which also returns every patch token (`DINOv2PatchTokens`); `DINOv2Node.embedTokens(image:)` and `DINOv2LayoutAnalyzer.analyze(tokens:)` read them. `MockDINOv2Backend` stays for tests.
- **Vision models are data in the one registry** (spec c6411128): `AIModelCapability.visionEmbedding` (`"vision-embedding"`) and an optional `AIModelDeclaration.source` (`AIModelSource`: `repo`, `file`, `revision`, `sha256`, `size_bytes`). A vision-embedding model without a source, a checksum that is not 64 hex digits or a non-positive size is refused naming the entry. `VisionModelCatalog` is a filter over `AIModelRegistry`, not a second registry. `VisionModelResolver` writes the weights into the Hugging Face cache layout (`blobs/<sha256>`, `snapshots/<commit>/<file>`, `refs/<revision>`), verifying the sha256 before linking.

#### Removed

- `DINOv2ModelDescriptor` and its `.vits14` entry, which pointed at an unpublished CoreML file with a placeholder checksum.

## 0.10.0 (2026-12-15): the tool loop reaches the MCP surface, reasoning models, the 5.5 Claude generation, ShellKit 0.14.0

Minor, additive for a consumer; it raises two requirements: **ShellKit `from: "0.14.0"`** (#41) and **SwiftMCP `from: "0.8.0"`** (#49).

### Added: the tool loop reaches the MCP surface (#49, spec 08782a59 rev 6: transport, W2, W3)

Nothing public is removed: the engine and provider deleted here were internal. **Requires SwiftMCP `from: "0.8.0"`** (a second raised requirement).

- **Transport.** `ToolLoop` binds SwiftMCP's `MCPToolClient`, so one contract serves a stdio child (CLI), HTTP (remote) and `InProcessMCPToolClient` (iOS, no child process). Arguments are typed (`JSONValue`), no longer `[String: String]`. `MCPEngine`, `MCPProvider`, `MCPPresets` and AIKit's own `MCPTool` are deleted: one contract, no duplicate vocabulary (closes the two FIXMEs, backlog 97a377f8 and 534204d0).
- **W2.** `ToolProjection` and `ToolGrant`: the model's `tools` array, bounded by the caller's grant, deterministic; a name is written within what a provider accepts and still routes back; an unprojectable schema is dropped with a named warning.
- **W3.** `ToolLoop.run`: executes `tool_calls` in process, bounded by iterations and a wall clock, a failing call goes back to the model as its result, every call is journalled through CoreKit's `RepositoryProtocol` (an `InMemoryRepository`, or `ToolJournalEntry.files(in:)`, one JSON file per call). `AIKitMLX` refuses a second heavy on-device request with a retry hint (`LocalSeatLimiter`, `MLXProviderError.seatBusy`).
- The loop, its projection, journal and client are public.

### Added: reasoning models (#47)

A model that spends its output budget thinking no longer returns an empty answer without a reason. The typed reply declares `reasoning_content` / `reasoning`; `AIResponse` gains `reasoning` and `finishReason` (stored payloads still decode); thinking is never returned as `content` nor emitted as a stream delta. A provider row declares `reasoning = true`, `max_output_tokens` and `reasoning_effort` (low, medium, high), validated at decode. Empty content with `finish_reason: length` is `AIKitError.reasoningExhaustedOutputBudget`, any other empty answer `AIKitError.emptyAnswer(finishReason:)`; both are fallback-eligible.

### Changed: the Claude catalog (#48)

The current generation: `opus55`, `sonnet55`, `haiku55`, `fable52` and `mythos52` (ids `claude-opus-5-5`, `claude-sonnet-5-5`, `claude-haiku-5-5`, `claude-fable-5-2`); `opus`, `sonnet`, `haiku`, `fable` and their `claude-` spellings resolve to them, and `mythos` / `claude-mythos` are new aliases. A caller that names `.fable51` explicitly stays on 5.1.

### Changed: requirements (#41)

- **ShellKit is required `from: "0.14.0"`**, up from 0.11.0.

## 0.9.0 (2026-12-13): NetKit 3.3.0, the Swift 6.2 toolchain, an in-process tool loop, and a Linux build

Minor, and it raises two requirements a consumer must meet: **NetKit `from: "3.3.0"`** and **a Swift 6.2 toolchain**.

### Changed: requirements (breaking for consumers)

- **NetKit is required `from: "3.3.0"`** (#43), up from 3.2.0. NetKit 3.2.0 to 3.3.0 only adds (typed request bodies, an injected transport, the portable target); no source here changed. A consumer whose manifest says NetKit `from: "2.x"` cannot resolve this release, and one on 3.0 to 3.2 is raised to 3.3.0.
- **`swift-tools-version: 6.2`** and Swift 6.2 approachable concurrency on every target (`NonisolatedNonsendingByDefault`, `InferIsolatedConformances`) (#40). The manifest is unreadable by an older toolchain.

### Added: the in-process tool loop (#37)

An engine can act, not only answer: the tool loop over `MCPEngine` runs inside the process.

### Added: AIKit builds on Linux (#25, epic c8fa126c W5)

A stale dependency graph and four unguarded `URLSession` files are fixed, `ModelDownloader` restarts a failed download on Linux instead of resuming it (Linux Foundation lacks the resume-data API), and a ratchet keeps the package portable. Measured on the pull request: native glibc `swift build --target AIKit` in `swift:6.3-jammy` passes.

**Known limitation:** the static-musl build fails, `Unsupported Platform` in TOMLKit 0.6.0 (it imports its C library only under Darwin, Glibc or ucrt; upstream LebJe/TOMLKit#28 and #32 are open). The Linux tests and an x86_64 build were not run.

### Lint

`@unchecked Sendable` is refused, the fleet base rule `unchecked_sendable_annotation` (#38).

## 0.8.1 (2026-12-08): an on-device model must fit with its KV cache and system headroom

### Fixed (#22, brought to `develop` by #34)

- **iOS memory budget:** the free memory a model may use now keeps headroom for the system, not only the process ceiling. An 8 GB iPad with an 8 GB process ceiling refused nothing and was killed for `vm-pageshortage`; it now refuses an 8B model and still takes a 3B.
- **KV cache counted:** a model's footprint is its weights plus the KV cache for its context plus overhead, read from `config.json`.
- **MLX:** a local or downloaded snapshot is measured before any of it is mapped.

## 0.8.0 (2026-12-08): an agent CLI launches through AIKit

### Added (#31)

- **`AgentProcessDriver`** (macOS and Linux): launches an agent CLI through ShellKit from an `AgentProcessLaunch` (arguments, working directory, environment, timeout, label) and returns a `SpawnedAgentProcess` whose `outcome()` is awaited.
- **`AgentProcessTracking`:** inject your own ledger; it hears `didSpawn(pid:label:)` and `didExit(pid:)`.
- **`AgentProcessError`** for a launch that yields no process.

Not in this release: the on-device memory-headroom fix (#22), which is merged into the AIKitVision branch (#20) and is not on `develop`.

## 0.7.0 (2026-12-06): one AI layer on macOS and iOS, current MLX, a verified model store

Two PRs. The public surface is listed in `AIKitPublicAPI.txt`; a test fails when the build exports something it does not list.

### Added: the AI layer (#18)

- **iOS:** `AIKit` builds for iOS. ShellKit is linked on macOS and Linux only.
- **One request:** `AIRequest` carries inputs by URL or data, `AIResponse` names the provider that answered, and `providerID` is required.
- **Provider families:** `OpenAIProvider` serves LM Studio, `AgentProviderAdapter` joins CLI backends to the router, and `AIProviderFamily` is the one list of provider types.
- **Wire standards:** OpenAI chat and responses, Anthropic messages and LM Studio native, each a NetKit `EndPoint` tested against captured replies.
- **Fallback:** `ProviderRouter` keeps every attempt's error and moves on only when `FallbackEligibility` allows.
- **Voice:** a transcription is an `AIRequest` with audio input, through `WhisperCLIProvider` on macOS and Core ML on iOS.
- **On-device MLX:** `AIKitMLX`, an optional product.
- **Models:** `ModelHub` and a verified model store.
- **Documentation:** a DocC catalog, two diagrams in the README and a compiled examples suite.
- **Dependencies:** every minimum is the latest release (CoreKit 0.19.0, NetKit 3.2.0, ShellKit 0.11.0).

### Fixed: a child process no longer waits on the parent's stdin (#28)

`ShellRunner.run` and `stream` launched children without a stdin, so a child that read it waited on the parent's descriptor until its deadline. Both now go through ShellKit's `TimedShellExecutor` (stdin `/dev/null`, a hard timeout, default 3600 s) and `commandExists` through `ExecutableResolver`. A ratchet keeps bare `Process()` out of `Sources/`. `stream` takes the concrete executor because ShellKit 0.11.0 drops streamed output through `ShellExecutorProtocol`.
