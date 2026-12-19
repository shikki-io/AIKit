#if canImport(ShellKit)

    import CoreKit
    import Foundation

    /// Parsed configuration for a `kind = "cli-subprocess"` provider entry.
    struct CLISubprocessProviderConfig: Sendable, Equatable {

        enum ConfigError: Error, Sendable, Equatable {
            /// The `kind` key was present but did not equal `cli-subprocess`.
            case wrongKind(String)
            /// A required field was missing (or, for `binary`, empty).
            case missingField(String)
            /// A field was present with the wrong shape (e.g. `args_template` not an array of strings).
            case invalidField(String)
        }

        /// The single accepted value for the `kind` field.
        static let kindLiteral: String = AIProviderFamily.cliSubprocess.rawValue

        /// The CLI binary to spawn (e.g. `claude`, `codex`, `aider`).
        /// Looked up via `/usr/bin/env` by the shell executor.
        let binary: String

        /// Positional arguments passed to `binary`, with `{prompt}` and `{model}`
        /// placeholders (see ``ArgsTemplate``). Rendered on each `run(...)`.
        let argsTemplate: [String]

        /// Model name used when the caller does not override it. Resolved
        /// through ``modelAliases`` before rendering.
        let defaultModel: String

        /// Short-name → canonical-id alias map (see ``ModelAliasMap``).
        let modelAliases: ModelAliasMap

        /// Extra environment variables merged into the subprocess env.
        let env: [String: String]

        /// Working directory for the subprocess; `nil` inherits the caller's.
        let cwd: String?

        init(
            binary: String,
            argsTemplate: [String],
            defaultModel: String,
            modelAliases: ModelAliasMap = ModelAliasMap([:]),
            env: [String: String] = [:],
            cwd: String? = nil
        ) {
            self.binary = binary
            self.argsTemplate = argsTemplate
            self.defaultModel = defaultModel
            self.modelAliases = modelAliases
            self.env = env
            self.cwd = cwd
        }

        /// Build a config whose aliases come from the operator's declared models.
        ///
        /// This is the registry-fed path: no alias list travels beside the model table.
        init(
            binary: String,
            argsTemplate: [String],
            defaultModel: String,
            registry: AIModelRegistry,
            env: [String: String] = [:],
            cwd: String? = nil
        ) throws(AIModelRegistryError) {
            self.init(
                binary: binary,
                argsTemplate: argsTemplate,
                defaultModel: defaultModel,
                modelAliases: try ModelAliasMap(registry: registry),
                env: env,
                cwd: cwd
            )
        }

        /// Parse a TOML-shaped table.
        init(dictionary: [String: JSONValue]) throws {
            if case .string(let kind) = dictionary["kind"],
                AIProviderFamily(kind: kind) != .cliSubprocess {
                throw ConfigError.wrongKind(kind)
            }

            guard case .string(let binary) = dictionary["binary"], !binary.isEmpty else {
                throw ConfigError.missingField("binary")
            }

            let argsTemplate = try Self.optional([String].self, "args_template", in: dictionary) ?? []

            guard case .string(let defaultModel) = dictionary["default_model"], !defaultModel.isEmpty else {
                throw ConfigError.missingField("default_model")
            }

            let aliases = try Self.optional([String: String].self, "model_aliases", in: dictionary) ?? [:]
            let env = try Self.optional([String: String].self, "env", in: dictionary) ?? [:]
            let cwd = try Self.optional(String.self, "cwd", in: dictionary)

            self.init(
                binary: binary,
                argsTemplate: argsTemplate,
                defaultModel: defaultModel,
                modelAliases: ModelAliasMap(aliases),
                env: env,
                cwd: cwd
            )
        }

        /// Builds a config from the typed options of a `[[providers]]` row.
        init(options: AICLISubprocessOptions, defaultModel: String) {
            self.init(
                binary: options.binary,
                argsTemplate: options.argsTemplate,
                defaultModel: defaultModel,
                modelAliases: ModelAliasMap(options.modelAliases),
                env: options.environment,
                cwd: options.workingDirectory
            )
        }

        /// The row's CLI fields again, for a caller that holds a config and
        /// needs a settings row.
        var options: AICLISubprocessOptions {
            AICLISubprocessOptions(
                binary: binary,
                argsTemplate: argsTemplate,
                modelAliases: modelAliases.mapping,
                environment: env,
                workingDirectory: cwd
            )
        }

        /// The value at `key`, nil when absent, and a typed error when it has another shape.
        private static func optional<T: Decodable>(
            _ type: T.Type,
            _ key: String,
            in dictionary: [String: JSONValue]
        ) throws -> T? {
            guard let raw = dictionary[key] else { return nil }
            let codec = JSONCodec()
            do {
                return try codec.decode(T.self, from: codec.encode(raw))
            } catch {
                throw ConfigError.invalidField(key)
            }
        }
    }

#endif
