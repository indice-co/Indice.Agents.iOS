# Agents.iOS

**Write code for visual comprehension.** A quick glance at a type, function or view should reveal
its structure, responsibilities and relationships. A sizable block should read like a table of contents.

**Consider the surrounding code.** A line that reads well in isolation may interrupt the flow
of the block. Apply these conventions to new and meaningfully changed code. Keep unrelated
formatting out of the diff.

## Repository boundaries

- `AgentsModels` owns API contracts, serialization and shared value types.
- `AgentsClient` owns networking, streaming, conversation services,
  content interpretation and request construction. Keep it usable independently of SwiftUI.
- `AgentsUI` owns presentation and interaction. Keep pending operation detection and submission coordination
  in `SessionModel`, independent of which message views are visible.
- Keep application-specific business logic in the consuming app or the `IndiceChat` showcase.
  Treat the backend and Angular repositories as read-only references.

## Make the flow visible

- Use four spaces for indentation. Leave blank lines empty and remove trailing whitespace from lines you edit.
- Group statements that serve one purpose. Use a blank line when the purpose changes,
  such as moving from validation to construction or from state updates to submission.
- Prefer vertical structure when a horizontal expression becomes difficult to scan.
  There is no character limit or fixed function length.
- Prefer early exits. Keep a short guard on one line. For substantial conditions, give `guard`
  and each condition a line, then start a new line with `else`. Keep a simple exit beside
  `else`. Expand a failure path that does more work.

```swift
guard canSubmit else { return }

guard
    let operation = pendingOperation,
    let requestID = operation.requestId
else { return }
```

Apply the same judgment to `if` and `while`. Give a complex predicate a name
when that makes the decision easier to understand.

### Parameters and expressions

Keep a few short parameters together. Give long types or expressions room even when there are only two.
For multiline declarations, initializers and calls, generally use one parameter or argument per line
and put the closing parenthesis on its own line.

```swift
func respond(
    source: ChatSessionService.Message,
    response: AgentsClient::Operation.Response
) {
    // ...
}
```

Break chains at meaningful transformations. Keep closely related accesses and calls together.

```swift
let labels = options
    .filter { $0.description.localizedCaseInsensitiveContains(query) }
    .map(\.description)
    .sorted()
```

Use ordinary spacing by default. Minor alignment is welcome within a short group of related assignments
when it makes them easier to compare. If in doubt, skip it.

```swift
self.client = client
self.theme  = theme
```

### Scope and extraction

- Prefer `let` and keep temporary values in the smallest useful scope.
  Construct a child value directly where it is assigned when possible.
  Use an initializer, an existing fluent API or a small factory for more involved setup.
- Keep intermediate names that explain a calculation or decision.
  Prefer type inference when the type is apparent.
  Use `self` when required or when it clarifies ownership.
- Prefer a trailing closure when it expresses the main purpose of a call.
  Extract a named function when nesting obscures control flow or when multiple branches reuse the same behavior.

## Organize files and declarations

- Organize folders by feature within each module. Prefer one primary type per file, named after the type.
  Keep small related helpers nearby. Use `Type+Responsibility.swift` for substantial extensions.
- Order members so readers can find the main behavior quickly. A useful default is
  1. Nested types, aliases and constants
  2. Property wrappers, stored properties and dependencies
  3. Initializers and computed properties
  4. Public behavior or SwiftUI `body`
  5. Actions and private helpers
- Group related responsibilities or protocol conformances in extensions.
  Use `// MARK: - Composer` style headings where they aid navigation.
  Omit empty sections and generated author or date headers in new files.

### Access and naming

- Default to implicit `internal`. Prefer `private` for implementation details,
  `fileprivate` for cooperating declarations in one file and `package` for intentional sharing across SDK modules.
- Keep public state immutable or restrict its setter. Check that public APIs are usable without `@testable import`.
- Use UpperCamelCase for types and protocols. Use lowerCamelCase for properties,
  ordinary functions and enum cases. Name booleans as predicates.
  Prefer `messageID` and `imageURL` in new Swift APIs.
  Preserve existing public names and wire keys such as `requestId`.
- Give public enum cases separate lines. Label associated values where that clarifies meaning.
  Prefer typed static factories returning `Self` with convenient flat arguments for nested models.
  Centralize validation and encoding.

## Compose SwiftUI views

- Keep `body` focused on composition. **Use UpperCamelCase for view-building functions**,
  including private helpers such as `TextInput()` and `AgentPill(_:)`. Keep actions such as `submit()` lowerCamelCase.
- Use computed properties for derived values, view-building functions for small fragments
  and separate `View` types for reusable components or independent state and lifecycle.
  Use `ViewModifier` for shared presentation behavior.
- Prefer concrete views, generics, `some View` and `@ViewBuilder`.
  Treat `AnyView` as a last resort at a consumer-provided customization boundary.
  Document why the alternatives are insufficient.
- Preserve stable identity in `ForEach`. Keep business operations out of view construction.
  Rebuilding a view or loading history must never replay an action.

## Dependencies, concurrency and errors

- Prefer initializer injection. Use closures for small capabilities,
  protocols for substantial interchangeable dependencies
  and the SwiftUI environment for scoped presentation and interaction context.
- Isolate UI models and UI interactions to `@MainActor`.
  Use actors for independently mutable service state,
  `Sendable` for shared values and `@Sendable` for closures crossing isolation boundaries.
  Document the safety argument for any `@unchecked Sendable` conformance.
- Prefer structured concurrency. Give long-running tasks an owner and a cancellation path.
  After suspension, recheck session and request identity before applying results that could be stale.
- Distinguish cancellation from failure. Prefer typed errors for actionable failures.
  Use `try?` only for intentional fallback.
  Keep sensitive payloads out of logs, previews and error messages.

## Documentation and verification

- Use `///` for public contracts. Document relevant defaults, side effects, fallback behavior,
  isolation and cancellation.
  Reserve detailed internal comments for non-obvious side effects, invariants, races and backend constraints.
  Remove obsolete commented-out code in the area being changed.
- Keep coding guidance here. Leave the README for consumers. Avoid SwiftFormat, SwiftLint and automatic reformatting.
- Use Swift Testing in the relevant test target. Group tests by feature and name them after observable behavior.
  Use `@Test(arguments:)` for variations, `#require` for prerequisites and `#expect` for assertions.
- Use deterministic test doubles and explicit synchronization for asynchronous tests.
  For behavior changes, run the relevant tests and report what passed, what failed and anything you could not verify.
