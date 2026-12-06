# Architecture

How a request travels from a settings row to a model and back.

## Layers

| Step | Type | Job |
|---|---|---|
| Settings | ``AIProviderSettings`` | The `[[providers]]` rows the host wrote, validated once |
| Construction | ``AIProviderFactory`` | One row becomes one ``AIProvider``; credentials come from a closure the host passes |
| Routing | ``ProviderRouter`` | Chooses and orders providers, and falls back |
| Wire | an endpoint enum per API | Path, method and body for each route, as NetKit `EndPoint` values |

``AIKitAssembly`` registers the same pieces in a CoreKit `Container`.

## Saving settings

A host that lets a user pick a model edits rows through ``AIProviderRepository``, takes `settings()` and calls
``AIProviderSettings/write(to:)`` with its own file. The file is replaced; comments in it are not kept.

## Providers

``AIProvider`` is the one protocol: `complete(request:)`, `stream(request:)`, an identifier, capabilities and a status.
A row's ``AIProviderFamily`` decides what is built.

| Family | Wire |
|---|---|
| `openai-chat`, `openai-responses` | HTTP, OpenAI-shaped (LM Studio, `mlx_lm.server` and cloud APIs) |
| `anthropic-messages` | HTTP, Anthropic |
| `lmstudio-native` | HTTP, LM Studio's own REST API |
| `cli-subprocess` | A command-line agent, where the platform has subprocesses |
| `mlx-in-process` | Swift MLX in the host's process, from the `AIKitMLX` product |
| `coreml` | Core ML; unit-tested only, not yet run on a device |

## Roles and profiles

AIKit has no role or profile type. A caller expresses a role as the `topic` of an ``AIRoutingPolicy`` and ranks provider
identifiers per topic; the vocabulary of topics stays the caller's.

## Endpoints

Each HTTP API is one enum conforming to NetKit's `EndPoint`, so route strings live in one place per API. A body is
encoded before the endpoint exists: if it cannot be encoded, the call throws and nothing is sent. Server addresses are
``AIServerAddress`` values: a server root with no path, never a default.

## The local-first chain

Local-first is an order, not a mode: list the local rows first. `routeWithFallback(request:)` asks providers in order and
moves on only when ``FallbackEligibility`` allows it.

- It moves on for an unreachable host, a timeout, an unavailable engine, a missing model, an unsupported request, a
  request that failed, and HTTP 408, 429 or 5xx.
- It stops for other HTTP statuses, an empty or undecodable reply, bad settings and a download that needs consent.

``ProviderRouter/candidates(for:policy:providers:)`` filters by capability, device and readiness and says why each
provider was rejected.

## MLX or HTTP

- **HTTP** reaches a model another process serves, on this machine or on the network. It needs a row with an `address`.
- **In-process MLX** loads weights inside the host on Apple silicon. Add the `AIKitMLX` product and pass your factory
  through `AIKitMLX.register(into:store:device:downloadPlanner:downloadConsent:)`. A device that cannot hold the model is
  refused with `engineUnavailable`, so the chain moves on.

## Public API

Every exported symbol is listed in `AIKitPublicAPI.txt` at the package root. A test fails when the build exports
something the file does not list; `scripts/public-api.sh --write` regenerates it.

## Not covered yet

AIKit has no public embedding call on this branch: `/v1/embeddings` is declared as a route and nothing calls it.
