# Podiatry Pulse

A native macOS intelligence platform for the podiatric medical profession. It collects news, professional politics, legislation and regulation, online discussions, organization webpages, conferences, employment and industry developments, and research into one local-first dashboard you can open every morning.

Built with Swift, SwiftUI, Swift Charts and SQLite (FTS5). All data stays on your Mac.

## Quick start

Requirements: macOS 14 or later and the Swift toolchain (the Xcode Command Line Tools are enough; full Xcode isn't required).

```bash
cd "PodiatryPulse"
./scripts/build_app.sh --install     # builds, signs ad-hoc, copies to /Applications and launches
```

Or build without installing (`./scripts/build_app.sh`) and open `dist/Podiatry Pulse.app`.

When it opens for the first time:

1. Click **Get Started**. The app tests and refreshes every source; this first pass takes a minute or two.
2. Optional: open **Settings › AI**, choose a model, paste an API key and set a monthly limit.
3. Optional: open **Settings › Integrations** and add your Gmail address and an app password, then turn on **Email newsletters** in **Sources**.
4. macOS asks whether Podiatry Pulse may send notifications. Allow it if you want alerts.

The app keeps running in the menu bar (pulse icon) after you close the window, so scheduled refreshes, page checks and the weekly digest keep working. You can turn on **Open at login** in Settings › General.

For development, `swift run PodiatryPulse` also launches the app. It has no bundle when run that way, so notifications are disabled.

## What's inside

| Area | What it does |
|---|---|
| **Today** | A daily briefing with stat strip, a 14-day volume chart by category, this week's category mix, source health, top developments, breaking news (published within 48 h), policy, new research, trending discussions, upcoming deadlines and conferences, watchlist updates, recently changed webpages, and emerging topics. |
| **Intelligence sections** | Professional Politics, Legislation & Policy, Online Discussions, Organizations, Conferences, Employment, and Industry & Technology. Each has a resizable list and reader with filters for date window, sort, source, topic and unread. |
| **Reader** | Shows the headline, source, **publication date vs. discovery date**, category, the relevance score and its breakdown, the source text, entities and topics, consolidated duplicate coverage, related stories, and an AI analysis that keeps reported facts separate from commentary. |
| **Watchlists** | 11 prepopulated watchlists. Each takes keywords (use `a+b` to require both words), excluded keywords, organizations, sources, categories, a minimum score and notification settings. |
| **Page Changes** | Snapshots of organization, board and agency webpages. It filters out navigation, footers, cookie banners, ads, timestamps and copyright lines, hashes pages with dates masked, keeps snapshot history, shows side-by-side diffs with word-level highlights, and scores how significant each change is. It can add an AI explanation and alert you. |
| **Research** | PubMed search with journal, study-design, year and has-abstract filters. Also PMID/DOI/PMCID lookup, abstract viewing, saved searches that alert on genuinely new results, collections, and AMA/APA/BibTeX/RIS export. Study design comes from PubMed publication types and abstract wording, and is labelled as abstract-level only. |
| **Weekly Digest** | Executive summary, major developments, politics and controversies, legislative and regulatory items, research, discussions, industry, upcoming events, issues worth monitoring, and numbered source links. Export to Markdown, HTML, PDF or plain text, or copy as Markdown, plain text or rich text for email or Substack. It's generated automatically each week, or on demand with ⇧⌘D. |
| **Search** | Local full-text search (SQLite FTS5) across headlines, content, summaries, AI text, organizations and entities, tags, research abstracts and webpage change history. Supports `"phrases"`, `OR` and `-exclusions`, with date, source and category filters. |
| **Sources** | Lists every source with its website, collection method, last success and last attempt, item count, interval, status, error and an enabled switch. You can test a source, refresh it, add RSS/API/PubMed/scrape/email sources, and view the activity log. |
| **Notifications** | High-priority items (with a threshold), watchlist matches, forum posts that name individuals, significant page changes, new research, legislative updates, and digest completion, with quiet hours. |

### Keyboard shortcuts

| Shortcut | Action |
|---|---|
| ⌘R | Refresh all sources |
| ⇧⌘D | Generate weekly digest |
| ⇧⌘F | Search everything |
| ⌘1 – ⌘9, ⌘0 | Jump to Today, All, Politics, Legislation, Discussions, Research, Watchlists, Saved, Digest, Page Changes |
| ⌥⌘S | Sources |
| ↑ ↓ | Move through a list |
| S / U / O | Save, toggle read, or open the original (list focused) |
| ⌘O | Open the original (reader) |

## How relevance is scored

Every item gets a 0–100 score made of six visible parts, and the reader shows each part with the reason behind it:

* **Professional significance**: high-stakes topics (scope, certification, parity, legislation, reimbursement, controversy, licensure, private equity), named organizations, and whether the item is podiatry-specific. When AI is on, the model's own 0–10 rating is averaged in.
* **Recency**: the publication date with a 4-day half-life. Items with no publication date are discounted and never treated as breaking.
* **Source reliability**: a per-source prior you can edit.
* **Your interests**: matches against your interest keywords (Settings › Scoring) plus watchlist hits.
* **Clinical impact**: clinical terms and study design.
* **Regulatory impact**: regulatory terms, or the legislation category.

You can change the weights in Settings › Scoring. Older items that are only discovered now are flagged as "older item" in orange. They are left out of breaking news, alerts and the weekly digest.

## AI engine (optional)

* Providers: **Anthropic Claude** (Opus 5.5, Sonnet 5.5 or Haiku 5.5, called over raw HTTPS because there is no official Swift SDK) or any **OpenAI-compatible** endpoint, such as OpenAI, LM Studio or Ollama.
* Article analysis uses JSON-schema structured output. It returns a summary, category, entities, why it matters to podiatrists, reported facts vs. commentary, evidence type (clinical evidence, marketing, opinion and so on), and ratings for significance, clinical impact and regulatory impact.
* Every prompt says to use only the supplied text and never invent facts, quotes, citations or events. AI output is always labelled as interpretation and shown next to the source text and original link.
* In the digest, the AI must cite numbered items. Any citation that doesn't point to a real item is removed before saving.
* Responses are cached by content hash, so each item is analysed once. Cost is estimated per call from token usage. A **monthly spending limit** blocks further calls once reached, and usage is shown in the sidebar footer and in Settings › AI.
* Email newsletters can be split into individual stories by the AI when it's enabled. Otherwise stories are taken from the newsletter's own links.
* API keys are stored in the macOS Keychain, never in the database.

## Sources

Every source starts as **Untested**. It only becomes **Operational** after a real fetch on your Mac returns items. A failure marks it **Degraded** (it worked before), **Failing**, or **Restricted** (HTTP 401/403/451, robots.txt disallow, or missing credentials). Each source runs separately with bounded concurrency, so one broken source never interrupts the others.

| Group | Sources (built in) | Method |
|---|---|---|
| Organizations | APMA, ACFAS, ABFAS/ABPM, AACPM/CPME, AAPPM/ASPS/ACFAOM/AAPSM, state associations, AOFAS | Google News RSS searches, plus page monitors on APMA, ACFAS, ABFAS, ABPM, CPME, AACPM and AAPPM sites |
| Professional news | Podiatry headlines, trade press (Podiatry Today, PM, LER, HMP), scope and parity | Google News RSS |
| Community | Reddit r/podiatry, Reddit-wide podiatry mentions, Student Doctor Network podiatry tag | Reddit RSS; SDN link scrape (robots.txt honoured) |
| Government | Federal Register (podiatry; CMS payment), Congress.gov bills, LegiScan state bills, CMS/MAC/CPT news, Indiana Board of Podiatric Medicine page, CMS Physician Fee Schedule page | Public JSON APIs, RSS, page monitor |
| Industry | FDA device recalls and 510(k) clearances (foot/ankle), PE and consolidation, devices and implants, AI in podiatry | openFDA API, Google News RSS |
| Employment & events | Podiatry employment, Indiana podiatry, conferences | Google News RSS |
| Research | Foot & ankle journals, podiatry research, diabetic-foot RCTs and reviews; 2 seeded saved searches | NCBI E-utilities |
| Email | Podiatric Medical News (bblock@podiatricnews.com) and PM Pulse from Podiatry Management (newsletter@pmpulse.podiatrymanagement.com, matched by domain); add The Footnotes' sender if you get it by email | IMAP (Gmail app password) |

Run `./scripts/verify_sources.sh` to test every built-in source and page against the live internet. It writes a report to `docs/source-verification.txt`.

### Known restrictions

* **LinkedIn** (The Footnotes) does not allow scraping. To include it, turn on LinkedIn's email delivery for the newsletter and add the sender address to the Email newsletters source.
* **Student Doctor Network** may block automated access or change its layout. The source honours robots.txt and shows Restricted or Failing instead of guessing.
* **Reddit** rate-limits unauthenticated RSS readers. Refresh intervals default to 1–2 hours.
* **Congress.gov** works with the shared `DEMO_KEY`, but a free api.data.gov key is more reliable. It only searches bill titles, using the 250 most recently updated bills each run.
* **State legislatures** have no common format. State bills come through **LegiScan**, which needs a free key and is off until you add one.
* **Medicare Administrative Contractors** have no consistent feeds. They're covered through news searches, and you can add any MAC page to the change monitor.
* **Organization pages** behind member logins can't be monitored. Only public pages are fetched.
* Google News links point to Google's redirect for the original publisher. The publisher's name is shown on every item.

## Gmail newsletter import

1. Turn on 2-Step Verification on your Google account, then create an **app password** (Google Account › Security › App passwords).
2. In **Settings › Integrations**, enter your Gmail address and the app password, then click Save to Keychain.
3. In **Sources**, turn on **Email newsletters**. Its options are:
   * `senders = bblock@podiatricnews.com, pmpulse.podiatrymanagement.com` lists the senders to import.
   * `trashAfterImport = 1` moves each processed email to Gmail **Trash**, where it stays recoverable for 30 days. Set it to `0` to leave emails in place.
   * `days = 21` sets how far back to look.
4. An email is moved to Trash only after its content has been saved as items. Each message is processed once.

## Architecture

```
Sources/
  PulseCore/                 Platform logic (no UI)
    Database/                SQLite wrapper, migrations (PRAGMA user_version), Store, FTS search
    Models/                  Article, Source, Watchlist, MonitoredPage, ResearchArticle, …
    Net/                     HTTP client (timeouts, UA, robots.txt)
    Parsing/                 RSS/Atom parser, HTML→text, dates
    Adapters/                One adapter per collection method (RSS, PubMed, Federal Register, Congress, openFDA, LegiScan, link scrape)
    Email/                   IMAP client (Network.framework) + MIME parser + newsletter adapter
    Intelligence/            Taxonomy/tags, entity extraction, dedup, relevance scoring, watchlists, trends
    AI/                      Provider-agnostic client (cache, usage, limits) + structured analyzers
    Monitor/                 Diff engine, normalisation, change significance
    Research/                PubMed client, study-design classifier, citation export
    Digest/                  Weekly digest builder + HTML/plain-text export
    Engine/                  Ingestion engine, page monitor, research monitor
    Registry/                Built-in sources, monitored pages, watchlists
  PodiatryPulse/             SwiftUI app (views, scheduler, notifications, Keychain, PDF export)
  PulseCLI/                  pulse-cli: verify / refresh / digest from the terminal
Tests/PulseCoreTests/        Swift Testing suite
scripts/                     build_app.sh, verify_sources.sh
```

**Adding a new kind of website:** add a case to `SourceKind`, write a `SourceAdapter` that returns `[FetchedItem]`, and register it in `AdapterRegistry`. Deduplication, tagging, scoring, watchlists, search, notifications and the digest all apply automatically.

**Adding a feed or page without code:** use Sources › Add Source, or Page Changes › +.

Data lives in `~/Library/Application Support/Podiatry Pulse/pulse.sqlite`, with WAL journaling. Secrets are kept in the Keychain under the service `com.soleintelligence.podiatrypulse`. Logs go to unified logging (subsystem `com.soleintelligence.podiatrypulse`) and to the in-app Activity Log.

## Tests

```bash
./scripts/test.sh
```

On a Mac with Xcode, plain `swift test` works too. With Command Line Tools only, `swift test` builds the tests but runs none, because SwiftPM does not find the Swift Testing framework on its own; the script passes the path it needs.

The tests cover migrations, ingestion and URL deduplication, FTS search, RSS/Atom parsing, HTML boilerplate removal, robots.txt, MIME and quoted-printable decoding, title-similarity dedup, transparent scoring and recency, the taxonomy and entity and person-name detection, watchlist logic, the study-design classifier, trend detection, digest citation validation, the diff engine, date-only change suppression, change significance, citation formats, digest HTML/plain-text export, and the PubMed query builder.
