import AgentsModels

public extension AgentOperation {
    /// The result of validating the final, trimmed composer text on submission.
    enum Validation: Sendable {
        /// Send the encoded answer to the workflow and show only the label in chat.
        case valid(response: Response, displayText: String)
        /// Preserve the draft and show this message until the user edits it.
        case invalid(String)
    }

    /// The composer's behavior while this custom request is active.
    enum Composer: Sendable {
        /// Send ordinary messages under the session's pending choice policy.
        case ordinaryMessages

        /// Require an answer from the custom view. The draft stays intact until a send starts.
        case disabled

        /// Derive editable suggestions locally from the request. The SDK filters
        /// them while typing. Only Send invokes the validator, after any prompt
        /// change confirmation. Both closures run synchronously on the main actor.
        case response(
            suggestions: @MainActor @Sendable (Request) -> [String],
            validate: @MainActor @Sendable (Request, String) -> Validation
        )

        /// Validate a typed answer on Send without providing suggestions.
        public static func response(
            validate: @escaping @MainActor @Sendable (Request, String) -> Validation
        ) -> Self {
            .response(suggestions: { _ in [] }, validate: validate)
        }
    }
}
