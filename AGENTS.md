---
description: Project architecture, constraints, and coding rules for the Atelier (tailor_book) Flutter app.
---

# Atelier (`tailor_book`) Project Rules

## Project Overview & Stack

- **App**: Flutter app "Atelier" — an offline-first customer measurement book for one tailor shop on one device.
- **Core Stack**: `sqflite` (tables: `customers`, `images`), `flutter_bloc`, `shared_preferences`.
- **Image Storage**: Images live under the app documents directory at `customer_images/customer_<id>/<file>`. `images.image_path` is stored **relative** to the documents directory.
- **Existing Backup**: Manual zip backup/restore lives in `lib/services/backup_service.dart` and must continue working.

## Drive Backup & Restore Goal

- Support Google Drive-based automatic backup (`Off` / `Daily` / `Weekly`) and restore after reinstall (WhatsApp-style), while staying offline-first.
- **Local SQLite is always the source of truth.**

## Architecture & Coding Standards

- **SOLID & DRY**: Write small, single-purpose classes. Depend on abstractions and use constructor injection.
- **No new singletons**: Do not introduce singletons in new code.
- **UI separation**: Keep business logic out of widgets.
- **Logging**: Never use `print()`. Use `debugPrint` behind a tiny logger abstraction/helper.
- **Project structure**: Follow the existing code style and folder layout (`lib/services`, `lib/models`, `lib/screens`, `lib/widgets`, `lib/bloc`, `lib/core`, `lib/database`).
- **Testing**: Write unit tests with fakes for all new non-UI logic.

## Dependencies & API Constraints

- **No unapproved packages**: Do not add dependencies other than those explicitly named by the user.
- **`google_sign_in` API**: Must use the `7.x` API (`authenticate` + `authorizationClient`), **not** `6.x` examples.

## Task Scope

- Do not modify unrelated files.
- Perform only the specific task requested, then stop and summarize what changed — do not start the next task.
