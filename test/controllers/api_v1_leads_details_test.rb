require "test_helper"

# Details follow-up contract (docs/leads-intake.md, intake-spec.md section 2).
class ApiV1LeadsDetailsTest < ActionDispatch::IntegrationTest
  ORIGIN = "https://www.sherpaholidays.com"

  setup do
    @settings = Setting.current
    @settings.update!(lead_webhook_url: nil)
    @settings.rotate_site_key!
    @relay_secret = @settings.rotate_relay_secret!
    @site_key = @settings.site_key
    @submission_id = SecureRandom.uuid
    @lead = Lead.create!(
      name: "Anna Lindqvist", email: "anna@example.com", source: "website_form",
      external_ref: "website_form:#{@submission_id}", received_at: Time.current
    )
  end

  def details_body(overrides = {})
    {
      "schema" => "sherpa.inquiry.details.v1",
      "submission_id" => @submission_id,
      "trip" => { "month" => 4, "year" => 2027, "timing_unknown" => false, "budget_band" => "4000_7000" },
      "party" => { "size" => 2 }
    }.deep_merge(overrides)
  end

  def post_details(body, headers: {})
    post "/api/v1/leads/intake/details", params: body.is_a?(String) ? body : JSON.generate(body),
      headers: { "CONTENT_TYPE" => "application/json", "Origin" => ORIGIN, "X-Sherpa-Site-Key" => @site_key, "User-Agent" => BROWSER_AGENT }.merge(headers)
  end

  test "valid details update only the provided fields and append a note" do
    assert_enqueued_with(job: LeadNotificationJob) do
      assert_no_enqueued_jobs only: LeadIntakeEmailJob do
        post_details details_body
      end
    end
    assert_response :ok
    assert_equal @lead.reload.reference, response.parsed_body["reference"]
    @lead.reload
    assert_equal 4, @lead.travel_month
    assert_equal 2027, @lead.travel_year
    assert_equal false, @lead.timing_unknown
    assert_equal "4000_7000", @lead.budget_band
    assert_equal 2, @lead.party_size
    assert_equal "Anna Lindqvist", @lead.name
    note = @lead.notes.order(:id).last
    assert_match(/Details added by the visitor at/, note.body)
  end

  test "partial details leave the rest alone" do
    post_details details_body
    assert_response :ok
    @lead.update!(budget_band: "under_2000")
    post_details({ "schema" => "sherpa.inquiry.details.v1", "submission_id" => @submission_id, "party" => { "size" => 3 } })
    assert_response :ok
    @lead.reload
    assert_equal 3, @lead.party_size
    assert_equal "under_2000", @lead.budget_band
  end

  test "the same body twice is one update and one note" do
    post_details details_body
    assert_response :ok
    assert_no_difference("Note.count") do
      post_details details_body
    end
    assert_response :ok
  end

  test "post-send source answer retries preserve one inquiry and original testimony" do
    body = details_body("source_answer" => { "code" => "personal_referral", "detail" => "Alex", "question_version" => "how-heard-v1" })
    assert_no_difference([ "Lead.count", "Client.count", "AdConversion.count" ]) { post_details body }
    assert_response :ok
    assert_equal "personal_referral", @lead.reload.reported_source_code
    original = @lead.activity_events.where(kind: "source_answer").last
    assert_equal "website_form", original.metadata["collection_method"]
    assert_nil @lead.source_confirmed_at
    assert_no_difference([ "ActivityEvent.count", "Note.count", "LeadNotification.count" ]) { post_details body }
    assert_response :ok
    post_details details_body("source_answer" => { "code" => "search" })
    assert_response :ok
    assert_equal "personal_referral", original.reload.metadata["answer_code"]
    assert_equal "search", @lead.reload.reported_source_code
  end

  test "source errors and confirmed answers cannot change any details" do
    post_details details_body("source_answer" => { "code" => "google_ads" })
    assert_response :bad_request
    assert_nil @lead.reload.travel_month
    SourceAnswers.record!(@lead, choice: "search", method: "website_form")
    @lead.update_column(:source_confirmed_at, Time.current)
    post_details details_body("source_answer" => { "code" => "facebook" })
    assert_response :unprocessable_entity
    assert_nil @lead.reload.travel_month
    assert_equal "search", @lead.reported_source_code
  end

  test "null optional touches on source follow-up preserve observed acquisition" do
    permission = { "state" => "allowed", "measurement" => true, "sharing" => true, "observed_at" => Time.current.iso8601 }
    touch = { "observed_at" => 1.hour.ago.iso8601, "utm_source" => "google", "utm_medium" => "cpc", "gclid" => "synthetic-click" }
    post_details details_body("acquisition" => { "permission" => permission,
      "first_touch" => touch, "last_touch" => touch, "last_non_direct_touch" => touch })
    assert_response :ok
    original = @lead.reload.metadata["acquisition"]
    body = { "schema" => "sherpa.inquiry.details.v1", "submission_id" => @submission_id,
      "source_answer" => { "code" => "search", "question_version" => "how-heard-v1" },
      "acquisition" => { "permission" => permission, "first_touch" => nil, "last_touch" => nil, "last_non_direct_touch" => nil } }
    assert_no_difference([ "Lead.count", "Message.count", "AutomaticFirstReply.count" ]) { post_details body }
    assert_response :ok
    assert_equal "search", @lead.reload.reported_source_code
    assert_equal original, @lead.metadata["acquisition"]
    assert_no_difference([ "Note.count", "ActivityEvent.count", "LeadNotification.count" ]) { post_details body }
    assert_response :ok
  end

  test "first touch remains immutable and withdrawal removes legacy and snapshot identifiers" do
    permission = { "state" => "allowed", "measurement" => true, "sharing" => true, "observed_at" => Time.current.iso8601 }
    first = { "observed_at" => 1.hour.ago.iso8601, "gclid" => "first-google" }
    body = details_body("acquisition" => { "permission" => permission, "first_touch" => first, "last_touch" => first })
    post_details body
    assert_response :ok
    assert_no_difference([ "Note.count", "ActivityEvent.count", "LeadNotification.count" ]) { post_details body }
    post_details details_body("acquisition" => { "permission" => permission, "first_touch" => { "observed_at" => Time.current.iso8601, "fbclid" => "meta" },
      "last_touch" => { "observed_at" => Time.current.iso8601, "fbclid" => "meta" } })
    assert_response :ok
    assert_equal "first-google", @lead.reload.metadata.dig("acquisition", "first_touch", "gclid")
    assert_nil @lead.metadata.dig("acquisition", "last_touch", "gclid")
    post_details details_body("acquisition" => { "permission" => { "state" => "withdrawn" } })
    assert_response :ok
    assert_nil @lead.reload.metadata.dig("attribution", "gclid")
    assert_nil @lead.metadata.dig("attribution", "fbclid")
    assert_equal({ "unknown_reason" => "declined_permission" }, @lead.metadata.dig("acquisition", "first_touch"))
  end

  test "permission withdrawal clears compatibility advertising fields before conversion" do
    SourceAnswers.record!(@lead, choice: "personal_referral", detail: "Alex", method: "website_form")
    @lead.update!(source: "google_ads", campaign_name: "nepal-paid", metadata: {
      "acquisition" => { "permission" => { "state" => "allowed" },
        "last_touch" => { "observed_at" => Time.current.iso8601, "gclid" => "paid-click", "utm_campaign" => "nepal-paid" } },
      "attribution" => { "gclid" => "paid-click", "utm_campaign" => "nepal-paid" }
    })
    post_details details_body("acquisition" => { "permission" => { "state" => "withdrawn" } })
    assert_response :ok
    assert_nil @lead.reload.campaign_name
    assert_equal "website_form", @lead.source
    assert_equal "personal_referral", @lead.reported_source_code
    assert_equal "Alex", @lead.reported_source_detail
    client = @lead.convert_to_client!(expected_client_id: "new")
    assert_nil client.campaign_name
    assert_equal "website_form", client.source
    assert_equal "personal_referral", client.reported_source_code
    event = client.activity_events.where(kind: "conversion").last
    assert_nil event.metadata["campaign"]
    assert_equal "website_form", event.metadata["source"]
  end

  test "all denied permission states clear both paid classifications" do
    [ { "state" => "denied" }, { "state" => "unavailable" },
      { "state" => "withdrawn" }, { "state" => "allowed", "opted_out" => true } ].each do |permission|
      %w[google_ads meta_ads].each do |source|
        @lead.update!(source: source, campaign_name: "paid-campaign")
        post_details details_body("acquisition" => { "permission" => permission })
        assert_response :ok
        assert_nil @lead.reload.campaign_name
        assert_equal "website_form", @lead.source
      end
    end
  end

  test "renewed permission projects last touch despite withdrawn non-direct placeholder" do
    post_details details_body("acquisition" => { "permission" => { "state" => "withdrawn", "observed_at" => 1.minute.ago.iso8601 } })
    assert_response :ok
    observed = Time.current.iso8601
    post_details details_body("acquisition" => {
      "permission" => { "state" => "allowed", "measurement" => true, "sharing" => true, "observed_at" => observed },
      "last_touch" => { "observed_at" => observed, "gclid" => "fresh-click", "utm_campaign" => "fresh-campaign" }
    })
    assert_response :ok
    assert_equal "fresh-click", @lead.reload.metadata.dig("attribution", "gclid")
    assert_equal "fresh-campaign", @lead.metadata.dig("attribution", "utm_campaign")
    assert_equal Time.iso8601(observed).utc.iso8601, @lead.metadata.dig("attribution", "first_seen_at")
  end

  test "identical confirmed answer permits withdrawal without changing testimony" do
    answer = { "code" => "personal_referral", "detail" => "Alex" }
    post_details details_body("source_answer" => answer)
    assert_response :ok
    SourceAnswers.record!(@lead, choice: "personal_referral", detail: "Alex", method: "call")
    confirmed_at = @lead.reload.source_confirmed_at
    answer_ids = @lead.activity_events.where(kind: "source_answer").pluck(:id)
    @lead.update!(source: "google_ads", campaign_name: "paid", metadata: {
      "acquisition" => { "permission" => { "state" => "allowed", "measurement" => true, "sharing" => true } },
      "attribution" => { "gclid" => "old-click", "utm_campaign" => "paid" }, "page" => { "url" => "https://example.com" }
    })
    body = details_body("source_answer" => answer.merge("detail" => " Alex "),
      "acquisition" => { "permission" => { "state" => "withdrawn" } })
    post_details body
    assert_response :ok
    assert_equal "withdrawn", @lead.reload.metadata.dig("acquisition", "permission", "state")
    assert_nil @lead.metadata.dig("attribution", "gclid")
    assert_nil @lead.metadata["page"]
    assert_nil @lead.campaign_name
    assert_equal "website_form", @lead.source
    assert_equal "personal_referral", @lead.reported_source_code
    assert_equal "Alex", @lead.reported_source_detail
    assert_equal confirmed_at, @lead.source_confirmed_at
    assert_equal answer_ids, @lead.activity_events.where(kind: "source_answer").pluck(:id)
    assert_no_difference([ "Note.count", "ActivityEvent.count", "LeadNotification.count" ]) { post_details body }
    assert_response :ok
    post_details body.deep_merge("source_answer" => { "detail" => "Someone else" })
    assert_response :unprocessable_entity
    assert_equal "Alex", @lead.reload.reported_source_detail
  end

  test "stale permission retries cannot undo withdrawal or restore advertising evidence" do
    first_at = 2.minutes.ago.change(usec: 0)
    withdrawn_at = 1.minute.ago.change(usec: 0)
    allowed = details_body("acquisition" => {
      "permission" => { "state" => "allowed", "measurement" => true, "sharing" => true, "observed_at" => first_at.iso8601 },
      "last_touch" => { "observed_at" => first_at.iso8601, "gclid" => "old-click", "utm_campaign" => "old-campaign" },
      "submission_page" => { "url" => "https://example.com" }
    })
    post_details allowed
    assert_response :ok
    assert AdConversions.measurement_permitted?(@lead.reload)
    post_details details_body("acquisition" => { "permission" => { "state" => "withdrawn", "observed_at" => withdrawn_at.iso8601 } })
    assert_response :ok
    retained = @lead.reload.metadata.deep_dup
    [ first_at, withdrawn_at ].each do |stale_at|
      assert_no_difference([ "Note.count", "ActivityEvent.count", "LeadNotification.count" ]) do
        post_details allowed.deep_merge("acquisition" => { "permission" => { "observed_at" => stale_at.iso8601 } })
      end
      assert_response :unprocessable_entity
      assert_equal "stale", response.parsed_body.dig("fields", "acquisition.permission")
      assert_equal retained, @lead.reload.metadata
      assert_not AdConversions.measurement_permitted?(@lead)
      assert_nil @lead.metadata.dig("attribution", "gclid")
    end
    renewed = allowed.deep_merge("acquisition" => { "permission" => { "observed_at" => Time.current.iso8601 },
      "last_touch" => { "observed_at" => Time.current.iso8601, "gclid" => "new-click" } })
    post_details renewed
    assert_response :ok
    assert AdConversions.measurement_permitted?(@lead.reload)
    assert_equal "new-click", @lead.metadata.dig("attribution", "gclid")
  end

  test "unordered grants cannot reverse withdrawal or broaden export permission" do
    grant = details_body("acquisition" => { "permission" => { "state" => "allowed", "measurement" => true, "sharing" => true },
      "last_touch" => { "observed_at" => 2.minutes.ago.iso8601, "gclid" => "old" } })
    post_details grant
    assert_response :ok
    post_details details_body("acquisition" => { "permission" => { "state" => "withdrawn", "observed_at" => 1.minute.ago.iso8601 } })
    assert_response :ok
    post_details grant
    assert_response :unprocessable_entity
    assert_not AdConversions.measurement_permitted?(@lead.reload)
    assert_nil @lead.metadata.dig("attribution", "gclid")
    @lead.update!(metadata: { "acquisition" => { "permission" => { "state" => "allowed", "measurement" => false, "sharing" => false } } })
    post_details grant
    assert_response :unprocessable_entity
    assert_not AdConversions.measurement_permitted?(@lead.reload)
  end

  test "latest visits survive delayed retries and newer visits replace complete snapshots" do
    permission = { "state" => "allowed", "measurement" => true, "sharing" => true, "observed_at" => 3.minutes.ago.iso8601 }
    payload = lambda do |at, click, campaign|
      details_body("acquisition" => { "permission" => permission,
        "last_touch" => { "observed_at" => at.iso8601, "gclid" => click, "utm_campaign" => campaign },
        "last_non_direct_touch" => { "observed_at" => at.iso8601, "fbclid" => click, "utm_campaign" => campaign } })
    end
    old = payload.call(2.minutes.ago, "old", "old-campaign")
    fresh = payload.call(1.minute.ago, "fresh", "fresh-campaign")
    [ old, fresh, old ].each { |body| post_details body; assert_response :ok }
    %w[last_touch last_non_direct_touch].each do |key|
      assert_equal "fresh-campaign", @lead.reload.metadata.dig("acquisition", key, "utm_campaign")
    end
    assert_equal "fresh", @lead.metadata.dig("attribution", "fbclid")
    post_details details_body("acquisition" => { "permission" => permission,
      "last_non_direct_touch" => { "observed_at" => Time.current.iso8601, "utm_source" => "google" } })
    assert_response :ok
    assert_nil @lead.reload.metadata.dig("attribution", "fbclid")
    assert_nil @lead.metadata.dig("attribution", "utm_campaign")
  end

  test "a missing first touch can capture a later genuine permission-allowed observation" do
    post_details details_body("acquisition" => { "permission" => { "state" => "allowed" }, "first_touch" => { "observed_at" => Time.current.iso8601, "unknown_reason" => "unavailable" } })
    assert_response :ok
    observed = Time.current.iso8601
    post_details details_body("acquisition" => { "permission" => { "state" => "allowed" },
      "first_touch" => { "observed_at" => observed, "fbclid" => "newly-observed", "unknown_reason" => "consent_granted_late" } })
    assert_response :ok
    assert_equal "newly-observed", @lead.reload.metadata.dig("acquisition", "first_touch", "fbclid")
    assert_equal Time.iso8601(observed).utc.iso8601, @lead.metadata.dig("acquisition", "first_touch", "observed_at")
  end

  test "unknown submission id is 404" do
    post_details details_body("submission_id" => SecureRandom.uuid)
    assert_response :not_found
    assert_equal({ "error" => "not_found" }, response.parsed_body)
  end

  test "a lead older than 24 hours is 410" do
    @lead.update_columns(received_at: 25.hours.ago, created_at: 25.hours.ago)
    post_details details_body
    assert_response :gone
    assert_equal({ "error" => "expired" }, response.parsed_body)
  end

  test "out-of-range values map to their fields" do
    post_details details_body("trip" => { "month" => 13 }, "party" => { "size" => 99 })
    assert_response :bad_request
    assert_equal "validation", response.parsed_body["error"]
    assert_equal "invalid", response.parsed_body["fields"]["trip.month"]
    assert_equal "invalid", response.parsed_body["fields"]["party.size"]
  end

  test "unknown budget band maps to its field" do
    post_details details_body("trip" => { "budget_band" => "millions" })
    assert_response :bad_request
    assert_equal "invalid", response.parsed_body["fields"]["trip.budget_band"]
  end

  test "wrong schema is a 400 bad_request" do
    post_details details_body("schema" => "sherpa.inquiry.v2")
    assert_response :bad_request
  end

  test "bad site key is 403 and bad relay signature is 401" do
    post_details details_body, headers: { "X-Sherpa-Site-Key" => "nope" }
    assert_response :forbidden

    raw = JSON.generate(details_body)
    post "/api/v1/leads/intake/details", params: raw,
      headers: { "CONTENT_TYPE" => "application/json", "X-Sherpa-Signature" => "t=1,v1=nope" }
    assert_response :unauthorized
  end

  test "relay mode works without an origin" do
    raw = JSON.generate(details_body)
    timestamp = Time.current.to_i
    digest = OpenSSL::HMAC.hexdigest("SHA256", @relay_secret, "#{timestamp}.#{raw}")
    post "/api/v1/leads/intake/details", params: raw,
      headers: { "CONTENT_TYPE" => "application/json", "X-Sherpa-Signature" => "t=#{timestamp},v1=#{digest}" }
    assert_response :ok
  end
  test "replay recovers details notification after queue failure" do
    LeadNotificationJob.stub(:perform_later, ->(*) { raise "queue unavailable" }) do
      post_details details_body
      assert_response :ok
    end
    assert_equal [ "lead.details_added" ], @lead.lead_notifications.pluck(:event)
    assert_no_difference([ "Note.count", "LeadNotification.count" ]) do
      assert_enqueued_with(job: LeadNotificationJob) { post_details details_body }
    end
    assert_response :ok
  end

  test "outbox failure rolls back details and note" do
    LeadNotification.stub(:new, ->(*) { raise "outbox unavailable" }) do
      assert_no_difference("Note.count") do
        assert_raises(RuntimeError) { post_details details_body }
      end
    end
    assert_nil @lead.reload.travel_month
  end

  test "conversion before lock rejects stale details without writing" do
    stale = Lead.find(@lead.id)
    @lead.convert_to_client!
    Lead.stub(:find_by, stale) do
      assert_no_difference([ "Note.count", "LeadNotification.count" ]) do
        post_details details_body
      end
    end
    assert_response :unprocessable_entity
    assert_equal "converted", response.parsed_body["error"]
    assert_nil @lead.reload.travel_month
  end

  test "archived leads reject details without writing" do
    @lead.archive!
    assert_no_difference([ "Note.count", "LeadNotification.count" ]) do
      post_details details_body
    end
    assert_response :unprocessable_entity
    assert_equal "archived", response.parsed_body["error"]
    assert_nil @lead.reload.travel_month
  end

  test "model validation failure returns a structured response" do
    @lead.update_column(:name, "")
    assert_no_difference([ "Note.count", "LeadNotification.count" ]) do
      post_details details_body
    end
    assert_response :unprocessable_entity
    assert_equal "validation", response.parsed_body["error"]
    assert_equal "invalid", response.parsed_body["fields"]["name"]
    assert_nil @lead.reload.travel_month
  end

  def tag_ad_lead!
    @lead.update!(source: "meta_ads", campaign_name: "sh_us_cold_cbo", metadata: { "attribution" => {
      "utm_source" => "ig", "utm_medium" => "paid", "utm_campaign" => "sh_us_cold_cbo",
      "campaign_id" => "52666579688338", "ad_id" => "52670563689538", "utm_content" => "hook-b2-01"
    } })
    @lead.metadata["attribution"].dup
  end

  test "details qualification answers keep the intake attribution and store bands honestly" do
    attribution = tag_ad_lead!
    post_details({
      "schema" => "sherpa.inquiry.details.v1",
      "submission_id" => @submission_id,
      "trip" => { "timing_window" => "3_to_6_months", "timing_label" => "Later this year", "intent" => "cultural_tour",
        "intent_label" => "Culture trip" },
      "party" => { "size_band" => "3_4", "size_label" => "Three or four of us" },
      "attribution" => { "utm_source" => "facebook", "utm_medium" => "paid_social", "campaign_id" => "999", "ad_id" => "998" },
      "page" => { "url" => "https://www.sherpaholidays.com/pages/contact?utm_source=facebook&utm_medium=paid&ad_id=997" }
    })
    assert_response :ok
    @lead.reload
    assert_equal attribution, @lead.metadata["attribution"]
    assert_equal [ "meta_ads", "sh_us_cold_cbo" ], [ @lead.source, @lead.campaign_name ]
    assert_equal "Meta ads · sh_us_cold_cbo · campaign 52666579688338 · ad 52670563689538 · utm_content=hook-b2-01",
      Class.new { include LeadsHelper }.new.lead_source_label(@lead)
    assert_nil @lead.party_size
    assert_equal [ "3_4", "3 to 4 travelers" ], [ @lead.party_size_band, @lead.party_size_band_label ]
    assert_equal [ "3_to_6_months", "In 3 to 6 months" ], [ @lead.timing_window, @lead.timing_window_label ]
    assert_equal false, @lead.timing_unknown
    assert_equal [ "cultural_tour", "Private cultural and sightseeing tour (hotel-based)" ], [ @lead.trip_intent, @lead.trip_intent_label ]
    assert_not_includes @lead.metadata.to_json, "Later this year"
    assert_not_includes @lead.metadata.to_json, "Culture trip"
    assert_not_includes @lead.metadata.to_json, "Three or four of us"
  end

  test "explicit party size and travel dates on details win over the dropdown bands" do
    post_details({
      "schema" => "sherpa.inquiry.details.v1",
      "submission_id" => @submission_id,
      "trip" => { "timing_window" => "not_sure", "month" => 4, "year" => 2027 },
      "party" => { "size_band" => "3_4", "size" => 3 }
    })
    assert_response :ok
    @lead.reload
    assert_equal [ 3, 4, 2027 ], [ @lead.party_size, @lead.travel_month, @lead.travel_year ]
    assert_nil @lead.timing_unknown
    assert_equal "3_4", @lead.party_size_band
    assert_equal "3 travelers · April 2027", Class.new { include ActionView::Helpers::TextHelper, RecordsHelper }.new.lead_party_and_when(@lead)
  end

  test "an approximate timing window or size band shows only when no exact answer exists" do
    post_details({
      "schema" => "sherpa.inquiry.details.v1",
      "submission_id" => @submission_id,
      "trip" => { "timing_window" => "within_3_months" },
      "party" => { "size_band" => "5_8" }
    })
    assert_response :ok
    helper = Class.new { include ActionView::Helpers::TextHelper, RecordsHelper }.new
    @lead.reload
    assert_equal "5 to 8 travelers · Within the next 3 months", helper.lead_party_and_when(@lead)

    post_details({ "schema" => "sherpa.inquiry.details.v1", "submission_id" => @submission_id, "trip" => { "month" => 10, "year" => 2027 } })
    assert_response :ok
    assert_equal "5 to 8 travelers · October 2027", helper.lead_party_and_when(@lead.reload)
  end

  test "an unknown details dropdown answer is a 400 that changes nothing" do
    attribution = tag_ad_lead!
    metadata = @lead.reload.metadata
    assert_no_difference("Note.count") do
      post_details({
        "schema" => "sherpa.inquiry.details.v1",
        "submission_id" => @submission_id,
        "trip" => { "timing_window" => "3_to_6_months", "intent" => "spaceflight" },
        "party" => { "size_band" => "3_4", "size_label" => "x" * 121 }
      })
    end
    assert_response :bad_request
    assert_equal({ "trip.intent" => "invalid" }, response.parsed_body["fields"])
    @lead.reload
    assert_equal metadata, @lead.metadata
    assert_equal attribution, @lead.metadata["attribution"]
    assert_nil @lead.timing_unknown
  end

  test "the 11th details post from one address in 10 minutes gets 429 with retry-after" do
    leads = 11.times.map do |n|
      id = SecureRandom.uuid
      Lead.create!(name: "Guest #{n}", email: "guest#{n}@example.com", source: "website_form",
        external_ref: "website_form:#{id}", received_at: Time.current)
      id
    end
    leads.first(10).each do |id|
      post_details details_body("submission_id" => id)
      assert_response :ok
    end
    post_details details_body("submission_id" => leads.last)
    assert_response :too_many_requests
    assert_equal "rate_limited", response.parsed_body["error"]
    assert response.headers["Retry-After"].to_i.positive?
  end

  test "the 11th details post for one sender email in an hour gets 429 from any address" do
    10.times do |n|
      post_details details_body("party" => { "size" => 1 + (n % 4) }), headers: { "X-Forwarded-For" => "203.0.113.#{n + 1}" }
      assert_response :ok
    end
    post_details details_body, headers: { "X-Forwarded-For" => "203.0.113.200" }
    assert_response :too_many_requests
    assert_equal "rate_limited", response.parsed_body["error"]
    assert response.headers["Retry-After"].to_i.positive?

    other_id = SecureRandom.uuid
    Lead.create!(name: "Other Guest", email: "other@example.com", source: "website_form",
      external_ref: "website_form:#{other_id}", received_at: Time.current)
    post_details details_body("submission_id" => other_id), headers: { "X-Forwarded-For" => "203.0.113.200" }
    assert_response :ok
  end
end
