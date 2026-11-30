# PerfectCRM

PerfectCRM is the client relationship and communication hub for Sherpa
Holidays, a small US-based family-run Himalayan adventure-travel company. It
is the sibling of
[PerfectBook](https://github.com/SamSherpaDev/BK-app) (bookkeeping and
compliance, live at `perfectbook.sherpaholidays.com`); PerfectCRM will live
at `perfectcrm.sherpaholidays.com` on the same VPS.

PerfectBook stays the system of record for bookings, invoices, and money.
The CRM owns people, conversations, quotes, tasks, and the pipeline, and
reads PerfectBook through a small versioned, token-authenticated API (see
"PerfectBook connection" below). The client foundation currently supports leads,
clients, organizations, people, notes, search, and export. The message-template
library, outbound email, [Pipeline](#pipeline), and approval-only
[AI assistance](#ai-assistance) are also available; see [Templates](#templates)
and [Replying](#replying). Sensitive traveler documents
and date-of-birth data belong in PerfectBook; do not put them in CRM notes.

Stack: Rails 8.1, Hotwire (Turbo, Stimulus, importmap), Tailwind v4, three
SQLite databases (primary, cache, queue), Solid Queue running inside Puma,
Active Storage on an S3-compatible bucket - identical to PerfectBook so
runbooks and crews transfer. PerfectCRM's Washi visual contract lives in
[docs/DESIGN.md](docs/DESIGN.md); the proposed shared package is described in
[docs/DESIGN-SYNC.md](docs/DESIGN-SYNC.md).

For the first sign-in walkthrough and local demo data, see
[Getting started](docs/getting-started.md).

## Local development

```sh
bin/setup --skip-server
bin/dev
```

Open http://localhost:3000; `/up` reports application health. The root opens
Google sign-in; only accounts in the environment allowlist can enter. After
signing in, the root opens Today. SQLite and local uploads live in
`storage/`; development and tests need no bucket credentials.

For a credentials-free local sign-in, run
`GOOGLE_AUTH_TEST_MODE=true ALLOWED_GOOGLE_EMAILS=captain@example.test bin/dev`
and use the Google button. This development-only mode uses a fixed mock
captain identity and is ignored in production; never use it with business
data.

Bullet reports potential N+1 queries in development through `log/bullet.log`
and the Rails log. It runs without browser alerts or a page footer;
configuration lives in `config/environments/development.rb`.

## Navigation

On desktop, hover or focus the icon rail to reveal navigation labels and Sign
out. On mobile, use Open menu to show the drawer. The rail holds **Today**
(root), **Inbox**, **Leads**, **Clients**, and **Settings**. **Pipeline**
(`/pipeline`), **Quotes** (`/quotes`), **Templates** (`/templates`), and
**Channels** (`/channels`) are hidden from primary navigation and remain
reachable by direct URL. See [Today and follow-ups](#today-and-follow-ups), [Mail](#mail),
[Replying](#replying), [Templates](#templates), [Pipeline](#pipeline), and [Quotes](#quotes) for the live features. Settings provides appearance,
connections, automation settings (including a direct link to edit the First reply template and the itinerary and trip quiz email switches with their previews), ad conversions, email sender settings, and a footer export link; morning and pipeline digests, the [weekly ads report](#weekly-ads-report) (`/settings/weekly_report`), history import, and AI assistance cards are hidden from the Settings UI while their routes and background jobs remain active.

On phones (under 750px) a bottom tab bar holds **Today**, **Inbox**,
**Leads**, **Clients**, and **Settings** directly while the rail hides. Signed-in builders can preview every
component of the kit at `/design` (listed nowhere in the rail) in Paper
and Night.

Open a lead, client, or organization from the Leads or Clients list, then
come back with the browser's Back or the page's ← Leads or ← Clients link:
the list reopens at the row you opened instead of the top. Rail and tab bar
links open lists at the top.

PerfectCRM defaults to **Paper**, the light Washi scheme. In **Settings →
Appearance**, choose **Paper** or **Night** to apply the scheme immediately
and save it automatically - the choice submits its own form, so there is no
separate Save step. The status beneath the choice confirms when it is saved.
The choice is shared across the app and persists across navigation and later
sign-ins; signed-out pages use Paper. Device reduced-motion preferences
disable the ridge and enso animations and show thinking orbs as static frames.

## Channels

Channels (`/channels`) keeps the latest regular check for YouTube, TikTok,
TripAdvisor, Google Business Profile, Instagram, Facebook, Google Ads and Meta ads
in one list. Open the open-item count to see the short actions. Last check, review
count/rating and followers come from aggregate snapshots; earlier checks stay
stored. There are no manual check forms or trend charts.

Google Ads and Meta ads spend, inquiries and cost per inquiry use the last
complete Pacific week and the [Monday report's rules](#weekly-ads-report).
Missing spend or no inquiries makes cost unavailable. The
[channel spend endpoint](docs/channel-checks.md#weekly-spend-request) is for the
channels manager's Monday check, an external agent run outside PerfectCRM,
configured separately with the same `CHANNEL_CHECKS_TOKEN`. Nothing in
PerfectCRM calls it. Until that check posts spend, enter it on the Monday ads report page (`/settings/weekly_report`) as before.
Paid inquiries still come from CRM leads, not checks.
For the six organic channels,
inquiries come from the latest check: an optional aggregate count of contacts
on that channel itself, such as direct messages, never guessed from website
leads. Omitted or null counts mean Not checked; zero means none. Organic rows
show inquiries, reviews and followers, with no ad spend or cost per inquiry.
Check ingestion and the fixed privacy-safe action text are in
[the API contract](docs/channel-checks.md); bearer setup is in
[operations](docs/operations.md#channel-checks).

For a daily website-only spend comparison, open **Channels > Cost per inquiry**.
It shows daily source, campaign, and ad aggregates, excludes marked suspected
spam, and leaves missing spend or attribution unknown. Exact daily campaign
totals and optional ad breakdowns use the existing token-authenticated daily
spend API; see [the request and report rules](docs/channel-checks.md#daily-spend-request).

## Templates

Templates are the messages the captain sends over and over (first reply,
itinerary follow-up, deposit nudge, document request, pre-trip briefing,
during-trip check-in, review ask, repeat nudge), email only, always from
info@sherpaholidays.com. The index groups them by kind with Active /
Archived tabs carrying counts; each row shows its usage count and last use
so dead templates get pruned. New/edit pairs the form with a live preview
pane and a placeholder chooser that inserts at the cursor.

Placeholders render through `TemplateRenderer` against live values; see
[Replying](#replying) for context resolution and missing-value behavior.
The placeholder chooser uses `TemplateRenderer::PLACEHOLDERS` as its source.
Templates are seeded from `db/seeds/templates.rb` (idempotent; reruns never
overwrite captain edits). For existing-template wording migrations and the
pre-rollout inventory, see [quote terms](docs/quote-terms.md#operational-templates-and-rollout).
Unknown financial amounts, accepted dates or terms versions must be completed
before an outbound payment instruction can queue.

The default First reply introduces our Sherpa family business and invites a
short call before suggesting options. It lists no packages or prices. Its
wording migration updates only rows whose name, subject, and body still
exactly match the previous default. Subject or body edits are skipped and
logged; renamed templates are outside the migration.

The default First reply and Itinerary follow-up each carry one booking
paragraph with `{{booking_link}}` (see [Replying](#replying)): First reply
after "Please reply with a couple of times...", Itinerary follow-up before
"Best,". Their migration (`AddBookingLinkToCallTemplates`) inserts only that
paragraph, at that exact anchor line, into the rows still named as the
defaults, keeping each row's line endings. Rows already carrying
`{{booking_link}}`, without the anchor line exactly once, or without one blank
line (or the body's edge) on the paragraph's side of the anchor are skipped
and logged.

The default Review ask requests a Google review; ask every traveler,
regardless of how the trip went, and never offer gifts or discounts for reviews.
Review ask and Repeat-trip nudge also invite referrals from past travelers.
Record resulting inquiries with the `referral` source and note who referred
them; advisor referral codes and commissions are separate (see [Leads](#leads)).

The reply box embeds a searchable template picker. Insert fills the subject
and inserts the body at the cursor for review; usage is counted when a
message is queued, not when a template is inserted. Duplicate places the
copy at the end of the ordering, where Move up/down still works. Delete
archives a template referenced by any message, draft, or group send;
unreferenced templates are deleted. For departure merges, see
[Replying](#replying).

## Replying

Replies send as `info@sherpaholidays.com` through the Microsoft 365 SMTP
submission endpoint (`smtp.office365.com:587`, `SMTP_USERNAME`/`SMTP_PASSWORD`
plus `MAIL_FROM` in `.env.app.example`), with
`From` and `Reply-To` on the mailbox, `In-Reply-To`/`References` from the
thread, a generated `Message-ID` that is kept, the signature from Settings → Signature
(managed in Settings as described below),
and uploaded attachments, subject to the [mail document restrictions](#mail).
Delivery runs on Solid Queue
(`OutboundDeliveryJob`, retries with backoff); the timeline shows each
message as queued, sending, sent, or failed. A failure retains the queued
message and any saved draft. Retry on the timeline resends that message;
it does not pick up later draft edits. A send cut off mid-delivery (a deploy
or worker restart) does not stay on sending: `OutboundDeliverySweepJob` (every
5 minutes, [`config/recurring.yml`](config/recurring.yml)) marks a message
still sending after 15 minutes as failed, with a note to check Sent Items in
Outlook before retrying because the email may already have gone out. The sweep
never resends on its own.

Private Nepal guide-only intake is a separate, default-off fulfillment path, not
an inquiry or marketing signup. It reuses this info@ outbox with one SMTP attempt
per address/guide edition and exact approved D0 copy. Its browser contract, receipt
semantics, reply-opt-out operating requirements and activation hold are documented
in [Guide requests](docs/guide-requests.md). Source merge does not authorize sending.

The lead and client pages put the composer first in the middle column,
above the one timeline: a Reply | Note segment, a summary of the current
recipient, subject, and sending mailbox that updates as you edit, a compact
well that grows on first focus, with text, or once Details opens and then
stays grown until you send or leave the page, template chips with the full
picker behind All templates, Save draft, and Send.
Details (recipients, subject, booking choice, attachments) stays folded.
Note mode swaps Send for Save note and writes a private note onto the
timeline. The organization and inbox thread views keep the same form
docked at the bottom of the thread: recipient chips prefilled from the
thread, `Re:` subject, a plain-text editor, attachments, one-tap template
chips and the full picker (filled from live data), a booking select when
several mirrored bookings exist, Save draft per conversation, and Send.
When every thread recipient is our own mailbox or an automated relay sender
(a website-form copy), the reply prefills the record's own email instead.
On a phone, tap Reply or Resume reply to open the composer; Details holds
recipients, subject, booking choice, and attachments. New message starts a
separate conversation regardless of subject. Saved attachments accompany
newly uploaded files; a successful delivery clears the submitted draft
only if it has not been edited since submission. Except for the one automatic
website-inquiry replies described under [Leads](#leads) and the default-off
requested-guide fulfillment above, correspondence sends only when the captain
presses Send.

In Settings → Signature, edit Signature lines with your name first and save.
The preview and outgoing HTML mail use the same layout, with the uploaded logo
beside the signature. When its dimensions can be read, the logo fits within
120 × 44 pixels without stretching or enlarging it. It travels embedded by
Content-ID, rather than as a remote image; display still depends on the
recipient's mail client. Attachments matching the uploaded signature logo
(including earlier logos after a replacement), such as the logo quoted back on
a reply, stay stored on the message but are never listed as files: not in a
record's Files card or counts, nor among a message's attachments on the record
timeline, Inbox thread, or Email card.

Existing formatted signatures retain their sanitized text, formatting, and
safe links until you change the displayed lines. Legacy images are omitted;
only the uploaded logo is rendered. Saving unchanged lines or replacing the
logo preserves the legacy formatting. Editing the lines replaces that formatting
and its links with plain text in the app's layout; typed addresses are not
automatically linked. Clearing the lines and saving removes the signature,
including its displayed logo, without deleting the uploaded logo. There is no
longer a formatted-HTML editor.

Editing a lead's, client's, or one of their people's email corrects matching
To, Cc, and Bcc addresses in reply defaults, unsent drafts, and future sends,
including forms opened before the edit. Deliberate alternate recipients
remain unchanged. Past messages and already-queued messages keep their
original recipients, including when retried.

If an address was reassigned or restored, review To, Cc, and Bcc against the
listed current contacts and confirm the intended recipients before sending.
Replace a former address that is no longer current instead of confirming it.
When a former owner address is still attached to the record, reply fields,
template context, group previews and delivery follow the recorded owner
correction to the owner's current address before confirmation. Confirmation
authorizes sending without changing the resolved destination; reassigned or
restored addresses with no outstanding owner correction stay as addressed.
Further contact edits can require a fresh confirmation; CRM does not guess
which traveler an ambiguous old draft meant. Lead conversion preserves this
correction and confirmation history, including when joining an existing client.
If that client's correction history conflicts with the lead's recipients,
choose the intended current recipient before sending a transferred draft.

Template inserts, task and pipeline nudges, and group sends resolve identity
from the recipient's effective email after correction, preferring their own
mirrored PerfectBook contact and bookings. Replies use only the composing
record's correction history, not another record's history.
Only when that contact is absent and the recipient belongs to the composing
record or its people (or is blank) do booking values fall back to that
CRM record; the booking reference names that owner. CRM advisor relationships
remain available independently of the recipient's identity. Replies default
to the booking with the latest start date, preferring active bookings, and
let you choose another; a group departure uses a booking for that departure.
When neither a booking nor an eligible quote supplies a trip, `trip` uses the
composing inquiry's manual trip interest, then its website trip title. Client
sends use the latest matching converted inquiry (received time, falling back
to creation time, then ID).
The inquiry's nonblank email must match the effective recipient after
correction, trimming and ignoring case, including with a mirrored contact;
other travelers' interests are never borrowed. A matching inquiry with a blank
or "Not sure yet" trip uses the neutral phrase "Nepal trip". Without a matching
inquiry or known trip, bodies keep `[missing: trip]`. Booking and eligible
quote values keep precedence.
If any subject placeholder is unknown or empty, the whole subject defaults
to "Planning your trip". Subjects with all placeholder values stay personalized.
In email bodies, unknown or empty placeholder values render `[missing: name]`,
never blanks or an email substituted for an unknown name. Apart from the
matching-inquiry trip fallback above, the optional placeholders
(`TemplateRenderer::OPTIONAL_PLACEHOLDERS`) are `google_review_link`,
`booking_link`, and `itinerary_link`. `itinerary_link` is the visitor's link back to the trip they
built in the free itinerary designer, taken from the composing inquiry or,
for a client, the newest matching converted inquiry that has one (the same
email match as the trip fallback); without one, its whole line is left out of
the email body. `google_review_link` comes
from Settings → Google reviews. Copy the write-review link from your Google
Business Profile's "Ask for reviews", paste the full HTTPS URL, and press
Save review link. Until that link is saved, its whole line is left out of
the email body. `booking_link` comes from Settings → Call booking: paste the
full HTTPS link of your Google Calendar booking page and press Save booking
link. Until it is saved, every line holding it is left out of email bodies
(so the automatic first reply still sends, without it) and the call texts
carry no booking line. Sample values appear only in the labeled
template-editor preview, which uses the real review and booking links. Set Your name,
Logo, and Signature in Settings → Signature and press Save email settings;
these values also fill templates for recipients without CRM records.

In Templates → Merge preview, select a template and a departure to fill the
recipient list from mirrored bookings, or paste one `Name <email>` or bare
email per line. Bookings without email are counted and omitted. Preview merge
shows personal messages and retains malformed lines with line numbers;
fix or remove them before sending. Review missing-value markers before
pressing Send personal emails. Review ask also shows a "Missing: google
review link" warning when the setting is empty; this does not block sending.
The same correction and confirmation rules
apply here; matching includes correction history, so a stale preview follows
an ordinary email correction. If an address matches multiple CRM records,
choose an unambiguous current address or send from the intended record.
All messages must pass validation and required recipient confirmations before
any delivery is queued. Each message is logged on a matching client
or open lead timeline (including matches through their people). Recipients
without a match remain supported and are logged only in the batch summary;
no CRM record is created. The summary shows delivery counts and Retry for
failed messages, including recipients without a CRM record.

## Google sign-in

Its own OAuth client will be created by the captain: create a Google OAuth
web client with
`https://perfectcrm.sherpaholidays.com/auth/google_oauth2/callback` as its
authorized redirect URI (use
`http://localhost:3000/auth/google_oauth2/callback` for real local OAuth).
The app requests only `openid`, `email`, and `profile`. Put only the company
address, `info@sherpaholidays.com`, in `ALLOWED_GOOGLE_EMAILS`; no other
Google account can sign in. For real local sign-in, export
`GOOGLE_CLIENT_ID`, `GOOGLE_CLIENT_SECRET`, and `ALLOWED_GOOGLE_EMAILS`
before starting `bin/dev`.

The callback verifies the ID token signature, issuer, audience, expiry and
verified email before checking the case-insensitive allowlist. Users are
keyed by Google's stable `sub`, never email. A verified email absent from the
allowlist gets a "Not allowed" page; unverified emails and other sign-in
failures get a "Sign-in failed" retry page. Neither failure creates a
session, and there is no registration page. Visiting `/auth/failure`,
including after cancelling Google consent, preserves an existing valid
session. Google account selection does not force consent on each sign-in.
Production cookies are Secure, HttpOnly and SameSite=Lax. Staff sessions
expire after 30 days of inactivity; each authenticated visit renews both
the cookie and the server-side expiry. The single duration setting is
`config.x.staff_session_idle_timeout` in `config/initializers/session_store.rb`.
The cookie carries a random token whose digest is stored in `LoginSession`.
Sign out (`DELETE /sign-out`) deletes that session, so replaying a copied
cookie fails. Signing in rotates and revokes the previous session in that
browser, while other devices retain their own sessions. Deploying the
revocable-session migration requires one new sign-in for existing cookies.
After an updated allowlist takes effect in the running
app, removing an email also denies its existing session on its next request;
`/up` stays public.

Request parameter logs retain only routing fields (`controller`, `action`,
`id`, `format`); customer fields, searches, composer bodies and nested intake
metadata are filtered. Public quote capability segments are redacted and all
redirect destinations are suppressed in Rails request logs; response status
metadata remains available. Public quote HTML and document
downloads send `Cache-Control: no-store`. Any future proxy access logging
must redact `/q/:token` paths as well. Existing log retention and access are
operational concerns; this change does not delete historical logs.

An enforced Content Security Policy restricts scripts and connections to
this app, nonces the importmap scripts, blocks embedded objects and framing,
and permits the Google/Microsoft OAuth form destinations. Assets and fonts
are served locally. Inline styles remain permitted for the kit's layouts,
progress bars and animations; inline script handlers are blocked.

## PerfectBook connection

PerfectBook (live at `perfectbook.sherpaholidays.com`) stays the system
of record for bookings, invoices, money, and every sensitive traveler
document. The CRM mirrors contacts, the trip and departure catalog, and
customer booking and invoice status, plus the per-traveler document-status
summary and checklist flags. It never stores passport, visa,
insurance, or date-of-birth data long-term: the only exception is the
temporary hand-off holding area described under [Mail](#mail). Production
polling is scheduled in
[`config/recurring.yml`](config/recurring.yml); these recurring jobs are
not scheduled in development. `PerfectBook::Catalog` feeds the quote
builder, and the `perfectbook_contact_url` and `perfectbook_booking_url`
helpers power the record's PerfectBook links; see [Quotes](#quotes) below.

Configure with `PERFECTBOOK_BASE_URL` (defaults to
`https://perfectbook.sherpaholidays.com`) and `PERFECTBOOK_API_TOKEN`
(see `.env.app.example`). Generate the token with `bin/rails secret` and
set the same value in PerfectBook's `.env.app`, then recreate both app
containers so the environment changes take effect. A collection read
returning 404 is treated as an unconfigured PerfectBook API. The client
(`PerfectBook::Client` in `lib/perfectbook/`) uses conditional ETag requests
and cursor pagination. Booking polling paces requests, pauses on 429 using
`Retry-After` (60 seconds when absent), and persists its contact position
so a later run resumes after an interruption. Catalog and contact polling
record and raise rate-limit errors; they do not pause and retry within the
run. Timeouts fail fast, and repeated connection or server failures open
a per-process circuit for a cooldown (see `lib/perfectbook/circuit.rb`).
Request logs omit the token and Authorization header; Rails parameters
also filter the token (`config/initializers/filter_parameter_logging.rb`).

Settings → PerfectBook connection shows configured/unconfigured, the last
successful sync, the last error, and a Test connection button.

## Outbound service origins

Credential-bearing HTTP clients and lead webhooks require HTTPS, verify
TLS certificates and never follow redirects. Microsoft Graph accepts only
`https://graph.microsoft.com` (including next/delta links); token exchanges
accept only `https://login.microsoftonline.com`.

AI defaults to the OpenAI and OpenRouter origins, and PerfectBook defaults
to `https://perfectbook.sherpaholidays.com`. Additional deployments require
the corresponding environment allowlist: `AI_ALLOWED_ORIGINS` or
`PERFECTBOOK_ALLOWED_ORIGINS`. Webhooks have no default destination; set
`LEAD_WEBHOOK_ALLOWED_ORIGINS` before saving a webhook URL (its Settings field is
currently hidden).
These are comma-separated HTTPS origins, including an explicit port when
nonstandard, with no credentials, path, query or fragment. For example,
`LEAD_WEBHOOK_ALLOWED_ORIGINS=https://n8n.example.com` allows that host's
webhook paths. Private services also require an explicit HTTPS origin and
a trusted certificate; there is no HTTP or wildcard exception. A different
host or port is rejected before credentials or customer data are attached.
Saved endpoints are checked again when used, so changing the allowlist
also applies to previously configured URLs. New or changed AI and webhook
URLs are validated on save; revoking an origin does not prevent unrelated
Settings updates, including Microsoft refresh-token rotation.

## Quotes

Quotes are built from the mirrored trip catalog or the published SherpaHolidays
storefront and sent as email plus a
Washi-styled PDF (`QuotePdf`, via `prawn`), always from
`info@sherpaholidays.com` through the app's SMTP settings. The
builder (`/quotes/new?client_id=` or `?lead_id=`) starts with the inquiry's
trip and group size when known. Pick a trip, then a departure with seats from
the latest PerfectBook sync, or set flexible start and end dates. **Browse all
published trips** also offers storefront trips with no PerfectBook mirror;
selecting one never creates or modifies a mirror. `QuoteCatalog` reads the
storefront's published full itinerary, inclusions and exclusions, and full-trip
USD offers. Deposit variants are excluded. Builder storefront pricing hints are labeled
**From**, including private-journey occupancy caveats; a priced USD PerfectBook
departure supplies an exact price instead. Product identifiers and handles are
cached for five minutes; itinerary, inclusions and offers are fetched at selection
and saved with the draft. Sending uses the owner-reviewed draft without requiring
the storefront to be available or unchanged. The editor retains a saved storefront
selection even if its product disappears or gains a PerfectBook mirror.
If neither source has a price, an earlier quote
may prefill it, explicitly labeled as an earlier quote (`Quote.last_unit_for_trip`),
or the captain enters a verified price. In the new
builder, changing the trip or departure preserves entered lines, edited
descriptions and prices, and notes; untouched catalog labels and prefilled
prices refresh for the selection. The itinerary keeps the published day ranges
as written, without inventing daily arrangements. Edit it for the inquiry; it
travels in both email parts, the PDF and the public quote. Changing Guests updates
the trip line quantity while custom adjustment quantities stay independent.
Enter prices and deposits without commas
(for example, `1500.00`). Trip and departure
lines snapshot catalog names and dates at build time, so later
PerfectBook edits never rewrite history; custom lines cover permits,
single supplements, and extra nights. Revisions chain through
`parent` with a bumped `version` and supersede the old accept link; duplicates
start fresh. Only drafts can be edited, including their trip and departure.
Drafts are private: the old public page says a newer quote is on its way,
and links to the revision only once it has been sent. Accepted quotes
cannot be revised. Draft PDFs are available for review. Published details are
stored as a source snapshot on each quote; the builder signs it for form
submission. Snapshots are retained through revisions; delivered preservation
follows [quote terms](docs/quote-terms.md#before-sending). **Load current trip details** in
the draft editor replaces the itinerary, inclusions and trip price for another
review, preserving personal notes and custom adjustment lines. An absent itinerary
or inclusions clears that previous field; a missing price resets the trip price
to zero for the captain to enter. An unavailable source leaves the
draft unchanged and shows a warning. Nothing sends
until the captain explicitly chooses **Send quote**; website intake, automatic
first replies, their kill switch, and reply alerts are unchanged.
Inclusions are entered per quote; “Remember these
inclusions for this trip” saves CRM-owned preferences separately from the
trip mirror. Remembered inclusions are a fallback when no live inclusions are
available and the field is untouched. New quotes default to the inquiry's group
size or two guests and a valid-until
date 14 days from today. Drafts may omit these fields; sending requires a
positive party size, at least one line, a recipient email, a valid-until
date of today or later, and completed booking documents and payment schedule
as described in [quote terms](docs/quote-terms.md). Drafts can retain past dates, but these must be
updated before sending. Validation errors appear in the builder. Sending a quote
moves a lead from New or Chatting to Quoted (`Quote#deliver!`). If the
email cannot be queued, the quote remains a draft and shows a retry message;
saved edits are retained. Edits commit before email enqueueing. After a lead
converts, draft quotes use the client's current contact details. New delivered
bundles keep the name and email they were sent to; activity still records on
the converted client's timeline.

Each quote carries an unguessable tap-to-accept link (`/q/:token`, no
sign-in). Public views are rate-limited and logged through `QuoteView`.
After `valid_until`, the page remains readable but acceptance is disabled.
Clients read the delivered booking documents and confirm acceptance on the
public page. Preview **If things go wrong** in the builder's Booking documents
section and walk through it on each quote call; see the
[summary page reference](docs/quote-terms.md#if-things-go-wrong) for delivery and historical-quote behavior.
Document preservation, payment-schedule expiry, historical quote
compatibility and acceptance evidence are defined in [quote terms](docs/quote-terms.md).
Accepting queues an email to the captain at
`info@`, writes the timeline, and stages an intake payload on the quote
page in the "Create booking in PerfectBook" panel. Its "Open PerfectBook
booking page" button opens
PerfectBook's new-booking page with the intake details in query parameters
and a copyable JSON payload alongside for manual entry. Use the intake download
and follow the [PerfectBook handoff](docs/quote-terms.md#manual-perfectbook-handoff)
to preserve the accepted documents and evidence. All use the intake
details saved at acceptance, so later client edits do not change the staged intake.
The captain reviews
and creates the actual booking in PerfectBook. If the acceptance notice
cannot be queued, acceptance is rolled back and the client is asked to retry.
A direct post replaces the manual intake step once
PerfectBook ships its enquiry-creation endpoint (see
`TODO(pb-inquiry-intake)` in `Quote#perfectbook_intake_url`).

The client page's "Trip in PerfectBook" block (also shown on leads linked
to a PerfectBook contact) lists each mirrored booking with ref, trip, dates,
status, total, paid, balance due, invoice badge and number, and "Open in
PerfectBook", plus a Refresh button that re-pulls just that contact
(`PerfectBook::SyncBookingsJob` with `perfectbook_contact_id`). Refresh
runs in the background; reload the page after the sync completes.
PerfectBook mirrors each booking's traveler documents summary (per traveler:
first name plus received/missing/expiring per document type, with the
booking-level missing count; never contents or values) and checklist done
flags (`documents_json`, `missing_count`, `checklist_json` on
`PerfectBook::Booking`, stored by `SyncBookingsJob`; the ETag flow is
unchanged). Files shows every traveler with a badge per document type and
the missing count. On editable records, while anything is outstanding,
"Nudge for missing documents" opens the reply box, including on
phones, and prefills an empty draft using the active document-request template.
The `missing_documents` placeholder names each traveler and their missing or
expiring document types; the booking reference and dates accompany the text.
If no active template exists, built-in copy includes that missing list.
Existing drafts are preserved. The action disappears when no tracked documents
are missing or expiring. The copy page (`document-nudge/:booking_id`) offers
the same text to review and an "Open in reply box" shortcut when documents are
outstanding. If the mirror has no document summary yet, Trip links to the
copy page with a reminder to check PerfectBook manually. Today lists the
mirrored missing count on departing-soon rows.

## Checks

```sh
bin/rails test
bin/rails test:system
bin/rubocop
bin/brakeman --no-pager
bin/bundler-audit
bin/importmap audit
shellcheck -S warning deploy/*.sh test/deploy/*.sh
bash test/deploy/test_deploy.sh
```

Tests normally use NullStore. Solid Cache integration tests use a separate
`storage/test_cache.sqlite3`, prepared from `db/cache_schema.rb` by Rails'
`db:test:prepare` and parallel-worker schema setup, just like production's
separate cache database. Cache expiry uses the test job adapter in the rate-limit
tests, so no background expiry thread escapes a test. Development uses
`storage/development.sqlite3`; do not point a dev server at the test database,
run overlapping suites against the same test files, or delete/recreate SQLite
files while another process is using them.

## Today and follow-ups

Today (the root route) is the captain's morning screen: three tiles
(Waiting on you, New leads, Active clients), then Scheduled calls, Calls to make today, and Replies waiting (Follow-ups due, Quotes out, Overdue, Follow-ups, Departing soon, and Back from the mountains are hidden from the Today view while their data and queries remain in `Today::Summary`). When background sync or delivery needs attention, a single muted line (`p.today-attention`, absent when everything is clear) appears above the tiles, combining any active items with links to fix them: `Mailbox has not been read since <time>` (when the last mail sync is older than 20 minutes or a mailbox error is set, linking to Settings → Mailbox; a time from another day carries its date, as in `Fri Nov 6, 2:10 pm`), `PerfectBook sync is behind` (when any PerfectBook sync job that has succeeded before last succeeded more than 45 minutes ago, linking to Settings → PerfectBook), `<N> reply was not delivered` / `<N> replies were not delivered` (personal replies and group sends on active records that failed in the last 7 days with no message delivered afterwards in the same conversation, linking to those records), and `<N> message could not be read` / `<N> messages could not be read` (emails set aside by `MailMessageQuarantine.quarantined`, linking to Settings → Mailbox). Waiting on you counts linked threads
where the client wrote last (same rule as the Inbox tab; unknown senders
wait in triage). Inquiry threads ignore automatic first replies and failed
personal email; they stay waiting until a successful personal reply or a
logged call after the latest inbound message. The call must belong to the
linked lead or, after conversion, the inquiry whose automatic greeting is in
that thread. Any logged call outcome counts as handling the inquiry; a new
inbound message after the call queues it again.
Replies waiting lists the newest five with reply links,
Quotes out counts live sent and viewed quotes whose valid-until has not
passed, New leads counts the leads in the Leads New tab (untriaged leads in
New, Chatting, or Nudged), and Active clients
counts clients that are not archived.

Calls to make today is the daily call list in priority order (receipt time, or
creation time if no receipt is recorded): first, active new inquiries from the
last 24 hours with a phone number and no logged call yet, newest first; second,
open leads with a phone number whose calls never connected (`Attempted`,
`Voicemail`, or `No answer`) and that are due another try (attempt 2 due 1 day
after attempt 1, attempt 3 due 2 days after attempt 2 - Day 0, Day 1, Day 3, up
to 3 attempts; leads on the call routine (ad, website, and quiz leads,
`Lead#call_routine?`) count
the same attempts as their Re-contact move and text reminder
(`CallLog.unanswered_attempts`: outbound `Voicemail` or `No answer`, one per
Pacific day, since the latest response or restore, with no 14-day or backlog
cutoff), so another call logged the
same day or an `Attempted` call does not use up a try and a new miss after a
response starts again at the 2nd try, and get attempt 3 1 day after attempt 2 -
Day 0, Day 1, Day 2 - with varied morning/afternoon/evening time-of-day
guidance); third, Re-contact leads whose re-contact date has
arrived and that have no logged call since that date, earliest date first;
fourth, older uncalled inquiries up to 14 days old, oldest
first. Uncalled inquiries over 14 days old and leads whose latest call is over
14 days old stay off the list. Calls logged before 2026-10-20
(`Today::Summary::CALL_CADENCE_STARTS_ON`) belong to the separate backlog call
sheet: a lead with such a call stays off the list until a new call is logged,
which starts its cadence (a call routine lead then still counts its earlier
unanswered backlog calls, as its Re-contact move does). Each
row shows its attempt badge (`1st try`, `2nd try`, `3rd try`, or
`Re-contact due`), a suggested time-of-day window and a `Text reminder`
marker on call routine retries, a `Check`
marker on inquiries flagged as looking like spam, wait time, and one-tap
`Talked` / `Voicemail` / `No answer` logging plus `Schedule call`. Leads drop
off the list once a call connects (`Talked`), they are marked
`Re-contact` (until the re-contact date), `Not interested`, `spam`, or
`archived`, have an open scheduled call, or have used 3 attempts. An open call booked on a client also takes that client's open
inquiries off the list, so the person shows once, under Scheduled calls.

Tasks belong to clients, leads, or organizations. Today lists overdue tasks
and those due through the next 7 days, using the Pacific date. Tap the
circle to complete a task and record it on the subject's timeline.
Snooze until tomorrow, 3 days, next week, or a picked date to hide a task
until that date without changing its due date. On lead and client pages,
the Upcoming card lists follow-ups, live quote deadlines, and confirmed departures
soonest first, with an inline check to complete a follow-up and title and
due-date fields to add the next one; the date defaults to tomorrow.

Tasks with a template offer Nudge, opening the client, lead, or organization
with `?template=<id>&task=<id>`. On clients and leads the composer arrives
with the template rendered into an empty draft, ready for review and Send;
existing draft content is preserved. Personalization follows [Replying](#replying).
The organization page shows a Suggested message panel with the rendered
template, Copy message,
and a prefilled Open email draft instead. Review and fill missing
details before sending; other placeholders follow the [Templates](#templates)
rules. Nothing sends automatically. Tasks without a template have no Nudge
link; deleting a template preserves its tasks and removes their template link.

`Tasks::Automatic` runs daily in production at 6am Pacific through
`Tasks::GenerateAutomaticJob`; see [`config/recurring.yml`](config/recurring.yml).
It proposes review asks due 3 days after return and repeat-trip nudges due
10 months after return. Late booking syncs or local contact creation still
produce eligible tasks with their original due dates. Deposit nudges require
a mirrored invoice marked sent or overdue with a positive balance, a booking
first seen at least 5 days ago, and a start date either missing or still in
the future. Review asks and repeat nudges each fire once per booking; deposit
nudges fire once per booking and invoice number. A matching local client,
organization, or lead is required; converted leads resolve to their client.
Everything is a task the captain acts on, never sent mail.

`Leads::Transition` calls `Tasks::OnStageChange` after lead stage changes
and conversion. Its task mapping is owned by
[`app/services/tasks/on_stage_change.rb`](app/services/tasks/on_stage_change.rb);
the empty mapping currently proposes no tasks.

**Scheduled calls** lists missed (past, not completed) calls, today's
remaining calls, and the next ten calls on later days, with one-tap outcome
logging (`Talked`, `Voicemail`, `No answer`), rescheduling, and cancellation,
followed by a Pacific week or month calendar
(`/?view=week|month&date=YYYY-MM-DD`) linking each scheduled call to its lead or client.

The production 7am Pacific digest (`TodayDigestJob` + `CaptainDigestMailer`,
same schedule file) emails today's follow-ups, overdue items, missed and
upcoming scheduled calls, replies waiting, the Calls to make today count, and
departures. Task and call links open their records, and Open Today opens the
morning screen. It goes to the first allowlisted address.
`Setting#digest_enabled` controls it; it is enabled by default, and its Settings
toggle is currently hidden.

## Clients

Clients own people, tags, notes, and a timeline. The record page keeps
three columns on a desktop: Details (facts, travelers, tags) on the left,
the composer and the one timeline of every email, note, quote, and
automated step in the middle, and Files on the right with
a compact read-only Trip in PerfectBook (the Upcoming follow-up-tasks card and the Review inquiry link form on Trip in PerfectBook are hidden). On a phone the same cards sit
behind Thread, Details, and Files tabs. Each visit starts on Thread
unless an explicit link targets another panel. Use New client to create a
record, and Edit to update facts or add another
person in the blank People fields. Renaming a lead, client, or person updates
the stored name and search for that same person across linked PerfectCRM
records (converted or origin leads, matching client, and linked people that
still carry the old name); renaming an organization changes only its own name.
Every rename refreshes the FTS5 search index and logs a `name_change` timeline
event. Existing notes, tasks, drafts, quotes, call notes, messages, and other
written text keep the wording they were written with, and synced PerfectBook
contacts stay untouched. Renaming the only person
on a record who carries its display name renames the display name and linked
records with that name too; on a record with two or more people, changing just
the display name relabels that record alone, and adding a person never renames
it. A linked
record that fails validation keeps the old name, and the saved notice says how
many did. Archive lives in the More menu and
moves a client to the Archived tab, where Restore makes it active again.
Archived client and lead pages keep their history readable, with editing
controls and composer hidden. Restore is the sole header action
except for the spam review described under [Leads](#leads).
The Organizations tab holds advisors, operators, and other companies,
with their own notes and timeline. On lead and client pages one Load
older pager walks the whole timeline; organization pages keep separate
Older notes and Older activity links.

Lead and client Details show the normalized phone when present, otherwise
the retained raw inquiry phone, even when it could not be parsed. Storefront
phone parsing and existing-data recovery follow the
[intake reference](docs/leads-intake.md#existing-data-recovery-after-deploy).

Search covers names, emails, phone tails, tags, and note text over SQLite
FTS5 with an email-substring fallback; no external service. Each row links
to PerfectBook when `perfectbook_contact_id` is set, via
`PERFECTBOOK_BASE_URL` (default `https://perfectbook.sherpaholidays.com`).
`/clients/by-perfectbook/:id` is PerfectBook's "Open in PerfectCRM"
target; an unlinked contact opens a create form with its PerfectBook ID
prefilled, without fetching contact details.

The Export everything link in the Settings footer downloads a zip containing leads, clients,
people, organizations, notes, tags, tag assignments, and timeline events as
CSV with a UTF-8 BOM. Cells beginning with `=`, `+`, `-`, or `@` receive a
leading single quote to prevent spreadsheet formula execution, including
phone numbers beginning with `+`. The leads CSV includes website inquiry
answers, consent, reference, and attribution (inside JSON metadata).
Both lead and client CSVs include a `referral_code` column.

## Leads

Leads are asks that have not booked yet; clients are everyone else.
A lead carries source (`google_ads`, `meta_ads`, `trade_show`, `website_form`,
`email`, `referral`, `manual`), campaign, `external_ref` for n8n idempotency, an optional
advisor `referral_code` from the storefront `?ref=` links, Panda
AI fit (`fit_score`, `fit_band`, `fit_reason`), and status (`new`,
`chatting`, `quoted`, `nudged`, `lost`). Visible tabs are New, Potential, Unsure,
Re-contact, Not interested, and Archived (the Quoted and Missing source tabs are hidden from the tab strip while their query params remain supported). Stages keep driving the pipeline, reports,
and automations; on the Leads tabs, chatting and nudged leads stay in New until
you sort them, and lost leads rest in Archived beside archived and spam leads
(old Chatting, Nudged, and Lost links open those tabs). Converted leads leave
the Leads tabs: find their clients under Clients (old Converted links open New).
A PerfectBook contact ID can recur
across lost or converted inquiries, but only one open lead (unconverted,
not lost, not archived) can hold it. The same email address may hold several
open inquiries at once. Storefront submission and replay behavior follows the
[website intake contract](docs/leads-intake.md#browser-mode-the-storefront-form).
`external_ref` remains unique across all leads.

Mark Potential on an inquiry or lead row to remember who you want to follow up
with. The Potential tab gathers marked leads across stages. Marking Potential
removes a lead from New immediately, including its tab count; removing Potential
returns it to New if its stage is new, chatting, or nudged. Marked leads also
appear in Quoted or Archived when their stage is quoted or lost, respectively;
marking does not change their pipeline stage. Remove Potential clears the
reminder without changing fit or stage. Archived and converted leads stay out
of Potential. Restoring an ordinarily archived lead restores its Potential
reminder. Mark as spam clears the reminder, and Not spam does not restore
it; suspected spam cannot be marked Potential.

Mark Unsure on a lead you cannot call yet: voicemail, no reply to email, or
no way to tell if it is spam. The Unsure tab gathers them across stages, and
marking removes a lead from New immediately; Remove Unsure returns it to New
the same way Remove Potential does.
Potential and Unsure exclude each other, so Mark Potential on an Unsure lead
moves it to Potential, and Mark Unsure on a Potential lead moves it back.
Automatically suspected spam can wait in Unsure. Not spam clears the spam flag
without removing Unsure; Mark Potential or Remove Unsure sorts it out of Unsure.
Mark as spam clears Unsure the same way it clears Potential,
and restoring an ordinarily archived lead restores its Unsure mark.
These actions move the lead to the matching tab while returning you to the
Leads list context you came from, including its tab, search, and sort. From a
lead detail page without a list context, they return to New. A lead page keeps
that list context through notes, calls, replies, drafts, and edits, so ← Leads
and these actions still return to the list you opened it from.

Mark not interested on a lead row or lead page sets `not_interested_marked_at`
and moves the lead into the Not interested tab while keeping you on the same
Leads list context (or returning to New from a detail page without one). It uses
a dedicated `not_interested_marked_at` mark rather than reusing the `lost`
pipeline stage because `lost` requires a `lost_reason`, can be set by external
automations (`AUTOMATION_STATUSES`), rests in the Archived tab, and drives
stage-change history and AI fit agreement; keeping `not_interested_marked_at`
separate preserves the lead's prior stage (`new`, `chatting`, `quoted`,
`nudged`, or `lost`) and any `Potential` or `Unsure` mark so clicking
**Interested again** (`unmark_not_interested!`) restores the lead to its exact
previous tab (`Potential`, `Unsure`, `Quoted`, `New`, or `Archived`). Marking
Potential or Unsure on a not-interested lead also clears `not_interested_marked_at`.
Not interested is not spam: it does not set `spam_marked_at` or the
`suspected_spam` tag, and it does not alter spam reports or ad conversions
already sent. Logging an outbound `Voicemail` or `No answer` call on a lead in
Unsure that is not an ad, website, or quiz lead (`Lead#call_routine_lead?`,
below) that now has three combined outbound
`Voicemail` or `No answer` outcomes (`Attempted` does not count) with no
response since the first of those three
also marks the lead not interested automatically via `Lead#mark_not_interested!`,
records a `not_interested` timeline note
(`Moved to Not interested automatically after three unanswered calls`), and adds
`Moved to Not interested after three unanswered calls.` to the `Call logged` notice,
while keeping `unsure_marked_at` intact for **Interested again**. Open ad,
website, and quiz leads (`Lead#call_routine_lead?`: `source` in
`AdSpend::SOURCES`, `google_ads` or `meta_ads`; `source` `website_form`,
including safety-net leads rebuilt from website-form emails; or `placement`
`trip_quiz`, whatever the source) that are not lost, archived, converted, not
interested, or an existing client's inquiry follow the call routine instead
(`Lead#call_routine?`; such inquiries outside it, such as an existing client's or a lost one, are never moved by
unanswered calls, to Re-contact or to Not interested, and get no text reminder
or time-of-day guidance; an existing client's open inquiry keeps the Day 0,
Day 1, Day 3 call list): unanswered attempts count once per Pacific
day, using that day's latest call, so the move needs unanswered attempts on
three different days. Such a lead in Unsure, or still in New at stage `new`,
moves to the **Re-contact** list (`Lead#mark_recontact!`, `recontact_on` 3
months out) rather than Not interested, records a `recontact` timeline note
(`Moved to Re-contact automatically after three unanswered calls`), and adds
`Moved to Re-contact after three unanswered calls.` to the `Call logged`
notice. Mark Unsure runs the same check, so a lead that is not an ad, website,
or quiz lead (trade show, email, referral, or manual) that already has three
unanswered calls moves straight to Not interested
(`Marked as Unsure - moved to Not interested after three unanswered calls.`)
or, for a call routine
lead with attempts on three days, to Re-contact (`Marked as Unsure - moved to
Re-contact after three unanswered calls.`). Leads moved to Not interested
before the ad-lead routine existed stay unchanged, and website and quiz leads
moved to Not interested before they joined the routine stay there. A
response is a `Talked` call, any inbound call, or an inbound message that is a
real reply (`Mail::ReplyAlerts.reply?`, the same rule that decides reply alerts)
on the lead or its existing client, or sent from the lead's or its people's
email addresses wherever it was filed: mail from the team's own
`@sherpaholidays.com` addresses, auto-replies, out-of-office notes, and bounces
are not responses. Clearing a not-interested mark (**Interested again**, or marking
Potential or Unsure) records an `interested_again` timeline note (`Restored
from Not interested`) and also restarts the count, so only unanswered calls after the
latest response or restore count. When live mail sync stores a real reply (the
reply-alert rule, `Mail::ReplyAlerts.eligible?`; history imports never do this)
from the lead's or its people's email address while its current Re-contact or
not-interested mark came from that automatic move, `CallLog.restore_after_reply!`
clears that mark. A lead restored from Not interested returns to Unsure and its
`interested_again` note reads `Moved back to Unsure: they replied after the
automatic move.`; a lead restored from Re-contact returns to where its marks
and stage place it, and its `recontact_restored` note names that tab (`Moved
back to Unsure: …` for a lead still marked Unsure, `Moved back to New: …` for a
New-stage routine lead, or `Moved back to Quoted: …`). A `Talked` call or any
inbound call that leaves fewer than three unanswered attempts after it (one
that happened after the attempts behind the automatic Re-contact move, not an
earlier call logged late) clears that mark the same way
(`CallLog.restore_automatic_recontact!`), with a note such as
`Moved back to New: they answered a call after the automatic move.` or
`Moved back to Unsure: they called after the automatic move.`; calls never
clear a Not interested mark. A lead marked Not interested by hand, including
one re-marked by hand after an automatic move, is never restored by a reply or
overwritten by unanswered calls.

Only that automatic call routine move puts a lead on the Re-contact list
(`Lead#recontact_eligible?`; there is no manual entry, and lost leads never
enter). It sets `recontact_marked_at` and a `recontact_on` date 3 months out.
For a lead already on the list, the lead page banner moves the date to 3 or 6
months from today (`Lead#reschedule_recontact!`, `Lead::RECONTACT_MONTH_OPTIONS`),
and **Restore from Re-contact** (`unmark_recontact!`, on the lead page, the lead
header, and the Re-contact tab rows) clears both and records a
`recontact_restored` note, which also restarts the unanswered-call count. The
lead keeps its stage and any Unsure mark, leaves New, Potential, Unsure, the
stale indicator, and the retry call list, and is never contacted
automatically. When its date arrives it shows on Today's Calls to make today
(`Re-contact due`) until a call is logged on or after that date, it is
rescheduled, or it is restored; nothing changes its status on its own. A missed
follow-up call gets the text reminder below and then waits for the captain:
the lead page banner reads `Re-contact list · follow-up due since <date>` and
the Re-contact tab badge `Re-contact due since <date>` until a new 3- or
6-month date or Restore. There is no automatic retry and no new attempt
count. A
Re-contact lead later moved to the `lost` stage leaves the list and rests in
Archived like other lost leads. Calls already booked, or booked later, stay
scheduled and visible on Today through moves and date changes, and follow-up
tasks stay listed.

Call logging also takes an optional "What video got you here?" answer on
every call form - the record call buttons and Add details, Today's call rows,
and the scheduled call bar on Today and the record page (`video_source`, up to
240 characters, stored only on that call event; the field starts empty on every
call, and the lead page shows the answer from the latest call that has one;
source-history expiry removes it with the lead's calls). When an outbound `Voicemail` or `No answer` call is
the latest unanswered attempt of a lead on the call routine
(`CallLog.missed_call_reminder`, a `CallLog::Reminder`, from the same
reset-aware per-day count as `CallLog.unanswered_attempts`), the `Call logged` notice, including after a
one-tap log from Today and after the third miss, adds `Send a short text by
hand.` with the attempt progress and the suggested time of day for the next
try, the Re-contact date once the lead has moved, or, for a missed follow-up on
a due Re-contact lead, a prompt to set a new date or restore. The lead's call
card shows the same reminder with the approved text for the try just missed
(`CallLog::TEXTS`, filled by `CallLog.missed_call_text`), labelled `Text 1`,
`Text 2`, `Text 3`, or `Text R (optional)`, in an editable box with a **Copy
text** button: Text 1 after the 1st miss, Text 2 after the 2nd, Text 3 after
the 3rd (and any later miss of a lead that cannot move to Re-contact), and the
optional Text R after a missed Re-contact follow-up: any miss made after the
lead entered Re-contact other than the one that moved it there
(`CallLog.recontact_follow_up?`), so rescheduling the date keeps Text R.
`{{first_name}}` is the
lead's first name (a nameless lead reads `Hi,`); `{{trip}}` is the trip
interest or trip title, skipping `Not sure yet`, else `trip`, `your trip`, or
`a trip` for Texts 2, 3, and R; `{{day}}` is the next weekday name in Pacific
time, never a weekend; `{{month}}` is the inquiry's month, with its year once
it is more than 11 months old. Once Settings → Call booking has a link, every
text gains one more line, `You can also pick a call time here: <link>`
(`CallLog::BOOKING_LINE`); `CallLog::TEXTS` itself never changes. When the log returns somewhere without that card
(Today, or a list after completing a scheduled call), the notice ends with
`Suggested text:` (or `Optional text:` for Text R) and the same text. The
captain sends it by hand; nothing is ever sent automatically.

While marked not interested, a lead is excluded from Today's Calls to make today,
New leads, Quotes out, Follow-ups, Replies waiting, and Scheduled calls, from
Inbox Waiting tabs, from the morning digest call and follow-up lists, from
pipeline columns, totals, and stale/nudge indicators, from task/document nudge
prefills, from automatic first replies (`AutomaticFirstReply`), automatic
booking follow-up proposals (`Tasks::Automatic`), stage-change follow-up hooks
(`Tasks::OnStageChange`), and group-departure template merges (`MergeBatch` and
`TemplatesController`). External automation verdicts still record fit scores
and stages, since they contact no one, and the lead stays not interested. Any open
scheduled call on the lead is cancelled when marked not interested, recording a
`scheduled_call` timeline note (`Scheduled call for … cancelled (marked not interested)`).
On the lead detail page, a prominent `Not interested - do not contact` alert
banner warns against accidental contact, Schedule call and document-nudge links
are hidden, and the reply box Send button and outbound call buttons require an
explicit confirmation dialog before sending an email or logging an outbound call.
Send quote on the quote page, builder, and new-quote form asks the same
do-not-contact confirmation before emailing the quote. A not-interested lead is
no longer open pipeline, so it stays out of pipeline value and open-lead counts
(`Pipeline::Report`), the Pipeline board columns (`Pipeline::Board`), and the
weekly report's waiting-on-reply list, while keeping its stage for a restore.

More → Delete lead archives it after one confirmation naming the lead; the
Archived tab restores it to its previous stage, and nothing is ever
hard-deleted. Archived leads leave every working list, pipeline column,
Today count, and digest, and Panda AI or n8n automations only act on
active leads. New mail from an archived lead's address waits in triage
instead of linking to it, Link in triage refuses an archived lead until it
is restored, and a new lead may take its email or PerfectBook contact ID;
Restore is refused while an open lead holds its PerfectBook contact ID.
Converted leads cannot be archived. The archived record presentation is
described under [Clients](#clients).

Mark as spam on an inquiry or lead row records your verdict, adds the existing
`suspected_spam` tag, and archives it in one tap. It leaves active leads,
Inbox, Today's replies and follow-ups, and Calls to make today. Find it in Archived;
Not spam clears your verdict and the tag and restores its previous stage.
Automatically flagged inquiries show Looks like spam with Mark as spam and
Not spam choices. Website inquiries that fill the hidden trap field, submit
within 3 seconds, or show two or more softer spam signs together (a bare link,
an advert, a random-letter name, a throwaway email domain and the like)
arrive already marked as spam in Archived, with their reasons shown; one
softer sign alone only flags the inquiry, and so do a random-letter message,
missing form timing, a form clock that does not match arrival, or a scripted
send
([intake contract](docs/leads-intake.md#browser-mode-the-storefront-form)).
These actions preserve the automatic spam score, fit,
messages, and history; the timeline records who reviewed it. Confirmed spam
stays excluded from cost-per-inquiry, Monday and monthly reports, and ad
conversions even if its tag is later edited. Monday's held-back spam count
includes archived spam.
Spam verdict, restore, archive, and stage-change actions use the same return
behavior: they move the lead to its destination but keep you in the originating
Leads list context, or return to New from a detail page without one.

Conversion is one-way and manual. Convert to client matches an existing
client by an explicit returning-inquiry link first, then PerfectBook contact
ID, then normalized primary email.
The confirmation names a matched client before attaching the lead's
people (deduplicated by email), tags, notes, and activity to them. Existing
client contact facts stay intact except that a blank phone is filled from the
inquiry, retaining the client's raw phone if present or copying the inquiry's
raw phone otherwise. Conversion sets their pipeline stage to Won
and preserves [AI opt-outs](#ai-assistance). Their timeline records Returned as a lead from
the source, with the campaign in the event metadata. Multiple historical
leads can link to the same client; conversion never merges two clients.
Without a match, conversion creates a client with the lead's facts,
including its exact source, campaign, and referral code when present,
and copies people and history.
Client Details show each converted enquiry's referral code with its enquiry link,
date, and trip when available, preserving the client's original attribution for
returning enquiries. Referral codes appear read-only in lead and client Details;
the creation and edit forms do not offer referral editing. Intake capture follows
the [referral API contract](docs/leads-intake.md#browser-mode-the-storefront-form).
Use the enquiry's code when creating the booking in PerfectBook to credit the
referrer. CRM records who sent the enquiry; PerfectBook owns commissions.
Only clients created by conversion show Started as a lead.
Both paths transfer the lead's tasks, drafts, linked conversations, and remembered
email identities to the client, then link forward and freeze the lead read-only,
with no reverse path. Only a rename carried over from a linked record (see
[Clients](#clients)) still changes the frozen lead's name.

Fit labels and bar colors use the supplied fit band; the CRM does not
derive a band from the numeric score. The AI fit score bar, Best fit sort option, Set your fit buttons, interactive Confirm source form, New quote buttons, and unused pipeline/AI/value fields on the lead form are hidden from the UI while their model attributes and endpoints remain intact.

Website inquiries now arrive directly in Leads. Open a lead to read its
facts in Details and its inquiry as the oldest entry on the timeline,
including a placeholder when a website submission has no message. Manual
leads without inquiry evidence have no inquiry entry. Unknown timing takes
precedence over previous dates, and an explicit month or year takes precedence
over an approximate timing window; an exact party size likewise wins over a
size band.
In Settings → Automations, manage the website site key, Automatic first reply (with a direct link to edit the First reply template), the Itinerary email, the Trip quiz email,
and review machine events and delivery results (the Relay secret and n8n webhook URL sub-sections are hidden from the Settings UI while their endpoints and background jobs remain active). The website form and external
n8n/Panda AI workflows are configured separately; see the
[website intake contract](docs/leads-intake.md) for setup, delivery behavior,
and the allowed automation actions.

**Automatic first reply** is on by default after its migration, with one kill
switch in Settings → Automations. About two minutes after a new website intake,
CRM renders the current first active template in the **First reply** purpose
using live recipient context and queues it as an ordinary outbound message on
the lead's timeline. Apart from the [itinerary email](#itinerary-designer) and
the [trip quiz email](#trip-quiz),
no other template or traveler flow sends automatically; lead status stays
unchanged, and saved drafts/attachments are never consumed.
Only inquiries created after the stored feature-enable time qualify. Existing
inquiries, backfills and replays cannot acquire an automatic greeting.

A permanent normalized-email reservation prevents another greeting, including
duplicate submissions and job retries. Any previous outbound message (manual,
imported, group, To/Cc/Bcc, or already queued) or existing client blocks it.
Invalid addresses, our domain, reserved test domains, a positive spam score or
the `suspected_spam` tag, inactive inquiries, unresolved placeholders, recipient
confirmation gates and an off switch all skip with a reason in Automations
activity. Fit scores, bands and explanatory verdict text do not classify spam.
Eligibility, including the switch and spam state, is checked again before delivery.
Automatic delivery gets one SMTP attempt: an uncertain or failed delivery is
not retried automatically or by timeline Retry, to avoid duplicate greetings.
Further correspondence must be composed and sent manually.

**Reply alerts** go to info@sherpaholidays.com when live Mail::SyncJob, or the
hourly retry of mail it set aside (see [Mail](#mail)), imports
new inbound mail from an existing lead/client or their person, matched by the
same identity rules as timelines. Each alert includes the sender, received
time, up to 300 characters of plain text and a direct conversation link, with
no attachments. Unknown/organization senders, sent/self mail, automated/out-of-
office messages and bounces never alert; history imports never alert. Alert
mail is excluded by the existing self-mail filter, so it cannot create a
conversation or loop. Provider-id reservations survive deletion/replay and
claim before SMTP; uncertain alert deliveries are not retried. The recurring
notification sweep recovers pending alerts whose enqueue was interrupted.
Today already lists linked threads whose latest inbound needs an answer.

### Itinerary designer

The website's free itinerary designer sends inquiries with the
`itinerary_designer` placement and the trip the visitor built (payload and
rules: [website intake contract](docs/leads-intake.md#itinerary-designer)).
The lead page shows it in an **Itinerary** card under Details: the published
trip it started from, length, pace, season, travelers, interests, the day-by-day
stops, the email-list box, where the visitor came from, the designer
version, and **Open theirs** for their own link. A free-call window picked on the designer's last screen shows as
**Free call** in Details with a "Free call requested" note; email the visitor
two call times by hand. No passport, visa, insurance, date-of-birth or price
data is stored.

**What people build** (`/leads/itineraries`, from the Leads header) counts one
month of designer inquiries at a time, Pacific time, without spam or test
inquiries: itineraries built, free-call requests, email-list ticks, the most
picked stops, common pairs of stops, starting trips, interests, lengths,
seasons, paces and entry points.

The **Itinerary email** is off until the owner approves its wording. Read it
first at `/settings/itinerary_email` (Settings → Automations → Read the
itinerary email), then switch it on in Settings → Automations. While it is on, each new
designer inquiry with an itinerary gets "Your Nepal itinerary" from
info@sherpaholidays.com about a minute after intake: the trip facts, the
day-by-day list, the link back to their itinerary and the free-call offer (or,
after a call request, "Sam or Gyalgin will email you two call times"). It
carries the Settings signature, no prices and no other marketing. Only
inquiries created after the switch was turned on qualify; our domain, test
addresses, spam, inactive or not-interested inquiries, a changed address and
more than three in a day to one address skip with a reason in the lead's
timeline. Eligibility is checked again before delivery, and delivery gets one
SMTP attempt, like the automatic first reply. Because the first reply skips
anyone we have already emailed, designer visitors get the itinerary email
instead of the automatic first reply while the itinerary email is on.

### Trip quiz

The website's "Find your perfect trip" questionnaire sends inquiries with the
`trip_quiz` placement and the visitor's answers and matched trips (payload and
rules: [website intake contract](docs/leads-intake.md#trip-quiz)). Before
showing a match, the quiz requires all five answers and a valid email or phone;
name is optional (rules: [contact gate](docs/leads-intake.md#contact-gate-and-acceptance-receipt)).
A nameless quiz lead shows its email or phone wherever the CRM labels it.
Contact permission is not marketing consent or a requested call. The lead page
shows the answers in a **Quiz answers** card under Details: the best match and
the up to two closest alternate trips (linked to their real trip pages),
interests, pace, length, season, travelers, what was asked for (email or free
call), and the trip-notes box. A free call requested in the quiz
shows as **Free call** in Details (`As soon as possible`, with their time zone
when present, and `Call them as soon as possible.`) with a "Free call requested"
note. `trip_quiz`
leads are excluded from ad conversion reporting (`AdConversions.excluded?`), so
the questionnaire stays separate from the ads.

The **Trip quiz email** is off until the owner approves its wording. Read both
variants (asked for a call, and email only) at `/settings/trip_quiz_email`
(Settings → Automations → Read the trip quiz email), then switch it on in
Settings → Automations. While it is on, each new `trip_quiz` inquiry with a
`quiz` object and valid email gets "Your trip match" from info@sherpaholidays.com about a
minute after intake: the best match with a link to its trip page ("Your
match", or "The closest of our 35 trips to your answers" when it misses any
answer), one short line per answer it meets under "Why it fits" and per answer
it misses under "Where it differs from your answers" (from the trip's own tags,
level, days and best season in `Leads::TripQuiz.answer_fit`), the up to two
closest trips with links, and the free-call confirmation ("Sam or Gyalgin will
call you as soon as possible.") or offer, followed by the Settings signature.
No prices and no marketing. The preview shows a full match and a closest match
in both variants. Only
inquiries created after the switch was turned on qualify, with the same address,
domain, spam, daily-limit (three per address per day) and single-attempt
delivery rules as the itinerary email. An email quiz visitor gets at most one
automatic email, never a guaranteed one: while the switch is on, intake schedules the trip quiz email
instead of the first reply, and `TripQuizEmailJob` schedules the general
automatic first reply notification (two minutes after intake) whenever it skips; while the switch is off, or without a
`quiz` object, the first reply is scheduled as for any website inquiry. The
first reply greets by first name, so it skips a nameless quiz visitor while
the switch is off; turning the switch on (with the sender ready) is what
delivers "Your trip match" to a nameless email visitor. Phone-only structured
quiz leads still send the captain the internal inquiry copy to info@ ("Call
now" with the number), but queue no match email or first reply and send the
visitor no email, SMS or call. A phone alone never records a free-call request.

## Source history and calls

Record **How did you first hear about SherpaHolidays? (Optional)** using one
shared list. The same question is first in the manual form, and record
Details show the answer read-only (the **Confirm source** / **Edit source**
form there is hidden while `SourceAnswersController` stays routed). The short
answer is optional, 240 characters; for referrals a first name is enough.
Confirming a form answer records the call confirmation without losing the
original answer. Corrections need a reason and append history, never rewrite it.
Log a call sits at the top of record Details: one tap on Talked, Voicemail or
No answer logs an outbound call at the current time, and the last three calls
show under the buttons. Add details keeps the full form for an inbound call,
an earlier time, the Attempted outcome or a duration. Talked is stored as
`connected`; only a `connected` call event counts as connected, not a completed
task. Double saves with the same save UUID produce one event. Client calls
always name an inquiry (one row of buttons per inquiry); no unbound calls are
counted as inquiry outcomes.

Active, unconverted leads and active clients also offer **Schedule call** on the
record page and on each row in the Leads and Clients lists (`ScheduledCall`,
Pacific date and time, default 30-minute duration, optional note, with quick
picks for Today/Tomorrow/Next Mon and common times). Converting a lead to a
client keeps its scheduled calls on the client, and scheduling a call on a
client never sends an ad conversion. Saving keeps the captain on the current
page. The record page shows its next scheduled call with one-tap completion
(`Talked`, `Voicemail`, `No answer` via `CallLog.record!`), rescheduling, and
cancellation. While that call is due (today's or a missed call) it replaces the
regular one-tap call buttons; for a booking on a later day the regular buttons
stay and leave the booking open. A double tap on the bar logs and completes
once. A client's call bar offers one row of buttons per inquiry and logs the
call only on the chosen inquiry; a client with no inquiry gets the New inquiry
link instead, and Today offers one-tap completion only when the client has
exactly one inquiry, otherwise a link to the client page. Only an open call
can be completed, rescheduled, or cancelled. A call logged through the regular
call buttons or Add details also completes the record's earliest open
scheduled call when that call was due on or before the logged call's Pacific
day (today's or a missed call); a booking on a later day stays open. A double
save completes one scheduled call at most.

The [intake contract](docs/leads-intake.md#exact-optional-question-and-stable-answers)
lists the shared answers and stable codes.

Internal states are `answered`, `unsure`, `declined` (Declined to answer) and
`not_asked` (Not asked yet). Arrival channels are `website_form`, `phone`,
`email`, `social_dm`, `trade_show`, `in_person`, `other`; they are independent
of discovery. Typed source/test/origin fields live on Lead, Client and Person;
source changes use append-only ActivityEvents until retention expiry. A new
conversion preserves the answer, confirmation, advisor and personal referrals; copied companions retain
their own source and origin-person pointer. Returning inquiries keep their
own source and explicitly link `existing_client_id`, without replacing the
client's lifetime origin. A shared email is a clue requiring review, not proof
that everyone is the same person. No person is created or contacted merely
because someone named a referrer. Personal referrals cannot self-link or cycle.
A person linked as a referrer or copied origin cannot be removed through the People form while that link exists.

Customer testimony, first observed website touch, and last inquiry-session
website touch are three separate facts. Versioned metadata holds `first_touch`,
`last_touch`, `last_non_direct_touch`, `submission_page` and permission.
Snapshots include actual observed time, source/campaign from the same visit,
stable campaign/ad IDs, sanitized landing URL/referrer host and permitted
`gclid`/`gbraid`/`wbraid`/`fbclid`. First touch is immutable while retained;
missing/denied collection is unknown, not direct. When `last_touch` is
unavailable on a permission-allowed inquiry, compatibility attribution,
`/channels/cost-per-inquiry`, and `AdConversions` fall back to
`submission_page.landing_url` (utm/ad parameters) so Meta inquiries carrying an
`ad_id` in the landing URL count as `meta_ads` and are reported under
[Ad conversions](#ad-conversions). `fbclid` alone is not paid Meta. Legacy
broad source remains compatible, not proven first discovery.

The additive payload and exact field contract are in
[docs/leads-intake.md](docs/leads-intake.md#source-database-contract-v1).
Optional post-send testimony saves to the existing submission with its existing
24-hour window, never creates another inquiry or conversion. Signed-in operators
can confirm later. Public callers cannot confirm, set test flags, change client
origins or bind bookings. Contact consent is not newsletter, measurement/sharing,
referrer-contact or future phone/SMS campaign permission. Advertising exports
require explicit allowed measurement and sharing permission, no opt-out and
no test/spam exclusions; an old click ID alone is insufficient. Test records
are excluded from inquiry reporting and exports. No sensitive traveler documents
or DOB enter this database; source details/referrer identities are not ad data.

For booking review, monthly reports and historical imports, see
[Monthly source reports and reviewed backfill](#monthly-source-reports-and-reviewed-backfill).
The booking and money wire contract lives in
[the intake reference](docs/leads-intake.md#calls-booking-references-time-and-money).

Source retention is bounded: 90-day browser cookies (storefront implementation),
180-day detailed clicks/URLs, 24 months after last substantive contact for
unbooked source history, seven years after the latest booking start/end or actual
first receipt date for booked discovery and relationships with annual review.
An inquiry with an actually paid binding uses this booked horizon even before
client conversion. `SourceHistoryRetentionJob` runs daily
and covers archives and copied source/call history. Without complete booking
mirrors converted clients use the conservative seven-year horizon. Contact,
correspondence, backup and PerfectBook document/accounting expiry remain in the
separate privacy/deletion review. De-identified source/month aggregates can
support decades of trends; no decades-long identifiable browser history.

## Ad conversions

PerfectCRM tells Google Ads and Meta which ad clicks became real inquiries
and bookings, so the platforms bid for travelers rather than form-fills.
Code: `AdConversions` (rules), `AdConversions::MetaClient`,
`AdConversions::GoogleFeed`, and the `AdConversions::ExportJob` nightly sweep.

| Outcome | When | Google conversion action | Meta event | Value |
|---|---|---|---|---|
| Inquiry | Lead created | Existing web tag, not in the feed | `Lead`, sent at intake | $300 |
| Qualified | You marked it Potential (`potential_marked_at`) | `Qualified inquiry` | `QualifiedLead` | $1,000 |
| Call scheduled | First scheduled call created (`ScheduledCall#created_at`) | Not in the feed (Meta only) | `Schedule`, sent when scheduled | $1,500 |
| Quote | Current or recorded past status Quoted, or a CRM quote sent | `Quote sent` | `Quote` | $2,000 |
| Booked | An explicitly linked or reviewed active PerfectBook booking with an authoritative timestamped first receipt at or after the inquiry | `Booking (deposit paid)` | `Purchase` | USD booking total times the booking value percent (default 35); other currencies report a fixed 2,000 USD |

- Only leads that arrived with a click ID (`gclid`, `gbraid`, `wbraid`, or
  `fbclid`, with `fbclid` also read from the landing URL), or Meta-sourced leads
  whose attribution carries an `ad_id`, are reported: the form drops
  click IDs when marketing consent is off. Explicit allowed measurement/sharing
  permission and no opt-out are required at recording and delivery; missing
  legacy permission is withheld. Archived, suspected-spam, explicit `is_test`,
  `trip_quiz`, and lost "not a fit" leads are never reported. Tests using the business mailbox
  or an owner address in `ALLOWED_GOOGLE_EMAILS` are also excluded.
- Purchase time is PerfectBook's `first_received_at` with `timestamp` precision,
  never sync time. Date-only manual receipts remain valid business facts but do
  not export an invented exact Purchase time. Inferred/unresolved links and old
  unbound Purchase rows are withheld. `first_paid_at` remains legacy estimated
  evidence for weekly compatibility only; no new observation dates are stamped.
  Marking a lead Potential (`Lead#mark_potential!`) records `Qualified` at
  `potential_marked_at`, regardless of fit band or stage, and enqueues
  `AdConversions::LeadJob` right away so the outcome is recorded and sent to Meta
  without waiting for the nightly sweep. Potential is the only qualification
  trigger: fit band and moves to Chatting or Quoted do not qualify a lead on
  their own. Scheduling a call (`ScheduledCall`) records `Call scheduled` once
  at the first call's `created_at` (when the call was scheduled, not the call
  time) and enqueues `AdConversions::LeadJob` once the call is saved; rescheduling,
  completing, or cancelling a call, or scheduling later calls, never reports
  again or retracts it. Quote milestones use activity history and
  sent quotes. Removing Potential, cancelling a call, lowering the fit band, or
  later marking spam does not send a retraction once an outcome is delivered,
  and already recorded outcomes are retained; a lead marked spam before the
  event is delivered is withheld and never sent.
- Inquiry, qualification, call scheduled, and quote are unique per lead/event. Purchase is unique
  per PerfectBook booking ID (`sh-booking-ID-purchase`), so two inquiries cannot
  export the same booking and a balance payment is not another Purchase. Repeat
  bookings get distinct IDs. The Lead event keeps the browser `submission_id`
  unchanged for deduplication. Events retain actual times; none are clamped to
  the click, refresh or export date. A previously attempted/pulled legacy
  Purchase without a booking ID conservatively holds potentially already
  reported receipts for that contact, with a visible diagnostic, rather than
  replaying them under a new ID. A genuinely later first receipt remains eligible.
  Undelivered booking outcomes follow reviewed inquiry corrections and refresh
  their receipt time and scoring value from current PerfectBook facts, including
  when the same inquiry is reconfirmed. Accepted or possibly delivered outcomes
  remain unchanged and require platform-history review.
- Meta: Settings → Ad conversions takes the dataset ID and access token
  (stored encrypted). Email and phone are
  SHA-256 hashed; `fbc` comes from the click. Definite rejections become eligible for retry after 1, 4, 9,
  and subsequent squared-hour intervals, checked by the nightly sweep; events older than Meta's 7-day limit are
  skipped. Delivery claims prevent overlapping sends. Timeouts, unknown responses,
  and interrupted claims are held for review and never retried.
  Only an explicit positive `events_received` confirms Meta acceptance.
  Each outcome has one delivery status: not sent, accepted, rejected, or unknown.
  Eligibility is checked on each sweep; withholding only records a diagnostic.
  Booking review restores undelivered outcomes, including the same inquiry.
  Acceptance by either platform stops further sends of that outcome.
- Google: create a feed password in the same card, then in Google Ads add a
  daily schedule under Goals → Conversions → Uploads → Schedules with source
  HTTPS, the feed URL (`/feeds/google-conversions.csv`), username
  `sherpaholidays`, and the password. The CSV carries the gclid, hashed email
  and phone (enhanced conversions for leads), and Pacific-time conversion
  times. CRM marks a pulled row accepted and never sends it again; this local
  status records delivery, not Google import acceptance. The feed includes gclid rows up to 90
  days after the click and rows matched by email/phone up to 63 days. Braid-only clicks
  use email/phone matching; this scheduled feed does not send gbraid/wbraid.
  Accept/reject counts are in Google Ads > Goals > Conversions > Uploads.
- Both are off until the owner enters credentials and confirms acceptance of
  the applicable platform terms himself. Settings lists missing inputs plainly.
  Configured is not verified acceptance: Meta received-event diagnostics and
  Google Uploads accepted/rejected counts must be checked in those platforms.
  Expired/missing-time clicks have stored visible Google skip reasons. A legacy
  click ID never fabricates a click observation time or restores permission.

## Monthly source reports and reviewed backfill

`/settings/weekly_report` also shows calendar-month results in Los Angeles time,
with an explicit as-of time. Known unique people are counted separately using
stable Client/PerfectBook links; inquiries with unresolved identity are disclosed
separately, never matched by email or name. `WeeklyReport::Monthly` offers separate reported
(discovery testimony, provisional until confirmed), first-observed and inquiry
paid-performance views. Each view reconciles independently; never add them.
Connected calls count inquiry-subject call events, not client copies or tasks.
Bookings use actual first receipts, including later cancellations; attached
traveler counts inherit the booker's source. Cash is receipts minus refunds by
cash-event date/currency, not contracted booking value. Missing cash/traveler
facts, unresolved identity and unlinked/inferred bookings remain visible.
Recognized revenue and unique returning travelers are unavailable upstream.
New and returning paying bookers use distinct PerfectBook contact IDs; repeat
bookings use distinct booking IDs. Returning bookers first paid before the month.
Original-source lifetime value uses the established client's confirmed/corrected
answer, otherwise the earliest eligible first touch labeled observed. Unknown
stays unknown; later purchasing inquiries retain their own source separately.

Inquiry review **Q-fit** is your separately audited `owner_fit_at_inquiry`
judgment (Strong/Possible), with no reply required. **Platform-qualified** is
a lead currently marked Potential, dated by its current mark; the ad platforms
keep a conversion already sent even if you later remove Potential. An AI score is never silently
substituted for your review count. Unreviewed fit is shown in completeness.
Cohorts use inquiry dates and mature 30/60/90/180-day denominators; immature
inquiries show as pending. Cohort bookings and their eventual value/net cash
exclude bookings whose first receipt precedes the inquiry. Timestamped receipts
retain exact ordering and horizon comparisons; date-only evidence stays date-only.
Eventual value/net cash are separated by currency.

Monthly ad costs use exact daily spend through the last completed day for the selected month, keyed by
stable campaign ID and currency. Every day, including explicitly zero days,
must be present for a ratio. Missing days or zero bookings means unavailable.
Weekly spend is never prorated or added on top. See the additive
[daily spend contract](docs/channel-checks.md#daily-spend-request).
The existing Monday email adds the monthly summary/link, not a second digest.

`BookingInquiryBinding` holds one primary inquiry per PerfectBook booking ID.
Sync holds unvalidated returned references for review. CRM provides a token-protected
inquiry lookup for the separate PerfectBook pre-storage validation follow-up;
see docs/source-reporting.md. Reviewed bindings retain unchanged upstream evidence. The binding endpoint
(`BookingInquiryBindingsController`; its Trip panel form is hidden) accepts a
contact-linked inquiry and evidence/reason, with actor/date/prior-link audit. Correct changed upstream references in PerfectBook
as well. Binding edits never edit either application's creation/source fields.
A lead-owned quote handoff passes that exact inquiry reference, including legacy
staged quotes, and uses PerfectBook's departure booking route when known. A
client-only quote never guesses its latest inquiry. Missing upstream bookings are retained as unavailable for reconciliation.

Backfill is **dry-run first**, never a production action during development:

```sh
OUTPUT=/private/source-review bin/rails sources:dry_run
# Review inventory.json and each deterministic batch-NNNN.csv (100 rows max).
sha256sum /private/source-review/batch-0001.csv
BATCH=/private/source-review/batch-0001.csv REVIEWER=operator APPROVED_SHA256=<reviewed-sha256> bin/rails sources:apply
```

Only existing source/campaign is copied to a provenance-labeled
`metadata.legacy_observed`, never to self-reported/first-touch fields. A sole
exact-contact/trip/time candidate may receive an **inferred** binding; ambiguous
cases remain unresolved. No email/name merges, deletions, test guesses or ad
history rewrites. No historical ad events are created; inferred links cannot
export. Each reviewed batch is content-addressed, replay-safe and atomic;
stale evidence fails the whole batch. `SourceBackfillBatch` stores before/after
counts and per-currency money reconciliation, and ActivityEvents retain the
added-key/prior-link change trail for reviewed reversal. Original metadata stays
intact. Keep outputs private; run production only after operator review.

## Mail

Email only, from `info@sherpaholidays.com` (fixed to `MAILBOX_ADDRESS`,
default `info@sherpaholidays.com`, with no additional accepted mailboxes). The CRM
reads the Microsoft 365 mailbox through Microsoft Graph with delegated
OAuth (the captain's own mailbox only; no tenant-wide grant). It keeps
only messages with an exact parsed mailbox address
in From, To, Cc, Bcc, Delivered-To, or X-Original-To; a message
naming the mailbox anywhere else (Reply-To, a list header) is not kept. Both sync
and Import history also skip mail sent only from the mailbox to itself, such as
PerfectBook reminders and the CRM's own digests. This exclusion requires a From
value and at least one To, Cc, or Bcc value, with every supplied value in those
four fields parsing to only the mailbox address. An outside address, an
unparseable value, or missing sender or recipients prevents this exclusion;
the mailbox-address requirement still applies. This filters incoming CRM
imports; it does not stop notification delivery or remove existing conversations. Personal
mail is skipped without storing it, before any attachment bytes are fetched. This release reads
received and sent history; see [Replying](#replying) for composing and
sending from CRM. [AI assistance](#ai-assistance) can prepare a draft for review.

Setup (captain, about 10 minutes): register the CRM as a Microsoft
application with the delegated mail scopes, add the redirect URI, paste the
client id, tenant id, and secret into `.env.app`, then click Connect mailbox
in Settings → Mailbox → Test connection. The grant is only stored when
Microsoft confirms it belongs to `MAILBOX_ADDRESS`; approving as another
account is refused by name. Full steps live in
[Microsoft 365 mailbox](docs/operations.md#microsoft-365-mailbox).
Production encryption keys must be configured and preserved; see
[Secrets inventory](docs/operations.md#secrets-inventory).

The Settings → Mailbox card shows the address, a Connected, Reconnect needed,
or Not connected status, the last sync and last error, and sync notices from
the past week under Worth a look, with Test connection and Reconnect mailbox
once connected. If access is revoked or expires, sync or Test connection
records it and the status reads Reconnect needed instead of failing silently.
Reconnect mailbox replaces the grant; a clean sync or a working Test
connection also clears the error.

Production sync runs every 5 minutes (`Mail::SyncJob` in `config/recurring.yml`) over
every mail folder, child folders included (Microsoft 365 has no All Mail
equivalent, and a server-side rule can file mail so it never touches the Inbox);
Deleted Items, Junk Email, Drafts, Outbox, and Conversation History are left
out, children and all. The folder list is re-read each run, so a folder created
in Outlook is watched without a reconnect. Connecting records when watching
began (a reconnect keeps it) and starts a sync straight away. Sync only takes
mail received since that first connect, in every folder, however late the
folder appears or its first sync runs; earlier mail is not synced (Import
history at `/mail_imports/new` can bring it in).
Because Microsoft reports read-state toggles, flags, and moves as changes too,
touching or filing away older mail never brings it in behind the depth chosen
there. Sync is incremental by per-folder delta link, threaded on the Graph
conversation id with a Message-ID/In-Reply-To/References fallback. Read-only
Graph access: only GET requests, never moves, deletes, or flags server mail.
Categories arrive as an initial read-only label snapshot on each message;
later server-side label changes are not refreshed.

One folder's failure is recorded against that folder and never stops the rest
of the run. If Microsoft expires a folder's sync token, the folder is re-primed
and the window since its last successful sync is re-read, so the gap is filled
rather than dropped - up to 24 hours. A longer outage than that is reported on
the Settings mailbox card, naming the date to import from, instead of the app
quietly opening months of mail: sync resumes from now and the depth of the
catch-up stays the captain's choice through Import history (`/mail_imports/new`), with a preview.
The notice also says that import cannot recover mail that reached the mailbox
only as a hidden copy (see the backfill rule below).

One unreadable message does not hold up its folder either. Every failed read of
a message counts against that message, whatever went wrong; after three tries
sync sets it aside and the folder moves on without it. A failure that the next
message would meet too (Microsoft unreachable, timing out, throttling or
answering 5xx, the database or file storage down) also ends that folder's read
for the run, so the mail behind such a message arrives once it has been set
aside. Being set aside is temporary: `Mail::SetAsideRetryJob` (hourly, same
schedule file, never alongside a sync run) re-reads every set-aside message,
longest waiting first, until it reads, and then stores it like any other mail.
While any are waiting, the Settings mailbox card says how many under Worth a
look; the line goes when none are left. The mail itself never leaves Outlook.

Every kept message lands on the right client, lead, or organization
timeline (`Conversation` + `Message`, attachments via Active Storage on
the R2 bucket), threaded, newest first, with the unread mark clearing when
the thread opens. Remembered `EmailIdentity` choices take precedence,
followed by exact email matches. Unknown senders sit in triage as suggested clients -
Link to existing, Create client, Create lead, Create organization, or
Ignore sender - and the choice is remembered. Nothing is ever created
silently. An unlinked thread holding only sent mail (such as a cold email
synced from Sent Items) stays out of Triage and Waiting on them, visible under
All, until the first inbound reply moves the whole thread into Triage (held
or sensitive documents still bring it to Triage at once).
Inbox tabs are Waiting on you, Waiting on them, All, and Triage,
with icons and counts. Inbox and record timelines offer Load older so complete
history is reachable, and expanded messages show their full body.

The inquiry safety net checks the last seven days of imported inbound mail at
7:10am Pacific every day (`InquirySafetyNetJob` in `config/recurring.yml`). Only
unlinked website-form copies (the form's notification or fallback email for a
website submission, sent from our own domain or the form's Shopify relay) are
candidates; mail from any other sender, including no-reply or notification
addresses elsewhere, is ordinary however it is laid out. Ordinary inbound emails
(human emails, vendor pitches, replies) stay in the inbox as threads and never
become leads, raise alerts, or appear as missing inquiries, whatever their
wording. Mail already linked to any record (a lead, client, or organization) is
visible on that record's thread and stays outside the safety net; the safety net
never moves a thread. Unlinked website copies match a saved lead by their
Reference or submission ID; an unrelated lead sharing the visitor's email is
insufficient unless that lead is still in the **New** tab. A matched thread is
linked to that lead (or its converted client) instead of creating a duplicate.
Otherwise, the check creates a lead in New (`source: "website_form"`, filling
the name, email, phone, trip, message text, and received time from the
website-form copy and leaving unknowns blank), and links the email thread to
that lead. Safety-net leads arrive untagged, with no spam scoring, so the
captain sorts them with the normal lead buttons; they never trigger an automatic
first reply to the customer. One message that cannot be resolved is logged and
does not stop the rest. Today and the morning digest only read; they never
create leads. Ignored threads, outbound mail, automatic replies and bounces, and
replies (`Re:`/`Fwd:` subjects, `In-Reply-To`/`References` headers, or messages
in conversations our side started or already replied to) stay out; website-form
copies from our own domain or the Shopify relay remain candidates even when sent
from a no-reply address. Classification headers are retained on newly imported
mail. The check cannot detect a submission that produced neither a lead nor
imported mail.

The safety net's report email is off by default (`Setting#inquiry_safety_net_email`,
no Settings toggle); Today lists the same leads either way. When enabled and
missing website-form submissions are added to New, one short email to
`Setting.captain_email` (the first allowed Google address, falling back to
info@, independently of the morning-digest toggle) reports that the inquiries
were added to New and links directly to each lead. A clear check or a run that
only linked threads to existing leads sends nothing. Each message is reserved
before SMTP, so overlapping runs, retries, and an uncertain SMTP acknowledgement
cannot send the same alert twice. An SMTP failure leaves the reservation in
place and the job raises the error; Today still shows the inquiry. A small
**Added to New from email** note on Today lists website-form safety-net leads
still in New during the seven-day window with links to each lead, while any
website-form copies the next daily check has not added yet appear under
**Unlinked inquiries** with links to their threads. A lead clears once it
leaves New (marked Potential, Unsure, or spam, quoted, or archived), is
re-linked to another record, or its thread is ignored.

Ordinary email attachments are part of the conversation and stay in CRM storage.
An hourly job also keeps an encrypted copy of each ordinary message attachment
in the Drive backup; held documents never get one
([Attachments backup](docs/operations.md#attachments-backup)).
There is no attachment-count cap. On import, files over 25 MB are skipped with a visible
message notice. A link-only attachment (a cloud file shared as a link, with no
bytes to copy) and a single attachment Microsoft refuses to hand over get a
notice pointing to Outlook instead, and the rest of the message is stored.
Before any blob is created or uploaded, filenames, content types,
and PDF titles are screened for passport, visa, insurance, identity/ID,
date-of-birth, and scan documents. Flagged attachments are held, never filed
as ordinary attachments. On import, the bytes wait in a short-lived holding
area (`DocumentHolding`, Active Storage on the same private bucket, expiring
24 hours after ingestion and swept hourly in production) purely so the captain
can hand the file to PerfectBook; the timeline shows only a placeholder with filename,
size, type, and "held: send to PerfectBook", with no download link anywhere.
From the placeholder, or a still-stored ordinary attachment the captain flags,
**Send to PerfectBook** asks for the booking, traveler, and document type, uploads the bytes to PerfectBook's traveler-document endpoint through
`PerfectBook::Client` (multipart, idempotent on a stable upload id per CRM
file), then deletes every CRM copy, records an activity event with the
PerfectBook response, and refreshes that booking's mirror. Unclaimed holdings
become unavailable for hand-off at expiry; the next successful sweep deletes
their bytes and marks their placeholders expired. Failed storage deletions keep
retry references, so storage outages can delay physical deletion beyond expiry.
Failed ingestion uploads also retain cleanup references for the sweep (see
`Mail::Ingester.prepare` for the transaction boundary). Files over 10 MB
stay metadata-only placeholders because PerfectBook refuses larger uploads.
PDF metadata is parsed in memory; unreadable or encrypted PDFs
are also held. PDF titles are not persisted. Attached emails are screened
recursively: sensitive enclosures become held placeholders, safe enclosures remain
available, and an enclosing .eml containing a sensitive file is never uploaded as
an ordinary attachment. Held documents
appear in Triage even on linked conversations.

Send, Save draft, and recovery after a send validation error use the same
screening. A refused upload shows "Sensitive documents live in PerfectBook -
attach it there" and is never persisted; an attached email containing any
held enclosure is refused in full. Send stops for correction, while draft
saving retains the text and allowed attachments.

Every stored ordinary attachment still offers **Remove from CRM, collect in
PerfectBook** if the captain identifies a sensitive file that screening missed.
This deletes its stored file and removes every message or draft attachment
sharing that file, records an activity event, and leaves a follow-up note.
A file removed from the CRM or sent to PerfectBook loses its Drive backup copy
on the next hourly run, normally within an hour.
Storage failures preserve the reference and triage retry path. Only the
explicit **Send to PerfectBook** action uploads bytes to PerfectBook; neither
holding nor removing a file changes the mailbox.

Import history (`/mail_imports/new`; its Settings card is hidden) backfills past mail: all, since a date, or last
N months (no 90-day cap), as requested by the captain. The backfill walks the
same folders as live sync, because archived and filed mail is exactly what
needs converting. Preview scans the whole selected range in a background job, paging each folder
by received date with a resumable cursor.
It matches on the four recipient fields a folder listing returns
(From, To, Cc, Bcc) and opens only the messages that match, so no personal
message body is ever fetched;
Microsoft documents the message headers as retrievable only when getting a
single message, so a hidden-Bcc arrival that names the mailbox purely in a
delivery header is picked up by live sync, which applies the full six-header
check, rather than by the backfill. Progress and failures are visible;
commit is available only after the preview completes. Preview and import
persist the history cursor, so a resume continues where it stopped even if
earlier mail vanished. Because Graph promises no order among messages sharing a
received timestamp, a resume replays that whole second and dedupes on the
provider message id rather than risk dropping mail; preview and import both
count each message once, so a replay never counts twice. Import progress counts
the same in-scope messages as preview. Microsoft Graph throttling
(429) is waited out for a bounded number of Retry-After delays instead of
failing the run. Preview counts both inbound and
outbound mail together and shows counterparties, remembered matches, duplicates,
and editable creation choices. Choose Client, Organization, Lead, or Skip per
address. Skip suppresses record creation, not message storage; unmatched threads
remain in triage. Existing matches are reused. Approved creations apply to every
chosen address, while each conversation stays linked to a single record. Use
Resume preview or Resume import after a failure. Shared domains
suggest organizations only with two or more distinct addresses on a non-public
domain or a PerfectBook partner match. Public email providers (Gmail,
Googlemail, Yahoo, Hotmail, Outlook, Live, iCloud, Me, AOL, Proton, Protonmail)
are exempt. Import respects the same exact parsed mailbox-address rule.

## Pipeline

The board at `/pipeline` draws leads and clients on one trail: New,
Chatting, Quoted, Nudged (leads), Won, Post-trip (clients), and Lost.
Each column shows its count and value. Lead values are expected amounts
entered in USD. Client values sum their mirrored PerfectBook bookings,
keeping currencies separate; until a client has a mirrored booking, its
value is the sum of its converted leads' expected values. These are
read-only booking totals, not a CRM ledger. Lead cards show source, trip
interest, days in stage, expected value, and the fit bar when scored.

Drag cards between stages, or use the Move menu with keyboard or touch.
Moving a lead to Won opens its record for the conversion review described
in [Leads](#leads). Moving to Lost opens a required-reason sheet with an
optional note; lost leads can move back to an open stage. Clients move
manually between Won and Post-trip. Filters narrow the board by source,
trip, and referrer; client trip matches use converted lead interests or
mirrored booking trip names. On the phone, a stage list shows counts and
money; tapping a stage opens its cards.

Open leads quiet for more than 7 days glow stale. Adding a note or importing
inbound or outbound mail linked to the lead counts as a touch. Linking an
existing conversation uses its latest message time; older imported mail
never overwrites a newer touch. Changing stage or editing details does not
count as contact. Nudge opens the lead composer using the first active
itinerary follow-up template, with the draft-preservation behavior described
under [Today and follow-ups](#today-and-follow-ups). Without an active
template it opens the ordinary composer. Opening a nudge does not clear
staleness; sending a message or adding a note records contact.

Lead transitions use `Leads::Transition`; its automation policy is documented
in that service. For the tasks hook, see [Today and follow-ups](#today-and-follow-ups). Stage moves
record `stage_change` events; conversion records `conversion` events.
`Lead#record_touch!` preserves the latest contact time; mail ingestion and
conversation linking call it through `Conversation#touch_linkable!`.

The Numbers card is independent of board filters. It shows value by stage
using the same value sources as the board, median first reply (currently
unavailable; reporting integration is pending), repeat-and-referral rate among this year's
conversions, and asks by source this month from leads that are not archived.
“Out in total” sums only open
leads' expected values. The repeat-and-referral rate counts each qualifying
conversion once, including returns to existing clients and referral leads.

The one-line digest reports open and stale leads, wins this month, and open
lead value. Its production schedule is in [`config/recurring.yml`](config/recurring.yml).
The Monday note to info@sherpaholidays.com is off by default and its Settings
toggle is hidden; it sends only when `Setting#pipeline_digest` is enabled. It is separate from the morning digest described
in [Today and follow-ups](#today-and-follow-ups); combining them is pending.

## Weekly ads report

Every Monday at 7am Pacific (schedule in
[`config/recurring.yml`](config/recurring.yml)) the captain gets last
week's numbers that decide the ads: inquiries, qualified leads, quotes, and
bookings by channel and campaign, with spend, cost per inquiry, and cost per
qualified inquiry. Month and year to date, the travelers goal pace, reply
metrics defined below, trips, landing placement,
inquiries with trip, month, and party size filled, suspected spam held
back, hidden trap field catches, a spam check line (spam archived by the
rules next to real inquiries that week, shown only in a week the rules
caught any), and how often the AI fit matched the captain's own calls follow.
Weeks run Monday to Sunday, Pacific time.

Definitions, in `WeeklyReport::Summary`:

- **Inquiry**: a lead received in the week, excluding archives, explicit tests
  and suspected spam.
- **Qualified**: a lead currently marked Potential, dated by its current
  mark (`potential_marked_at`). Removing Potential drops it from the report,
  but the ad platforms keep a `Qualified` conversion already sent.
- **Your fit**: inquiry review [Q-fit](#monthly-source-reports-and-reviewed-backfill)
  among the week's eligible inquiries, shown beside Qual for each source/campaign
  and total. It does not change Qualified or cost per qualified inquiry.
- **Quote**: a lead's first captain move to Quoted or first sent quote,
  whichever came first. Inquiry, qualified, and quote counts exclude explicit
  tests, archived and suspected-spam leads across all sources; Paid total includes only Google
  Ads and Meta Ads.
- **Booked**: a mirrored PerfectBook booking whose authoritative first receipt
  falls that week (`first_received_at`; old rows without it retain the estimated
  `first_paid_at` compatibility count), unless
  since cancelled, voided, or refunded, or its matched lead or client is
  marked as a test. It counts toward the channel and
  campaign selected by the attribution rules below; travelers are its party
  size. Booked value
  sums the full booking total for USD bookings only, not the deposit amount;
  non-USD bookings still count as bookings and travelers.
- **Attribution**: the lead's own `source` and `campaign_name`. Ad
  platforms' own conversion counts are for tuning inside each platform.

Personal reply speed uses only sent or received outbound email in the lead's or
converted client's conversations, excluding messages recorded in
`automatic_first_replies`. The report shows personal reply count and median,
and automatic first reply count and median on a separate line, for inquiries
received that week. Automatic replies are attributed to their reserved inquiry,
including after conversion to a shared client. Notes, visitor details, calls,
stage changes, and conversion are not email replies. Open inquiries without a
successful personal email stay listed after 24 hours until emailed, lost,
converted, or archived. Waiting is a live list even in past-week previews;
historical reports are recomputed from current records, not saved
snapshots. Every trip is listed; unknown timing does not count as a filled
month. AI agreement uses the latest owner move to Chatting, Quoted, or Lost,
or conversion, within the 28 days ending on the report week's Sunday. A latest
Lost judgment counts only when its reason is not a fit; other loss reasons
exclude the lead from the comparison. The window uses judgment dates, not inquiry dates.
Owner stage changes retain their loss reason even if automation later changes
the lead; older events without that snapshot use the lead's current reason.

Booking attribution uses only the unique booking inquiry binding. Unresolved
references and unbound bookings stay unknown, with no newest-lead or client-source
fallback. Source and campaign come from the bound inquiry. Bookings with no
CRM origin appear as "Booked outside the CRM". Booked value and cost per
booking are shown by campaign whenever bookings exist, independent of ROAS;
cost per booking requires spend. ROAS is paid booked value divided by paid
spend. Missing spend for any paid campaign with activity makes paid total
spend, costs, and ROAS
unknown, shown as "-", and names the campaigns needing spend.

The report page (`/settings/weekly_report`) sets the recipient (empty sends to the first
allowlisted Google sign-in, or info@sherpaholidays.com if none is configured).
The Monday email always sends using the spend already stored.
[The channel spend API](docs/channel-checks.md#weekly-spend-request) is for the
channels manager's Monday check, an external agent run that is not part of
PerfectCRM and is configured separately with the same `CHANNEL_CHECKS_TOKEN`.
Nothing in PerfectCRM calls this endpoint. The external check should read last
week's per-campaign USD spend from Google Ads and Meta and post both channels
before the Monday 7am Pacific email. Until that check posts, spend is entered
on the report page as before.
Paid-cost screens and both Monday email formats show spend receipt time, the
dates represented, and selected-period coverage separately. Use **Review week**
or **Review missing days** on a paid Channels card to inspect gaps. See
[spend status rules and limitations](docs/channel-checks.md#spend-status).
The report page supports entry and corrections for one of the last eight complete
weeks, per channel and required campaign name, matching the lead's campaign
exactly, including capitalization (surrounding whitespace is ignored).
Saving the same week, channel, and campaign replaces its amount; unmentioned
entries stay unchanged. Remove in Settings deletes that entry. There is no
channel-total entry. Preview
past weeks or the current week in progress at `/settings/weekly_report`, where
"Send it now" queues the displayed week's report to the recipient.

Goals are year-specific: 10 total travelers booked in 2026 and 100 travelers
who book during 2027. Other years show no goal. Month and year lines show
inquiries, qualified leads, bookings, and travelers, without spend totals.
The 2026 milestone line counts new travelers booked since Oct 1 against the
next unpassed target: 2 by Oct 31, 6 by Nov 30, and 8 by Dec 31. Flags highlight
cost per qualified inquiry over $300, inquiries waiting over 24 hours, and
missing spend. Next review is the next date on or after the report date from
Oct 10, Oct 24, Nov 7, 2026 and Jan 31, 2027, then each month end. Review dates
and milestone deadlines use the day the report is generated, even when
previewing a past week. Conversion upload counts are not included in this
report; delivery and export status are covered in [Ad conversions](#ad-conversions).

## AI assistance

The AI assistance panel and triage classification block in Inbox, as well as the AI assistance card in Settings, are currently hidden from the UI; all AI endpoints, `Ai::Client`, `Ai::Scrub`, `Ai::Guard`, and background prune jobs remain intact.

Approval-only help on every thread: reply drafts, three-bullet summaries,
and suggested next actions. On unlinked threads, Classify with AI adds a
category, one-line reason, and suggested lead source to the triage card;
the captain still chooses link, create, or ignore. Link a client, lead, or
organization before accepting a suggested task. Acceptance creates only the
displayed proposal; if it has changed, review the current one. New mail
clears summaries, suggestions, and classifications; tap again to regenerate.
Nothing sends automatically; prices, availability promises, and legal or
refund language stay human. Thinking orbs show composing for drafts and
summaries, shaping for triage and suggestions. Plain fallbacks keep manual
work available when AI is off or fails.

AI assistance is on by default. Its Settings card is hidden, so set the
OpenAI-compatible base URL (OpenAI or OpenRouter), model name, provider key,
and short voice guide (templates are the style examples) on `Setting` from a
Rails console. Without a key,
threads show "Add a provider key in Settings to enable drafts".
Endpoint requirements and additional deployments follow
[Outbound service origins](#outbound-service-origins).
Drafts appear in an editable dashed-edge block. Use this draft replaces the
body in the [reply box](#replying), opening it on phones, for editing and
review before Send. Copy draft lets the captain paste the text into his mail app.
Leaving the key blank when
saving preserves the saved key. For encrypted key storage and recovery, see
the [Secrets inventory](docs/operations.md#secrets-inventory).

The daily cost cap blocks new calls when recorded estimated spend reaches it;
zero disables the cap. Estimates use the fixed token rates in
`Ai::Client.estimate_cost`, not the selected model's actual billing rates,
and concurrent calls can exceed the cap. The per-minute limit paces bursts.
Turn off Enable AI assistance to block new calls (kill switch); calls already
sent to the provider are not cancelled. To exclude one record, tick Opt out
of AI assistance on that client, lead, or organization. This prevents new
generation for linked threads; it does not erase cached results or call logs.
Lead conversion preserves an opt-out on the destination client.

Prompts live in `config/ai_prompts.yml` under version control; the version is
logged on every call. Attempts reaching `Ai::Client.chat` are logged to
`ai_calls` (purpose, prompt version, model, token counts, cost estimate,
latency, status, redacted request and response) and pruned after 90 days
(`Ai::PruneCallsJob`). Requests blocked by the controller guard and cached
summary reads do not create call logs. Costs are stored as integer micro-cents
and summed before applying the daily cap. Only message text and CRM facts
reach the provider - never attachments, document bytes, or PDF titles. The
shared `Ai::Scrub` filter redacts recognized passport numbers, dates of birth,
and card-number patterns before sending and from returned text. This
application does not configure or guarantee provider-side zero retention;
retention depends on the chosen provider and account settings.

## Production shape

The Docker image is built by GitHub Actions and published to
`ghcr.io/samsherpadev/perfectcrm` after all required CI checks pass on a
`main` push. The server pulls it with `deploy/deploy.sh` and never builds. See
[docs/operations.md](docs/operations.md) for the deploy checklist, the
secrets inventory, backups, and the restore drill. Production credential and
bucket templates are in `.env.app.example` and `.env.litestream.example`;
backup cron variables are documented in the runbook.
