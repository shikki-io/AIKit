import Foundation
import NetKit

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

// MARK: - ProviderHealthCheck

/// Quick ping to verify a provider endpoint is alive and responsive.
/// Used to pre-check availability before routing prompts.
struct ProviderHealthCheck: Sendable {

    // MARK: - Result

    /// Result of a health check ping.
    struct HealthStatus: Sendable, Equatable {
        /// Whether the provider is reachable.
        let available: Bool
        /// Round-trip latency in milliseconds (nil if unavailable).
        let latencyMs: Double?
        /// Human-readable status message.
        let message: String
    }

    // MARK: - Check

    /// Ping a provider's server root to check availability.
    static func check(baseURL: String, timeout: TimeInterval = 5) async -> HealthStatus {
        let request: URLRequest
        do {
            let address = try AIServerAddress(validating: baseURL)
            request = try URLSessionHTTPTransport(timeout: timeout)
                .createRequest(endPoint: try OpenAIEndPoint.models(address: address, credential: nil))
        } catch {
            return HealthStatus(
                available: false,
                latencyMs: nil,
                message: AIProviderAttempt.describe(error)
            )
        }

        let start = ContinuousClock.now

        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            let elapsed = Self.milliseconds(since: start)

            guard let httpResponse = response as? HTTPURLResponse else {
                return HealthStatus(available: false, latencyMs: nil, message: "Non-HTTP response")
            }

            if (200...299).contains(httpResponse.statusCode) {
                return HealthStatus(
                    available: true,
                    latencyMs: elapsed,
                    message: "OK (\(Int(elapsed))ms)"
                )
            } else {
                return HealthStatus(
                    available: false,
                    latencyMs: elapsed,
                    message: "HTTP \(httpResponse.statusCode)"
                )
            }
        } catch {
            return HealthStatus(
                available: false,
                latencyMs: nil,
                message: "Connection failed: \(error.localizedDescription)"
            )
        }
    }

    /// Milliseconds elapsed since `start` on the continuous clock.
    private static func milliseconds(since start: ContinuousClock.Instant) -> Double {
        let components = (ContinuousClock.now - start).components
        return Double(components.seconds) * 1000.0
            + Double(components.attoseconds) / 1_000_000_000_000_000.0
    }
}
