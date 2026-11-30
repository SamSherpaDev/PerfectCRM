require "test_helper"

class WeeklyReportMailerTest < ActionMailer::TestCase
  setup do
    travel_to Time.zone.local(2026, 9, 21, 7)
    @old_allowlist = ENV["ALLOWED_GOOGLE_EMAILS"]
    ENV["ALLOWED_GOOGLE_EMAILS"] = "owner@example.com, other@example.com"
  end

  teardown do
    ENV["ALLOWED_GOOGLE_EMAILS"] = @old_allowlist
  end

  test "last week's numbers go to the captain in text and html" do
    lead = Lead.create!(name: "Ama Dorje", source: "google_ads", campaign_name: "ebc_search",
      received_at: Time.zone.local(2026, 9, 15, 10), trip_title: "Everest Base Camp", placement: "trip_page")
    AdSpend.record!(week_start: Date.new(2026, 9, 14), source: "google_ads", campaign_name: "ebc_search", amount_dollars: "126")

    mail = WeeklyReportMailer.weekly
    assert_equal [ "owner@example.com" ], mail.to
    assert_equal "SherpaHolidays ads, Sep 14-20: 1 inquiry, 0 qualified, 0 booked", mail.subject
    text = mail.text_part.body.decoded
    assert_includes text, "Goal: 10 travelers by Dec 31, 2026. So far 0. Need 0.7 a week for 15 weeks."
    assert_includes text, "Google ebc_search: $126 spend | 1 inq | 0 qual | 0 your fit | 0 quoted | 0 booked | $126/inq"
    assert_includes text, "Meta: - spend | 0 inq"
    assert_includes text, "Paid total: $126 spend | 1 inq"
    assert_includes text, "All sources: 1 inq | 0 qual | 0 your fit | 0 quoted | 0 booked\n"
    assert_includes text, "Everest Base Camp: 1 inq, 0 qual, 0 booked"
    assert_includes text, "Came in from: trip page 1"
    assert_includes text, "1 inquiry waiting over 24 h"
    assert_includes text, "http://example.com/leads/#{lead.id}"
    html = mail.html_part.body.decoded
    assert_includes html, "SherpaHolidays ads, week of Sep 14-20"
    assert_includes html, "Google ebc_search"
    [ text, html, mail.subject ].each { |part| assert_not_includes part, "\u2014" }
  end

  test "the spam check line shows caught spam next to real inquiries in both formats, beside the held-back and trap lines" do
    Lead.create!(name: "Ama Dorje", source: "google_ads", received_at: Time.zone.local(2026, 9, 15, 10))
    Lead.create!(name: "Spam One", source: "website_form", received_at: Time.zone.local(2026, 9, 16, 10)).mark_as_spam!
    mail = WeeklyReportMailer.weekly
    [ mail.text_part.body.decoded, mail.html_part.body.decoded ].each do |part|
      assert_not_includes part, "Spam check"
      assert_includes part, "Held back as suspected spam: 1"
    end

    caught = Lead.create!(name: "Bot", source: "website_form", received_at: Time.zone.local(2026, 9, 16, 11),
      archived_at: Time.current, spam_marked_at: Time.current, tag_list: Lead::SUSPECTED_SPAM_TAG,
      metadata: { "suspicion_hits" => %w[honeypot] })
    caught.activity_events.create!(kind: "spam_review", summary: "Automatically archived as spam", occurred_at: caught.received_at,
      metadata: { "verdict" => "spam", "actor" => "automation" })
    mail = WeeklyReportMailer.weekly
    line = "Spam check: 1 caught as spam by the rules, 1 real inquiry. A real inquiry caught by mistake can be put back from Leads, Archived."
    text = mail.text_part.body.decoded
    html = mail.html_part.body.decoded
    assert_includes text, "#{line}\n"
    assert_includes html, line
    assert_includes html, %(href="http://example.com/leads?tab=archived")
    [ text, html ].each do |part|
      assert_includes part, "Held back as suspected spam: 2"
      assert_includes part, "Caught by the hidden trap field: 1"
    end
  end

  test "Monday report displays owner fit beside unchanged qualified counts in both formats" do
    Lead.create!(name: "Owner reviewed", source: "google_ads", owner_fit_at_inquiry: "possible",
      received_at: Time.zone.local(2026, 9, 15))
    mail = WeeklyReportMailer.weekly
    assert_includes mail.subject, "0 qualified"
    assert_includes mail.text_part.body.decoded, "1 inq | 0 qual | 1 your fit"
    html = Nokogiri::HTML(mail.html_part.body.decoded)
    assert_equal [ "Qual", "Your fit" ], html.css("thead th").map(&:text)[3, 2]
    google = html.css("tbody tr").find { |tr| tr.css("td").first.text.include?("Google") }
    assert_equal [ "0", "1" ], google.css("td").map(&:text)[3, 2]
    [ mail.text_part, mail.html_part ].each do |part|
      assert_includes part.body.decoded, "your Strong or Possible judgment for inquiries received this week, no reply required"
    end
  end

  test "asks for spend when the week has none and honors a saved recipient" do
    Setting.current.update!(weekly_report_recipient: "Reports@Example.com")

    mail = WeeklyReportMailer.weekly
    assert_equal [ "reports@example.com" ], mail.to
    assert_includes mail.text_part.body.decoded, "Spend not entered for this week yet."
  end

  test "both mail formats separate personal and automatic speed" do
    lead = Lead.create!(name: "Demo inquiry", source: "website_form", received_at: Time.zone.local(2026, 9, 15, 10))
    thread = Conversation.create!(linkable: lead, subject: "Trip")
    automatic = thread.messages.create!(direction: "out", status: "sent", subject: "Trip",
      to_addrs: "demo@example.com", text_body: "Welcome", sent_at: lead.received_at + 1.minute)
    AutomaticFirstReply.create!(lead: lead, message: automatic, email: "demo@example.com")
    mail = WeeklyReportMailer.weekly
    [ mail.text_part, mail.html_part ].each do |part|
      assert_includes part.body.decoded, "Personal replies: 0 | median first reply no replies yet | 1 inquiry waiting over 24 h"
      assert_includes part.body.decoded, "Automatic first replies: 1 | median 1 min"
    end

    thread.messages.create!(direction: "out", status: "sent", subject: "Trip",
      to_addrs: "demo@example.com", text_body: "Let's talk", sent_at: lead.received_at + 3.hours)
    mail = WeeklyReportMailer.weekly
    [ mail.text_part, mail.html_part ].each do |part|
      assert_includes part.body.decoded, "Personal replies: 1 | median first reply 3 h | 0 inquiries waiting over 24 h"
      assert_includes part.body.decoded, "Automatic first replies: 1 | median 1 min"
    end
  end
  test "booked values flags and missing campaign spend render in both formats without ROAS" do
    lead = Lead.create!(name: "Booker", source: "meta_ads", campaign_name: "social",
      perfectbook_contact_id: 42, received_at: Time.zone.local(2026, 9, 15))
    seen = Time.zone.local(2026, 9, 17)
    booking = PerfectBook::Booking.create!(perfectbook_id: 1, perfectbook_contact_id: 42, status: "confirmed",
      party_size: 2, paid_minor: 50_000, total_minor: 700_000, first_paid_at: seen, synced_at: seen)
    BookingInquiryBinding.link!(booking, lead: lead, actor: "test", evidence: "Reviewed booking")
    mail = WeeklyReportMailer.weekly
    [ mail.text_part, mail.html_part ].each do |part|
      body = part.body.decoded
      assert_includes body, "$7,000 booked value"
      assert_includes body, "-/booking"
      assert_includes body, "ROAS -"
      assert_includes body, "Spend not entered for: Meta social."
      assert_includes body, "Flags:"
      assert_includes body, "Next review: Oct 10, 2026"
    end
    AdSpend.record!(week_start: Date.new(2026, 9, 14), source: "meta_ads", campaign_name: "social", amount_dollars: "200")
    mail = WeeklyReportMailer.weekly
    [ mail.text_part, mail.html_part ].each { |part| assert_includes part.body.decoded, "$200/booking" }
  end

  test "a rounded zero pace does not claim the goal is reached and unknown years omit the goal" do
    seen = Time.zone.local(2026, 1, 6)
    PerfectBook::Booking.create!(perfectbook_id: 1, perfectbook_contact_id: 99, status: "confirmed", party_size: 9,
      paid_minor: 50_000, first_paid_at: seen, synced_at: seen)
    mail = WeeklyReportMailer.weekly(week_start: Date.new(2026, 1, 5))
    [ mail.text_part, mail.html_part ].each do |part|
      assert_includes part.body.decoded, "So far 9."
      assert_not_includes part.body.decoded, "Goal reached"
    end
    mail = WeeklyReportMailer.weekly(week_start: Date.new(2028, 1, 3))
    [ mail.text_part, mail.html_part ].each { |part| assert_not_includes part.body.decoded, "Goal:" }
  end

  test "Monday email includes an authoritative date-only booking" do
    lead = Lead.create!(name: "Date-only", source: "google_ads", perfectbook_contact_id: 88,
      received_at: Time.zone.local(2026, 9, 15))
    booking = PerfectBook::Booking.create!(perfectbook_id: 88, perfectbook_contact_id: 88,
      first_received_on: Date.new(2026, 9, 17), first_received_precision: "date", paid_minor: 50_000,
      total_minor: 700_000, currency: "USD", party_size: 3, status: "confirmed", synced_at: Time.current)
    BookingInquiryBinding.link!(booking, lead: lead, actor: "test", evidence: "Reviewed date")
    mail = WeeklyReportMailer.weekly
    assert_includes mail.subject, "1 booked"
    assert_includes mail.text_part.body.decoded, "1 booked"
    assert_nil booking.reload.first_received_at
    assert_nil booking.first_paid_at
  end
end
