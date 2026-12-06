# Examples

Each block below is compiled and run by `UsageExamples` in the test target.

## Build a router from settings

Rows keep the order of the document, so write the local ones first. The credential closure is the host's secret store.

```swift
let settings = try AIProviderSettings.parse(toml: toml, file: "ai.toml")
let factory = AIProviderFactory(credentials: { reference in "resolved-by-the-host:\(reference)" })
let providers = try factory.makeAll(settings)
let router = ProviderRouter(providers: providers.providers)
```

## A completion, local first

```swift
let router = ProviderRouter(providers: [studio, claude])
let request = AIRequest(messages: [AIMessage(role: .user, content: "Summarise this diff.")])
let response = try await router.routeWithFallback(request: request)
```

## A fallback chain

The local server is unreachable, so the next provider answers.

```swift
studio.shouldThrow = URLError(.cannotConnectToHost)
let router = ProviderRouter(providers: [studio, claude])
let request = AIRequest(messages: [AIMessage(role: .user, content: "Hello")])
let response = try await router.routeWithFallback(request: request)
```

## Choose a provider by role

```swift
let router = ProviderRouter(providers: [studio, claude])
let request = AIRequest(messages: [AIMessage(role: .user, content: "Review this change.")])
let policy = AIRoutingPolicy(
    topic: "review",
    topicRanking: ["review": ["claude", "studio"], "draft": ["studio", "claude"]])
let plan = await router.candidates(for: request, policy: policy)
let response = try await router.routeWithFallback(request: request, providers: plan.selected)
```
