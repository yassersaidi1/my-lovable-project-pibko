# Accounts Manager (Netflix / Prime Video / Crunchyroll)

## What you'll see in the admin

- Sidebar: **Netflix Manager** → **Accounts Manager**.
- New landing page at `/admin/accounts` with **3 cards** (Netflix, Prime Video, Crunchyroll), each showing:
  - Total accounts, available, sold, deleted
  - Last sync time
  - **Red warning** when available = 0
- Clicking a card opens that platform's manager (same UI as today's Netflix manager), with a top tab bar to switch platforms.
- Account detail page works the same for all three platforms.
- The current `/admin/yintflix` URL **keeps working** (redirects to `/admin/accounts/netflix`) so nothing breaks.

## Sheets

| Platform     | Sheet ID                                          | Profiles |
| ------------ | ------------------------------------------------- | -------- |
| Netflix      | (existing — unchanged)                            | current  |
| Prime Video  | `1Afd344-unwgbfzhoYTorsLKWY7zurOT3-aDsrhIJI14`    | **6**    |
| Crunchyroll  | `1OtaZyzZ8Ldbl-fax0vMFis3BTuBvvUPwECOLXARVIkc`    | **5**    |

Each platform reads/writes only its own sheet — data is never mixed.

## Products

- Each product gets a **platform** tag (`netflix` / `prime` / `crunchyroll` / `none`).
- All existing products default to `netflix`, so current orders behave exactly as today.
- The product form gets a "Platform" dropdown so you can mark a product as Prime Video or Crunchyroll.
- When a paid order is completed, the system auto-assigns an account **from the matching platform's pool only**.

## Netflix preservation

- Existing Netflix sheet mapping, profile count, UI flows, sync direction, and webhook are untouched.
- The refactor adds a `platform` parameter to the shared sync code; Netflix continues to call it with `'netflix'` and the existing sheet ID — bytes-for-bytes identical behavior.

## Technical details

### Database migration
- Add `platform text NOT NULL DEFAULT 'netflix'` to `sub_accounts`, `customer_sub_accounts`, and `products`.
- Add a CHECK constraint: `platform IN ('netflix','prime','crunchyroll','none')`.
- Backfill: all existing rows stay `netflix`.
- Add index `(platform, status)` on `sub_accounts` for fast inventory counts.

### Sheet sync refactor
- `src/lib/yintflix-sync.server.ts` → `src/lib/accounts-sync.server.ts` keyed by platform:
  ```ts
  const PLATFORM_CONFIG = {
    netflix:    { sheetId: env.NETFLIX_SHEET_ID,    profiles: 5, tab: 'Sheet1' },
    prime:      { sheetId: env.PRIME_SHEET_ID,      profiles: 6, tab: 'Sheet1' },
    crunchyroll:{ sheetId: env.CRUNCHYROLL_SHEET_ID, profiles: 5, tab: 'Sheet1' },
  }
  ```
- All `listSheetRows`, `pushToSheet`, `markDeleted`, etc. take `platform` and route to the correct sheet.
- Webhook at `/api/public/hooks/yintflix-sync` keeps the same URL (Netflix wiring intact) and gets two new sibling routes for the other platforms.

### Routes
```
src/routes/
  admin.accounts.tsx              (layout, tab bar)
  admin.accounts.index.tsx        (3 platform cards)
  admin.accounts.$platform.index.tsx   (account list — current yintflix.index.tsx, parameterized)
  admin.accounts.$platform.$id.tsx     (detail — current yintflix.$id.tsx, parameterized)
  admin.yintflix.*                (kept as thin redirects to /admin/accounts/netflix/*)
```

### Auto-assign on order
`src/lib/yintflix-sync.server.ts`'s assignment function will filter `sub_accounts` by `platform = products.platform` so a Prime Video order never pulls a Netflix account.

### i18n
New keys added to ar/fr/en for the landing cards, tabs, platform names, and "out of stock" warning.

## Out of scope (let me know if you want any of this)

- Changing pricing, plans, or customer-facing product pages — only admin and order-fulfillment wiring change.
- A separate Prime/Crunchy webhook secret — they'll share the existing `YINTFLIX_SYNC_SECRET`. If you want one secret per platform, say so and I'll split them.

## Deliverables

1. DB migration (platform column + index + backfill).
2. Refactored `accounts-sync` server module with per-platform sheet config.
3. New `/admin/accounts` landing with platform cards.
4. Platform-parameterized list + detail routes.
5. `platform` field in ProductForm + product list badge.
6. Sidebar rename + redirects from old `/admin/yintflix`.
7. Translations for ar / fr / en.
8. Two new secrets requested before coding: `PRIME_SHEET_ID`, `CRUNCHYROLL_SHEET_ID` (you've given them above — I'll add them).

After you approve, I'll: (a) request the two sheet IDs as secrets, (b) run the DB migration for approval, (c) ship the code.
