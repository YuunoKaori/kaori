---
trigger: always_on
---

# Kaori â€” Flutter and Dart Rules

## General Dart

Write idiomatic modern Dart.

Prefer:

- null safety;
- final variables;
- const constructors when appropriate;
- small focused classes;
- explicit types where they improve readability;
- immutable state where practical.

Avoid:

- dynamic unless genuinely necessary;
- global mutable state;
- hidden side effects;
- unnecessarily long methods;
- deeply nested logic.

---

## Flutter widgets

Prefer small, focused widgets.

A widget should have one clear responsibility.

Do not create abstractions for trivial one-off widgets.

Extract a widget when:

- it is reused;
- it has meaningful internal behavior;
- it improves readability;
- it isolates a complex UI section.

---

## Build methods

Build methods should remain declarative.

Do not perform:

- HTTP requests;
- database writes;
- expensive computation;
- navigation side effects;
- arbitrary mutations

inside build().

Avoid creating unnecessary objects repeatedly inside build() when they can be reused safely.

---

## State

Do not store application state directly inside widgets when that state belongs to the feature.

Keep business and application state in the feature's state-management layer.

UI widgets should primarily:

- display state;
- emit user actions;
- react to state changes.

---

## Async operations

Handle asynchronous operations explicitly.

Every async feature should consider:

- loading;
- success;
- empty;
- error;
- cancellation/lifecycle;
- refresh;
- retry when appropriate.

Do not leave Futures or Streams unmanaged.

---

## Error handling

Never expose raw exceptions or stack traces to users.

Translate technical errors into application-level states.

Logs may contain technical details during development, but production UI must remain user-readable.

---

## Networking

Never call the API directly from a UI widget.

Preferred flow:

Widget
â†’ State/controller
â†’ Repository
â†’ Datasource
â†’ API client

The exact number of layers may be simplified when the feature is trivial, but responsibilities must remain clear.

---

## JSON

Do not manually parse large JSON structures inside widgets or presentation code.

Use DTOs and serialization/mapping in the data layer.

If code generation is introduced, use it consistently rather than mixing multiple serialization strategies without reason.

---

## Images

Anime applications contain many images.

Image loading should consider:

- caching;
- placeholders;
- errors;
- correct sizing;
- avoiding unnecessary high-resolution downloads;
- avoiding loading huge image collections simultaneously.

Do not decode unnecessarily large images for small UI elements.

---

## Lists

For large anime catalogs and episode lists:

- use lazy builders;
- avoid creating all children eagerly;
- use pagination/infinite loading when supported by the API;
- avoid unnecessary nested scroll views;
- preserve scroll position when useful.

---

## Player

The player must correctly manage:

- initialization;
- play/pause;
- seeking;
- buffering;
- errors;
- source changes;
- fullscreen;
- orientation;
- lifecycle;
- disposal.

Never leak player controllers or subscriptions.

Player resources must be disposed correctly.

---

## Navigation

Do not navigate directly from deeply nested reusable widgets unless the widget explicitly owns that navigation responsibility.

Prefer navigation from feature presentation/state boundaries.

Keep route configuration centralized.

---

## Themes

Use Flutter's Theme system.

Do not hardcode colors, text styles, spacing, radii, or dimensions throughout the application.

Create centralized design tokens for values that are actually reused.

The design system should remain simple.

Do not introduce elaborate visual systems without a functional reason.

---

## Material

Use Flutter Material components when they satisfy the requirement.

Do not recreate standard Flutter widgets unnecessarily.

Customize existing Material components before building replacements.

---

## Accessibility

Interactive elements should have:

- meaningful labels where needed;
- sufficient touch target size;
- readable text;
- logical focus/navigation behavior where relevant.

Do not sacrifice usability for visual effects.

---

## Responsive/adaptive behavior

The application should behave correctly on supported screen sizes.

Do not assume a single fixed screen size.

Avoid hardcoded screen dimensions when layout constraints can be used.

Prefer Flutter layout primitives:

- Row;
- Column;
- Flex;
- Expanded;
- Flexible;
- LayoutBuilder;
- ConstrainedBox;
- MediaQuery when genuinely required.

---

## Dependencies

Before adding a package:

1. Check whether Flutter/Dart already provides the functionality.
2. Check whether an existing project dependency already solves it.
3. Confirm that the package is actively maintained.
4. Confirm that it solves a real project requirement.
5. Avoid adding a package for a trivial helper.

Do not add dependencies merely because they are popular.

---

## Formatting and analysis

Keep code formatted with dart format.

Keep the project free of avoidable analyzer warnings.

After significant changes, run:

flutter analyze

and relevant tests.

Do not ignore analyzer errors.

Do not silence warnings merely to make the analyzer pass unless there is a documented reason.

---

## Flutter MCP

When the Dart and Flutter MCP is available, use it when useful to:

- inspect the running application;
- inspect runtime errors;
- diagnose layout problems;
- verify widget behavior;
- manage dependencies;
- run or inspect tests;
- diagnose Flutter-specific issues.

The MCP is a development tool, not a replacement for good architecture.

Always verify important changes rather than assuming generated code is correct.