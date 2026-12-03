# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Direction (Nov 2026)

Boolaa ships as a **native SwiftUI iOS app** (`apps/boolaa-ios`), a **native Kotlin/Jetpack Compose Android app** (`apps/boolaa-android`) and a **Next.js web app** (`apps/boolaa-web`), all talking straight to Supabase. All three ship in **en, ro, fr, es, it**. `docs/i18n-glossary.md` fixes the product terms, the informal tone, the plural and diacritic rules and how backend errors are mapped. Every new user-visible string needs all 5 languages.

- **Product spec**: `docs/boolaa-spec.md` lists the screens, flows and visual language, and summarizes the backend contract. Keep both clients in step with it.
- **Backend contract**: `supabase/migrations/*.sql` holds the tables, RLS policies and RPCs. Membership changes go only through RPCs (`create_bubble`, `request_to_join`, `approve_join_request` (majority vote), `reject_join_request`, `remove_member` (owner only), `toggle_rsvp`). After a member is removed, a trigger hands ownership to the oldest member, deletes a bubble once it has no members, and admits queued requests that now have a majority. `try_admit_join_request` is internal only. Change the schema with a new migration, never by editing an applied one. Then regenerate the web types with `npm run db:types` (repo root).
- **Storage**: the photo buckets are `avatars`, `food.images`, `market.images`, `bubble.images` (`<bubble id>/`), `link.previews` (server-written) and `chat.images`, and **all are private** (`20261123210000_private_photos.sql`). Object paths must start with `<auth uid>/`, which RLS enforces. Rows keep the `/object/public/` URL only as an identifier; clients show signed URLs through one helper each (web `src/lib/storage-url.ts`, iOS `PhotoURLs`, Android `PhotoUrls`). Never render a stored photo URL directly.

## Local Supabase

`supabase start` (or `npm run db:start`) runs on the **553xx ports** (API `http://127.0.0.1:55321`, DB `55322`, Studio `55323`, Mailpit `55324`), because CleanMyMac holds 54321. `supabase db reset` re-applies the migrations and `supabase/seed.sql`. `supabase status -o env` prints the keys. Seeded logins are `alice@`, `bob@` and `carol@boolaa.test`, all with password `password123`. To check RLS in SQL, set `role authenticated` and `request.jwt.claims` with `sub` in a transaction.

## Repository layout

The root is one git repo (`unalome-ai/boolaa`, branches `develop` and `main`; a push to `main` deploys boolaa.ro). The root `package.json` only holds the Supabase scripts; each app has its own toolchain (`boolaa-web` uses npm with its own lockfile). The legacy Expo prototype (`apps/boolaa`) was deleted in Dec 2026; it is in git history if a reference is ever needed.

## Commands

**Web** (`apps/boolaa-web`, npm). Run `npm run dev -- -p 3100`, plus `npm run build`, `npm run lint`, `npm run typecheck` and `npm run test:e2e` (Playwright against the local Supabase). To run one test: `npx playwright test tests/smoke.spec.ts -g "carol"`. Some Next 16 details matter here:
- The middleware file is `src/proxy.ts`.
- Pages are thin server wrappers around a client-side `view.tsx` and export `instant = false`.
- The current bubble is stored in the `boolaa_bubble` cookie.
- Visited routes stay mounted but hidden, so Playwright selectors must be scoped to the visible page.

**iOS** (`apps/boolaa-ios`). The project is generated with xcodegen and the `.xcodeproj` is gitignored, so edit `project.yml` and then run `xcodegen generate`. Build and test with `xcodebuild -project Boolaa.xcodeproj -scheme Boolaa -destination 'platform=iOS Simulator,id=<UDID>' build|test`. To run one target or test, add `-only-testing:BoolaaTests/<Suite>`. Use `id=` rather than `name=`, because simulator names are duplicated on this machine. To view a simulator, run `open -a DeviceHub`; Xcode 27 replaced Simulator.app with DeviceHub. Other details:
- Supabase settings live in `Config/Local.xcconfig` (gitignored). Write the URL as `http:/$()/…`, because xcconfig treats `//` as a comment.
- The project uses Swift 6 strict concurrency.
- The DEBUG-only launch arguments are listed in `Boolaa/App/DebugHooks.swift`. For example, `-UITestAutoLogin` signs in automatically.
