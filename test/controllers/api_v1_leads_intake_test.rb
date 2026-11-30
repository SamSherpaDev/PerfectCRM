require "test_helper"
require_relative "../support/request_logs_test_helper"

# Public intake contract (docs/leads-intake.md, intake-spec.md section 2):
# every status code and mode, in validation order.
class ApiV1LeadsIntakeTest < ActionDispatch::IntegrationTest
  include RequestLogsTestHelper
  ORIGIN = "https://www.sherpaholidays.com"

  setup do
    @settings = Setting.current
    @settings.update!(lead_webhook_url: nil)
    @settings.rotate_site_key!
    @relay_secret = @settings.rotate_relay_secret!
    @site_key = @settings.site_key
  end

  # -- helpers -----------------------------------------------------------

  def intake_body(overrides = {})
    {
      "schema" => "sherpa.inquiry.v2",
      "submission_id" => SecureRandom.uuid,
      "placement" => "landing",
      "contact" => { "name" => "Anna Lindqvist", "email" => "anna@example.com", "phone_raw" => "+1 415 555 0134" },
      "trip" => { "handle" => "private-nepal-tour", "title" => "Private Nepal tour" },
      "message" => "Two of us, first time in Nepal, thinking spring.",
      "consent" => { "contact" => true, "contact_at" => "2026-09-14T18:06:40Z", "text_version" => "2026-09-consent-v2" },
      "attribution" => { "utm_campaign" => "private-nepal-us-2027" },
      "page" => { "url" => "https://www.sherpaholidays.com/pages/private-nepal-tours" },
      "timing" => form_timing,
      "honeypot" => "",
      "client" => { "version" => "inquiry-form@1.0.0" }
    }.deep_merge(overrides)
  end

  class FakeResolver
    def initialize(answers = { "A" => [ Dnsruby::RR.create("example.com. 60 IN A 192.0.2.1") ] })
      @answers = answers
    end

    def query(_domain, type)
      value = @answers[type]
      raise value if value.is_a?(Exception)

      Struct.new(:answer).new(Array(value))
    end

    def close; end
  end

  def post_intake(body, headers: {}, dns: FakeResolver.new)
    Leads::MailDomain.stub(:resolver, dns) do
      post "/api/v1/leads/intake", params: body.is_a?(String) ? body : JSON.generate(body),
        headers: { "CONTENT_TYPE" => "application/json", "Origin" => ORIGIN, "X-Sherpa-Site-Key" => @site_key, "User-Agent" => BROWSER_AGENT }.merge(headers)
    end
  end

  def relay_headers(body, at: Time.current, kid: nil)
    timestamp = at.to_i
    digest = OpenSSL::HMAC.hexdigest("SHA256", @relay_secret, "#{timestamp}.#{body}")
    sig = "t=#{timestamp},v1=#{digest}"
    sig += ",kid=#{kid}" if kid
    { "X-Sherpa-Signature" => sig }
  end

  def with_memory_cache(&block)
    Rails.stub(:cache, ActiveSupport::Cache::MemoryStore.new, &block)
  end

  # -- CORS preflight ----------------------------------------------------

  test "preflight answers with the allowlist and a 24h cache" do
    options "/api/v1/leads/intake", headers: { "Origin" => ORIGIN }
    assert_response :no_content
    assert_equal ORIGIN, response.headers["Access-Control-Allow-Origin"]
    assert_equal "POST, OPTIONS", response.headers["Access-Control-Allow-Methods"]
    assert_includes response.headers["Access-Control-Allow-Headers"], "X-Sherpa-Site-Key"
    assert_equal "86400", response.headers["Access-Control-Max-Age"]
  end

  test "preflight from elsewhere carries no CORS headers" do
    options "/api/v1/leads/intake", headers: { "Origin" => "https://evil.example" }
    assert_response :no_content
    assert_nil response.headers["Access-Control-Allow-Origin"]
  end

  test "details preflight answers too" do
    options "/api/v1/leads/intake/details", headers: { "Origin" => "https://sherpaholidays.com" }
    assert_response :no_content
    assert_equal "https://sherpaholidays.com", response.headers["Access-Control-Allow-Origin"]
  end

  # -- happy path ----------------------------------------------------------

  test "intake request logs retain operational status without identity or nested free text" do
    logs = capture_request_logs do
      post_intake intake_body("contact" => { "name" => "PrivateSyntheticName", "email" => "private@example.com" },
        "message" => "PrivateSyntheticMessage", "attribution" => { "utm_campaign" => "PrivateSyntheticCampaign" })
      assert_response :accepted
    end
    assert_includes logs, "Started POST"
    assert_includes logs, "Completed 202"
    assert_includes logs, "[FILTERED]"
    %w[PrivateSyntheticName private@example.com PrivateSyntheticMessage PrivateSyntheticCampaign].each do |value|
      assert_not_includes logs, value
    end
    assert_equal "PrivateSyntheticMessage", Lead.last.message
  end

  test "valid browser request creates one lead and answers 202" do
    assert_enqueued_jobs 3, only: LeadNotificationJob do
      post_intake intake_body
    end
    assert_response :accepted
    json = response.parsed_body
    assert json["reference"].match?(/\ASH-[A-Z2-9]{4}\z/)
    assert_equal true, json["conversion"]
    assert_equal 1, Lead.where("external_ref LIKE 'website_form:%'").count

    lead = Lead.last
    assert_equal json["id"], lead.id
    assert_equal json["reference"], lead.reference
    assert_equal "Anna Lindqvist", lead.name
    assert_equal "anna@example.com", lead.email
    assert_equal "+14155550134", lead.phone
    assert_equal "+1 415 555 0134", lead.phone_raw
    assert_equal "private-nepal-tour", lead.trip_handle
    assert_equal "Private Nepal tour", lead.trip_title
    assert_equal "private-nepal-us-2027", lead.campaign_name
    assert_equal "landing", lead.placement
    assert_equal "website_form", lead.source
    assert_equal "new", lead.status
    assert_equal 0, lead.spam_score
    assert lead.received_at.present?
    assert_equal "2026-09-consent-v2", lead.consent_text_version
    assert_equal "https://www.sherpaholidays.com/pages/private-nepal-tours",
      lead.metadata["page"]["url"]
    assert_equal "inquiry-form@1.0.0", lead.metadata["client"]["version"]
    assert lead.metadata["ip_hash"].present?
  end

  test "direct website inquiry without a non-direct visit gets one first reply two minutes later" do
    Setting.current.update!(auto_first_reply_enabled_at: 1.hour.ago, sender_name: "Sam", email_signature: "Sam")
    Template.create!(name: "First reply", purpose: :first_reply, body: "Hi {{first_name}}, let's arrange a call.", channel: "email")
    travel_to Time.current.change(usec: 0) do
      # The live storefront emits null when this visitor has no sh_non_direct
      # cookie. Direct visits still carry their observed first and last touch.
      touch = { "observed_at" => Time.current.iso8601, "landing_url" => "https://www.sherpaholidays.com/pages/contact" }
      body = intake_body("contact" => { "email" => "synthetic@gmail.com" }, "acquisition" => {
        "permission" => { "state" => "allowed", "measurement" => true, "sharing" => true, "opted_out" => false,
          "observed_at" => Time.current.iso8601 },
        "first_touch" => touch, "last_touch" => touch, "last_non_direct_touch" => nil
      })
      post_intake body
      assert_response :accepted
      lead = Lead.last
      assert_equal "new", lead.status
      assert_equal "direct", lead.metadata.dig("acquisition", "last_touch", "source")
      assert_nil lead.metadata.dig("acquisition", "last_non_direct_touch")
      notification = lead.lead_notifications.find_by!(event: "auto_first_reply")
      assert_equal 2.minutes.from_now, notification.available_at
      assert_enqueued_with(job: LeadNotificationJob, args: [ notification.id ], at: 2.minutes.from_now)
      assert_no_difference("Message.outbound.count") { LeadNotificationJob.perform_now(notification.id) }
      travel 2.minutes
      assert_difference("Message.outbound.count", 1) { LeadNotificationJob.perform_now(notification.id) }
      assert_no_difference([ "Message.outbound.count", "LeadNotification.count" ]) do
        post_intake body
        LeadNotificationJob.perform_now(notification.id)
      end
      assert_response :ok
    end
  end

  # Same contact payload the BK-app inquiry extension sends after a visitor
  # fills the full form. Only the spelling of the optional phone changes.
  {
    "ten digits" => "4155550134",
    "eleven digits" => "14155550134",
    "spaces" => "415 555 0134",
    "dashes" => "415-555-0134",
    "dots" => "415.555.0134",
    "parentheses" => "(415) 555-0134",
    "plus US" => "+1 415 555 0134",
    "international" => "+44 20 7946 0958"
  }.each do |format, raw|
    test "visitor phone survives intake and conversion: #{format}" do
      post_intake intake_body("contact" => { "phone_raw" => raw })
      assert_response :accepted
      lead = Lead.find(response.parsed_body.fetch("id"))
      expected = format == "international" ? "+442079460958" : "+14155550134"
      expected_display = format == "international" ? "+442079460958" : "415-555-0134"
      assert_equal expected, lead.phone
      assert_equal raw, lead.phone_raw
      assert_equal expected_display, lead.display_phone
      assert_nil lead.country # A parsing default is not evidence of residence.
      client = lead.convert_to_client!
      assert_equal expected, client.phone
      assert_equal raw, client.phone_raw
      assert_equal expected_display, client.display_phone
      assert_not_includes client.attributes_before_type_cast["phone_raw"], raw
    end
  end

  test "unparseable visitor phone is retained through conversion" do
    raw = "  ask for Alex at reception  "
    post_intake intake_body("contact" => { "phone_raw" => raw })
    assert_response :accepted
    lead = Lead.find(response.parsed_body.fetch("id"))
    assert_nil lead.phone
    assert_equal raw, lead.phone_raw
    assert_equal raw, lead.display_phone
    client = lead.convert_to_client!
    assert_nil client.phone
    assert_equal raw, client.display_phone
  end

  test "full form intake and both optional followups retain every collected answer" do
    observed = 1.hour.ago.iso8601
    touch = { "observed_at" => observed, "utm_source" => "google", "utm_medium" => "cpc", "utm_campaign" => "synthetic-nepal", "gclid" => "synthetic-click" }
    acquisition = {
      "permission" => { "state" => "allowed", "measurement" => true, "sharing" => true, "observed_at" => observed },
      "first_touch" => touch, "last_touch" => touch, "last_non_direct_touch" => touch,
      "submission_page" => { "url" => "https://www.sherpaholidays.com/pages/contact" }
    }
    body = intake_body("contact" => { "phone_raw" => "415-555-0134" }, "acquisition" => acquisition,
      "page" => { "template" => "page.contact", "locale" => "en-US" })
    post_intake body
    assert_response :accepted
    lead = Lead.find(response.parsed_body.fetch("id"))
    assert_equal body.dig("contact", "name"), lead.name
    assert_equal body.dig("contact", "email"), lead.email
    assert_equal "+14155550134", lead.phone
    assert_equal body.dig("trip", "handle"), lead.trip_handle
    assert_equal body.dig("trip", "title"), lead.trip_title
    assert_equal body["message"], lead.message
    assert_equal Time.iso8601(body.dig("consent", "contact_at")), lead.consent_contact_at
    assert_equal body.dig("consent", "text_version"), lead.consent_text_version
    assert_equal "page.contact", lead.metadata.dig("page", "template")
    assert_equal "en-US", lead.metadata.dig("page", "locale")
    %w[first_touch last_touch last_non_direct_touch].each do |key|
      assert_equal "synthetic-click", lead.metadata.dig("acquisition", key, "gclid")
      assert_equal "synthetic-nepal", lead.metadata.dig("acquisition", key, "utm_campaign")
      assert_equal Time.iso8601(observed), Time.iso8601(lead.metadata.dig("acquisition", key, "observed_at"))
    end
    assert_equal true, lead.metadata.dig("acquisition", "permission", "measurement")
    assert_equal "https://www.sherpaholidays.com/pages/contact", lead.metadata.dig("acquisition", "submission_page", "landing_url")
    headers = { "CONTENT_TYPE" => "application/json", "Origin" => ORIGIN, "X-Sherpa-Site-Key" => @site_key, "User-Agent" => BROWSER_AGENT }
    post "/api/v1/leads/intake/details", headers: headers, params: JSON.generate({
      schema: "sherpa.inquiry.details.v1", submission_id: body["submission_id"],
      trip: { month: 4, year: 2027, timing_unknown: false, budget_band: "4000_7000" }, party: { size: 3 }
    })
    assert_response :ok
    post "/api/v1/leads/intake/details", headers: headers, params: JSON.generate({
      schema: "sherpa.inquiry.details.v1", submission_id: body["submission_id"], acquisition: acquisition,
      source_answer: { code: "personal_referral", detail: "Synthetic friend", question_version: "how-heard-v1" }
    })
    assert_response :ok
    lead.reload
    assert_equal [ 4, 2027, false, 3, "4000_7000" ], [ lead.travel_month, lead.travel_year, lead.timing_unknown, lead.party_size, lead.budget_band ]
    assert_equal "personal_referral", lead.reported_source_code
    assert_equal "Synthetic friend", lead.reported_source_detail
    assert_equal "answered", lead.source_answer_state
  end

  test "compact form payload does not invent uncollected contact or trip details" do
    body = intake_body("placement" => "trip_page", "contact" => { "phone_raw" => "" })
    post_intake body
    assert_response :accepted
    lead = Lead.find(response.parsed_body.fetch("id"))
    assert_nil lead.phone
    assert_nil lead.country
    assert_nil lead.party_size
    assert_nil lead.travel_month
    assert_nil lead.travel_year
    assert_nil lead.budget_band
    assert_equal "trip_page", lead.placement
    post "/api/v1/leads/intake/details", params: JSON.generate({ schema: "sherpa.inquiry.details.v1",
      submission_id: body["submission_id"], source_answer: { code: "search", question_version: "how-heard-v1" } }),
      headers: { "CONTENT_TYPE" => "application/json", "Origin" => ORIGIN, "X-Sherpa-Site-Key" => @site_key, "User-Agent" => BROWSER_AGENT }
    assert_response :ok
    assert_equal "search", lead.reload.reported_source_code
    assert_nil lead.party_size
  end

  test "country supplied by an API caller is retained without guessing a US phone" do
    post_intake intake_body("contact" => { "phone_raw" => "020 7946 0958", "country" => "GB" })
    assert_response :accepted
    assert_equal "GB", Lead.last.country
    assert_nil Lead.last.phone
    assert_equal "020 7946 0958", Lead.last.display_phone
  end

  test "a non-US ten-digit phone keeps its own spelling through display and conversion" do
    post_intake intake_body("contact" => { "phone_raw" => "9841234567", "country" => "Nepal" })
    assert_response :accepted
    lead = Lead.find(response.parsed_body.fetch("id"))
    assert_nil lead.phone
    assert_equal "9841234567", lead.display_phone
    assert_equal "9841234567", lead.convert_to_client!.display_phone
  end

  test "bare domain origin is accepted" do
    post_intake intake_body, headers: { "Origin" => "https://sherpaholidays.com" }
    assert_response :accepted
    assert_equal "https://sherpaholidays.com", response.headers["Access-Control-Allow-Origin"]
  end

  test "a valid referral code is stored with the lead" do
    post_intake intake_body("attribution" => { "referral_code" => "KQ7X2D" })
    assert_response :accepted
    assert_equal "KQ7X2D", Lead.last.referral_code
    assert_equal "KQ7X2D", Lead.last.metadata["attribution"]["referral_code"]
  end

  test "a missing referral code stores nothing" do
    post_intake intake_body
    assert_response :accepted
    assert_nil Lead.last.referral_code
  end

  test "an invalid referral code is ignored, never rejected" do
    post_intake intake_body("attribution" => { "referral_code" => "REF-1" })
    assert_response :accepted
    assert_nil Lead.last.referral_code
  end

  test "a lowercase referral code is normalized" do
    post_intake intake_body("attribution" => { "referral_code" => "kq7x2d" })
    assert_response :accepted
    assert_equal "KQ7X2D", Lead.last.referral_code
  end

  # -- source derivation table ----------------------------------------------

  {
    "gclid present" => [ { "gclid" => "Cj0K" }, "google_ads" ],
    "gbraid present" => [ { "gbraid" => "x" }, "google_ads" ],
    "wbraid present" => [ { "wbraid" => "x" }, "google_ads" ],
    "google paid search" => [ { "utm_source" => "google", "utm_medium" => "cpc" }, "google_ads" ],
    "google paid alternate medium" => [ { "utm_source" => "Google", "utm_medium" => "paid" }, "google_ads" ],
    "google organic" => [ { "utm_source" => "google", "utm_medium" => "organic" }, "website_form" ],
    "facebook paid" => [ { "utm_source" => "facebook", "utm_medium" => "cpc" }, "meta_ads" ],
    "instagram paid" => [ { "utm_source" => "instagram", "utm_medium" => "ppc" }, "meta_ads" ],
    "meta paid" => [ { "utm_source" => "meta", "utm_medium" => "paid" }, "meta_ads" ],
    "fb paid macro" => [ { "utm_source" => "fb", "utm_medium" => "paid" }, "meta_ads" ],
    "ig paid macro" => [ { "utm_source" => "ig", "utm_medium" => "paid" }, "meta_ads" ],
    "facebook organic" => [ { "utm_source" => "facebook", "utm_medium" => "social" }, "website_form" ],
    "trade show booth" => [ { "utm_source" => "bay-area-travel-show", "utm_medium" => "event" }, "trade_show" ],
    "trade show medium any case" => [ { "utm_medium" => " Event " }, "trade_show" ],
    "no attribution" => [ {}, "website_form" ]
  }.each do |name, (attribution, expected)|
    test "source derivation: #{name} is #{expected}" do
      post_intake intake_body("attribution" => attribution)
      assert_response :accepted
      assert_equal expected, Lead.last.source
    end
  end

  test "business test inquiries never queue ad conversions" do
    body = intake_body("attribution" => { "gclid" => "Cj0K" })
    body["contact"]["email"] = Mail.mailbox_address
    assert_no_enqueued_jobs only: AdConversions::LeadJob do
      post_intake body
    end
    assert_response :accepted
    assert_empty AdConversions.record!(Lead.last)
  end

  test "a new permission-allowed lead queues its ad conversion job" do
    assert_enqueued_with(job: AdConversions::LeadJob) do
      post_intake intake_body("acquisition" => {
        "permission" => { "state" => "allowed", "measurement" => true, "sharing" => true },
        "last_touch" => { "observed_at" => Time.current.iso8601, "gclid" => "Cj0K" }
      })
    end
    assert_response :accepted
    assert_equal "website_form", Lead.last.capture_channel
    assert_equal "google_ads", Lead.last.source
  end

  test "a permission-allowed Meta inquiry with unavailable last_touch falls back to submission_page landing_url and queues ad conversion" do
    landing_url = "https://www.sherpaholidays.com/pages/everest-base-camp-trek?utm_source=ig&utm_medium=paid&utm_campaign=sh_us_cold_cbo&campaign_id=52666579688338&adset_id=52666579688138&utm_content=Ad+B+At+your+pace+-+Round+2+Hook+A&ad_id=52670563689538"
    assert_enqueued_with(job: AdConversions::LeadJob) do
      post_intake intake_body(
        "attribution" => {},
        "acquisition" => {
          "permission" => { "state" => "allowed", "measurement" => true, "sharing" => true, "observed_at" => Time.current.iso8601 },
          "first_touch" => { "unknown_reason" => "unavailable" },
          "last_touch" => { "unknown_reason" => "unavailable" },
          "last_non_direct_touch" => nil,
          "submission_page" => { "url" => landing_url, "referrer" => "https://www.instagram.com/" }
        }
      )
    end
    assert_response :accepted
    lead = Lead.last
    assert_equal "meta_ads", lead.source
    assert_equal "sh_us_cold_cbo", lead.campaign_name
    assert_equal "52670563689538", lead.metadata.dig("attribution", "ad_id")
  end

  test "legacy intake remains accepted but missing advertising permission withholds exports" do
    assert_no_enqueued_jobs only: AdConversions::LeadJob do
      post_intake intake_body("attribution" => { "gclid" => "Cj0K" })
    end
    assert_response :accepted
    assert_equal "Cj0K", Lead.last.metadata.dig("attribution", "gclid")
    assert_equal "google_ads", Lead.last.source
  end

  test "denied fbclid landing is scrubbed and new snapshots are bounded" do
    post_intake intake_body("acquisition" => {
      "permission" => { "state" => "denied" },
      "first_touch" => { "fbclid" => "secret-click", "landing_url" => "https://www.sherpaholidays.com/?fbclid=secret-click" }
    }, "page" => { "url" => "https://www.sherpaholidays.com/?fbclid=secret-click&email=private%40example.com" },
      "attribution" => { "fbclid" => "secret-click", "landing_url" => "https://www.sherpaholidays.com/?fbclid=secret-click" })
    assert_response :accepted
    assert_nil Lead.last.metadata.dig("page", "url")
    assert_equal({ "unknown_reason" => "declined_permission" }, Lead.last.metadata.dig("acquisition", "first_touch"))
    assert_nil Lead.last.metadata.dig("attribution", "fbclid")
    assert_no_difference("Lead.count") do
      post_intake intake_body("acquisition" => { "permission" => { "state" => "anything" } })
    end
    assert_response :bad_request
  end

  # -- replay -----------------------------------------------------------------

  test "replay of the same submission id returns 200 with the original reference and conversion true" do
    body = intake_body
    post_intake body
    assert_response :accepted
    reference = response.parsed_body["reference"]
    assert_equal true, response.parsed_body["conversion"]

    assert_no_difference("Lead.count") do
      post_intake body
    end
    assert_response :ok
    assert_equal reference, response.parsed_body["reference"]
    assert_equal true, response.parsed_body["conversion"]
  end

  test "replay of an auto-archived submission returns 200 with conversion false" do
    honeypot_body = intake_body("honeypot" => "http://spam.example", "message" => "Autofilled by my browser")
    post_intake honeypot_body
    assert_response :accepted
    honeypot_ref = response.parsed_body["reference"]
    assert_equal false, response.parsed_body["conversion"]

    assert_no_difference("Lead.count") do
      post_intake honeypot_body
    end
    assert_response :ok
    assert_equal honeypot_ref, response.parsed_body["reference"]
    assert_equal false, response.parsed_body["conversion"]

    fast_body = intake_body(
      "contact" => { "name" => "Speed Bot", "email" => "speedbot@example.com" },
      "timing" => form_timing(1)
    )
    post_intake fast_body
    assert_response :accepted
    fast_ref = response.parsed_body["reference"]
    assert_equal false, response.parsed_body["conversion"]

    assert_no_difference("Lead.count") do
      post_intake fast_body
    end
    assert_response :ok
    assert_equal fast_ref, response.parsed_body["reference"]
    assert_equal false, response.parsed_body["conversion"]
  end

  # -- honeypot -----------------------------------------------------------------

  test "filled honeypot is saved to Archived as spam with its reason, no notifications, and a counted catch" do
    assert_difference("Lead.count", 1) do
      assert_difference("Leads.honeypot_catches_count", 1) do
        post_intake intake_body("honeypot" => "http://spam.example", "message" => "Autofilled by my browser")
      end
    end
    assert_response :accepted
    assert_equal false, response.parsed_body["conversion"]
    lead = Lead.find(response.parsed_body["id"])
    assert_equal lead.reference, response.parsed_body["reference"]
    assert_equal [ "Anna Lindqvist", "anna@example.com", "Autofilled by my browser" ], [ lead.name, lead.email, lead.message ]
    assert lead.archived?
    assert lead.spam_marked_at.present?
    assert lead.suspected_spam?
    assert_equal "Hidden field filled", lead.spam_reason
    assert_empty lead.lead_notifications
    assert_includes lead.activity_events.find_by(kind: "spam_review").summary, "Hidden field filled"
  end

  # -- auth -----------------------------------------------------------------------

  test "unknown site key is 403" do
    post_intake intake_body, headers: { "X-Sherpa-Site-Key" => "nope" }
    assert_response :forbidden
    assert_equal({ "error" => "forbidden" }, response.parsed_body)
  end

  test "bad origin is 403" do
    post_intake intake_body, headers: { "Origin" => "https://evil.example" }
    assert_response :forbidden
  end

  test "missing origin is 403" do
    post "/api/v1/leads/intake", params: JSON.generate(intake_body),
      headers: { "CONTENT_TYPE" => "application/json", "X-Sherpa-Site-Key" => @site_key }
    assert_response :forbidden
  end

  # -- relay mode ------------------------------------------------------------------

  test "relay mode skips the origin check and records the caller" do
    raw = JSON.generate(intake_body)
    Leads::MailDomain.stub(:resolver, FakeResolver.new) do
      post "/api/v1/leads/intake", params: raw,
        headers: { "CONTENT_TYPE" => "application/json" }.merge(relay_headers(raw, kid: "n8n"))
    end
    assert_response :accepted
    assert_equal "n8n", Lead.last.metadata["attribution"]["relay"]
  end

  test "relay mode with a bad signature is 401" do
    raw = JSON.generate(intake_body)
    post "/api/v1/leads/intake", params: raw,
      headers: { "CONTENT_TYPE" => "application/json", "X-Sherpa-Signature" => "t=#{Time.current.to_i},v1=deadbeef" }
    assert_response :unauthorized
  end

  test "relay mode with a stale timestamp is 401" do
    raw = JSON.generate(intake_body)
    post "/api/v1/leads/intake", params: raw,
      headers: { "CONTENT_TYPE" => "application/json" }.merge(relay_headers(raw, at: 10.minutes.ago))
    assert_response :unauthorized
  end

  # -- validation order ---------------------------------------------------------------

  test "malformed json is a 400 bad_request" do
    post_intake "{oops"
    assert_response :bad_request
    assert_equal({ "error" => "bad_request" }, response.parsed_body)
  end

  test "wrong schema is a 400 bad_request" do
    post_intake intake_body("schema" => "sherpa.inquiry.v1")
    assert_response :bad_request
    assert_equal({ "error" => "bad_request" }, response.parsed_body)
  end

  test "oversize body is a 400 bad_request" do
    post_intake intake_body("message" => "x" * (33 * 1024))
    assert_response :bad_request
    assert_equal({ "error" => "bad_request" }, response.parsed_body)
  end

  test "missing name maps to its field" do
    post_intake intake_body("contact" => { "name" => "A", "email" => "anna@example.com" })
    assert_response :bad_request
    assert_equal "validation", response.parsed_body["error"]
    assert_equal "invalid", response.parsed_body["fields"]["contact.name"]
  end

  test "bad email shape maps to its field" do
    post_intake intake_body("contact" => { "name" => "Anna Lindqvist", "email" => "not-an-email" })
    assert_response :bad_request
    assert_equal "invalid", response.parsed_body["fields"]["contact.email"]
  end

  test "email domain without records is invalid" do
    post_intake intake_body("contact" => { "name" => "Anna Lindqvist", "email" => "anna@anything.invalid" })
    assert_response :bad_request
    assert_equal "invalid", response.parsed_body["fields"]["contact.email"]
  end

  test "email domain with NXDOMAIN or null MX is rejected on the contact form" do
    post_intake intake_body("contact" => { "name" => "Anna Lindqvist", "email" => "anna@nxdomain.example.org" }),
      dns: FakeResolver.new("MX" => Dnsruby::NXDomain.new)
    assert_response :bad_request
    assert_equal "invalid", response.parsed_body["fields"]["contact.email"]

    null_mx = Dnsruby::RR.create("nullmx.example.org. 60 IN MX 0 .")
    post_intake intake_body("contact" => { "name" => "Anna Lindqvist", "email" => "anna@nullmx.example.org" }),
      dns: FakeResolver.new("MX" => [ null_mx ])
    assert_response :bad_request
    assert_equal "invalid", response.parsed_body["fields"]["contact.email"]
  end

  test "contact form saves the lead when DNS returns server failure or times out" do
    assert_difference("Lead.count", 1) do
      post_intake intake_body("contact" => { "name" => "Anna Lindqvist", "email" => "anna@servfail.example.org" }),
        dns: FakeResolver.new("MX" => Dnsruby::ServFail.new)
    end
    assert_response :accepted
    assert_equal "anna@servfail.example.org", Lead.last.email

    assert_difference("Lead.count", 1) do
      post_intake intake_body("contact" => { "name" => "Clara Jensen", "email" => "clara@timeout.example.org" }),
        dns: FakeResolver.new("MX" => [], "A" => [], "AAAA" => Dnsruby::ResolvTimeout.new)
    end
    assert_response :accepted
    assert_equal "clara@timeout.example.org", Lead.last.email
  end

  test "contact form accepts a domain with only an IPv6 AAAA record" do
    aaaa = Dnsruby::RR.create("ipv6.example.org. 60 IN AAAA 2001:db8::1")
    assert_difference("Lead.count", 1) do
      post_intake intake_body("contact" => { "name" => "Anna Lindqvist", "email" => "anna@ipv6.example.org" }),
        dns: FakeResolver.new("MX" => [], "A" => [], "AAAA" => [ aaaa ])
    end
    assert_response :accepted
    assert_equal "anna@ipv6.example.org", Lead.last.email
  end

  test "missing consent is invalid" do
    post_intake intake_body("consent" => { "contact" => false })
    assert_response :bad_request
    assert_equal "invalid", response.parsed_body["fields"]["consent.contact"]
  end

  # -- rate limits ----------------------------------------------------------------------

  test "the 11th request from one ip in 10 minutes gets 429 with retry-after" do
    with_memory_cache do
      10.times do |n|
        post_intake intake_body("contact" => { "name" => "Visitor #{n}", "email" => "visitor#{n}@example.com" })
        assert_response :accepted
      end
      post_intake intake_body("contact" => { "name" => "Visitor X", "email" => "visitorx@example.com" })
      assert_response :too_many_requests
      assert_equal "rate_limited", response.parsed_body["error"]
      assert response.headers["Retry-After"].to_i.positive?
    end
  end

  test "a made-up forwarded address cannot dodge the per-address limit" do
    with_memory_cache do
      10.times do |n|
        post_intake intake_body("contact" => { "name" => "Visitor #{n}", "email" => "visitor#{n}@example.com" }, "message" => "Question number #{n} about a trek."),
          headers: { "X-Forwarded-For" => "198.51.100.#{n}, 203.0.113.9" }
        assert_response :accepted
      end
      post_intake intake_body("contact" => { "name" => "Visitor X", "email" => "visitorx@example.com" }),
        headers: { "X-Forwarded-For" => "198.51.100.77, 203.0.113.9" }
      assert_response :too_many_requests
    end
  end

  test "the 4th request for one email in an hour gets 429" do
    with_memory_cache do
      # Each distinct inquiry opens its own lead, and every attempt
      # still counts toward the email window.
      messages = [
        "Two of us, first time in Nepal, thinking spring.",
        "Family of four looking for a private cultural tour in Bhutan next October.",
        "Solo trekker asking about Upper Mustang permits and autumn departure dates."
      ]
      messages.each do |msg|
        post_intake intake_body("message" => msg)
        assert_response :accepted
      end
      post_intake intake_body("message" => "Fourth inquiry within the hour about helicopter charter options.")
      assert_response :too_many_requests
    end
  end

  # -- duplicate filter -----------------------------------------------------------------

  test "same email with the same normalized message within 24h merges into existing lead as timeline entry" do
    first_body = intake_body("contact" => { "name" => "Anna Lindqvist", "email" => "Anna@Example.com", "phone_raw" => "" })
    post_intake first_body
    assert_response :accepted
    first = response.parsed_body
    assert_equal true, first["conversion"]
    lead = Lead.find(first["id"])

    duplicate_submission_id = SecureRandom.uuid
    assert_no_difference([ "Lead.count", "LeadNotification.count", "AdConversion.count" ]) do
      assert_no_enqueued_jobs do
        post_intake intake_body(
          "submission_id" => duplicate_submission_id,
          "contact" => { "name" => "Anna Lindqvist", "email" => "  anna@example.com ", "phone_raw" => "+1 415 555 0134" },
          "message" => "Two of us, first time in Nepal, thinking spring!"
        )
      end
    end
    assert_response :ok
    second = response.parsed_body
    assert_equal first["id"], second["id"]
    assert_equal first["reference"], second["reference"]
    assert_equal false, second["conversion"]

    lead.reload
    assert_equal "+14155550134", lead.phone
    assert_includes lead.metadata["merged_submission_ids"], duplicate_submission_id
    event = lead.activity_events.find_by(kind: "duplicate_inquiry")
    assert event.present?
    assert_includes event.summary, "Duplicate website inquiry merged"
    assert_equal duplicate_submission_id, event.metadata["submission_id"]

    # Step 2 details submitted under the merged duplicate submission_id still attach to the existing lead.
    post "/api/v1/leads/intake/details",
      params: JSON.generate({ schema: "sherpa.inquiry.details.v1", submission_id: duplicate_submission_id, party: { size: 4 } }),
      headers: { "CONTENT_TYPE" => "application/json", "Origin" => ORIGIN, "X-Sherpa-Site-Key" => @site_key, "User-Agent" => BROWSER_AGENT }
    assert_response :ok
    assert_equal 4, lead.reload.party_size
  end

  test "a second inquiry from the same email with a different message or trip opens its own lead" do
    post_intake intake_body
    assert_response :accepted
    first = response.parsed_body
    assert_equal true, first["conversion"]

    assert_difference("Lead.count", 1) do
      post_intake intake_body("message" => "Actually we are also interested in a Bhutan cultural tour in autumn for four people.")
    end
    assert_response :accepted
    second = response.parsed_body
    assert_not_equal first["id"], second["id"]
    assert_not_equal first["reference"], second["reference"]
    assert_equal true, second["conversion"]

    assert_difference("Lead.count", 1) do
      post_intake intake_body("trip" => { "handle" => "everest-base-camp-trek", "title" => "Everest Base Camp Trek" })
    end
    assert_response :accepted
    assert_equal true, response.parsed_body["conversion"]
    assert_equal 3, Lead.where(email: "anna@example.com").count
  end

  test "a near-identical but different message from the same email opens its own lead" do
    post_intake intake_body(
      "trip" => {},
      "message" => "Hi, we are two adults interested in the Everest Base Camp trek in April 2027, please send prices and availability"
    )
    assert_response :accepted
    first = response.parsed_body

    assert_difference("Lead.count", 1) do
      post_intake intake_body(
        "trip" => {},
        "message" => "Hi, we are two adults interested in the Annapurna Base Camp trek in October 2027, please send prices and availability"
      )
    end
    assert_response :accepted
    assert_not_equal first["id"], response.parsed_body["id"]
  end

  test "a duplicate of an inquiry already converted to a client opens a new lead instead of failing" do
    post_intake intake_body
    assert_response :accepted
    converted = Lead.find(response.parsed_body["id"])
    converted.convert_to_client!

    assert_difference("Lead.count", 1) do
      post_intake intake_body
    end
    assert_response :accepted
    assert_not_equal converted.id, response.parsed_body["id"]
  end

  test "replaying a merged duplicate submission id returns the original lead even after the merge window" do
    post_intake intake_body
    assert_response :accepted
    original = response.parsed_body
    assert_equal true, original["conversion"]
    duplicate_body = intake_body
    post_intake duplicate_body
    assert_response :ok
    assert_equal original["id"], response.parsed_body["id"]
    assert_equal false, response.parsed_body["conversion"]

    travel 25.hours do
      assert_no_difference([ "Lead.count", "LeadNotification.count" ]) do
        post_intake duplicate_body
      end
      assert_response :ok
      assert_equal original["id"], response.parsed_body["id"]
      assert_equal original["reference"], response.parsed_body["reference"]
      assert_equal false, response.parsed_body["conversion"]
    end
  end

  test "only an auto-archived resubmission merges into an archived spam lead; flag-only and clean ones open a lead in New" do
    fast = form_timing(1)
    contact = { "name" => "Pemba", "email" => "pemba@example.com" }
    post_intake intake_body("contact" => contact, "timing" => fast)
    assert_response :accepted
    assert_equal false, response.parsed_body["conversion"]
    archived = Lead.find(response.parsed_body["id"])
    assert archived.archived?

    assert_no_difference("Lead.count") do
      post_intake intake_body("contact" => contact, "timing" => fast)
    end
    assert_response :ok
    assert_equal archived.id, response.parsed_body["id"]
    assert_equal false, response.parsed_body["conversion"]

    assert_difference("Lead.count", 1) do
      post_intake intake_body("contact" => contact)
    end
    assert_response :accepted
    assert_equal false, response.parsed_body["conversion"]
    retry_lead = Lead.find(response.parsed_body["id"])
    assert_not_equal archived.id, retry_lead.id
    assert_equal [ "name_matches_email" ], retry_lead.suspicion_hits
    assert_not retry_lead.archived?
  end

  test "same email and message after 24 hours opens a new inquiry" do
    post_intake intake_body
    assert_response :accepted
    assert_equal true, response.parsed_body["conversion"]

    travel 25.hours do
      assert_difference("Lead.count", 1) do
        post_intake intake_body
      end
      assert_response :accepted
      assert_equal true, response.parsed_body["conversion"]
    end
  end

  # -- suspicion scoring & high-confidence spam routing ---------------------------------

  test "a rushed submit under 3s is saved but archived and marked spam with its reason" do
    body = intake_body(
      "timing" => form_timing(1)
    )
    post_intake body
    assert_response :accepted
    assert_equal false, response.parsed_body["conversion"]
    lead = Lead.last
    assert_equal 25, lead.spam_score
    assert lead.suspected_spam?
    assert lead.archived?
    assert lead.spam_marked_at.present?
    assert_includes lead.metadata["suspicion_hits"], "too_fast"
    assert_equal "Submitted under 3s", lead.spam_reason
    assert_empty lead.lead_notifications
    review = lead.activity_events.find_by(kind: "spam_review")
    assert review.present?
    assert_includes review.summary, "Submitted under 3s"
  end

  test "missing or unreadable form timing flags a browser send for a look; a signed relay is never judged on it" do
    [
      intake_body.except("timing"),
      intake_body.merge("timing" => {}),
      intake_body("timing" => { "started_at" => "not-a-timestamp" })
    ].each_with_index do |body, idx|
      body = body.deep_merge("contact" => { "email" => "timing#{idx}@example.com" }, "message" => "Timing case #{idx}: a spring trek for two.")
      post_intake body
      assert_response :accepted
      assert_equal false, response.parsed_body["conversion"]
      lead = Lead.last
      assert_equal [ "timing_missing" ], lead.suspicion_hits
      assert lead.suspected_spam?
      assert_not lead.archived?
      assert lead.lead_notifications.exists?(event: "email_copy")
    end

    raw = JSON.generate(intake_body("contact" => { "email" => "relayed@example.com" }).except("timing"))
    post_intake raw, headers: relay_headers(raw).merge("Origin" => "", "X-Sherpa-Site-Key" => "", "User-Agent" => "n8n")
    assert_response :accepted
    assert_equal true, response.parsed_body["conversion"]
    assert_empty Lead.last.suspicion_hits
  end

  test "the form's send stamp is checked against the server clock: a stale or replayed stamp is flagged" do
    post_intake intake_body("timing" => { "started_at" => "2026-09-14T18:05:58Z", "submitted_at" => "2026-09-14T18:06:41Z" })
    assert_response :accepted
    assert_equal false, response.parsed_body["conversion"]
    lead = Lead.last
    assert_equal [ "timing_mismatch" ], lead.suspicion_hits
    assert_equal "Form clock does not match arrival", lead.spam_reason
    assert_not lead.archived?

    ahead = 8.minutes.from_now
    post_intake intake_body(
      "contact" => { "email" => "fastclock@example.com" }, "message" => "My laptop clock runs a little fast.",
      "timing" => { "started_at" => (ahead - 50).utc.iso8601, "submitted_at" => ahead.utc.iso8601 }
    )
    assert_response :accepted
    assert_equal true, response.parsed_body["conversion"]
    assert_empty Lead.last.suspicion_hits
  end

  test "flag-only signs never archive: a scripted post with no timing, a stripped User-Agent, a random-letter message" do
    [
      [ intake_body.except("timing"), { "User-Agent" => "python-requests/2.32.0" }, %w[timing_missing automated_client] ],
      [ intake_body("contact" => { "name" => "annalee", "email" => "annalee@gmail.com" }), { "User-Agent" => "" },
        %w[name_matches_email automated_client] ],
      [ intake_body("contact" => { "name" => "kQzVbWpLmTrXnDfGh", "email" => "someone@example.com" }, "message" => "hGtRwQpLmNbVcXz"), {},
        %w[gibberish_name gibberish_message] ]
    ].each do |body, headers, signs|
      post_intake body, headers: headers
      assert_response :accepted
      assert_equal false, response.parsed_body["conversion"]
      lead = Lead.last
      assert_equal signs, lead.suspicion_hits
      assert lead.suspected_spam?
      assert_not lead.archived?, signs.inspect
      assert_nil lead.spam_marked_at
      assert lead.lead_notifications.exists?(event: "email_copy")
    end
  end

  test "two soft signs together are archived as spam and stay restorable" do
    assert_no_enqueued_jobs only: AdConversions::LeadJob do
      post_intake intake_body("contact" => { "name" => "kQzVbWpLmTrXnDfGh", "email" => "kqzvbwplmtrxndfgh@example.com" })
    end
    assert_response :accepted
    assert_equal false, response.parsed_body["conversion"]
    lead = Lead.last
    assert_equal %w[name_matches_email gibberish_name], lead.suspicion_hits
    assert_equal 50, lead.spam_score
    assert lead.archived?
    assert lead.spam_marked_at.present?
    assert_empty lead.lead_notifications
    review = lead.activity_events.find_by(kind: "spam_review")
    assert_equal "automation", review.metadata["actor"]
    assert_includes review.summary, "Name matches email, Random-letter name"

    lead.mark_not_spam!
    assert_not lead.reload.archived?
    assert_not lead.suspected_spam?
  end

  test "one new soft sign alone only flags: a bare link, an advert, a random-letter name" do
    {
      "link_only" => { "message" => "https://cheap-deals.example/win" },
      "advert_message" => { "message" => "We offer SEO and web design. Boost your traffic and get on the first page of Google." },
      "gibberish_name" => { "contact" => { "name" => "kQzVbWpLmTrXnDfGh" } }
    }.each_with_index do |(sign, overrides), idx|
      post_intake intake_body("contact" => { "email" => "soft#{idx}@example.com" }).deep_merge(overrides)
      assert_response :accepted
      assert_equal false, response.parsed_body["conversion"]
      lead = Lead.last
      assert_equal [ sign ], lead.suspicion_hits
      assert_equal 25, lead.spam_score
      assert lead.suspected_spam?
      assert_not lead.archived?
      assert_nil lead.spam_marked_at
      assert lead.lead_notifications.exists?(event: "email_copy")
    end
  end

  test "the same long message from a third sender is flagged; the first two are not" do
    advert = "Hello, we are a leading provider and would love to talk about a partnership with you."
    %w[first second].each do |sender|
      post_intake intake_body("contact" => { "name" => "Sender #{sender}", "email" => "#{sender}@example.com" }, "message" => advert)
      assert_response :accepted
      assert_empty Lead.last.suspicion_hits
    end
    post_intake intake_body("contact" => { "name" => "Sender third", "email" => "third@example.com" }, "message" => advert)
    assert_response :accepted
    assert_equal false, response.parsed_body["conversion"]
    assert_equal [ "repeated_message" ], Lead.last.suspicion_hits
    assert_not Lead.last.archived?
  end

  test "lower-confidence suspect with a single moderate signal stays in New and is flagged only with conversion false" do
    body = intake_body(
      "contact" => { "name" => "Anna Lindqvist", "email" => "annalindqvist@example.com" }
    )
    post_intake body
    assert_response :accepted
    assert_equal false, response.parsed_body["conversion"]
    lead = Lead.last
    assert_equal 25, lead.spam_score
    assert lead.suspected_spam?
    assert_not lead.archived?
    assert_nil lead.spam_marked_at
    assert_equal [ "name_matches_email" ], lead.metadata["suspicion_hits"]
    assert_equal "Name matches email", lead.spam_reason

    assert_no_difference("Lead.count") do
      post_intake body
    end
    assert_response :ok
    assert_equal false, response.parsed_body["conversion"]
  end

  test "spam signs never reject: disposable domain and link-stuffing together still 202, archived as spam and restorable" do
    body = intake_body(
      "contact" => { "name" => "Cheap Deals", "email" => "x@mailinator.com" },
      "message" => "Have a look at these three and tell me what you think: http://a.example http://b.example http://c.example"
    )
    post_intake body
    assert_response :accepted
    assert_equal false, response.parsed_body["conversion"]
    lead = Lead.last
    assert_equal %w[many_links disposable_domain], lead.suspicion_hits
    assert_equal 50, lead.spam_score
    assert lead.suspected_spam?
    assert lead.archived?
    assert lead.spam_marked_at.present?
    assert_empty lead.lead_notifications

    lead.mark_not_spam!
    assert_not lead.reload.archived?
    assert_nil lead.spam_marked_at
  end

  test "flagged real-looking inquiry gets a check-first call alert while a clean inquiry gets call now" do
    body = intake_body(
      "contact" => { "name" => "Anna Lindqvist", "email" => "annalindqvist@gmail.com", "phone_raw" => "+1 415 555 0199" }
    )
    post_intake body
    flagged = Lead.last
    assert flagged.suspected_spam?
    assert flagged.lead_notifications.exists?(event: "email_copy")
    assert_emails 1 do
      perform_enqueued_jobs only: LeadNotificationJob
    end
    check = ActionMailer::Base.deliveries.last
    assert_equal "Check, then call: Anna - Private Nepal tour", check.subject
    check_lines = check.body.to_s.lines.first(4).map(&:strip)
    assert_equal "Call now: tel:+14155550199 (+1 415 555 0199)", check_lines[0]
    assert_equal "Check first: flagged as possible spam (Name matches email), suspicion score 25.", check_lines[1]
    assert_equal "Reference: #{flagged.reference}", check_lines[2]
    assert_match(%r{\ALead page: https?://.+/leads/#{flagged.id}\z}, check_lines[3])
    assert_includes Today::Summary.new.call_entries.map(&:lead), flagged

    real_body = intake_body(
      "contact" => { "name" => "Clara Jensen", "email" => "clara@example.com", "phone_raw" => "+1 415 555 0134" }
    )
    post_intake real_body
    assert_emails 1 do
      perform_enqueued_jobs only: LeadNotificationJob
    end
    mail = ActionMailer::Base.deliveries.last
    assert_equal "Call now: Clara - Private Nepal tour", mail.subject
    assert_includes mail.body.to_s.lines.first, "tel:+14155550134"
  end

  test "end-to-end bot protection: real submission creates a lead and conversion while fast, honeypot, and duplicate submissions do not" do
    @settings.update!(
      meta_dataset_id: "123456789012345",
      meta_access_token: "EAAB-token",
      meta_terms_accepted: true,
      google_terms_accepted: true,
      auto_first_reply_enabled_at: 1.hour.ago
    )
    @settings.rotate_google_feed_password!

    observed = Time.current.iso8601
    ad_acquisition = {
      "permission" => { "state" => "allowed", "measurement" => true, "sharing" => true, "observed_at" => observed },
      "last_touch" => { "observed_at" => observed, "gclid" => "Cj0K-real", "fbclid" => "IwAR-real", "utm_source" => "google", "utm_medium" => "cpc" }
    }

    # 1. Real submission creates an active lead in New and records an ad conversion.
    real_body = intake_body(
      "contact" => { "name" => "Clara Jensen", "email" => "clara@gmail.com" },
      "acquisition" => ad_acquisition
    )
    assert_difference("Lead.count", 1) do
      assert_enqueued_with(job: AdConversions::LeadJob) do
        post_intake real_body
      end
    end
    assert_response :accepted
    assert_equal true, response.parsed_body["conversion"]
    real_lead = Lead.find(response.parsed_body["id"])
    assert_not real_lead.archived?
    assert_not real_lead.suspected_spam?
    assert real_lead.lead_notifications.exists?(event: "auto_first_reply")
    assert_difference("AdConversion.count", 1) do
      AdConversions.record!(real_lead)
    end

    # 2. Fast submission (< 3s) is saved to Archived as spam, gets no auto first reply, and records no ad conversion.
    fast_body = intake_body(
      "contact" => { "name" => "Automated Script", "email" => "bot-runner@gmail.com" },
      "message" => "A second, different message about a trek.",
      "timing" => form_timing(1),
      "acquisition" => ad_acquisition
    )
    assert_difference("Lead.count", 1) do
      assert_no_enqueued_jobs only: AdConversions::LeadJob do
        post_intake fast_body
      end
    end
    assert_response :accepted
    assert_equal false, response.parsed_body["conversion"]
    fast_lead = Lead.find(response.parsed_body["id"])
    assert fast_lead.archived?
    assert fast_lead.spam_marked_at.present?
    assert_equal "Submitted under 3s", fast_lead.spam_reason
    assert_empty fast_lead.lead_notifications
    assert_no_difference("AdConversion.count") do
      assert_empty AdConversions.record!(fast_lead)
    end
    assert_not_includes AdConversions::GoogleFeed.rows.map(&:lead_id), fast_lead.id

    # 3. Honeypot submission is saved to Archived as spam with no notifications or ad conversion, and is counted as a catch.
    honeypot_body = intake_body(
      "contact" => { "name" => "Trap Bot", "email" => "trapbot@gmail.com" },
      "message" => "A third, different message about a tour.",
      "honeypot" => "https://bot.example",
      "acquisition" => ad_acquisition
    )
    assert_difference("Lead.count", 1) do
      assert_no_enqueued_jobs only: AdConversions::LeadJob do
        assert_difference("Leads.honeypot_catches_count", 1) do
          post_intake honeypot_body
        end
      end
    end
    assert_response :accepted
    assert_equal false, response.parsed_body["conversion"]
    honeypot_lead = Lead.find(response.parsed_body["id"])
    assert honeypot_lead.archived?
    assert honeypot_lead.spam_marked_at.present?
    assert_equal "Hidden field filled, Name matches email", honeypot_lead.spam_reason
    assert_empty honeypot_lead.lead_notifications
    assert_no_difference("AdConversion.count") do
      assert_empty AdConversions.record!(honeypot_lead)
    end
    assert_not_includes AdConversions::GoogleFeed.rows.map(&:lead_id), honeypot_lead.id

    # 4. Duplicate submission within 24h merges into the real lead without creating a second lead, notification, or conversion.
    duplicate_body = real_body.merge(
      "submission_id" => SecureRandom.uuid,
      "contact" => { "name" => "Clara Jensen", "email" => "CLARA@gmail.com" },
      "message" => "Two of us, first time in Nepal, thinking spring"
    )
    assert_no_difference([ "Lead.count", "AdConversion.count", "LeadNotification.count" ]) do
      assert_no_enqueued_jobs do
        post_intake duplicate_body
      end
    end
    assert_response :ok
    assert_equal real_lead.id, response.parsed_body["id"]
    assert_equal false, response.parsed_body["conversion"]
    assert_equal 1, real_lead.activity_events.where(kind: "duplicate_inquiry").count
  end
  test "malformed contact receives field validation errors" do
    [ "invalid", [] ].each do |contact|
      post_intake intake_body.merge("contact" => contact)
      assert_response :bad_request
      assert_equal "invalid", response.parsed_body["fields"]["contact.email"]
    end
  end

  test "malformed signature receives unauthorized" do
    post_intake intake_body, headers: { "X-Sherpa-Signature" => "invalid" }
    assert_response :unauthorized
  end

  test "replay recovers notification enqueue failure" do
    body = intake_body
    LeadNotificationJob.stub(:perform_later, ->(*) { raise "queue unavailable" }) do
      post_intake body
      assert_response :accepted
    end
    assert_equal %w[email_copy lead.created auto_first_reply], Lead.last.lead_notifications.order(:id).pluck(:event)
    assert_no_difference("LeadNotification.count") do
      assert_enqueued_jobs 3, only: LeadNotificationJob do
        post_intake body
        assert_response :ok
      end
    end
  end

  test "notification persistence failure rolls back the inquiry" do
    LeadNotification.stub(:new, ->(*) { raise "outbox unavailable" }) do
      assert_no_difference("Lead.count") do
        assert_raises(RuntimeError) { post_intake intake_body }
      end
    end
  end

  test "a replay missed by the lookup recovers from validation conflict" do
    body = intake_body
    post_intake body
    assert_response :accepted
    original = response.parsed_body
    lookup = Lead.method(:find_by)
    calls = 0
    travel 11.minutes do
      Lead.stub(:find_by, ->(*args) { calls += 1; calls == 1 ? nil : lookup.call(*args) }) do
        assert_no_difference([ "Lead.count", "LeadNotification.count" ]) do
          assert_enqueued_jobs 3, only: LeadNotificationJob do
            post_intake body
          end
        end
      end
    end
    assert_response :ok
    assert_equal original, response.parsed_body
  end

  test "a uniqueness conflict recovers the original submission and notifications" do
    body = intake_body
    post_intake body
    assert_response :accepted
    original = response.parsed_body
    lookup = Lead.method(:find_by)
    calls = 0
    conflicting = Lead.new
    def conflicting.save
      raise ActiveRecord::RecordNotUnique, "submission already exists"
    end
    travel 11.minutes do
      Lead.stub(:find_by, ->(*args) { calls += 1; calls == 1 ? nil : lookup.call(*args) }) do
        Lead.stub(:new, conflicting) do
          assert_no_difference([ "Lead.count", "LeadNotification.count" ]) do
            assert_enqueued_jobs 3, only: LeadNotificationJob do
              post_intake body
            end
          end
        end
      end
    end
    assert_response :ok
    assert_equal original, response.parsed_body
  end

  def ad_permission
    { "state" => "allowed", "measurement" => true, "sharing" => true, "opted_out" => false, "observed_at" => Time.current.iso8601 }
  end

  def source_tag(lead)
    Class.new { include LeadsHelper }.new.lead_source_label(lead)
  end

  # Every string stored in the lead's metadata, so a macro check does not trip over JSON braces.
  def stored_values(value)
    case value
    when Hash then value.values.flat_map { |item| stored_values(item) }
    when Array then value.flat_map { |item| stored_values(item) }
    when String then [ value ]
    else []
    end
  end

  test "a direct ad landing inquiry is tagged with the campaign and ad IDs from its landing touch" do
    landing = "https://www.sherpaholidays.com/pages/private-nepal-tours?utm_source=ig&utm_medium=paid&utm_campaign=sh_us_cold_cbo" \
      "&campaign_id=52666579688338&adset_id=52670563689400&ad_id=52670563689538&utm_content=hook-b2-01&utm_term=private-nepal&fbclid=PAZXh0bgNhZW0"
    touch = { "observed_at" => 2.minutes.ago.iso8601, "landing_url" => landing, "referrer" => "https://l.instagram.com/" }
    body = intake_body("acquisition" => { "permission" => ad_permission, "first_touch" => touch, "last_touch" => touch,
      "last_non_direct_touch" => touch, "submission_page" => { "url" => landing } })
    body["attribution"] = { "landing_url" => landing, "utm_source" => "ig", "utm_medium" => "paid", "utm_campaign" => "sh_us_cold_cbo" }
    post_intake body
    assert_response :accepted
    lead = Lead.find(response.parsed_body["id"])
    assert_equal "meta_ads", lead.source
    assert_equal "sh_us_cold_cbo", lead.campaign_name
    attribution = lead.metadata["attribution"]
    assert_equal %w[52666579688338 52670563689400 52670563689538 hook-b2-01 private-nepal],
      attribution.values_at("campaign_id", "adset_id", "ad_id", "utm_content", "utm_term")
    assert_not_includes attribution["landing_url"], "fbclid"
    assert_equal "Meta ads · sh_us_cold_cbo · campaign 52666579688338 · ad 52670563689538 · utm_content=hook-b2-01 · utm_term=private-nepal",
      source_tag(lead)
  end

  test "a contact page inquiry reached through a decorated link keeps the ad IDs on its destination touch and leaves campaign_name to utm_campaign" do
    destination = "https://www.sherpaholidays.com/pages/contact?utm_source=facebook&utm_medium=paid_social" \
      "&campaign_id=52666579688338&adset_id=52666579688138&ad_id=52670563689999&utm_content=opener-v5-03"
    organic = { "observed_at" => 3.days.ago.iso8601, "landing_url" => "https://www.sherpaholidays.com/", "referrer" => "https://www.google.com/" }
    decorated = { "observed_at" => 1.minute.ago.iso8601, "landing_url" => destination, "referrer" => "https://www.sherpaholidays.com/pages/private-nepal-tours" }
    body = intake_body("contact" => { "name" => "Path B Traveler", "email" => "pathb@gmail.com" }, "placement" => "contact",
      "acquisition" => { "permission" => ad_permission, "first_touch" => organic, "last_touch" => decorated,
        "last_non_direct_touch" => decorated, "submission_page" => { "url" => destination } })
    body["attribution"] = {}
    post_intake body
    assert_response :accepted
    lead = Lead.find(response.parsed_body["id"])
    assert_equal "meta_ads", lead.source
    assert_nil lead.campaign_name
    assert_equal %w[52666579688338 52666579688138 52670563689999 opener-v5-03],
      lead.metadata["attribution"].values_at("campaign_id", "adset_id", "ad_id", "utm_content")
    assert_equal "Meta ads · campaign 52666579688338 · ad 52670563689999 · utm_content=opener-v5-03", source_tag(lead)
    assert_emails 1 do
      perform_enqueued_jobs only: LeadNotificationJob
    end
    source_line = ActionMailer::Base.deliveries.last.body.to_s.lines.map(&:strip).find { |line| line.start_with?("Source:") }
    assert_equal "Source: meta_ads", source_line
  end

  test "attribution comes from one touch and never borrows an ad ID from an older visit" do
    old_ad = "https://www.sherpaholidays.com/pages/everest-base-camp-trek?utm_source=facebook&utm_medium=paid_social&utm_campaign=old_ebc" \
      "&campaign_id=111111&adset_id=111112&ad_id=111113"
    recent_ad = "https://www.sherpaholidays.com/pages/private-nepal-tours?utm_source=ig&utm_medium=paid&utm_campaign=sh_us_cold_cbo&campaign_id=222222"
    body = intake_body("contact" => { "name" => "Two Visits", "email" => "two-visit-lead@gmail.com" }, "acquisition" => {
      "permission" => ad_permission,
      "first_touch" => { "observed_at" => 9.days.ago.iso8601, "landing_url" => old_ad },
      "last_non_direct_touch" => { "observed_at" => 1.day.ago.iso8601, "landing_url" => recent_ad },
      "last_touch" => { "observed_at" => 1.minute.ago.iso8601, "landing_url" => "https://www.sherpaholidays.com/pages/contact" },
      "submission_page" => { "url" => "https://www.sherpaholidays.com/pages/contact" }
    })
    body["attribution"] = {}
    post_intake body
    assert_response :accepted
    lead = Lead.find(response.parsed_body["id"])
    attribution = lead.metadata["attribution"]
    assert_equal [ "222222", "sh_us_cold_cbo" ], attribution.values_at("campaign_id", "utm_campaign")
    assert_nil attribution["ad_id"]
    assert_nil attribution["adset_id"]
    assert_equal "Meta ads · sh_us_cold_cbo · campaign 222222", source_tag(lead)
  end

  test "without acquisition a tagged page URL adds no campaign or ad IDs" do
    tagged = "https://www.sherpaholidays.com/pages/private-nepal-tours?utm_source=ig&utm_medium=paid&utm_campaign=sh_us_cold_cbo" \
      "&campaign_id=52666579688338&ad_id=52670563689538"
    body = intake_body("contact" => { "name" => "No Consent", "email" => "no-consent-visitor@gmail.com" }, "page" => { "url" => tagged })
    body["attribution"] = {}
    post_intake body
    assert_response :accepted
    lead = Lead.find(response.parsed_body["id"])
    assert_equal "website_form", lead.source
    assert_nil lead.campaign_name
    assert_equal({}, lead.metadata["attribution"])
    assert_equal "https://www.sherpaholidays.com/pages/private-nepal-tours", lead.metadata.dig("page", "url")
    assert_equal "Website form", source_tag(lead)
  end

  test "denied, withdrawn, or opted-out permission keeps ad IDs off the lead" do
    landing = "https://www.sherpaholidays.com/pages/private-nepal-tours?utm_source=ig&utm_medium=paid&utm_campaign=sh_us_cold_cbo" \
      "&campaign_id=52666579688338&ad_id=52670563689538"
    [ { "state" => "denied" }, { "state" => "withdrawn" }, { "state" => "allowed", "opted_out" => true } ].each_with_index do |permission, i|
      touch = { "observed_at" => 1.minute.ago.iso8601, "landing_url" => landing }
      body = intake_body("contact" => { "name" => "Private Visitor", "email" => "private#{i}@gmail.com" }, "acquisition" => {
        "permission" => permission, "first_touch" => touch, "last_touch" => touch, "last_non_direct_touch" => touch,
        "submission_page" => { "url" => landing }
      })
      body["attribution"] = {}
      post_intake body
      assert_response :accepted
      lead = Lead.find(response.parsed_body["id"])
      assert_equal "website_form", lead.source, permission.inspect
      assert_nil lead.campaign_name, permission.inspect
      assert_equal({}, lead.metadata["attribution"].slice(*Leads::Acquisition::CAMPAIGN_KEYS, "landing_url"), permission.inspect)
    end
  end

  test "Meta ads tagging keeps the existing paid-medium or ad_id rule" do
    assert_equal "meta_ads", Leads.derive_source("utm_source" => "facebook", "utm_medium" => "paid")
    assert_equal "meta_ads", Leads.derive_source("utm_source" => "ig", "utm_medium" => "social", "ad_id" => "52670563689538")
    [
      { "utm_source" => "facebook", "utm_medium" => "paid_social" },
      { "utm_source" => "instagram", "utm_medium" => "paidsocial" },
      { "utm_source" => "facebook", "utm_medium" => "social", "campaign_id" => "52666579688338" },
      { "utm_source" => "facebook", "utm_medium" => "social", "adset_id" => "52666579688138" },
      { "utm_source" => "meta_ads", "utm_medium" => "paid_social" },
      { "fbclid" => "IwAR-click", "ad_id" => "52670563689538" },
      { "fbclid" => "IwAR-click", "campaign_id" => "52666579688338", "utm_medium" => "paid_social" }
    ].each do |attribution|
      assert_equal "website_form", Leads.derive_source(attribution), attribution.inspect
    end
  end

  test "the source tag keeps a supplied utm_term even when it repeats the ad set ID" do
    lead = Lead.new(name: "Term Lead", source: "meta_ads", campaign_name: "sh_us_cold_cbo", metadata: { "attribution" => {
      "utm_campaign" => "sh_us_cold_cbo", "campaign_id" => "52666579688338", "adset_id" => "52666579688138",
      "ad_id" => "52670563689538", "utm_term" => "52666579688138"
    } })
    assert_equal "Meta ads · sh_us_cold_cbo · campaign 52666579688338 · ad 52670563689538 · utm_term=52666579688138", source_tag(lead)
  end

  test "unresolved macros on the snapshot path are stored blank while the inquiry and valid IDs are kept" do
    landing = "https://www.sherpaholidays.com/pages/private-nepal-tours?utm_source=ig&utm_medium=paid" \
      "&utm_campaign={{campaign.name}}&campaign_id={{campaign.id}}&adset_id=52666579688138&ad_id={{ad.id}}&utm_content={{ad.name}}"
    touch = { "observed_at" => 2.minutes.ago.iso8601, "landing_url" => landing, "referrer" => "https://l.instagram.com/" }
    body = intake_body("acquisition" => { "permission" => ad_permission, "first_touch" => touch, "last_touch" => touch,
      "last_non_direct_touch" => touch, "submission_page" => { "url" => landing } })
    body["attribution"] = {}
    post_intake body
    assert_response :accepted
    lead = Lead.find(response.parsed_body["id"])
    assert_equal "meta_ads", lead.source
    assert_nil lead.campaign_name
    assert_equal "52666579688138", lead.metadata.dig("attribution", "adset_id")
    assert_equal [ nil, nil, nil ], lead.metadata["attribution"].values_at("campaign_id", "ad_id", "utm_content")
    assert_equal "https://www.sherpaholidays.com/pages/private-nepal-tours?utm_source=ig&utm_medium=paid&adset_id=52666579688138",
      lead.metadata.dig("attribution", "landing_url")
    assert_no_match(/%7B|%7D|\{\{|\}\}/i, stored_values(lead.metadata).join(" "))
    assert_equal "Meta ads", source_tag(lead)
  end

  test "unresolved macros on the legacy attribution path never tag an ad or add a literal source" do
    body = intake_body("attribution" => { "utm_source" => "ig", "utm_medium" => "social", "utm_campaign" => "{{campaign.name}}",
      "campaign_id" => "{{campaign.id}}", "ad_id" => "{{ad.id}}", "utm_term" => "private-nepal",
      "landing_url" => "https://www.sherpaholidays.com/pages/private-nepal-tours?utm_campaign=%7B%7Bcampaign.name%7D%7D&ad_id=%7B%7Bad.id%7D%7D" })
    post_intake body
    assert_response :accepted
    lead = Lead.find(response.parsed_body["id"])
    assert_equal "website_form", lead.source
    assert_nil lead.campaign_name
    assert_equal({ "utm_source" => "ig", "utm_medium" => "social", "utm_term" => "private-nepal",
      "landing_url" => "https://www.sherpaholidays.com/pages/private-nepal-tours" }, lead.metadata["attribution"])
    assert_equal "Website form · utm_term=private-nepal", source_tag(lead)
  end

  test "URL-encoded macros in a submission-page fallback stay out of the stored ad fields" do
    landing = "https://www.sherpaholidays.com/pages/private-nepal-tours?utm_source=ig&utm_medium=paid" \
      "&utm_campaign=%7B%7Bcampaign.name%7D%7D&campaign_id=%7B%7Bcampaign.id%7D%7D&ad_id=%7B%7Bad.id%7D%7D&utm_content=%7B%7Bad.name%7D%7D"
    body = intake_body("acquisition" => { "permission" => ad_permission, "submission_page" => { "url" => landing } })
    body["attribution"] = {}
    post_intake body
    assert_response :accepted
    lead = Lead.find(response.parsed_body["id"])
    assert_equal "meta_ads", lead.source
    assert_nil lead.campaign_name
    assert_equal({ "utm_source" => "ig", "utm_medium" => "paid" }, lead.metadata["attribution"].slice(*Leads::Acquisition::CAMPAIGN_KEYS))
    assert_no_match(/%7B|%7D|\{\{|\}\}/i, stored_values(lead.metadata).join(" "))
    assert_equal "Meta ads", source_tag(lead)
  end

  test "ad IDs sent as JSON numbers on the snapshot path are stored blank while the inquiry is accepted" do
    touch = { "observed_at" => 2.minutes.ago.iso8601, "utm_source" => "ig", "utm_medium" => "paid", "utm_campaign" => "sh_us_cold_cbo",
      "campaign_id" => 52666579688338, "adset_id" => 52670563689400, "ad_id" => 10**250,
      "landing_url" => "https://www.sherpaholidays.com/pages/private-nepal-tours" }
    body = intake_body("acquisition" => { "permission" => ad_permission, "first_touch" => touch, "last_touch" => touch,
      "last_non_direct_touch" => touch })
    body["attribution"] = {}
    post_intake body
    assert_response :accepted
    lead = Lead.find(response.parsed_body["id"])
    %w[first_touch last_touch last_non_direct_touch].each do |key|
      assert_equal [ nil, nil, nil ], lead.metadata.dig("acquisition", key).values_at("campaign_id", "adset_id", "ad_id"), key
    end
    assert_equal [ nil, nil, nil ], lead.metadata["attribution"].values_at("campaign_id", "adset_id", "ad_id")
    assert_equal "meta_ads", lead.source
    assert_equal "sh_us_cold_cbo", lead.campaign_name
    assert_equal "Meta ads · sh_us_cold_cbo", source_tag(lead)
  end

  test "ad IDs sent as JSON numbers on the legacy attribution path are stored blank while the inquiry is accepted" do
    post_intake intake_body("attribution" => { "utm_source" => "ig", "utm_medium" => "social", "utm_campaign" => "sh_us_cold_cbo",
      "campaign_id" => 52666579688338, "adset_id" => 52670563689400, "ad_id" => 10**250 })
    assert_response :accepted
    lead = Lead.find(response.parsed_body["id"])
    assert_equal({ "utm_source" => "ig", "utm_medium" => "social", "utm_campaign" => "sh_us_cold_cbo" }, lead.metadata["attribution"])
    assert_equal "website_form", lead.source
    assert_equal "Website form · sh_us_cold_cbo", source_tag(lead)
  end

  test "a non-digit ad ID alongside a valid campaign ID keeps the campaign and blanks only the ad" do
    touch = { "observed_at" => 2.minutes.ago.iso8601, "utm_source" => "ig", "utm_medium" => "social",
      "campaign_id" => "52666579688338", "ad_id" => "ad-{{ad.id}}", "landing_url" => "https://www.sherpaholidays.com/pages/private-nepal-tours" }
    body = intake_body("acquisition" => { "permission" => ad_permission, "first_touch" => touch, "last_touch" => touch,
      "last_non_direct_touch" => touch })
    body["attribution"] = {}
    post_intake body
    assert_response :accepted
    lead = Lead.find(response.parsed_body["id"])
    assert_equal "52666579688338", lead.metadata.dig("attribution", "campaign_id")
    assert_nil lead.metadata.dig("attribution", "ad_id")
    assert_not_equal "meta_ads", lead.source
    assert_equal "Website form · campaign 52666579688338", source_tag(lead)
  end

  test "intake stores inquiry dropdown codes with the CRM's approved wording and without inventing exact party sizes" do
    post_intake intake_body("trip" => { "timing_window" => "3_to_6_months", "timing_label" => "Spring-ish", "intent" => "helicopter_lodge",
      "intent_label" => "Chopper trip" }, "party" => { "size_band" => "3_4", "size_label" => "3 to 4 of us" })
    assert_response :accepted
    lead = Lead.find(response.parsed_body["id"])
    assert_nil lead.party_size
    assert_equal [ "3_4", "3 to 4 travelers" ], [ lead.party_size_band, lead.party_size_band_label ]
    assert_equal [ "3_to_6_months", "In 3 to 6 months" ], [ lead.timing_window, lead.timing_window_label ]
    assert_equal [ "helicopter_lodge", "Everest by air or helicopter-supported lodge trip" ], [ lead.trip_intent, lead.trip_intent_label ]
    assert_equal({ "timing_window" => "3_to_6_months", "intent" => "helicopter_lodge" }, lead.metadata["trip"])
    assert_equal({ "size_band" => "3_4" }, lead.metadata["party"])
    assert_equal false, lead.timing_unknown

    post_intake intake_body("contact" => { "name" => "Pair Traveler", "email" => "pair@gmail.com" },
      "trip" => { "timing_window" => "not_sure", "intent" => "not_sure" }, "party" => { "size_band" => "2" })
    assert_response :accepted
    pair = Lead.find(response.parsed_body["id"])
    assert_equal 2, pair.party_size
    assert_equal true, pair.timing_unknown
    assert_equal "Not sure yet, help me choose", pair.trip_intent_label
  end

  test "an unanswered timing question leaves timing unknown unset" do
    post_intake intake_body("party" => { "size_band" => "1" })
    assert_response :accepted
    lead = Lead.find(response.parsed_body["id"])
    assert_equal 1, lead.party_size
    assert_nil lead.timing_unknown
    assert_nil lead.timing_window
  end

  test "intake saves the inquiry and drops dropdown answers it does not recognize" do
    assert_difference("Lead.count", 1) do
      post_intake intake_body("trip" => { "timing_window" => "next_century", "intent" => "trek", "intent_label" => "x" * 121 },
        "party" => { "size_band" => "100", "size_label" => "A hundred" })
    end
    assert_response :accepted
    lead = Lead.find(response.parsed_body["id"])
    assert_nil lead.timing_window
    assert_nil lead.timing_unknown
    assert_nil lead.party_size_band
    assert_nil lead.metadata["party"]
    assert_equal [ "trek", "Private Himalayan trek (lodge-to-lodge)" ], [ lead.trip_intent, lead.trip_intent_label ]
    assert_equal({ "intent" => "trek" }, lead.metadata["trip"])
    assert_not_includes lead.metadata.to_json, "next_century"
    assert_not_includes lead.metadata.to_json, "A hundred"

    assert_no_difference("Lead.count") do
      post_intake intake_body("contact" => { "name" => "", "email" => "nobody@gmail.com" }, "trip" => { "timing_window" => "bogus" })
    end
    assert_response :bad_request
    assert_equal({ "contact.name" => "invalid" }, response.parsed_body["fields"])
  end
end
