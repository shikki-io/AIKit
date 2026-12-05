# AIKit

AI provider abstraction layer.

## Installation

Add to your `Package.swift`:

```swift
.package(url: "https://github.com/shikki-io/AIKit", branch: "develop")
```

Depends on CoreKit, NetKit, ShellKit and TOMLKit; `AIKitMLX` adds MLX.

## Documentation

The DocC catalog in `Sources/AIKit/AIKit.docc` explains the architecture (settings, factory, router, endpoints, the
local-first chain, MLX or HTTP), the public API and the compiled examples.

## Providers

`Sources/AIKit/Providers/` holds the dependency-free provider-parsing family:

- `ProviderModelCatalog` / `AnthropicFamily` — SSoT for canonical model ids and alias resolution.
- `ModelAliasMap` — short-name → canonical-id lookup used by CLI-subprocess providers.
- `ArgsTemplate` — placeholder substitution for CLI argument templates.
- `CLISubprocessProviderConfig` — parses a `kind = "cli-subprocess"` provider config entry.
- `StreamParsing` / `StreamEvent` — the normalized event vocabulary CLI stream parsers emit into.
- `ClaudeCodeStreamJSONParser`, `CursorTextParser`, `AiderMixedParser` — per-vendor stdout parsers.
- `ProviderHealthCheck` — lightweight reachability ping for HTTP-based providers.

## License

Apache-2.0 — see [LICENSE](LICENSE) and [NOTICE](NOTICE).
