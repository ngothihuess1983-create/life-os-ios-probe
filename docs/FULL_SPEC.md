# Life OS iOS — Full Product Specification & M1–M4 Acceptance Matrix

Target baseline: **iOS 18.0+ deployment target · Swift 6.0 · Xcode 27.2 · Real-device target iOS 26.7.3**  
All 3 XcodeGen targets (`LifeOSBase`, `LifeOSFull`, `LifeOSWidget`) must stay buildable, `hub/docs/sync-v1.md` (9-field event envelope + 16/16 tests) stays frozen and untouched, and zero proprietary third-party binaries may be committed.

---

## 0. Core Product Architecture (Non-Negotiable Redlines)

1. **Strict 3-Tab Separation (No Mixed Bookkeeping & Status, No Crowded Single Page)**:
   - **Tab 1 · `状态` (Status — Auto iOS Health + Light Life Tracking, ZERO bookkeeping)**:
     - Top-level screen stays calm and uncrowded: foreground/pull-to-refresh **auto-synced Apple Health summary** (first-launch in-page authorization banner, never buried in Settings), 1-tap Smoking `+1`, today's **Life Stamp Chips** (one-tap preset tags: 跑了客户上门 / 折腾项目 / 朋友开黑 / 独处LOL / 好好吃饭 / 喝奶茶 / 看番 / 睡了个好觉), and Screen Time OCR readout.
     - All deep breakdowns (sleep stages Deep/Core/REM/Awake + bedtime/wake time, 7/30-day honest gap-breaking trends, record history/edit/void) live in pushed **secondary detail pages**.
   - **Tab 2 · `记账` (Ledger — Full Cungen-Grade Bookkeeping Core, ZERO life status)**:
     - Top-level screen: tactile **vertical 3-ticket fan + precision ruler & vermilion needle** + **expandable physical paper drawer** showing recent notched receipt stubs (with brand/merchant badges & tilted seals) and upcoming recurring bills.
     - Dedicated **secondary pages / sheets** reachable cleanly from top bar & drawer:
       - **Wallet Card Stack (`钱包`)**: multi-account layered physical cards (WeChat, Alipay, bank cards, credit cards, cash), tap stack to cycle, peelable diagonal film effect, custom photo avatar icon, bank/brand search, per-account ledger & projected balance.
       - **Recurring Bills & Subscriptions (`周期账单`)**: both **recurring expense** and **recurring income** (daily / every N days / weekly / monthly / yearly), pause & skip paused dates on resume, due reminders, step-wise future balance projection.
       - **Water Pool Calendar (`水池日历`)**: real-time **「天光入池」** weather-linked Metal water ripple calendar (pure `CoreLocation` GPS/system location — NEVER IP geolocation — + Open-Meteo 7-day forecast + offline 100+ city search + 8 weather × light/dark × day/night sky), calendar cells display **daily income & expense directly**, tap/0.2s long-press drag selects any day, bottom shows **streamlined monthly summary** (count/expense/income/net) + upcoming bills + selected day stubs.
       - **Monthly Report (`月报 · 支出去向`)**: categories + merchants unified under 「支出去向」 (each item drills down into matching transactions), transfers & repayments isolated cleanly (excluded from income/expense totals), 7/30-day trend charts.
       - **Multi-Model AI Ledger Assistant (`AI 助手`)**: OpenAI-compatible presets (DeepSeek, Qwen, Kimi, Zhipu, SiliconFlow, Doubao, OpenAI, OpenRouter, local LAN Hub), tool-calling queries & natural-language bill entry.
       - **Import / Backup (`导入与备份`)**: WeChat & Alipay CSV bill import with idempotent deduplication, local full JSON backup & safe corruption-preserving recovery (never uses iCloud backup).
   - **Tab 3 · `存档` (Archive — Light RPG Save-Point & Data Center)**:
     - Layered **Archive Card Stack** (switchable titles + never-decreasing 3 attributes: 有序 / 建造 / 好奇) + **Monthly Milestone Wall** (life stamps + PC-Agent pushed `milestone` records) + Conflicts / OCR Drafts / LAN Hub Sync & Settings.
2. **Data Honesty & Privacy Redlines**:
   - Missing/unlogged days are always `nil` / `未知` / `—` (never coerced to `0`, never drag down daily averages, always break lines honestly in charts).
   - Midnight rule (`00:00–04:00`): defaults to today with 1-tap toggle to attribute to yesterday (`business_date`).
   - Home Screen, Lock Screen, and App Switcher display clear numbers by default; manual privacy toggle remains available in Settings.
   - Tactile physical craft: warm cotton paper + vermilion accent + `SF Pro Rounded` monospaced digits + notched dashed receipt stubs + tilted seals + iOS 26 `.glassEffect` strictly on navigation/floating controls (never on scrolling content cards), graceful `.regularMaterial` fallback on iOS 18–25.

---

## 1. Milestone Breakdown & Exclusive File Ownership

No concurrent edits to the same file. Each milestone passes offline tests + cross-vendor review before merging into `main`.

### M1 · Core Data Engine & Ledger Foundation
- **Codex Exclusive Files**: `src/app/ProbeStore.swift`, `src/app/Domain/*`, `src/app/Ledger/*`, `scripts/check-p1.mjs`, `scripts/JournalChecks.swift`
  - Freeze clean Swift DTOs & `LedgerRepository` protocol + realistic mock fixtures so Gemini can build M1 UI immediately after M1-Core merges.
  - Additive GRDB `v3_ledger_core` migration (zero loss of existing `v1_sync_events` / `v2_local_captures` data; 100% compatible with `sync-v1` `events` table):
    - `accounts` (id, name, kind: cash/debit/credit/ewallet/investment, currency, initial_cents, icon_key, custom_photo_path, color_hex, film_peeled, archived, sort_order)
    - `ledger_entries` (projection / double-entry fields: type: `expense` / `income` / `transfer` / `repayment`, amount_cents, currency, fx_rate_micros, base_cents, account_id, target_account_id, category, merchant, brand_key, note, business_date, recurring_rule_id, source, voided)
    - `recurring_rules` (id, direction: `expense` / `income`, title, amount_cents, currency, account_id, category, merchant, brand_key, cadence: `everyNDays(n)` / `weekly` / `monthly` / `yearly`, next_due_date, paused, paused_since, remind_days_before)
    - `fx_rates` (currency, rate_to_cny_micros, updated_at, source) — supporting CNY, USD, JPY, HKD, EUR, GBP, TWD, CAD, KRW, MYR.
  - Pure deterministic `LedgerEngine` (100% testable in pure Swift without UIKit/iOS SDK):
    - Exact `Int64` minor-unit / `Decimal` math (never float accumulation).
    - Real-time per-account balance calculation (`initial + income - expense - transferOut + transferIn - repaymentOut + repaymentIn`).
    - Transfer & repayment strictly excluded from income/expense totals & 「支出去向」.
    - Recurring schedule generator: handles `everyNDays`, month-end clamping (e.g. Jan 31 → Feb 28/29), **skips paused intervals on resume**, produces upcoming due list (`本月还要扣`) & 30/90-day step-wise balance projection curve.
    - Clean `sync-v1` event emission helpers so every account/transaction/recurring mutation also appends valid 9-field `SyncEvent`s (`ledger.account`, `ledger.entry`, `ledger.recurring`, `record.void`, etc.) accepted by frozen `hub/src/sync.mjs`.
  - Automated checks: extend `scripts/JournalChecks.swift` & `scripts/check-p1.mjs` to test v2→v3 migration on a populated v2 DB, double-entry balance invariants, transfer/repayment exclusion, multi-currency conversion, recurring pause/skip & balance projection, and Hub `sync-v1` replay with deliberate negative tests.
- **Gemini Exclusive Files (immediately after M1-Core lands)**: `src/app/Design/*`, `src/app/Homes.swift`, `src/app/Paper.swift`, `src/app/Views/WalletStackView.swift`, `src/app/Views/OverviewDrawerView.swift`, `project.yml`, `codemagic.yaml`
  - Full tactile Overview Ticket Fan + Ruler Red Needle + Expandable Drawer (recent notched stubs + upcoming recurring bills) + Interactive Wallet Card Stack (tap to cycle, peelable diagonal film, bank search, custom photo avatar).

### M2 · Auto iOS HealthKit Status + Strong OCR V2 + Frictionless Capture
- **Codex Exclusive Files**: `src/app/SleepProbe.swift`, `src/app/Health/*`, `src/app/ReceiptParser.swift`, `src/app/OCR/*`
  - Full HealthKit reader (`HealthKitEngine`): sleep bedtime/wake time + total + Watch stages (Deep/Core/REM/Awake), steps, active kcal, exercise minutes, stand hours, walking/running distance, resting & latest heart rate; foreground & pull-to-refresh auto-sync with manual-entry protection.
  - `ReceiptParser` V2: extracts **actual paid amount + merchant name + matched brand key + inferred category + payment channel** (WeChat Pay / Alipay / Meituan / Eleme / JD / Luckin / Chagee / Lawson / Apple / Steam), excludes refunds/strikethrough/discounts, realistic confidence calibration (high-confidence auto-commit instead of blocking at `0.90`), plus Screen Time multi-app parser (Bilibili / League / etc.).
- **Gemini Exclusive Files**: `src/app/Capture.swift`, `src/app/ProbeIntent.swift`, `src/widget/ProbeWidget.swift`, Share Extension target (optional 3rd App ID), `src/app/Views/StatusHomeView.swift`, `src/app/Views/HealthDetailView.swift`
  - Auto-pull HealthKit on foreground & pull-to-refresh + in-page authorization banner; `/grill-me` Life Stamp Chips; 1-step Back Tap / Action Button Shortcuts setup + Share Extension & clipboard OCR entry.

### M3 · Complete Ledger Loop (CSV Import, Backup, Monthly Report, AI Assistant)
- **Codex Exclusive Files**: `src/app/Import/*`, `src/app/Reports/*`, `src/app/AI/*`
  - WeChat Pay & Alipay CSV parsers with idempotent transaction-ID / fingerprint dedup; full local JSON export/import & corruption-preserving backup validator.
  - Monthly Report 「支出去向」 aggregation engine (category + merchant drill-down, 7/30-day honest-gap trend series).
  - Multi-model OpenAI-compatible AI ledger tool-calling engine (provider presets + structured tools: query spend, search bills, add entry, inspect upcoming recurring).
- **Gemini Exclusive Files**: `src/app/Editor.swift`, `src/app/Details.swift`, `src/app/Views/MonthlyReportView.swift`, `src/app/Views/RecurringView.swift`, `src/app/Views/AIAssistantView.swift`, `src/app/Views/ImportBackupView.swift`, brand icon catalog.

### M4 · 「天光入池」 8-Weather Metal Shader, 120Hz Optimization & Archive Wall
- **Codex Exclusive Files**: `src/app/Shaders/*`, `src/app/Renderer/*`
  - 8 weather types × light/dark × day/night Metal water-pool shader (sunbeams, moon/stars, clouds/fog, refracting raindrops, lightning flash, snowflakes) with off-screen 0% GPU halt and adaptive 30/120Hz frame pacing.
- **Gemini Exclusive Files**: `src/app/PoolCalendar.swift`, `src/app/Weather/*` (`CoreLocation` pure system GPS/location — zero IP fallback + Open-Meteo 7-day + offline 100+ city search), `src/app/Views/ArchiveView.swift` (Save-Point Card Stack + Monthly Milestone Wall), final integration & Codemagic release build.
