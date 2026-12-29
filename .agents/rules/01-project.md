---
trigger: always_on
---

# Kaori â€” Project Rules

## Purpose

Kaori is a Flutter application for discovering and watching anime.

The application prioritizes:

1. Functionality.
2. Reliability.
3. Maintainability.
4. Clear architecture.
5. Performance.
6. Good user experience.
7. Scalability.

Visual design is secondary.

Do not prioritize visual effects, animations, gradients, glassmorphism, decorative components, or "premium" aesthetics unless they provide a clear functional benefit.

The interface should be simple, consistent, readable, and functional.

---

## Technology

Frontend:

- Flutter
- Dart

Flutter is the only frontend framework.

Do not introduce:

- React
- React Native
- Vue
- Angular
- other frontend frameworks

The Flutter application communicates with an external API.

Flutter is a client.

Flutter is NOT responsible for scraping.

---

## Backend boundary

The backend is a separate system.

The backend is responsible for:

- scraping external sources;
- normalizing scraped data;
- storing data;
- updating data;
- exposing the API;
- providing anime metadata;
- providing seasons;
- providing episodes;
- providing schedule information;
- providing playback sources.

Flutter must not contain scraper-specific logic.

Flutter must not directly scrape websites.

Flutter must not contain knowledge of specific external anime websites.

Flutter must not contain provider-specific parsing logic.

Flutter consumes normalized API data.

---

## Main features

The application contains these main features:

- Home
- Anime Directory
- Schedule
- Anime Details
- Player
- Settings

Feature boundaries must remain clear.

A feature should own its own UI, state, data access and domain logic when appropriate.

---

## Anime domain

The application must support at least:

- Anime
- Season
- Episode
- VideoSource
- Genre
- ScheduleItem
- WatchProgress
- UserSettings

An Anime can contain multiple seasons.

A Season can contain multiple episodes.

An Episode can have multiple VideoSources.

Do not simplify the domain into a single Anime object containing primitive episode strings.

---

## Player

The player is a first-class feature.

It must be designed to support:

- video playback;
- multiple sources;
- source selection;
- quality selection when available;
- subtitles when available;
- playback progress;
- continue watching;
- next episode;
- previous episode;
- fullscreen;
- orientation;
- buffering;
- playback errors;
- source fallback when appropriate.

Do not assume every source is a direct MP4 file.

Do not implement mechanisms to bypass DRM, authentication, access restrictions, or protections belonging to third parties.

Only use playback sources that the application is authorized to access and reproduce.

---

## API

The application communicates with the backend through a centralized networking layer.

Features must not make arbitrary HTTP requests directly from widgets.

The API layer should isolate:

- base URL;
- endpoints;
- headers;
- serialization;
- HTTP errors;
- authentication if added later;
- timeouts;
- request handling.

API implementation details must not leak into presentation widgets.

---

## Data flow

The preferred flow is:

API
â†’ DTO
â†’ Mapper
â†’ Domain Entity
â†’ State
â†’ UI

Do not use raw JSON objects throughout the application.

Do not make UI components responsible for parsing API responses.

---

## UX principles

Prioritize:

- predictable navigation;
- fast loading;
- clear loading states;
- clear error states;
- clear empty states;
- correct back navigation;
- preserving useful state;
- avoiding unnecessary network requests;
- useful feedback after actions.

Do not add UI complexity without a functional reason.

---

## Scope discipline

Do not implement features that were not requested.

Do not add:

- unnecessary authentication;
- social features;
- comments;
- chat;
- AI recommendations;
- unnecessary animations;
- unnecessary personalization;
- unnecessary analytics;
- unnecessary packages.

If a feature is not required by the current task, do not implement it.

---

## Decision making

Prefer the simplest solution that correctly solves the problem.

Avoid:

- premature abstraction;
- speculative architecture;
- unnecessary design patterns;
- unnecessary interfaces;
- unnecessary dependency injection;
- unnecessary global state;
- unnecessary packages.

Complexity must have a concrete reason.

---

## Agent behavior

Before making significant changes:

1. Inspect the existing project.
2. Understand the current architecture.
3. Reuse existing solutions when appropriate.
4. Identify affected features.
5. Explain important architectural decisions.
6. Make the smallest coherent change.
7. Verify the result.

Do not rewrite unrelated parts of the project.

Do not rename or reorganize large portions of the project without a concrete reason.

Do not replace working architecture merely because another pattern is preferred.

---

## Quality

After implementing a significant change:

- run formatter;
- run analyzer;
- run relevant tests;
- verify affected functionality;
- check for unnecessary rebuilds;
- check for obvious error states.

When possible, verify the running application using Flutter development tools and the Dart/Flutter MCP.

Never assume generated code is correct without verification.