# ``AIKit``

One layer for every model a host talks to: on-device, on the local network, behind a command line, or in the cloud.

## Overview

A host writes its providers in a settings document, builds them with ``AIProviderFactory``, and asks a
``ProviderRouter``. AIKit names no server, model, credential or storage location of its own: the host does.

## Topics

### Guides

- <doc:Architecture>
- <doc:Examples>

### Providers and settings

- ``AIProvider``
- ``AIProviderSettings``
- ``AIProviderEntry``
- ``AIProviderFamily``
- ``AIProviderFactory``
- ``AIProviderRepository``
- ``AIKitAssembly``

### Requests and replies

- ``AIRequest``
- ``AIMessage``
- ``AIResponse``
- ``AIChunk``
- ``AIKitError``

### Routing

- ``ProviderRouter``
- ``AIRoutingPolicy``
- ``AIRoutingPlan``
- ``AIProviderOutcome``
- ``FallbackEligibility``

### Local models

- ``ModelStore``
- ``LocalModelStore``
- ``ModelDownloadPlanner``
- ``DeviceCapability``
- ``AIKitPaths``
