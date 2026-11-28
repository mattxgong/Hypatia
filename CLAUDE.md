# CLAUDE.md

Guidance for an LLM agent (or human) contributing to Hypatia.

## What Hypatia is

Hypatia is a cross-platform Flutter application with a FastAPI Python backend
that lets users create **Classes** — independent, self-contained study wikis.
Each Class has its own repository of uploaded source material (lecture videos,
notes, PDFs, slides, images, etc.) and an LLM-maintained wiki built from that
material. Users interact with their Class through a chat interface that
supports querying, summarizing, and managing the knowledge base.

The core idea is the **LLM Wiki pattern**: instead of re-deriving answers from
raw documents on every query (like RAG), the LLM incrementally builds and
maintains a persistent, interlinked wiki of markdown pages. See
`docs/plan/00-master-plan.md` for the full architecture overview and phase
breakdown, and `docs/plan/` for the per-phase task plans.

## Repository structure

```
backend/            FastAPI Python backend
  app/
    __init__.py      Version string (__version__), single source of truth
    main.py          FastAPI app, lifespan (DB init/migrations), HTTP logging middleware
    config.py        Pydantic Settings (HYPATIA_-prefixed env vars, .env support)
    database.py      Async SQLAlchemy engine/session, Alembic migration runner
    dependencies.py  FastAPI dependency injection (session, LLM availability check)
    errors.py        Structured error catalog: ErrorCode enum, HypatiaError + subclasses
    security.py      LocalAccessMiddleware: Host/Origin checks, launch and device tokens
    serve.py         Remote-access entry point: loopback HTTP + HTTPS for phones, one process
    exceptions.py    Legacy exception types (being consolidated into errors.py)
    models/
      db_models.py    SQLAlchemy ORM models (the DB schema)
      schemas.py      Pydantic API schemas (request/response bodies)
    routers/
      backup.py       Backup export/import endpoints
      chat.py         WebSocket chat with /ask, /summarize, /remove, /lint, /rebuild, /export,
                      /flashcards, /quiz, /review-quiz
      classes.py      Class CRUD endpoints
      devices.py      Device pairing (codes, pair), list and revoke paired devices,
                      the computer's current addresses for phones
      files.py        File upload and listing
      settings.py     Settings get/put and usage stats
      study.py        Flashcard decks, SM-2 review, practice quizzes, deck export
      tasks.py        Background task status polling
      wiki.py         Wiki tree, page retrieval, search, export
    services/
      credential_store.py  Platform-native credential storage (keyring → file fallback)
      device_auth.py  Pairing codes (in memory) and device token checks
      remote_access.py  Self-signed cert (pinned by phones), LAN/Tailscale pairing URLs
      discovery.py    mDNS advertising of `_hypatia._tcp` while remote access is on
                      (zeroconf; TXT `fp` = first 16 hex of the cert SHA-256)
      settings_store.py    Persistent non-secret settings (settings.json in data_dir)
      wiki_store.py   DB-is-truth helpers: per-Class operation lock, index from rows,
                      mirror_to_disk (rewrites wiki files + git commit), log.md
      wiki_git.py     Per-Class git repo for wiki version history (init/commit/history,
                      bundles for backups, pages at a commit for revert)
      wiki_search.py  FTS5 full-text search across wiki pages
      study/          Study tools: extractors.py (offline cards from wiki
                      markdown), quiz_builder.py, grading.py, scheduler.py
                      (SM-2), llm_generator.py (AI cards/questions, short-
                      answer grading), jobs.py (background AI generation),
                      service.py (scope, staleness, export, points-weighted
                      attempt scores), mistake_review.py (/review-quiz:
                      tutoring prompt from an attempt's wrong answers)
      file_converter.py  MarkItDown-based document-to-markdown conversion; images and
                         scanned PDF pages (no text layer) go through ocr.py
      ocr.py          Local OCR (RapidOCR, models in the wheel): EXIF-upright and
                      downscaled photos, one at a time; direction classifier off,
                      a low-confidence read is retried at 180 degrees
      video_processor.py ffmpeg + faster-whisper transcription pipeline
      storage_service.py Per-Class file storage with path-traversal-safe filenames
      summary_generator.py Heuristic source summaries (no LLM)
      task_manager.py    In-memory background task tracking
      llm_service.py     LLM provider abstraction + factory
      llm_providers/     Concrete LLM implementations:
        base.py           Abstract LLMProvider base class
        copilot_provider.py   github-copilot-sdk (Copilot CLI + BYOK Ollama)
        anthropic_provider.py Default: direct Anthropic SDK, claude-sonnet-5-5. Sends
                              no temperature (current models reject it) and opts
                              into server-side refusal fallback where supported
        openai_provider.py    Direct OpenAI SDK (also Ollama via base_url)
    utils/
      logging.py      structlog JSON logging setup (rotating file handler + stdout)
  alembic/            Alembic migration environment + versions/
  tests/
    e2e/              End-to-end tests (conftest.py fixtures, test_e2e_scenarios.py,
                      test_study_flow.py: ingest -> deck/quiz -> backup with mock LLM)
    test_*.py         Unit test files (pytest, mocked LLM)
  pyproject.toml      Deps, ruff, mypy, pytest config

frontend/            Flutter application
  lib/
    main.dart          App entry point
    models/            Data models (task_status.dart, etc.)
    providers/         Riverpod state providers (settings, search, tasks, etc.; layout_provider:
                       pane widths, collapsed panes, collapsed-sidebar sections;
                       connection_provider: a phone's link to its paired desktop;
                       study_sync_provider: queue of card ratings and quiz attempts,
                       sent in order with client IDs, kept on a phone while offline,
                       and due cards worked out offline; study_reminders_provider:
                       the daily "cards due" reminder, planned from the kept cards)
    screens/           Full-screen views (home_screen, class_settings_screen)
      home/            Home screen layouts by window size class: compact (phones, bottom
                       nav), medium (rail + 2 panes), expanded (3 panes); home_panes.dart
                       has the shared panes, app bar, and GlobalKeys that keep pane state
                       when the size class changes
    services/
      api_client.dart     HTTP/WebSocket client for backend API
      backend_launcher.dart   Launches/manages the backend subprocess
      desktop_window.dart     Window close/quit (stops the backend), system tray while
                              remote access is on
      connection_store.dart   Phone side: pairing kept in flutter_secure_storage, and the
                              pinned-certificate HttpOverrides for the desktop's cert
      offline_store.dart      Phone side: JSON files for study/wiki reads (ApiClient caches
                              them and answers from them when the desktop is unreachable)
                              and the study queue
      quiz_grading.dart       Grades quizzes on the phone offline, following grading.py
      study_notifications.dart  Phone side: flutter_local_notifications for study
                              reminders (a no-op on desktop and in tests)
      capture.dart            Phone side: photos and camera (image_picker), lecture
                              recording (record), friendly names for captured uploads
      mobile_uploads.dart     Phone side: keeps uploads alive (Android UploadService:
                              foreground service + wake lock), mobile-data check
      media_proxy.dart        Phone side: loopback proxy so the video player, PDF viewer
                              and image loader reach the computer over the pinned client
      desktop_discovery.dart  Phone side: finds the paired computer with mDNS when no
                              stored address answers (multicast_dns, Android multicast lock)
    utils/
      platform.dart      isDesktop
      window_size.dart   WindowSizeClass (compact < 600 <= medium < 840 <= expanded), from the window
    widgets/
      chat_panel/      Chat UI (message list, input, streaming)
      sidebar/         Sidebar (class dropdown, wiki tree, search bar, task indicator)
      source_viewer/   Source file viewer (PDF, video, images, text): SourcePanel, shown in
                       a dialog (full-screen on phones) or beside the page on a tablet
      wiki_viewer/     Wiki page renderer (markdown with citations)
      study/           Study panel, generate dialog, flashcard review, quiz view
      remote/          Remote access dialog (desktop): toggle, addresses, pairing
                       QR, paired devices; opened from the sidebar footer.
                       connection_gate.dart (phone): connection screens, offline
                       banner, pause polling in the background, reconnect on resume,
                      "Your computer" dialog. pairing_screen.dart (phone): pair by
                      QR scan, or typed address + code with a fingerprint check
      capture/         Phone capture: record_screen.dart (record a lecture),
                       share_dialog.dart (files shared from another app: pick a Class)
      common/          Shared widgets (error_card.dart; activity_status.dart: top-bar
                       status strip + file finished/failed notices; pane_divider.dart;
                       action_menu.dart: menu, or bottom sheet on a phone)
  android/, ios/       Mobile targets (Phase 10), app ID com.mattxgong.hypatia.
                       compileSdk is 37 for the app and, via android/build.gradle.kts,
                       for every plugin (some still declare older SDKs). AGP 9.3.1,
                       Gradle 9.5.0, core library desugaring on (local notifications).
                       Gradle heap capped at 4 GB (gradle.properties). iOS minimum
                       14.0 (file_picker's Swift package needs it).
                       UploadService.kt + a channel in MainActivity.kt keep uploads
                       running in the background (see mobile_uploads.dart).
                       After a plugin change, `flutter clean` if Android builds fail
                       oddly: stale output caused a false "plugin class not found"

data/                Runtime data (gitignored; DB, wiki repos, uploaded files live here)
docs/
  plan/               Phase-by-phase implementation plans (00-master-plan.md is the index)
  troubleshooting.md  Common issues and solutions
  api-contract.yaml   OpenAPI contract between frontend and backend
scripts/
  setup.sh            One-time dev environment setup (backend venv + deps, flutter pub get)
  run_dev.sh          Runs backend (uvicorn --reload) and frontend (flutter run) together
spikes/               Early technical spikes/prototypes (Phase 0.5), not part of the app
third_party/
  flutter_markdown_plus/  Vendored 1.0.12 (lib/ only) with two "Hypatia patch"es in
                      builder.dart: tall inline math grows its line, and MinColumnWidth
                      tables scroll sideways; see its pubspec.yaml
.github/workflows/    CI (ci.yml), nightly (nightly.yml), manual (manual.yml),
                      release (release.yml), shared desktop packaging (build-desktop.yml)
```

## Running the project

First-time setup:

```bash
scripts/setup.sh
```

This creates `backend/.venv`, installs the pinned backend deps from
`backend/requirements.lock` (then `pip install --no-deps -e .`),
and runs `flutter pub get` in `frontend/`. It also reminds you to install
`ffmpeg`, which the backend needs for audio/video conversion.

Run both backend and frontend for local development:

```bash
scripts/run_dev.sh
```

This starts `uvicorn app.main:app --reload --port 8000` in `backend/` and
passes `HYPATIA_BACKEND_URL=http://127.0.0.1:8000` to `flutter run` in
`frontend/`. Flutter health-checks that externally managed process instead of
launching a second backend, and the script stops Uvicorn when Flutter exits. In
production or a direct `flutter run`, the app auto-launches and owns the backend
itself (see `frontend/lib/services/backend_launcher.dart` and Task 1.9).

`main()` creates the `BackendLauncher` and exposes it through
`providers/backend_provider.dart`. There is a single `MaterialApp.router`, whose
`builder` (`widgets/backend_gate.dart`) shows the startup and error screens
until the backend is ready. Closing the window or quitting (Cmd+Q) awaits
`stopBackend()` first (`DesktopWindow` in `services/desktop_window.dart`);
while remote access is on, closing instead keeps Hypatia running in the
system tray (minimized on Linux). As a backstop, the
launcher sets `HYPATIA_EXIT_ON_STDIN_CLOSE=1`, so the backend shuts itself down
when the app's stdin pipe closes, even if the app crashed.

To run just the backend:

```bash
cd backend
.venv/Scripts/python.exe -m uvicorn app.main:app --reload --port 8000   # Windows
.venv/bin/python -m uvicorn app.main:app --reload --port 8000           # macOS/Linux
```

## Database

- SQLite in WAL mode with a 5s busy timeout (`app/database.py`), single file at
  `<data_dir>/hypatia.db`, where `data_dir` defaults to
  `~/.hypatia/data` (overridable via the `HYPATIA_DATA_DIR` env var / `.env`;
  see `backend/app/config.py`).
- Schema is defined with SQLAlchemy 2.0 async ORM models in
  `backend/app/models/db_models.py` and versioned with Alembic
  (`backend/alembic/`). Migrations run automatically on backend startup via
  the FastAPI `lifespan` in `app/main.py`.
- Core tables:
  - `classes` — a Class (name, description, timestamps).
  - `files` — uploaded source material for a Class (`file_type`, `status`,
    `raw_path`/`converted_path`, `metadata_json`). `original_filename` is
    unique per Class (`uq_files_class_id_original_filename`); uploads of an
    existing name return 409. Converted artifacts are named by file ID
    (`converted/<file_id>.md`, `.summary.md`, ...) so sources never collide.
  - `wiki_pages` — LLM-maintained wiki pages for a Class (`path`, `title`,
    `category`, `content`, `source_file_ids`, `user_edited`). This table is
    the single source of truth for page content. `wiki/pages/**` and
    `index.md` on disk are a mirror that `wiki_store.mirror_to_disk` rewrites
    after each committed change, then commits to the Class's git repo.
    Nothing reads page files back. Ingest collects the LLM's pages in memory
    and writes them in one transaction only once every chunk succeeds, so
    a cancel or failure changes nothing. Ingest, `/rebuild`, `/remove` and
    `/summarize` take `wiki_store.class_operation_lock(class_id)`. `/rebuild`
    writes the pages it deletes to `.rebuild-backup.json` in the Class
    directory first; `recover_interrupted_rebuilds` (startup) restores any a
    crash left missing.
  - `chat_messages` — chat history for a Class (`role`, `content`, `command`,
    `metadata_json`).
- Study tables (Phase 9, DB-only, included in backups): `decks` →
  `flashcards` (SM-2 state: `ease`, `interval_days`, `repetitions`, `lapses`,
  `due_at`) → `flashcard_reviews` (one row per rating; `client_review_id`
  makes offline replays idempotent, `previous_state` backs Undo), and `quizzes` → `quiz_questions` / `quiz_attempts`
  (`client_attempt_id` does the same for attempts taken offline). Cards and
  questions store `page_hashes` (`{page_path: body hash}`); a mismatch with
  the current page body marks them out of date (computed on read, frontmatter
  ignored).
- `devices` (Phase 10): paired phones/tablets (`name`, `token_hash`,
  `last_seen_at`, `last_seen_ip`, `revoked_at`). Not per-Class, so not in backups.
- Timestamp columns use `UTCDateTime` (`db_models.py`): SQLite drops
  tzinfo, so values are stored as UTC and always come back timezone-aware,
  and the API sends them with an offset. The Flutter models call `.toLocal()`.
- Enums (`FileType`, `FileStatus`, `WikiCategory`, `ChatRole`, and the study
  enums) are Python
  `str` enums stored by their string `.value` (via a `values_callable` helper),
  not by member name — e.g. `WikiCategory.SOURCE_SUMMARY` is stored as
  `"source-summary"`.
- After changing `db_models.py`, generate a new migration:
  ```bash
  cd backend
  alembic revision --autogenerate -m "description of the change"
  ```

## API contract

`docs/api-contract.yaml` is the OpenAPI contract between the frontend and
backend (health check, Classes CRUD, file upload/list, wiki tree/page
retrieval, and the chat WebSocket message protocol). Keep it in sync with
`backend/app/models/schemas.py` and the actual routes as endpoints are added.

## LLM calls and long-running work

- Size prompts with `wiki_engine._prompt_budget(system_prompt)`. It reserves
  the output budget, the system prompt and 5% headroom against the
  configured context window.
- Close providers after use (`async with _llm() as provider:` in the
  engine). Copilot's provider holds a CLI process.
- Providers set `last_truncated` when output stopped at `max_tokens`. Ingest
  then re-runs that chunk split in half.
- A rate-limited ingest re-raises `LLM_RATE_LIMITED` with the file reset to
  READY, so `IngestionQueue._ingest_with_retry` retries it.
- Synchronous heavy work (document conversion, backup zip/unzip, git) runs
  in `asyncio.to_thread`.
- Chat commands run in a per-connection worker (`routers/chat.py`) and
  outlive the socket. They write their results to chat history (failures
  too, via `_report_error`, as a system "Error: ..." message), and the
  `complete` frame's `message_id` is the saved row's ID. The frontend reloads
  history when it reconnects. The router owns chat history;
  the engine's streaming `/ask` and `/summarize` don't save messages.

## Logging

The backend uses `structlog` for structured JSON logging
(`backend/app/utils/logging.py`): a rotating file handler writes to
`<logs_dir>/hypatia.log` (`logs_dir` defaults to `~/.hypatia/logs`, also
configurable via `HYPATIA_LOGS_DIR`), mirrored to stdout. Per-request context
(`correlation_id`, `class_id`, `file_id`, `operation`) is bound via contextvars
and attached to every log line for the duration of a request/operation.

## Error handling

The backend uses a structured error catalog in `backend/app/errors.py`:
- `ErrorCode` is a `StrEnum` with 27 codes across 6 groups: general, LLM,
  chat commands, file/system, settings/provider, and auth.
- `HypatiaError` is the base exception; subclasses include
  `LLMUnavailableError`, `LLMProviderError`, `ResourceNotFoundError`,
  `FileProcessingError`, and `SettingsError`.
- All errors carry an HTTP status, machine-readable code, human-readable detail,
  and an optional `user_action` hint.
- A global `@app.exception_handler(HypatiaError)` in `main.py` serializes these
  to `{"detail": ..., "code": ..., "user_action": ...}` JSON responses.

## Local access security

The backend binds `127.0.0.1`, but web pages in the user's browser can still
reach loopback. `backend/app/security.py` (`LocalAccessMiddleware`, outermost)
therefore checks every HTTP request and WebSocket handshake:
- `Host` must be in `settings.allowed_hosts` (blocks DNS rebinding). Tests add
  `test`/`testserver` in the conftest fixtures.
- A browser `Origin`, if sent, must match `cors_origins` / `cors_origin_regex`.
- When `settings.api_token` (`HYPATIA_API_TOKEN`) is set, everything except
  `/health` needs `Authorization: Bearer <token>`. `BackendLauncher` generates a
  fresh token per launch and passes it to the backend process. `ApiClient` sends
  it, and exposes `authHeaders` for loaders that fetch backend URLs themselves
  (WebSocket, media, PDF, image). `scripts/run_dev.sh` makes one per run and
  passes it to Flutter as `--dart-define=HYPATIA_API_TOKEN`.
- A paired device's token works too (Phase 10, `devices` table). The desktop
  shows a single-use code from `POST /api/devices/pairing-code` (launch token
  only, via `require_local_client`), and the phone redeems it at the open
  `POST /api/devices/pair`, which also returns all the desktop's addresses. Only
  token SHA-256s are stored; revoked devices get
  401 `AUTH_INVALID`. `request.state.principal` is `"local"` or the device ID.
  Without a launch token every request counts as local, so remote access must
  never bind beyond loopback unless one is set.
- On a phone (`remoteClientProvider`), `connectionProvider` replaces the launcher:
  it tries the paired desktop's URLs (last good first), pins its certificate via
  `HttpOverrides.global`, and sets the same base URL and token providers. Any
  `HttpClient` made outside Dio must come after the pin is installed;
  `WebSocket.connect` ignores `HttpOverrides`, so the chat socket gets a pinned
  client explicitly.
- Remote access (Phase 10, off by default) is a launcher setting
  (`RemoteAccess` in `backend_launcher.json`; `setRemoteAccess` saves it and
  restarts the backend). When on, the launcher runs `python -m app.serve`:
  the usual loopback HTTP listener for the desktop, plus HTTPS on `0.0.0.0`
  on a fixed port (8765) with a self-signed certificate in
  `<data_dir>/remote/` that phones pin by SHA-256. Only the loopback server
  runs the lifespan. `HYPATIA_REMOTE_ACCESS_ENABLED=1` makes the backend accept
  any Host header, and it refuses to start in that mode without a launch
  token. A token that isn't the launch token is
  looked up in the database, so tests sending one need the schema migrated.

Wiki page paths from LLM output, `PUT /wiki/pages/...` and backups go through
`wiki_parser.normalize_page_path`. It accepts only `pages/**/*.md` with no `..`
or `.git` segments (backups may also restore top-level `index.md`). Backups
carry wiki git history as `wiki-history.bundle` and never a `.git` directory.
Import ignores `.git` entries, so an untrusted backup can't plant git config or
hooks.

## Credential storage

API keys are stored via `backend/app/services/credential_store.py`:
- Primary: platform-native keyring (Windows Credential Manager, macOS Keychain,
  Linux Secret Service / GNOME Keyring / KDE Wallet) via the `keyring` library.
- Fallback: access-restricted JSON file (`.credentials` in `data_dir`,
  chmod 600 on Unix) when no keyring backend is available (CI, headless Linux).
- On startup, the lifespan in `main.py` seeds the credential store from any
  `HYPATIA_*_API_KEY` / `HYPATIA_GITHUB_TOKEN` env vars if the store is empty,
  and backfills `settings` from the store if env vars are unset.

Non-secret settings (`llm_provider`, `llm_model`, `whisper_model_size`, etc.)
are persisted via `backend/app/services/settings_store.py` to
`<data_dir>/settings.json`.

## Coding conventions

**Python (backend)**:
- Formatted and linted with [ruff](https://docs.astral.sh/ruff/) —
  `line-length = 100`, `target-version = "py311"` (see `backend/pyproject.toml`).
  There is no separate black step; `ruff format` is the formatter.
- Type-checked with `mypy` (`python_version = "3.11"`, `ignore_missing_imports = true`).
- SQLAlchemy 2.0 style: `DeclarativeBase`, `Mapped[...]` / `mapped_column`.
- Settings live in `app/config.py` as a single Pydantic `Settings` singleton
  (`settings`), populated from `HYPATIA_*` env vars / a `.env` file.

**Dart (frontend)**:
- Formatted with `dart format` and linted with `flutter analyze`, using the
  standard Flutter/Dart lint set (see `frontend/analysis_options.yaml`).
- Import `package:material_ui/material_ui.dart`, not the deprecated
  `package:flutter/material.dart`. Material is a separate package since Flutter
  3.50, with its own `ThemeData`. `MaterialUiCompatibilityBridge` in `app.dart`
  passes the theme to dependencies still on the old library; drop it once they
  move.
- Don't hard-code `VisualDensity.compact` or small button constraints: the
  theme's adaptive density keeps desktop compact and makes touch targets 48 dp.
  Use `HypatiaTokens.iconButtonSize` / `HypatiaTokens.touch`. Widget tests run
  as Android (touch) by default; pin desktop behaviour with
  `TargetPlatformVariant.only(TargetPlatform.windows)`.

## Testing and quality checks

These are exactly the checks CI runs (`.github/workflows/ci.yml`); run them
locally before committing. CI pins Flutter (`flutter-version` in `ci.yml` and
`build-desktop.yml`) to the version used locally, currently 3.50.1, because the
formatter and analyzer change between releases. Upgrade both together.

```bash
# Backend (from backend/, with .venv active or using .venv's python directly)
ruff check .
ruff format --check .
mypy app
pytest tests/ -m "not integration"     # fast unit tests, mocked LLM

# Frontend (from frontend/)
flutter analyze
dart format --set-exit-if-changed .
flutter test
```

Integration tests that need a real LLM API key are marked `@pytest.mark.integration`
and excluded from the fast run above; they run nightly instead
(`.github/workflows/nightly.yml`) via `pytest tests/ -m integration`.

Test isolation (`backend/tests/conftest.py`, `backend/tests/e2e/conftest.py`):
- Every test restores all `settings` fields afterwards and uses an in-memory
  credential store instead of the platform keyring.
- The process-wide ingestion queue is an inert stub; tests that need a live
  worker construct `IngestionQueue` themselves (see
  `tests/e2e/test_file_deletion_races.py`).
- E2E tests start from default settings and patch `get_llm_provider` in every
  module that imports it by name, plus the Ollama lifecycle hooks. When a
  new module imports `get_llm_provider`, add it to `_LLM_PROVIDER_TARGETS`.

`backend/requirements.lock` is a universal `uv` lock of runtime + dev deps.
CI regenerates it and fails on any diff; after editing `pyproject.toml` run
`python -m uv pip compile pyproject.toml --extra dev --universal --python-version 3.11 -o requirements.lock`
from `backend/`. `--python-version 3.11` matches `requires-python`; without it
uv targets the local interpreter and drops markers CI's 3.11 run needs.

`ci.yml` also builds an unsigned debug APK (ubuntu) and an unsigned iOS release
build (`--no-codesign`, macOS runner) on every PR, so mobile breakage shows up
before the mobile client exists.

`.github/workflows/build-desktop.yml` is a reusable workflow that builds the
Windows, macOS, and Linux desktop apps, bundles the backend source, packages
them (Windows zip + Inno Setup installer, macOS zip, Linux tarball + AppImage),
and smoke-tests the packaged backend's `/health`. `manual.yml`
(`workflow_dispatch`) calls it to upload the packages as artifacts and also
runs the backend E2E suite. `release.yml` runs on `v*` tags: it checks that the
tag matches both `frontend/pubspec.yaml` and `backend/app/__init__.py`, calls
the build, and publishes the packages plus `SHA256SUMS.txt` to GitHub Releases.

## Conventions for contributions

- Don't add abstractions, error handling, or config for scenarios the current
  phase doesn't need — follow the phase-by-phase plans in `docs/plan/`.
- Keep `docs/api-contract.yaml` and `backend/app/models/schemas.py` consistent
  with each other and with the actual implemented routes.
- Never commit secrets; API keys are read from env vars / `.env`
  (`.env` is gitignored) or, for nightly CI, from repository secrets.
