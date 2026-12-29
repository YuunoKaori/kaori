---
trigger: always_on
---

# Kaori â€” Architecture Rules

## Architecture

Use a feature-first architecture.

Preferred structure:

lib/
â”œâ”€â”€ app/
â”œâ”€â”€ core/
â”œâ”€â”€ features/
â””â”€â”€ shared/

Features:

lib/features/
â”œâ”€â”€ home/
â”œâ”€â”€ anime_directory/
â”œâ”€â”€ schedule/
â”œâ”€â”€ anime_details/
â”œâ”€â”€ player/
â””â”€â”€ settings/

---

## Feature structure

When complexity justifies it, use:

feature/
â”œâ”€â”€ data/
â”œâ”€â”€ domain/
â””â”€â”€ presentation/

Do not create empty architectural layers only to satisfy a pattern.

Use the minimum structure required by the feature.

---

## Data layer

The data layer handles external data sources.

Typical structure:

data/
â”œâ”€â”€ datasources/
â”œâ”€â”€ dto/
â””â”€â”€ repositories/

Responsibilities:

### Datasources

Responsible for communication with external data sources.

Examples:

- REST API;
- local storage;
- cache.

Datasources must not contain presentation logic.

### DTOs

Represent API or persistence data.

DTOs may contain serialization logic.

DTOs must not become the application's primary domain model.

### Repository implementations

Coordinate datasources and convert external data into domain models.

---

## Domain layer

The domain layer contains application concepts and business rules.

Typical structure:

domain/
â”œâ”€â”€ entities/
â”œâ”€â”€ repositories/
â””â”€â”€ usecases/

Use cases should only be introduced when they provide meaningful separation or reuse.

Do not create one unnecessary use-case class for every trivial method.

Domain entities must not depend on Flutter widgets.

Domain entities should not depend directly on HTTP clients.

---

## Presentation layer

Typical structure:

presentation/
â”œâ”€â”€ pages/
â”œâ”€â”€ widgets/
â””â”€â”€ state/

Responsibilities:

### Pages

Compose the feature UI.

### Widgets

Represent reusable UI within the feature.

### State

Manages UI state and coordinates presentation with domain/data layers.

Widgets should not contain business logic.

Widgets should not perform raw HTTP requests.

Widgets should not parse JSON.

---

## Shared code

Use:

lib/shared/

only for code genuinely shared by multiple features.

Examples:

- reusable widgets;
- extensions;
- generic UI components;
- truly shared models.

Do not move feature-specific code into shared merely because it might be reused someday.

If a widget belongs only to Anime Details, keep it inside Anime Details.

---

## Core

Use:

lib/core/

for infrastructure shared across the application.

Examples:

- networking;
- storage;
- errors;
- constants;
- utilities;
- configuration.

Core must not become a dumping ground.

Do not create generic folders containing unrelated code.

---

## Dependency direction

Preferred dependency direction:

Presentation
â†“
Domain
â†“
Data / infrastructure

Presentation must not directly depend on concrete infrastructure implementations when avoidable.

Widgets should not know:

- API URLs;
- HTTP implementation details;
- JSON structure;
- scraper providers;
- database implementation.

---

## Domain entities

At minimum:

Anime
Season
Episode
VideoSource
Genre
ScheduleItem
WatchProgress
UserSettings

Relationships:

Anime
â†’ Seasons

Season
â†’ Episodes

Episode
â†’ VideoSources

Do not flatten these relationships unnecessarily.

---

## Anime

Conceptually:

Anime
- id
- titles
- synopsis
- images
- genres
- status
- type
- year
- seasons
- metadata

Do not assume a single title field is always sufficient if the API supports multiple titles.

---

## Season

Conceptually:

Season
- id
- animeId
- number
- title
- episodes

---

## Episode

Conceptually:

Episode
- id
- seasonId
- number
- title
- duration
- thumbnail
- airDate
- sources

---

## VideoSource

Conceptually:

VideoSource
- id
- episodeId
- provider
- url
- type
- quality
- language
- subtitles

The domain model must not assume that all video sources are MP4.

---

## API isolation

API endpoints must be centralized.

Do not scatter strings such as:

"/anime"
"/anime/123"
"/episodes/123"

through widgets and controllers.

Keep API-specific paths inside the data/networking layer.

---

## State

Use one consistent state-management approach across the application.

Do not introduce multiple state-management libraries without a strong architectural reason.

Represent meaningful states explicitly:

- initial;
- loading;
- success;
- empty;
- error;
- refreshing;
- loading more.

Avoid collections of unrelated booleans such as:

isLoading
hasError
isEmpty
isRefreshing

when a proper state representation would be clearer.

---

## Navigation

Navigation must have one central strategy.

Routes must be defined centrally.

Main destinations:

- Home
- Anime Directory
- Schedule
- Anime Details
- Player
- Settings

The player must be able to receive the episode/source context required for playback.

Back navigation must preserve useful previous state.

---

## Caching

Use caching only where it provides a measurable or obvious benefit.

Potential cache candidates:

- anime details;
- directory pages;
- schedule;
- images;
- watch progress;
- settings.

Do not build a complex caching system before it is required.

---

## Performance

Prefer:

- lazy lists;
- pagination;
- image caching;
- avoiding unnecessary rebuilds;
- avoiding repeated requests;
- keeping heavy work off the UI thread;
- disposing resources correctly;
- correct player lifecycle management.

Do not optimize based on assumptions.

Measure before making complex performance changes.

---

## Testing

Prioritize tests for:

- DTO parsing;
- DTO â†’ domain mapping;
- repositories;
- important business logic;
- state transitions;
- navigation-critical behavior;
- player-critical behavior.

Do not create tests solely to increase a coverage percentage.

Tests should verify meaningful behavior.