# Changelog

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
