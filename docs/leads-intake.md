# Website leads intake

How the storefront inquiry form and the automation ecosystem talk to
PerfectCRM. This page owns the API contract served by this app.

Base URL: `https://perfectcrm.sherpaholidays.com`.

## Endpoints

| Method | Path | Auth | Success |
|---|---|---|---|
| `OPTIONS` | `/api/v1/leads/intake`, `/api/v1/leads/intake/details` | none | `204` + CORS headers |
| `POST` | `/api/v1/leads/intake` | site key or relay signature | `202`, replay `200` |
| `POST` | `/api/v1/leads/intake/details` | site key or relay signature | `200` |
| `POST` | `/api/v1/leads/:id/verdict` | relay signature only | `200` |

Bodies are `application/json`, max 32 KB. Error bodies are
`{ "error": "bad_request" | "forbidden" | "unauthorized" | "validation" |
"rate_limited" | "not_found" | "expired" | "converted" | "archived" | "server" }`;
structured quiz intake additionally uses `contact_validation_unavailable` (503).
Validation errors add a `fields` map from payload key (or model attribute
for save failures) to `invalid` / `taken` / `required`. A verdict for a converted or
archived lead instead returns `{ "error": "validation", "fields": { "base": "converted" } }`
or `{ "base": "archived" }`.

## Browser mode (the storefront form)

CORS allow-origin: `https://www.sherpaholidays.com` and
`https://sherpaholidays.com` only. Methods `POST, OPTIONS`; headers
`Content-Type, X-Sherpa-Site-Key`; no credentials; preflight cached 24 h.

Every browser request sends the public site key (Settings → Automations) and an
`Origin` on the allowlist. Unknown key, bad `Origin`, or missing `Origin`:
`403 { "error": "forbidden" }`.

```bash
curl -X POST https://perfectcrm.sherpaholidays.com/api/v1/leads/intake \
  -H 'Content-Type: application/json' \
  -H 'Origin: https://www.sherpaholidays.com' \
  -H 'X-Sherpa-Site-Key: sh_site_...' \
  -d '{
    "schema": "sherpa.inquiry.v2",
    "submission_id": "6f4b2f3c-0d7f-4a19-9d7e-4d0b2b0f7d8a",
    "placement": "landing",
    "contact": { "name": "Anna Lindqvist", "email": "anna@example.com", "phone_raw": "+1 415 555 0134" },
    "trip": { "handle": "private-nepal-tour", "title": "Private Nepal tour" },
    "message": "Two of us, first time in Nepal, thinking spring.",
    "consent": { "contact": true, "contact_at": "2026-09-14T18:06:40Z", "text_version": "2026-09-consent-v2" },
    "attribution": { "gclid": "Cj0K...", "utm_source": "google", "utm_medium": "cpc",
      "utm_campaign": "private-nepal-us-2027", "landing_url": "https://www.sherpaholidays.com/pages/private-nepal-tours?gclid=..." },
    "page": { "url": "https://www.sherpaholidays.com/pages/private-nepal-tours", "locale": "en-US" },
    "timing": { "started_at": "2026-09-14T18:05:58Z", "submitted_at": "2026-09-14T18:06:41Z" },
    "honeypot": "",
    "client": { "version": "inquiry-form@1.0.0" }
  }'
# 202 { "id": 123, "reference": "SH-4K7Q", "received_at": "...", "conversion": true }
```

Behavior, in order: schema/size check (`400`); auth (`403`); rate limits
(10 per IP per 10 minutes, 3 per email per hour - `429` with `Retry-After`;
the IP is the address the proxy saw, never a client-supplied forwarded header);
required fields (`contact.name` 2–120 chars, `contact.email` shaped with a
receivable domain, `consent.contact: true`, nonblank `submission_id` up to 64
chars); replay / 24-hour duplicate merge (`200`); and suspicion scoring that
never rejects (`202`). The domain check accepts an MX record, or an A or AAAA
record when MX is absent; temporary DNS failures (timeout, SERVFAIL, refusal)
fail open; a completed lookup rejects the address when the domain does not
exist, has no MX, A or AAAA record, or publishes a null MX. Every `200`/`202`
intake body returns
`{ "id", "reference", "received_at", "conversion" }`: `conversion` is `false`
when this submission is tagged `suspected_spam` (including auto-archived bot
catches) or merged as a duplicate
from a new `submission_id` into an existing lead, and `true` otherwise.
Structured `trip_quiz` posts replace the name/email requirement and DNS
fail-open with the [contact gate](#contact-gate-and-acceptance-receipt) rules,
and add `accepted` to that receipt.

Replays and duplicates pass authentication, rate limits, and required-field
validation first. Replaying the same `submission_id`, including one that was
merged as a duplicate, returns `200` with the original reference and the same
`conversion` boolean the original submission got (`true` for a real new lead,
`false` for a lead tagged `suspected_spam` or a merged duplicate), and re-enqueues
pending notifications without replacing the inquiry. A new `submission_id` from
the same normalized email within 24 hours with the same message (equal after
lowercasing and collapsing punctuation and whitespace) and no conflicting trip
merges into the existing lead (`200` with the original `id` and `reference`, and
`conversion: false`), appending a `duplicate_inquiry` timeline entry without
creating a second lead, notification, or ad conversion (and Step 2
`/api/v1/leads/intake/details` calls with the merged `submission_id` still
resolve to that lead). Converted leads are never merge targets, and archived or
spam leads are merge targets only for a submission that is itself auto-archived.
Different trips or different messages from the same email open a separate
inquiry (`202` with its own reference and `conversion: true` unless tagged
`suspected_spam`), as do repeat submissions after 24 hours.

Bot and spam scoring (`Leads.suspicion_hits`, `25` points per sign; soft signs
live in `Leads::SpamSignals`). Scoring never rejects a request:
- Hard signs (`Leads::AUTO_ARCHIVE_HITS`) archive on their own: `honeypot` (the
  hidden `honeypot` field is filled) and `too_fast` (`timing.submitted_at -
  timing.started_at < 3` seconds).
- Soft signs flag on their own and archive when two or more appear together
  (`Leads::SOFT_HITS_TO_ARCHIVE`):
  - `many_links`: 3+ links in `message`.
  - `link_only`: a link to another site with under 20 letters or digits written
    around it. Links to sherpaholidays.com never count.
  - `advert_message`: sales wording (SEO, web design, "we offer", loans and the
    like) that outweighs any talk of a trip, or one such phrase next to an
    outside link with at most one trip word.
  - `repeated_message`: the same message (40+ characters after normalizing)
    already sent by two or more other emails in the last 30 days. Itinerary
    designer and trip quiz sends are exempt because the page writes their text.
  - `gibberish_name`: random letters, meaning a Latin-letter word with three or
    more lower-to-upper switches or seven consonants in a row (y counts as a
    vowel). Names in other scripts are never judged.
  - `disposable_domain`: the email domain, or a parent of it, is on the vendored
    public list in `config/disposable_email_domains.txt` (about 10,000 domains,
    CC0, refresh by replacing the file from the source named in its header).
  - `name_matches_email`: the email's local part matches the normalized name.
- Flag-only signs (`Leads::FLAG_ONLY_HITS`) flag the inquiry for a look but
  never count toward archiving, alone or with other signs:
  - `gibberish_message`: at least half the message's words are random letters
    by the `gibberish_name` rule.
  - Browser sends only: `timing_missing` (no readable `timing.started_at` and
    `timing.submitted_at`; the real form always sends both), `timing_mismatch`
    (`timing.submitted_at` is more than 10 minutes from the moment the request
    reached the server, as after a late retry of the same body or on a badly
    set device clock), and `automated_client` (no browser `User-Agent`, or one naming a script or an
    automated browser such as curl, python or HeadlessChrome).
- Send time is measured against the server clock: the browser's send stamp has
  to agree with the server's receipt time, so stale, replayed or absent stamps
  behind the form's own fill time and the under-3-seconds rule are flagged for
  a look. A script that invents a plausible start time just before sending still
  passes this check; closing that needs a start stamp issued by the server,
  which is a form change.
- An archived inquiry is saved so nothing is ever silently deleted, but routed
  straight to `Archived` (`archived_at` and `spam_marked_at` set,
  `suspected_spam` tag, and an automated `spam_review` timeline entry),
  returning `202` with `conversion: false`. It shows in the `Archived` tab with
  its reasons (`Leads::SPAM_HIT_LABELS`), sends no notifications (no email copy,
  `lead.created` webhook, or automatic first reply), and is excluded from Meta
  and Google ad conversion uploads and feeds. Choosing `Not spam` restores the
  lead to `New`. Settings → Automations counts leads whose `suspicion_hits`
  include `honeypot`; the Monday weekly ads report counts the week's spam
  caught by the rules next to its real inquiries (see [Weekly ads report](../README.md#weekly-ads-report)).
- A flagged inquiry (one soft sign, or only flag-only signs) is tagged `suspected_spam` (`Looks like
  spam`), returned with `conversion: false`, kept in the `New` tab and on the
  Today call list (with a `Check` marker) for review, alerted with a `Check,
  then call:` subject, and withheld from automatic first replies and ad
  conversions until reviewed.
- Team test sends from a script or an automated (headless) browser are flagged
  or archived like any other; test from an ordinary browser.

Instant call alert (`LeadIntakeMailer#inquiry_copy`): sent immediately to
`info@sherpaholidays.com` (with `Reply-To` set to the visitor) for every new
inquiry except confirmed spam, bot traps, duplicates, and safety-net copies.
Subject starts with `Call now: <First name> - <Trip>`, or
`Check, then call: <First name> - <Trip>` when the inquiry is flagged but
not archived. Without a phone number it starts with `Reply now:` (or
`Check, then reply:`) instead. The first lines carry a tap-to-call `tel:` link
(or a `mailto:` reply link when there is no phone), the suspicion reason for
flagged inquiries, `Reference: SH-XXXX`, and a direct link to the lead page.

Source derivation: `google_ads` on `gclid`/`gbraid`/`wbraid`, or
`utm_source=google` with a paid medium (`cpc`, `ppc`, `paid`); `meta_ads` on
`facebook`/`instagram`/`meta`/`fb`/`ig` with a paid medium or `ad_id`;
`trade_show` on `utm_medium=event` (travel show booth links and QR codes); else
`website_form`. `campaign_name` copies `utm_campaign` only (it stays empty
when `utm_campaign` is absent, so the inquiry email, reports, and webhook keep
their meaning). The initial intake owns
attribution: the lead's source tag (`LeadsHelper#lead_source_label`) reads
only the stored `metadata["attribution"]` projection and shows its campaign
name, `campaign <campaign_id>`, `ad <ad_id>`, `utm_campaign`, `utm_content`,
and `utm_term`. A
missing `ad_id` stays missing; nothing is inferred from another visit. The
top-level `page.url` never contributes campaign or click parameters.
With `acquisition`, this compatibility projection uses the eligible
last-non-direct touch, falling back to the eligible last touch, and when
`last_touch` is `unavailable` on a permission-allowed submission, falling back
to `submission_page.landing_url` (utm/ad parameters). The projection is one
complete snapshot: `campaign_id`, `adset_id`, `ad_id`, and `utm_*` come from
the chosen touch (its own fields, plus any missing ones from its own
`landing_url` query) or from that fallback, never merged across touches. See the
[source contract](#additive-browser-payloads) for permission and ordering rules.
The reference is `SH-XXXX`.

Referral: `attribution.referral_code` is optional. The storefront sends the
advisor code from its `?ref=CODE` landing links here (six chars from
`ABCDEFGHJKMNPQRSTUVWXYZ23456789`, no I, L, O, 0, or 1). A code outside
that format after trimming whitespace and uppercasing is ignored as if no
code was given; intake never rejects over it. A valid code is stored on the
lead in normalized form; the original attribution remains in metadata.
For display, conversion, and booking use, see [Leads](../README.md#leads).

## Storefront field audit and phone recovery (2026-10-06)

The PerfectBook **repository** owns the Shopify extension, but PerfectBook's
Rails server is not an intake hop. `BK-app/shopify/src/inquiry-form.js`
(`assemblePayload`, `postJson`) posts directly to the configured PerfectCRM
intake URL. The full/compact Liquid blocks and shared source-question snippet
live in `BK-app/shopify/extensions/inquiry-form/`. No BK-app changes are needed
for this repair.

| Field | Full form | Compact form | Transport / CRM storage |
|---|---|---|---|
| Name, email | Collected | Collected | `contact.name/email` → `Lead.name/email`; copied to new client |
| Phone | Optional | **Not asked** | `contact.phone_raw` → encrypted `Lead.phone_raw` + normalized encrypted `phone`; both copied to new client |
| Country | **Not asked** | **Not asked** | Normally absent, so `Lead.country` stays blank; optional API `contact.country` is retained |
| Trip | Picker, hidden interest or preset | Current product | `trip.handle/title` → `Lead.trip_handle/trip_title` |
| Party size | Optional post-send step (if enabled) | **Not asked** | Details `party.size` → `Lead.party_size` |
| Travel month/year, unknown timing | Optional post-send step (if enabled) | **Not asked** | Details `trip.month/year/timing_unknown` → `Lead.travel_month/travel_year/timing_unknown` |
| Budget | Optional post-send step (if enabled) | **Not asked** | Details `trip.budget_band` → `Lead.budget_band` |
| Message | Optional | Optional question | `message` → `Lead.message` |
| Contact consent | Consent text at submit | Same | Required `consent.contact=true`; `contact_at/text_version` → `Lead.consent_contact_at/consent_text_version` |
| Optional source answer/detail | Post-send; no preselection | Same | Details `source_answer` → typed reported source/state/detail + append-only source-answer event |
| Acquisition snapshots | Automatic, permission-gated | Same | `acquisition` → `Lead.metadata.acquisition` (permission, first/last/non-direct touches, submission page); intentional sanitization/scrubbing follows the source contract below |
| Legacy attribution / advisor code | Automatic, permission-gated | Same | `attribution` → metadata; compatibility source/campaign + normalized referral code |
| Page, locale, template, timing, placement, version | Automatic | Same | Page/timing/client → metadata; placement → typed column. Page template is now retained rather than dropped. |

The gaps above are not transport loss: neither form asks country, the compact
form asks no phone or trip-detail questions, and full-form details may be
skipped or disabled. No new form fields were added. Consent to contact is not
marketing permission. Source skip sends no answer; missing/denied acquisition
permission intentionally stores unknown reasons, not click evidence.

### Reproduction and regression

Local browser checks used BK-app's full-form harness and its actual shipped
extension asset, with only local intake routing substituted. A local proxy
supplied the documented allowed storefront Origin to a test-environment CRM;
no requests went to a production API. Submitting synthetic `4155550134`,
`+1 415 555 0134`, and `(415) 555-0134` produced accepted inquiries with raw
phone preserved in all three, but only the plus-prefixed input populated
`phone` before this repair. The loss was in
`Api::V1::Leads::IntakesController#build_lead`: its plus-only regex rejected
national-format numbers; the Details view then omitted the Phone row entirely.
The extension sent all three raw values correctly.

Intake now accepts ten US digits, eleven digits starting with 1, and common
spaces/dashes/dots/parentheses, using US only as the parsing default when no
country is supplied (or it names the US). An explicit `+` international number
accepts 7-15 digits with a nonzero first digit. This formats a number; it does
not prove reachability or infer a visitor's residence. Other national-region
formats remain raw rather than
being guessed. Nonblank raw input is preserved exactly as received; blank or
whitespace-only input stores no raw phone. Both inquiry and client phone/raw
fields are encrypted. Details display and returning-conversion behavior are
owned by [Clients](../README.md#clients) and [Leads](../README.md#leads).
Tests replay the extension contact payload across formats,
follow both optional details/source saves, check encrypted conversion/display,
and exercise repeatable recovery.

### Existing-data recovery (after deploy)

Run once after deploying/migrating, or safely repeat:

```sh
RAILS_ENV=production bin/rails leads:backfill_phones
```

The task prints **only numeric counts** as JSON: `leads_updated`,
`clients_updated`, `people_updated`, `unparseable`. It never prints phone
numbers, names, emails or record IDs. It scans existing encrypted raw values
(including archived/converted inquiries), normalizes only blank inquiry phones,
and repairs the explicitly linked converted client's blank phone/raw copy.
A client's own raw copy takes precedence. Only people on the inquiry or its
converted client whose email equals the inquiry's nonblank primary email can
receive its number; companions and global email matches are never used. All
present phones are preserved, raw values are never replaced, and repeating the
task makes no further writes. `unparseable` counts still-unparseable blank
inquiry phones on each run; client updates include preserving raw-only fallback
when parsing fails. Locked, encryption-aware column writes deliberately bypass
converted inquiries' read-only validation without generating notifications or
sales activity. Each repaired inquiry, client, or person's owner refreshes its
existing search projection so recovered phone tails are searchable, without
changing activity timestamps. No production execution is part of this change.

To apply the `submission_page.landing_url` source fallback to inquiries saved
before it existed, run once after deploying, or safely repeat:

```sh
RAILS_ENV=production bin/rails leads:backfill_attribution
```

It prints only numeric counts as JSON: `leads_updated`, `conversions_queued`.
It touches only permission-allowed inquiries whose `last_touch` was
`unavailable` and whose landing URL carries utm/ad/click parameters. It changes
`source` only from `website_form`, fills a blank `campaign_name`, adds missing
attribution keys without overwriting present ones, and refreshes search without
activity. Each updated reportable inquiry queues `AdConversions::LeadJob`, so
platform event windows still apply. Repeating it makes no further writes.

## Details follow-up (optional step two)

Posted after a successful send, with the same `submission_id`:

```bash
curl -X POST https://perfectcrm.sherpaholidays.com/api/v1/leads/intake/details \
  -H 'Content-Type: application/json' \
  -H 'Origin: https://www.sherpaholidays.com' \
  -H 'X-Sherpa-Site-Key: sh_site_...' \
  -d '{
    "schema": "sherpa.inquiry.details.v1",
    "submission_id": "6f4b2f3c-0d7f-4a19-9d7e-4d0b2b0f7d8a",
    "trip": { "month": 4, "year": 2027, "timing_unknown": false, "budget_band": "4000_7000" },
    "party": { "size": 2 }
  }'
# 200 { "reference": "SH-4K7Q" }
```

Unknown id: `404`. Older than 24 hours: `410`. Converted lead: `422` with
`error: "converted"`; archived lead: `422` with `error: "archived"`. Details
have their own IP rate limit (10 per IP per 10 minutes) and a sender limit of
10 per inquiry email per hour (per inquiry when it has no email), both `429`
with `Retry-After`. Only provided fields
change; each change appends a "Details added by the visitor" note. Repeating
answers already stored makes no new note or notification. No email is sent;
the lead page shows the answers.

Month accepts integers 1-12, year 2020-2100, and party size 1-20.
Budget bands are defined by `Lead::BUDGET_BANDS`. These fields accept `null`
to clear them; `timing_unknown` accepts only `true` or `false`. Details takes
qualification fields only and has no attribution channel of its own: only a
details `acquisition` snapshot, under the permission and ordering rules above,
refreshes the projection, and a rejected details post (`400`) leaves the
initial intake's attribution unchanged.

Both intake and details also accept three optional qualification dropdowns
(`Leads.extract_inquiry_dropdowns`), each sent as a code:
`trip.timing_window` (`within_3_months`, `3_to_6_months`, `6_to_12_months`,
`12_plus_months`, `not_sure`); `party.size_band` (`1`, `2`, `3_4`, `5_8`,
`9_plus`, `not_sure`); and `trip.intent` (`cultural_tour`, `trek`,
`mixed_tour_walks`, `helicopter_lodge`, `expedition_climb`, `multi_country`,
`not_sure`). Only the codes are stored, in `metadata["trip"]` and
`metadata["party"]`; the CRM owns the approved option wording
(`Leads::TIMING_WINDOWS`, `Leads::PARTY_SIZE_BANDS`, `Leads::TRIP_INTENTS`)
and ignores any display label a client sends. Bands `"1"`
and `"2"` set `Lead.party_size` to 1 or 2; range bands leave it `nil` unless
details also sends an explicit integer `party.size`. A timing window sets
`timing_unknown` (`true` only for `not_sure`) unless `trip.month`, `trip.year`,
or an explicit `trip.timing_unknown` is sent; with no answer it stays `nil`.
Intake never rejects an inquiry over them: an unknown code is dropped and the
lead is saved. Details stays strict: there, an unknown code is a `400` and
changes nothing. Invalid field
values return `400`; model validation failures return `422`. Setting unknown
timing does not clear stored dates; see [Leads](../README.md#leads) for display behavior.

## Itinerary designer

The website's free itinerary designer posts to the same intake endpoint with
`"placement": "itinerary_designer"` and a structured `itinerary` object. It
goes through every browser-mode rule above unchanged: site key and `Origin`,
rate limits, honeypot and timing scores, MX check, required contact fields,
consent, replays, and the 24-hour duplicate merge. Other placements ignore an
`itinerary` key exactly as before, so a `"landing"` post that carries the
plain-text itinerary in `message` keeps working.

```json
{
  "schema": "sherpa.inquiry.v2",
  "submission_id": "0b8e6a52-1c4d-4f5e-9a7b-3d2c1e0f9a8b",
  "placement": "itinerary_designer",
  "contact": { "name": "Anna Lindqvist", "email": "anna@example.com" },
  "message": "Itinerary: Kathmandu, Pokhara and Sarangkot, Dhampus, Ghandruk, back to Kathmandu.",
  "consent": { "contact": true, "contact_at": "2026-11-02T18:06:40Z", "text_version": "2026-11-designer-v1" },
  "page": { "url": "https://www.sherpaholidays.com/pages/design-your-trip" },
  "timing": { "started_at": "2026-11-02T18:02:58Z", "submitted_at": "2026-11-02T18:06:41Z" },
  "honeypot": "",
  "client": { "version": "itinerary-designer@1.0.0" },
  "itinerary": {
    "base_trip": { "handle": "pokhara-mountain-views-tour", "title": "Pokhara Mountain Views Tour" },
    "stops": [
      { "title": "Kathmandu", "day_from": 1, "code": "ktm1" },
      { "title": "Pokhara and Sarangkot", "day_from": 2, "day_to": 3, "code": "sara",
        "from_trip": { "handle": "pokhara-mountain-views-tour", "title": "Pokhara Mountain Views Tour" } }
    ],
    "interests": ["Mountain views, easy walking", "Temples and old cities"],
    "pace": "easy",
    "length_days": 7,
    "season": "fall",
    "group_size": 2,
    "email_list": false,
    "share_url": "https://www.sherpaholidays.com/pages/design-your-trip#p=easy&s=ktm1,sara&n=2&w=fall",
    "source": "instagram_bio"
  }
}
```

Fields (`Leads::Itinerary.parse`; every one is optional except `stops`):

| Field | Accepts |
|---|---|
| `base_trip` | `{ "handle", "title"? }`: the published trip the draft started from |
| `stops` | 1-30 objects in visit order: `title` (required), `day_from` 1-60 (required), `day_to` from `day_from` to 60 (defaults to `day_from`), `code` slug, `from_trip` `{ "handle", "title"? }` |
| `interests` | labels from `Everest up close`, `Temples and old cities`, `Mountain views, easy walking`, `Jungle safari in Chitwan`, `A real Himalayan trek`, `Birthplace of the Buddha`; duplicates dropped |
| `pace` | `easy`, `some_hiking`, `real_trek` |
| `length_days` | `7`, `14` or `21` (about one, two or three weeks) |
| `season` | `spring`, `fall`, `winter`, `not_sure` |
| `group_size` | integer 1-20 |
| `email_list` | `true` or `false`: the optional email-list box, unticked by default |
| `share_url` | the visitor's link back to their itinerary |
| `source` | slug up to 40 chars naming the designer entry point, such as `instagram_bio` |

Handles, codes and `source` are lowercase slugs (`a-z`, `0-9`, `-`, `_`).
Interests must match a label exactly. Titles (up to 120 chars for stops, 160
for trips) are taken from the site's published trips by the designer, but the
server does not check them against those trips; it only requires plain words:
letters, digits, spaces and plain punctuation, with no links, domain names,
email addresses, markup, currency symbols or currency codes. En and em dashes
are stored as a plain dash. `share_url` must be `https` on `www.sherpaholidays.com`
or `sherpaholidays.com`, with no credentials, port or query; the fragment
carries the visitor's choices, and the host is stored lowercased. `client.version`
(up to 64 chars) is stored with the itinerary along with a schema `version`.
Unknown keys are dropped, so passport, visa, insurance, date-of-birth or payment
data and prices are never stored. A field that breaks a rule answers
`400 { "error": "validation", "fields": { "itinerary.<field>": "invalid" } }`
(for example `itinerary.pace` or `itinerary.stops.title`) and stores nothing.
A designer post without `itinerary` is still saved as an ordinary inquiry.

The itinerary is stored in the lead's metadata. When `trip` is absent,
`base_trip` fills the lead's trip handle and title; `group_size` fills party
size, and `season: "not_sure"` sets unknown timing. Keep sending the
plain-text itinerary in `message` too: the instant call alert to info@ (and
the daily inquiry safety net that reads those alerts) shows `message`, not
the structured object.

Duplicate merge: a designer post merges into an earlier inquiry only when the
built trip is the same (base trip, stops and their days, interests, pace,
length, season and group size) on top of the usual email, message and trip
rules. A changed itinerary from the same email is its own inquiry.

Free-call window: the ready screen's "Request my call" posts to the details
endpoint with the same `submission_id` and the same 24-hour window, status and
rate rules:

```json
{
  "schema": "sherpa.inquiry.details.v1",
  "submission_id": "0b8e6a52-1c4d-4f5e-9a7b-3d2c1e0f9a8b",
  "call_request": { "window": "weekday_morning", "timezone": "America/New_York" }
}
```

`window` is `weekday_morning`, `weekday_evening` or `weekend`. It is required,
except on `trip_quiz` leads, where it is optional (a call as soon as possible);
any other placement without a window answers `400` with `call_request.window`.
`timezone` is an
optional IANA zone name. The details payload may also carry
`"contact": { "phone_raw": "+1 (415) 555-0134" }` (7-15 digits with an optional
leading `+`, up to 40 characters) when a visitor adds their phone on a
post-intake call sheet; it sets `phone_raw` and normalized `phone` only when the
lead has no phone yet. Bad values answer `400` with `call_request.window`,
`call_request.timezone`, `call_request` or `contact.phone_raw` in `fields`. A
new or changed call request is stored on the lead with the time it arrived and
adds a "Free call requested" line to the "Details added by the visitor" note;
repeating it changes nothing. Sam or Gyalgin email two call times by hand (no
booking tool) when a window is given, or call as soon as possible.

Itinerary email: when Settings → Automations → Itinerary email is on, a new
designer inquiry with an itinerary schedules a "Your Nepal itinerary" email to
the visitor one minute after intake, so a call request sent from the ready
screen usually lands first and the email confirms it. It is off by default;
eligibility, wording and delivery are owned by [README, Leads](../README.md#leads).

## Trip quiz

The website's "Find your perfect trip" questionnaire posts to the same intake
endpoint with `"placement": "trip_quiz"` and a structured `quiz` object. It goes
through the existing browser-mode site key and `Origin`, rate limits, honeypot
and timing scores, consent, replays, and 24-hour duplicate merge. Structured
quiz contact validation differs as described below; ordinary nonquiz inquiries
and legacy `trip_quiz` posts without a `quiz` object keep their existing rules. Other placements ignore a `quiz` key
as before, so a `"landing"` post that carries the plain-text quiz summary in
`message` keeps working.

```json
{
  "schema": "sherpa.inquiry.v2",
  "submission_id": "2c7b1e44-9a10-4c6f-8d2e-7b5f3a1c0e9d",
  "placement": "trip_quiz",
  "contact": { "name": "Anna Lindqvist", "email": "anna@example.com" },
  "trip": { "handle": "nepal-cultural-wildlife-tour", "title": "15-Day Nepal Cultural and Wildlife Tour" },
  "message": "Find your perfect trip: email match requested\nMatch: 15-Day Nepal Cultural and Wildlife Tour (nepal-cultural-wildlife-tour)",
  "consent": { "contact": true, "contact_at": "2026-11-02T18:06:40Z", "text_version": "2026-09-consent-v2" },
  "page": { "url": "https://www.sherpaholidays.com/pages/find-your-perfect-trip" },
  "timing": { "started_at": "2026-11-02T18:02:58Z", "submitted_at": "2026-11-02T18:06:41Z" },
  "honeypot": "",
  "client": { "version": "trip-quiz-1" },
  "quiz": {
    "interests": ["temples", "jungle-safari", "lumbini"],
    "pace": "easy",
    "length": "under-14",
    "season": "spring",
    "group_size": 4,
    "match": {
      "handle": "nepal-cultural-wildlife-tour",
      "title": "15-Day Nepal Cultural and Wildlife Tour"
    },
    "alternates": [
      {
        "handle": "nepal-luxury-tour-kathmandu-chitwan-pokhara",
        "title": "13-Day Nepal Premium Tour: Kathmandu, Chitwan & Pokhara"
      },
      {
        "handle": "nepal-highlights-premium-tour",
        "title": "9-Day Nepal Highlights Premium Tour"
      }
    ],
    "intent": "email",
    "share_url": "https://www.sherpaholidays.com/pages/find-your-perfect-trip#k=temples,jungle-safari,lumbini&p=easy&l=under-14&s=spring&n=4",
    "email_list": false,
    "source": "website"
  }
}
```

Fields (`Leads::TripQuiz.parse`; structured quiz intake requires `match` and
all five answers: `interests`, `pace`, `length`, `season`, `group_size`; other
fields remain optional):

| Field | Accepts |
|---|---|
| `match` | `{ "handle", "title" }`: the best-matching published trip |
| `alternates` | 0-2 objects of `{ "handle", "title" }`: the closest other published trips |
| `interests` | 1-3 codes with no repeats from `everest`, `temples`, `mountain-views`, `jungle-safari`, `himalayan-trek`, `lumbini`, `peak`, `rafting`, `beyond`, `remote` |
| `pace` | `easy`, `moderate`, `challenging`, `strenuous` |
| `length` | `under-14`, `14-20`, `21-plus`, `not_sure` |
| `season` | `spring`, `summer`, `fall`, `winter`, `not_sure` |
| `group_size` | integer 1-20 |
| `intent` | `email` or `call` |
| `share_url` | an `https` URL on `www.sherpaholidays.com` or `sherpaholidays.com` only |
| `email_list` | `true` or `false`: the optional trip-notes box, unticked by default |
| `source` | slug matching `\A[a-z0-9][a-z0-9_-]{0,39}\z` |

A handle matches `\A[a-z0-9][a-z0-9-]{0,99}\z`. A title is at most 200
characters, with the same filters as itinerary titles: no links, domain names,
email addresses, markup or currency, and en/em dashes normalized to `-`.
Unknown keys are dropped. A field that breaks a rule answers
`400 { "error": "validation", "fields": { "quiz.<field>": "invalid" } }` and
stores nothing. A `trip_quiz` post without `quiz` is still accepted as an
ordinary inquiry.

The parsed object is stored under `metadata["quiz"]`. When `trip` is absent,
`match` fills the lead's trip handle and title; `group_size` fills `party_size`,
and `season: "not_sure"` sets `timing_unknown`. Call requests from the quiz post
`call_request` (with `timezone` and no `window`, plus `contact.phone_raw` when
requested from the thank-you call sheet) to the details endpoint above.

### Contact gate and acceptance receipt

Before revealing a match, the storefront submits all five answers and at least
one contact: `contact.email` or `contact.phone_raw` (both are allowed).
`contact.name` is optional; no name is invented. Nameless quiz records display
the email or formatted phone wherever the CRM labels the lead (leads list,
record header, Today call queue, pipeline, calls, tasks); converting one to a
client still needs a real name entered first.
Every supplied nonblank contact must validate, even if the other is valid:
remove or correct an invalid optional field. Missing both returns
`400 {"error":"validation","fields":{"contact":"required"}}`; invalid
fields return the same shape with `contact.email` or `contact.phone_raw` mapped
to `invalid`.

Email trims/lowercases and requires format plus a receivable domain, not proof
that a mailbox exists. Quiz-only DNS checks use MX, reject explicit null MX
(including mixed null/non-null records), and support A or AAAA fallback only
when MX is absent. NXDOMAIN/no mail records reject. Up to three DNS queries each
have a one-second overall timeout, with no application retries. Timeout,
SERVFAIL, refusal or network unavailability returns HTTP 503 with
`Retry-After: 30` and
`{"error":"contact_validation_unavailable","fields":{"contact.email":"temporary"}}`,
but only when that is the sole blocker: any definite field error (for example
an invalid `contact.phone_raw` or missing `consent.contact`) returns the 400
field map instead. It never fails open, sends a verification message, probes SMTP or uses an
external verification service. Both ordinary intake and the quiz use dnsruby
(`Leads::MailDomain`), because stdlib `Resolv` returns the same empty answer for
NXDOMAIN, SERVFAIL and refusal and cannot separate a domain that cannot receive
mail from an unavailable check; ordinary intake treats `:temporary` as
acceptable and saves the lead, whereas the quiz returns 503 with retry.

Quiz phones use Phonelib's maintained libphonenumber metadata, not the ordinary
intake's formatting-only helper. US national input defaults to US; an explicit
`+` supports international input, and optional ISO `contact.country` supports
other national formats. Spaces, parentheses, periods and hyphens are allowed;
letters/extensions are not. Valid numbers store canonical E.164 in encrypted
`phone`, retaining the original input in encrypted `phone_raw`. Parsing is not
proof of reachability. Examples: `(415) 555-0134` becomes `+14155550134`;
`+44 20 7946 0958` becomes `+442079460958`.

`consent.contact: true` and the actual usage-line time/version remain required.
This is permission to send the match and follow up about the trip, never
marketing/five-note permission or a requested call. The gate leaves
`quiz.email_list` false/absent and omits `quiz.intent` for phone-only reveal;
`intent: "call"` must not be used as a substitute. Only the separate explicit
call action uses the existing details `call_request`. This app does not
subscribe anyone from the quiz metadata.

A structured quiz's 200/202 receipt is the existing id/reference/time/
conversion receipt plus one `accepted` flag. It does not echo the contact or
quiz answers:

```json
{"id":123,"reference":"SH-4K7Q","received_at":"2026-11-06T18:06:41Z","conversion":true,"accepted":true}
```

The receipt proves persistence, not delivery. Unlock only on 200/202 with
`accepted:true` and id/reference/received_at. A bot-archived lead returns
`accepted:false`; generic 2xx/empty responses and validation/storage errors
never mean completion. The browser should use a 15-second timeout, no
automatic retries, and no optimistic reveal. After timeout/network failure the
outcome is unknown: an explicit retry resends the identical body with the same
submission_id and gets the original lead's receipt. Changed contact, name,
message or answers need a new submission_id; the server does not detect or
reject a same-id replay whose body changed, it returns the receipt of the lead
already stored for that id. Existing nonquiz replay behavior is unchanged.

Duplicate merge: a quiz post merges into an earlier inquiry only when
`Leads::TripQuiz.signature` (the match handle plus answers) and message match,
so changed answers make a new inquiry under existing conventions. Email remains
the only duplicate identity: a quiz with a phone that conflicts with the
earlier lead's nonblank phone does not merge and becomes its own inquiry. A
merge fills the earlier lead's blank name or phone from the new submission,
so no accepted contact is dropped. Phone-only quiz posts never merge: each new
submission_id creates its own lead. Replays and duplicates create no new
visitor notification.

The details endpoint does not accept email updates. A later 'Email me my match'
from a phone-only lead uses the existing email intake with a new submission_id
and may create its own inquiry; do not claim this links identities or adds an
email to the original phone-only record.

Ad reporting: `trip_quiz` leads are excluded in `AdConversions.excluded?`,
keeping the questionnaire separate from ad conversion reporting.

Trip quiz email: when Settings → Automations → Trip quiz email is on, a new
`trip_quiz` inquiry with `quiz` and valid email schedules a "Your trip match" email one minute
after intake in place of the general automatic first reply, which runs only
when that email is skipped. It ships off by default; while it is off, the first
reply is scheduled as for any website inquiry with email. An email quiz
visitor gets at most one automatic email, never a guaranteed one: the match
email and the first reply each keep their own guards, and the first reply's
template greets by first name, so it skips a nameless visitor ("missing
placeholder") while the trip quiz email is off; see
[README, Leads](../README.md#leads). Live "Your trip match" delivery needs the
switch above turned on with the sender ready; merging this intake support does
not turn it on. Phone-only quiz intake queues the usual internal `email_copy`
alert to info@sherpaholidays.com ("Call now" with a `tel:` link) and the
`lead.created` event, but no visitor match email or first reply, and sends the
visitor no email, SMS or call. Merely supplying a phone does not create a
requested-call record.

## Source database contract (v1)

Three independent facts are retained: what the person says first introduced
SherpaHolidays, the first eligible website touch actually observed, and the
latest inquiry visit. None overwrites either of the others. Existing `source`
and `campaign_name` remain compatibility groups, not self-reported testimony;
`last_touch_at` remains sales contact time, not a website visit. Legacy source
is not backfilled as an answer or a proven first touch.

### Exact optional question and stable answers

After the inquiry is saved: **How did you first hear about SherpaHolidays? (Optional)**
No source is preselected. Operators use the same codes, and can record the
answer immediately at the start of a call. Short detail is optional (240 chars).

| Visible answer | Code | Optional detail |
|---|---|---|
| A friend or family member | `personal_referral` | Who mentioned us? First name is enough. |
| Google or another search engine | `search` | Search engine; ad versus ordinary result only if remembered on the call. |
| Facebook | `facebook` | Paid/organic unknown unless separately supported. |
| Instagram | `instagram` | Paid/organic unknown unless separately supported. |
| YouTube | `youtube` | Video name/link on the call. |
| TikTok | `tiktok` | Account/video. |
| Pinterest | `pinterest` | Pin/article. |
| A travel show or event | `event` | Event name. |
| A travel advisor or another business | `advisor_partner` | Business/advisor name, optional code. |
| Google Maps or Tripadvisor | `maps_reviews` | Which one, if remembered. |
| An email from SherpaHolidays | `email_marketing` | No implied newsletter permission. |
| I already knew Sam, Gyalgin or SherpaHolidays | `existing_relationship` | Relationship or past trip, clarified on the call. |
| Somewhere else | `other` | Short explanation, including an AI assistant or article. |
| I don't remember | `unsure` | No forced follow-up. |

Internal answer states: `not_asked` (Not asked yet), `answered`, `unsure`, and
`declined` (Declined to answer). A source code of `unsure` uses state `unsure`;
other codes use `answered`. `not_asked` and `declined` have no code or detail.
The source answer is optional and never inferred from a click. `source_confirmed_at`
marks operator confirmation; original website answers stay in append-only
`ActivityEvent` history with `question_version=how-heard-v1`, answer/detail,
server recording time/actor, collection method, prior answer, correction reason
and optional evidence reference. A correction needs a reason. A form answer
cannot replace a later operator-confirmed answer.

Leads, clients and people have typed `reported_source_code`,
`reported_source_detail`, `source_answer_state`, `source_confirmed_at`,
`capture_channel`, `is_test`, `origin_lead_id`, and optional
`referred_by_client_id` / `referred_by_person_id`. Channel values:
`website_form`, `phone`, `email`, `social_dm`, `trade_show`, `in_person`, `other`.
Missing legacy channels remain null. Leads may explicitly link `existing_client_id`;
people copied at conversion link `origin_person_id`. New clients inherit the
inquiry's answer/referrals; returning inquiries do not replace a client's
lifetime origin. Companions retain their own answers, never the booker's.
Emails are match clues requiring operator review, not global identity proof.
Personal referrals cannot self-link or cycle, do not create marketable contacts,
and do not authorize contact with the referrer. Advisor codes remain separate;
commissions remain in PerfectBook. Tests are explicit, not inferred from source,
and excluded from inquiry reporting and ad exports.

### Additive browser payloads

Existing schemas, callers and success bodies remain unchanged. Intake and
post-send details accept an optional `acquisition` object. Details additionally
accept `source_answer`; it updates the existing submission within the same
24-hour window, locks, CORS/auth and rate limits. No second lead, conversion,
or ad outcome is created. Identical answers are no-ops. Converted and archived
inquiries stay protected. The authenticated CRM confirmation has no public
24-hour limit.

Each optional `first_touch`, `last_touch`, and `last_non_direct_touch` snapshot
may be omitted or JSON `null` when unobserved. The storefront sends `null` for
the non-direct snapshot on a visitor's first direct visit. Both forms mean
absent evidence: intake still saves the inquiry and schedules its eligible
First reply, while details preserve previously observed snapshots. Missing
evidence never implies a direct visit; non-null snapshots must be objects and
retain their existing permission and validation rules.

```json
{
  "acquisition": {
    "permission": {
      "state": "allowed", "measurement": true, "sharing": true,
      "opted_out": false, "observed_at": "2026-10-04T18:00:00Z"
    },
    "first_touch": {
      "observed_at": "2026-10-04T18:00:00Z", "utm_source": "instagram",
      "utm_medium": "social", "landing_url": "https://www.sherpaholidays.com/",
      "referrer": "https://www.instagram.com/"
    },
    "last_touch": {
      "observed_at": "2026-10-04T20:00:00Z", "utm_source": "google",
      "utm_medium": "cpc", "utm_campaign": "nepal", "campaign_id": "52666579688338",
      "gclid": "example-click", "landing_url": "https://www.sherpaholidays.com/pages/contact"
    },
    "last_non_direct_touch": {
      "observed_at": "2026-10-04T20:00:00Z", "utm_source": "google",
      "utm_medium": "cpc", "campaign_id": "52666579688338", "gclid": "example-click"
    },
    "submission_page": { "url": "https://www.sherpaholidays.com/pages/contact" }
  },
  "source_answer": {
    "code": "personal_referral", "detail": "A friend, Alex",
    "question_version": "how-heard-v1"
  }
}
```

Each touch is a complete snapshot, never merged click-by-click. Allowed keys:
`observed_at`, `utm_source`, `utm_medium`, `utm_campaign`, `utm_content`,
`utm_term`, `campaign_id`, `ad_id`, `adset_id`, `gclid`, `gbraid`, `wbraid`,
`fbclid`, `landing_url`, `referrer`, `unknown_reason`. IDs/campaign strings max 200 chars.
`campaign_id`, `adset_id`, and `ad_id` must be digit-only strings; a JSON number
or any other non-string ID is stored blank, never coerced. UTM values may not
contain an unresolved `{{` or `}}` macro. Both rules also cover `landing_url`
queries (URL-encoded too) and the legacy `attribution` object. Those IDs and
macros are stored blank and never reject the inquiry; other non-string touch
values still return `400`. URLs store host/path (path max 512), only allowlisted campaign queries,
no fragments, credentials, arbitrary queries or referrer paths. Click IDs are
separate columns of the snapshot, never retained inside URLs. Timestamps must
be ISO 8601, no older than ten years and no more than five minutes in the future. The CRM records
classifier version `crm-source-v1` and permission recording time itself.
Normalized `source` is server-derived. Classifier v1 values are `google_ads`,
`meta_ads`, `trade_show`, `google`, `facebook`, `instagram`, `youtube`, `tiktok`,
`pinterest`, `search`, `email`, `referral`, `direct`, `unknown`. These observed
codes are independent of the self-reported list. `fbclid` alone does not prove paid Meta.
Paid source/campaign must come from the same snapshot. `first_touch` is immutable
on details updates while retained. Each latest-touch snapshot replaces an
eligible stored snapshot only when its observation time is strictly newer;
omitted, ineligible or older snapshots preserve the stored visit unless
permission requires evidence to be scrubbed. Last touch
can reflect a genuine direct return. Internal navigation is not new acquisition.
No timestamp means unknown,
not direct. Missing reasons: `legacy_missing`, `not_asked`, `declined_permission`,
`no_detectable_referrer`, `unresolved_identity`, `unavailable`, `withdrawn`,
`consent_granted_late`. Do not backdate a click when permission is granted late.
Anonymous cross-device identity stitching and fingerprinting are not supported.

Permission states: `allowed`, `denied`, `unavailable`, `withdrawn`.
Touch persistence requires Shopify marketing processing permission and respects
sale/sharing opt-out and withdrawal; there is no analytics-cookie workaround.
Denied/unavailable/withdrawn or `opted_out: true` stores a missing reason instead
of marketing evidence. Withdrawal through details removes existing evidence.
Details rejects permission observations older than the stored observation with
`422` and `fields["acquisition.permission"] = "stale"`. Restoring permission,
enabling measurement/sharing or clearing opt-out requires observation times on
both permissions and a strictly newer incoming observation. Restrictive changes
can proceed without comparable observation times; server receipt time never
substitutes for observation time. An identical confirmed source answer is a
no-op and does not block a valid permission update; a changed confirmed answer
returns `422` with `fields["source_answer"] = "confirmed"`.
Server ad exports require explicit allowed state plus `measurement: true`,
`sharing: true`, no opt-out, and no test/spam exclusion. Legacy records with
no permission snapshot are withheld, not silently treated as consented.
Contact consent, optional source testimony, newsletter subscriptions and
measurement/sharing permission are distinct. No messages, source details,
referrer identities, passport/visa/insurance/DOB/medical/emergency data enter ad
exports or this source database. Hashing contact facts is not anonymization.

### Calls, booking references, time and money

Connected calls are explicit `ActivityEvent(kind=call)` entries on an inquiry,
not task completion. Outcomes: `attempted`, `connected`, `voicemail`, `no_answer`;
direction inbound/outbound, occurrence time, optional duration, operator and
source-answer event reference. A stable per-save UUID is unique per inquiry;
a double save counts once. Client call logging must identify one of
that client's explicit inquiries. For the call buttons and details form, see
[Source history and calls](../README.md#source-history-and-calls).
Copying a timeline on conversion retains the
original inquiry ID; count only inquiry-subject events for business call counts.

The shared booking reference is **`crm_inquiry_ref` = Lead.reference**, the
existing unique `SH-` plus four characters from `Lead.build_reference`, not the
submission UUID or PerfectBook contact ID. One primary inquiry per booking;
multiple bookings per inquiry. PerfectBook must validate the reference through
the trusted authenticated sibling integration, not trust a browser query alone.
For CRM binding review, the authenticated inquiry lookup, and the approved
temporary PerfectBook validation handoff, see
[Link review](source-reporting.md#link-review).

PerfectBook's additive booking API contract: `crm_inquiry_ref`,
`first_received_at`, `first_received_on`, `first_received_precision`
(`timestamp` / `date` / null), `receipts_minor`, `refunds_minor`,
`net_received_minor`, `traveler_count`, `cancelled_at`, and
`cash_events` containing `{id, kind: receipt|refund, occurred_at, occurred_on,
time_precision, amount_minor, currency}`. USD only in the agreed sibling
contract. Existing `total_minor`, `paid_minor`, `party_size`, `status`,
`currency`, and booking `source` (`manual`/`shopify`) retain their meaning.
Date-only money evidence must not be invented as an exact receipt timestamp.
Calendar months use `America/Los_Angeles`; timestamp wire values use ISO 8601
with offset/UTC. Money uses integer minor units and explicit currency; no FX
mixing or inferred recognized revenue. PerfectBook remains the money/traveler
system of record. Bookings/travelers are distinct IDs; group attribution is
labeled booker's source, not each companion's discovery. Repeat bookings do
not reacquire a person. Attribution and qualification definitions live in
[Monthly source reports and reviewed backfill](../README.md#monthly-source-reports-and-reviewed-backfill)
and [Weekly ads report](../README.md#weekly-ads-report).

### Retention and access

The [source retention policy](../README.md#source-history-and-calls) owns the
retention schedule and scope. At expiry, source-bearing conversion metadata and
returning-inquiry summaries are scrubbed while conversion events remain.
Whole-contact deletion and backup expiry require the separate privacy review.

Access stays within existing signed-in operator authentication. Public callers
can only add optional testimony to their accepted submission under existing
window/auth limits, never confirm identity, bind bookings, set tests, authorize
commissions or overwrite client origins. Source corrections/deletions must cover
metadata, copied history and referral pointers, with deliberate backup expiry.
Customer-facing privacy text stays minimal and replaceable pending policy review.

## Relay mode (n8n, Panda AI, any server)

Signed with the relay secret (its Settings → Automations sub-section is
hidden; `Setting#rotate_relay_secret!` returns a new secret once):

```
X-Sherpa-Signature: t=<unix seconds>,v1=<hex HMAC-SHA256(secret, t + "." + raw body)>
```

`|now - t| > 300` or a mismatch: `401`. The `Origin` check is skipped.
An optional `,kid=<name>` names the caller (e.g. `kid=panda-ai`) for the
timeline. Intake and details accept relay mode; the verdict endpoint
requires it (`401` for browser credentials).

Rotate the relay secret to obtain its full value, copy it immediately, and
update server callers and webhook verifiers together. Rotation invalidates
the previous secret immediately. Site-key rotation likewise requires updating
the storefront form; there is no overlap period for either credential.

```bash
T=$(date +%s)
BODY='{...}'
SIG=$(printf '%s.%s' "$T" "$BODY" | openssl dgst -sha256 -hmac "$RELAY_SECRET" | sed 's/.* //')
curl -X POST https://perfectcrm.sherpaholidays.com/api/v1/leads/intake \
  -H 'Content-Type: application/json' \
  -H "X-Sherpa-Signature: t=$T,v1=$SIG,kid=n8n" \
  -d "$BODY"
```

## Verdicts (Panda AI scoring)

```bash
T=$(date +%s)
BODY='{"fit_score":82,"fit_band":"strong","fit_reason":"Honeymoon, flexible dates","status":"chatting"}'
SIG=$(printf '%s.%s' "$T" "$BODY" | openssl dgst -sha256 -hmac "$RELAY_SECRET" | sed 's/.* //')
curl -X POST https://perfectcrm.sherpaholidays.com/api/v1/leads/123/verdict \
  -H 'Content-Type: application/json' \
  -H "X-Sherpa-Signature: t=$T,v1=$SIG,kid=panda-ai" \
  -d "$BODY"
# 200 { "reference": "SH-4K7Q", "status": "chatting", "fit_score": 82, "fit_band": "strong" }
```

`fit_score` 0–100, `fit_band` strong/possible/weak, `status` optional and
limited to `new`, `chatting`, `lost` - `quoted`, `nudged`, `won`, or a
converted or archived lead are `422`. Reopening a lost lead also returns `422` if its
email or PerfectBook identity belongs to another open lead. Every successful
call saves its changes and an `automation` timeline event naming the caller
in one transaction. Failed calls do not add events.

A verdict with `"status":"lost"` must include `lost_reason`, using the same
values as the captain's loss form: `no_reply`, `price`, `dates`, `chose_another`,
`not_a_fit`, or `other`. Missing or invalid reasons return `400`, with
`error: "validation"`, `fields.lost_reason: "required"` or `"invalid"`, and an
explanatory `message`. For example:

```json
{ "status": "lost", "lost_reason": "not_a_fit", "fit_score": 20 }
```

Optional `lost_note` supplies the loss note. When omitted or blank, it defaults
to `Set by automation <kid>` (or `Set by automation relay` without a `kid`).
Actual status changes use the same transition rules as manual changes: they
reset `stage_changed_at`, record a `stage_change` event with actor `automation`,
and clear the loss reason and note when reopening a lead. The transition and
caller-specific automation event share one locked transaction. Score-only
verdicts and repeated statuses leave stage timing unchanged.

## What happens after intake

- **Traveler greeting.** New intakes schedule the automatic first reply;
  eligibility, controls and delivery guarantees are owned by
  [README, Leads](../README.md#leads).
- **Itinerary email.** Itinerary designer inquiries also schedule the
  "Your Nepal itinerary" email one minute in, only while its Settings switch
  is on; see [Itinerary designer](#itinerary-designer).
- **Trip quiz email.** Trip quiz inquiries schedule the "Your trip match"
  email one minute in, only while its Settings switch is on, in place of the
  automatic first reply, which runs only when that email is skipped; see
  [Trip quiz](#trip-quiz).
- **Email copy.** A background job mails the inquiry to
  `info@sherpaholidays.com`, Reply-To the visitor, From the app's `MAIL_FROM`
  (default `info@sherpaholidays.com`). Suspected spam starts
  the subject with `Check, then call:` (`Check, then reply:` without a phone). Attribution metadata is omitted, and the
  displayed page URL strips `gclid`, `gbraid`, `wbraid`, and `utm_*` query
  parameters. A mail failure never touches the lead. If a website-form copy or
  fallback email arrives in the mailbox without a saved intake lead, the daily
  inquiry safety net turns that website-form copy (and never ordinary inbound
  email) into a New lead; see [README, Mail](../README.md#mail).
- **Webhooks.** `lead.created` and `lead.details_added` are POSTed as
  `{ "event", "lead": { public fields plus attribution } }` to the single URL in
  Settings, signed with the relay secret in the same `X-Sherpa-Signature`
  format, retried on failure, and logged. `LeadWebhookJob#webhook_payload`
  defines the payload fields; each attempt reads the current lead and current
  subscription settings. An empty URL disables delivery, completing pending
  webhook notifications without sending; enabling it later does not replay
  those completed notifications. Endpoint configuration follows
  [Outbound service origins](../README.md#outbound-service-origins).
- **Spam.** Filled honeypots, fast submits, and the softer signs (links,
  adverts, repeated or random-letter text, throwaway domains,
  name-equals-email, absent or stale form timing, scripted senders) are
  scored, tagged `suspected_spam`, and counted - never rejected. Honeypot and
  fast-submit catches, and any two softer signs together, go straight to
  Archived as spam without an email copy or webhook.

Notification intent is saved in `lead_notifications` in the same transaction
as the inquiry or details update. Intake and details replays re-check pending
rows. The outbox makes failed notification jobs eligible for retry after five minutes.
In production, a recurring minute-by-minute drain enqueues eligible rows that do
not already have a job in flight (`last_enqueued_at` blank or at least 10
minutes old) in Solid Queue, recovering lost enqueues and expired delivery
claims. Rows that remain undelivered after 20 attempts or 24 hours are marked as
gave up (`gave_up_at`), stop retrying, and appear on the Settings → Automations
card.
Email copies and webhooks have at-least-once delivery: a crash after sending
but before recording completion can resend them. Automatic greetings retain
the separate delivery guarantees linked above. Each webhook attempt remains
in the delivery log.
Rate-limit admission uses a primary-database transaction shared across workers.
