import Foundation
import PlatformKit

/// What the composer's model menu offers for one Agent, and the pair each
/// pick makes. A value, so every rule here is tested without a screen.
public struct ModelMenu: Equatable, Sendable {
    public let catalog: ModelCatalog
    public var pair: SessionPair?

    public init(catalog: ModelCatalog, pair: SessionPair?) {
        self.catalog = catalog
        self.pair = pair
    }

    public var harness: String { pair?.harness ?? catalog.defaultHarness }

    /// The providers that listed models this harness can run.
    public var providers: [ModelCatalog.Provider] {
        catalog.providers.filter {
            $0.status == "listed" && $0.harnesses.contains(harness) && !models(of: $0).isEmpty
        }
    }

    public func models(of provider: ModelCatalog.Provider) -> [ModelCatalog.Model] {
        provider.models.filter { $0.harnesses.contains(harness) }
    }

    /// The provider in use: the one picked, else the one that lists the
    /// model, else the first.
    public var provider: ModelCatalog.Provider? {
        providers.first { $0.connectionId == pair?.provider }
            ?? providers.first { provider in models(of: provider).contains { $0.name == pair?.model } }
            ?? providers.first
    }

    public var models: [ModelCatalog.Model] { provider.map(models(of:)) ?? [] }

    public var model: ModelCatalog.Model? { models.first { $0.name == pair?.model } }

    /// The harness's per-session settings other than the model, such as
    /// thinking. The permission mode is not a model choice and stays out.
    public var settings: [ModelCatalog.Option] {
        guard let harness = catalog.harnesses.first(where: { $0.name == harness }) else { return [] }
        let offered = Set(harness.sessionSettings ?? [])
        return (harness.harnessConfigCatalog?.options ?? []).filter {
            $0.id != "model" && $0.category != "mode" && $0.subagents != true && offered.contains($0.id)
                && $0.choices.count > 1
        }
    }

    public func value(of option: ModelCatalog.Option) -> String? {
        pair?.settings?[option.id] ?? option.default
    }

    public var isEmpty: Bool { providers.isEmpty }

    /// The line the composer shows: the model, then its provider.
    public var title: String {
        let name = model.map { Self.label($0) } ?? pair?.model.map { Self.label(upstreamId: $0) }
        return [name ?? "Model", name == nil ? nil : provider?.displayName]
            .compactMap { $0 }.joined(separator: " · ")
    }

    // MARK: Picks

    public func picking(model: ModelCatalog.Model) -> SessionPair {
        SessionPair(
            harness: harness, provider: provider?.connectionId, model: model.name, settings: pair?.settings)
    }

    /// Moves to another provider, on the same model where it lists it.
    public func picking(provider next: ModelCatalog.Provider) -> SessionPair {
        let offered = models(of: next)
        let same = offered.first { $0.upstreamId == model?.upstreamId }
        return SessionPair(
            harness: harness, provider: next.connectionId, model: (same ?? offered.first)?.name,
            settings: pair?.settings)
    }

    public func picking(_ value: String, for option: ModelCatalog.Option) -> SessionPair {
        var settings = pair?.settings ?? [:]
        settings[option.id] = value
        return SessionPair(
            harness: harness, provider: provider?.connectionId, model: pair?.model ?? models.first?.name,
            settings: settings)
    }

    // MARK: Names

    public static func label(_ model: ModelCatalog.Model) -> String { label(upstreamId: model.upstreamId) }

    /// A model id as a name: `inkling-small-2` reads "Inkling Small 2" and
    /// `claude-opus-5-5-20260101` reads "Claude Opus 5.5".
    public static func label(upstreamId: String) -> String {
        let id = upstreamId.split(separator: "/").last.map(String.init) ?? upstreamId
        var words: [String] = []
        var lastWasVersion = false
        for token in id.split(whereSeparator: { $0 == "-" || $0 == "_" }).map(String.init) {
            let digits = token.allSatisfy(\.isNumber)
            if digits && token.count >= 6 || token == "latest" { continue }
            if digits && token.count <= 2 && lastWasVersion, let last = words.popLast() {
                words.append(last + "." + token)
            } else if token.count <= 3 && token.lowercased() == "gpt" {
                words.append("GPT")
            } else {
                words.append(token.prefix(1).uppercased() + token.dropFirst())
            }
            lastWasVersion = digits && token.count <= 2
        }
        return words.isEmpty ? upstreamId : words.joined(separator: " ")
    }
}
