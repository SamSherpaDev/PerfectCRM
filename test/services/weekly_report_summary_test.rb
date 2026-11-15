require "test_helper"

class WeeklyReportSummaryTest < ActiveSupport::TestCase
  WEEK = Date.new(2026, 9, 14)

  setup do
    travel_to Time.zone.local(2026, 9, 21, 7)
  end

  def inquiry(name, source: "google_ads", campaign: nil, at: Time.zone.local(2026, 9, 15, 10), **attrs)
    Lead.create!(name: name, source: source, campaign_name: campaign, received_at: at, **attrs)
  end

  def move(lead, to, at:, actor: :captain)
    travel_to(at) { Leads::Transition.call(lead, to: to, actor: actor) }
  end

  def row(summary, label)
    summary.rows.find { |candidate| candidate.label == label }
  end

  test "last complete week is the Monday to Sunday before today" do
    assert_equal WEEK, WeeklyReport::Summary.last_complete_week
    assert_equal WEEK, WeeklyReport::Summary.last_complete_week(today: Date.new(2026, 9, 27))
    assert_equal "Sep 14-20", WeeklyReport::Summary.week_label(WEEK)
    assert_equal "Sep 28-Oct 4", WeeklyReport::Summary.week_label(Date.new(2026, 9, 30))
  end

  test "owner spam is held back in Monday and monthly reports until restored" do
    lead = inquiry("Owner confirmed spam")
    lead.mark_as_spam!
    lead.update!(tag_list: "")
    summary = WeeklyReport::Summary.new(week_start: WEEK)
    assert_equal 0, summary.total.inquiries
    assert_equal 1, summary.suspected_spam_count
    assert_not_includes WeeklyReport::Monthly.new.eligible_leads, lead

    lead.mark_not_spam!
    summary = WeeklyReport::Summary.new(week_start: WEEK)
    assert_equal 1, summary.total.inquiries
    assert_equal 0, summary.suspected_spam_count
    assert_includes WeeklyReport::Monthly.new.eligible_leads, lead

    inquiry("Trap caught", at: Time.zone.local(2026, 9, 16, 12), metadata: { "suspicion_hits" => [ "honeypot" ] })
    inquiry("Trap caught earlier", at: Time.zone.local(2026, 9, 13, 12), metadata: { "suspicion_hits" => [ "honeypot" ] })
    inquiry("Fast only", at: Time.zone.local(2026, 9, 16, 12), metadata: { "suspicion_hits" => [ "too_fast" ] })
    assert_equal 1, WeeklyReport::Summary.new(week_start: WEEK).honeypot_caught_count
    assert_equal 2, Leads.honeypot_catches_count
  end

  test "spam watch sets the week's caught, marked, flagged and restored spam next to real inquiries" do
    inquiry("Real one")
    inquiry("Real two")
    watch = WeeklyReport::Summary.new(week_start: WEEK).spam_watch
    assert_equal [ 2, 0, 0, 0, 0 ], watch.to_a
    assert_not watch.any?

    caught = inquiry("Rule caught", archived_at: Time.current, spam_marked_at: Time.current, tag_list: Lead::SUSPECTED_SPAM_TAG)
    caught.activity_events.create!(kind: "spam_review", summary: "Automatically archived as spam", occurred_at: caught.received_at,
      metadata: { "verdict" => "spam", "actor" => "automation" })
    inquiry("Hand marked").mark_as_spam!
    inquiry("Flagged", tag_list: Lead::SUSPECTED_SPAM_TAG)
    inquiry("Test spam", is_test: true).mark_as_spam!
    inquiry("Earlier week spam", at: Time.zone.local(2026, 9, 10, 10)).mark_as_spam!
    restored = inquiry("Wrongly caught", archived_at: Time.current, spam_marked_at: Time.current, tag_list: Lead::SUSPECTED_SPAM_TAG)
    travel_to(Time.zone.local(2026, 9, 17, 9)) { restored.mark_not_spam! }
    later = inquiry("Restored after the week")
    later.mark_as_spam!
    travel_to(Time.zone.local(2026, 9, 23, 9)) { later.mark_not_spam! }

    watch = WeeklyReport::Summary.new(week_start: WEEK).spam_watch
    assert_equal({ real: 4, caught: 1, marked: 1, flagged: 1, restored: 1 }, watch.to_h)
    assert watch.any?
  end

  test "owner fit counts the week's eligible inquiries separately from qualification by source and campaign" do
    inquiry("Owner strong", campaign: "EBC", owner_fit_at_inquiry: "strong")
    inquiry("Owner possible", source: "meta_ads", owner_fit_at_inquiry: "possible", fit_band: "weak")
    inquiry("Owner weak", owner_fit_at_inquiry: "weak", fit_band: "strong")
    ai_only = inquiry("AI only", campaign: "EBC", fit_band: "strong")
    travel_to(Time.zone.local(2026, 9, 16)) { ai_only.mark_potential! }
    inquiry("Unpaid owner fit", source: "referral", owner_fit_at_inquiry: "possible")
    inquiry("Before week", at: Time.zone.local(2026, 9, 13, 23, 59), owner_fit_at_inquiry: "strong")
    inquiry("After week", at: Time.zone.local(2026, 9, 21), owner_fit_at_inquiry: "strong")
    inquiry("Test fit", is_test: true, owner_fit_at_inquiry: "strong")
    inquiry("Spam fit", tag_list: Lead::SUSPECTED_SPAM_TAG, owner_fit_at_inquiry: "strong")
    inquiry("Archived fit", owner_fit_at_inquiry: "strong").archive!
    AdSpend.record!(week_start: WEEK, source: "google_ads", campaign_name: "EBC", amount_dollars: "100")

    summary = WeeklyReport::Summary.new(week_start: WEEK)
    google = row(summary, "Google EBC")
    assert_equal [ 1, 1, 10_000 ], [ google.qualified, google.q_fit, google.cost_per_qualified ]
    assert_equal 1, summary.channel_total("meta_ads").q_fit
    assert_equal 2, summary.paid_total.q_fit
    assert_equal 3, summary.total.q_fit
    assert_equal 3, summary.q_fit
    assert_equal 1, summary.total.qualified
  end

  test "counts inquiries and qualified leads by channel and campaign with cost per inquiry" do
    strong = inquiry("Strong", campaign: "ebc_search", fit_band: "strong")
    inquiry("Weak", campaign: "ebc_search", fit_band: "weak")
    auto = inquiry("Auto chat", campaign: "ebc_search", fit_band: "possible")
    inquiry("Meta ask", source: "meta_ads", campaign: "social")
    inquiry("Form", source: "website_form")
    inquiry("Before the week", at: Time.zone.local(2026, 9, 13, 23))
    inquiry("Archived test").archive!
    inquiry("Spam", tag_list: Lead::SUSPECTED_SPAM_TAG)
    travel_to(Time.zone.local(2026, 9, 16, 9)) { strong.mark_potential! }
    move(auto, "chatting", at: Time.zone.local(2026, 9, 16, 9), actor: :automation)
    AdSpend.record!(week_start: WEEK, source: "google_ads", campaign_name: "ebc_search", amount_dollars: "126")
    AdSpend.record!(week_start: WEEK, source: "meta_ads", campaign_name: "social", amount_dollars: "140")

    summary = WeeklyReport::Summary.new(week_start: WEEK)
    google = row(summary, "Google ebc_search")
    assert_equal [ 12_600, 3, 1 ], [ google.spend_minor, google.inquiries, google.qualified ]
    assert_equal 4_200, google.cost_per_inquiry
    assert_equal 12_600, google.cost_per_qualified
    meta = row(summary, "Meta social")
    assert_equal [ 14_000, 1, 0 ], [ meta.spend_minor, meta.inquiries, meta.qualified ]
    assert_nil meta.cost_per_qualified
    assert_equal 1, row(summary, "Website form").inquiries
    assert_equal [ 5, 1, 26_600 ], [ summary.total.inquiries, summary.total.qualified, summary.total.spend_minor ]
    assert_equal [ 4, 6_650 ], [ summary.paid_total.inquiries, summary.paid_total.cost_per_inquiry ]
    assert_equal "5 inquiries, 1 qualified, 0 booked", summary.headline
    assert summary.spend_entered?
    assert_equal 1, summary.suspected_spam_count
  end

  test "campaign identity is exact and incomplete spend makes aggregate costs unknown" do
    inquiry("One", campaign: "EBC")
    inquiry("Two", campaign: "ebc")
    inquiry("Meta", source: "meta_ads", campaign: "social")
    AdSpend.record!(week_start: WEEK, source: "google_ads", campaign_name: "EBC", amount_dollars: "100")
    AdSpend.record!(week_start: WEEK, source: "google_ads", campaign_name: "ebc", amount_dollars: "120")

    summary = WeeklyReport::Summary.new(week_start: WEEK)
    assert_equal 10_000, row(summary, "Google EBC").spend_minor
    assert_equal 12_000, row(summary, "Google ebc").spend_minor
    assert_equal 1, row(summary, "Google EBC").inquiries
    assert_equal 1, row(summary, "Google ebc").inquiries
    assert_nil summary.paid_total.spend_minor
    assert_nil summary.paid_total.cost_per_inquiry
    assert_nil summary.paid_total.cost_per_qualified
    assert_nil summary.paid_total.cost_per_booking
    assert_nil summary.roas
    assert_not summary.spend_entered?
    assert_equal [ "Meta social" ], summary.missing_spend_labels
  end

  test "channel totals share campaign aggregation and cost rules" do
    inquiry("First", campaign: "search")
    inquiry("Second", campaign: "tour")
    inquiry("Other channel", source: "meta_ads")
    AdSpend.record!(week_start: WEEK, source: "google_ads", campaign_name: "search", amount_dollars: "100")
    AdSpend.record!(week_start: WEEK, source: "google_ads", campaign_name: "tour", amount_dollars: "50")

    summary = WeeklyReport::Summary.new(week_start: WEEK)
    google = summary.channel_total("google_ads")
    assert_equal [ 15_000, 2, 7_500 ], [ google.spend_minor, google.inquiries, google.cost_per_inquiry ]
    assert_nil summary.channel_total("meta_ads").spend_minor
    assert_nil summary.channel_total("youtube")
    assert_nil summary.channel_total("google_business_profile")

    inquiry("Missing spend", campaign: "unfunded")
    google = WeeklyReport::Summary.new(week_start: WEEK).channel_total("google_ads")
    assert_equal 3, google.inquiries
    assert_nil google.spend_minor
    assert_nil google.cost_per_inquiry
  end

  test "a quiet channel shows zero inquiries but unknown spend and cost" do
    google = WeeklyReport::Summary.new(week_start: WEEK).channel_total("google_ads")
    assert_equal 0, google.inquiries
    assert_nil google.spend_minor
    assert_nil google.cost_per_inquiry
  end

  test "a quiet week still lists both paid channels" do
    labels = WeeklyReport::Summary.new(week_start: WEEK).rows.map(&:label)
    assert_equal [ "Google", "Meta" ], labels
    assert_not WeeklyReport::Summary.new(week_start: WEEK).spend_entered?
  end

  test "deposits count as bookings for the lead's channel with travelers toward the goal" do
    lead = inquiry("Booker", source: "meta_ads", campaign: "social", fit_band: "strong", at: Time.zone.local(2026, 9, 1, 9))
    client = travel_to(Time.zone.local(2026, 9, 2, 9)) { lead.convert_to_client! }
    client.update!(perfectbook_contact_id: 42)
    seen = Time.zone.local(2026, 9, 17, 12)
    PerfectBook::Booking.create!(perfectbook_id: 1, perfectbook_contact_id: 42, trip_name: "Everest Base Camp",
      status: "confirmed", party_size: 2, paid_minor: 50_000, total_minor: 700_000, first_paid_at: seen, synced_at: seen)
    BookingInquiryBinding.link!(PerfectBook::Booking.find_by!(perfectbook_id: 1), lead: lead, actor: "test", evidence: "Reviewed booking")
    PerfectBook::Booking.create!(perfectbook_id: 2, perfectbook_contact_id: 42, trip_name: "Everest Base Camp",
      status: "cancelled", party_size: 3, paid_minor: 50_000, total_minor: 700_000, first_paid_at: seen, synced_at: seen)
    PerfectBook::Booking.create!(perfectbook_id: 3, perfectbook_contact_id: 99, trip_name: "Annapurna",
      status: "confirmed", party_size: 2, paid_minor: 50_000, first_paid_at: Time.zone.local(2026, 7, 10), synced_at: seen)
    AdSpend.record!(week_start: WEEK, source: "meta_ads", campaign_name: "social", amount_dollars: "350")

    summary = WeeklyReport::Summary.new(week_start: WEEK)
    meta = row(summary, "Meta social")
    assert_equal 1, meta.booked
    assert_equal 35_000, meta.cost_per_booking
    assert_equal 20.0, summary.roas
    assert_equal [ "Everest Base Camp", 1 ], summary.trips.first.then { |trip| [ trip.trip, trip.booked ] }
    year = summary.periods.last
    assert_equal [ "2026", 2, 4 ], [ year.label, year.booked, year.travelers ]
    assert_equal 4, summary.year_travelers
    assert_equal 15, summary.weeks_left_in_year
    assert_equal 0.4, summary.goal_pace
  end

  test "AI fit agreement counts only the captain's own calls" do
    worked = inquiry("Worked", fit_band: "strong")
    dropped = inquiry("Dropped", fit_band: "weak")
    missed = inquiry("Missed", fit_band: "weak")
    auto = inquiry("Auto", fit_band: "strong")
    move(worked, "quoted", at: Time.zone.local(2026, 9, 16, 9))
    travel_to(Time.zone.local(2026, 9, 16, 9)) { Leads::Transition.call(dropped, to: "lost", lost_reason: "not_a_fit") }
    move(missed, "chatting", at: Time.zone.local(2026, 9, 16, 9))
    move(auto, "chatting", at: Time.zone.local(2026, 9, 16, 9), actor: :automation)

    assert_equal({ agreed: 2, total: 3 }, WeeklyReport::Summary.new(week_start: WEEK).ai_agreement)
  end

  test "reply speed counts outbound mail and lists leads still waiting" do
    answered = inquiry("Answered", at: Time.zone.local(2026, 9, 15, 10))
    conversation = Conversation.create!(subject: "Everest", linkable: answered, last_message_at: Time.current)
    conversation.messages.create!(direction: "out", status: "sent", subject: "Re: Everest", to_addrs: "a@example.com",
      text_body: "Hello", sent_at: Time.zone.local(2026, 9, 15, 13))
    waiting = inquiry("Waiting", at: Time.zone.local(2026, 9, 18, 10))
    inquiry("Fresh", at: Time.zone.local(2026, 9, 20, 20))

    summary = WeeklyReport::Summary.new(week_start: WEEK)
    assert_equal 3.0, summary.median_first_reply_hours
    assert_equal [ waiting ], summary.waiting
    assert_equal 2, summary.unanswered_in_week
  end

  test "personal speed and waiting exclude automatic greetings and report them separately" do
    automatic_only = inquiry("Automatic only")
    answered = inquiry("Personal after automatic")
    manual_only = inquiry("Manual only")
    [ [ automatic_only, 15.minutes ], [ answered, 45.minutes ] ].each do |lead, delay|
      thread = Conversation.create!(linkable: lead, subject: "Trip")
      message = thread.messages.create!(direction: "out", status: "sent", subject: "Trip",
        to_addrs: "#{lead.id}@example.com", text_body: "Welcome", sent_at: lead.received_at + delay)
      AutomaticFirstReply.create!(lead: lead, message: message, email: "#{lead.id}@example.com")
    end
    [ [ answered, 2.hours ], [ manual_only, 4.hours ] ].each do |lead, delay|
      thread = Conversation.where(linkable: lead).first || Conversation.create!(linkable: lead, subject: "Trip")
      thread.messages.create!(direction: "out", status: "received", subject: "Trip",
        to_addrs: "#{lead.id}@example.com", text_body: "Personal reply", sent_at: lead.received_at + delay)
    end
    # Permanent reservations can outlive their message; NULL must not exclude all replies.
    AutomaticFirstReply.create!(email: "removed@example.com")
    Conversation.where(linkable: automatic_only).first.messages.create!(direction: "out", status: "failed",
      subject: "Trip", to_addrs: "failed@example.com", text_body: "Failed", sent_at: automatic_only.received_at + 1.hour)
    Conversation.where(linkable: manual_only).first.messages.create!(direction: "out", status: "sent",
      subject: "Earlier trip", to_addrs: "old@example.com", text_body: "Previous contact", sent_at: manual_only.received_at - 1.day)

    summary = WeeklyReport::Summary.new(week_start: WEEK)
    assert_equal 2, summary.personal_reply_count
    assert_equal 3.0, summary.median_first_reply_hours
    assert_equal 2, summary.automatic_reply_count
    assert_equal 0.5, summary.median_automatic_reply_hours
    assert_equal 1, summary.unanswered_in_week
    assert_equal [ automatic_only ], summary.waiting
  end

  test "automatic-only converted threads still have no personal reply" do
    lead = inquiry("Converted automatic only")
    thread = Conversation.create!(linkable: lead, subject: "Trip")
    automatic = thread.messages.create!(direction: "out", status: "sent", subject: "Trip",
      to_addrs: "converted@example.com", text_body: "Welcome", sent_at: lead.received_at + 1.minute)
    AutomaticFirstReply.create!(lead: lead, message: automatic, email: "converted@example.com")
    lead.convert_to_client!
    summary = WeeklyReport::Summary.new(week_start: WEEK)
    assert_nil summary.median_first_reply_hours
    assert_equal 0, summary.personal_reply_count
    assert_equal 1, summary.automatic_reply_count
    assert_empty summary.waiting
  end

  test "automatic reply metrics stay attributed to their inquiry after shared client conversion" do
    older = inquiry("Before automation", at: Time.zone.local(2026, 9, 15, 8))
    greeted = inquiry("After automation", at: Time.zone.local(2026, 9, 15, 10))
    thread = Conversation.create!(linkable: greeted, subject: "Trip")
    message = thread.messages.create!(direction: "out", status: "sent", subject: "Trip",
      to_addrs: "greeted@example.com", text_body: "Welcome", sent_at: greeted.received_at + 15.minutes)
    AutomaticFirstReply.create!(lead: greeted, message: message, email: "greeted@example.com")

    summary = WeeklyReport::Summary.new(week_start: WEEK)
    assert_equal 1, summary.automatic_reply_count
    assert_equal 0.25, summary.median_automatic_reply_hours

    client = older.convert_to_client!
    greeted.update!(existing_client: client)
    assert_equal client, greeted.convert_to_client!(expected_client_id: client.id)
    assert_equal client, thread.reload.linkable

    summary = WeeklyReport::Summary.new(week_start: WEEK)
    assert_equal 1, summary.automatic_reply_count
    assert_equal 0.25, summary.median_automatic_reply_hours
    assert_equal 0, summary.personal_reply_count
    assert_equal 2, summary.unanswered_in_week
  end

  test "notes and stage changes are not replies and old unanswered inquiries remain visible" do
    lead = inquiry("Details submitted")
    Note.create!(notable: lead, body: "Visitor filled in details")
    move(lead, "chatting", at: Time.zone.local(2026, 9, 16, 9))
    old = inquiry("Old unanswered", at: Time.zone.local(2026, 7, 1))
    summary = WeeklyReport::Summary.new(week_start: WEEK)
    assert_nil summary.median_first_reply_hours
    assert_equal [ old, lead ], summary.waiting
    assert_equal 1, summary.unanswered_in_week
  end

  test "only successful outbound email counts including conversations moved to the converted client" do
    lead = inquiry("Converted")
    client = lead.convert_to_client!
    conversation = Conversation.create!(subject: "Trip", linkable: client, last_message_at: Time.current)
    conversation.messages.create!(direction: "out", status: "failed", subject: "Failed", to_addrs: "a@example.com",
      text_body: "Hello", sent_at: Time.zone.local(2026, 9, 15, 11))
    assert_nil WeeklyReport::Summary.new(week_start: WEEK).median_first_reply_hours
    conversation.messages.create!(direction: "out", status: "sent", subject: "Reply", to_addrs: "a@example.com",
      text_body: "Hello", sent_at: Time.zone.local(2026, 9, 15, 13))
    assert_equal 3.0, WeeklyReport::Summary.new(week_start: WEEK).median_first_reply_hours
  end

  test "qualification counts leads currently marked Potential, dated by the current mark" do
    moved = inquiry("Owner chatting", fit_band: "strong")
    move(moved, "chatting", at: Time.zone.local(2026, 9, 16))
    move(moved, "quoted", at: Time.zone.local(2026, 9, 17))
    unmarked = inquiry("Unmarked", fit_band: "strong")
    travel_to(Time.zone.local(2026, 9, 16)) { unmarked.mark_potential! }
    unmarked.unmark_potential!
    valid = inquiry("Qualified", fit_band: "weak")
    travel_to(Time.zone.local(2026, 9, 16)) { valid.mark_potential! }
    later = inquiry("Marked next week")
    travel_to(Time.zone.local(2026, 9, 22)) { later.mark_potential! }
    assert_equal 1, WeeklyReport::Summary.new(week_start: WEEK).total.qualified
    assert_equal 1, WeeklyReport::Summary.new(week_start: WEEK + 7).total.qualified
  end

  test "the latest owner rejection supersedes an earlier positive judgment" do
    lead = inquiry("Rejected", fit_band: "strong")
    move(lead, "chatting", at: Time.zone.local(2026, 9, 16))
    travel_to(Time.zone.local(2026, 9, 17)) { Leads::Transition.call(lead, to: "lost", lost_reason: "not_a_fit") }
    assert_equal({ agreed: 0, total: 1 }, WeeklyReport::Summary.new(week_start: WEEK).ai_agreement)
  end

  test "unbound bookings stay unknown despite multiple converted inquiries" do
    original = inquiry("Original", source: "google_ads", campaign: "first")
    client = travel_to(Time.zone.local(2026, 9, 16)) { original.convert_to_client! }
    client.update!(perfectbook_contact_id: 42)
    returning = inquiry("Returning", source: "meta_ads", campaign: "return")
    returning.update!(converted_client: client, converted_at: Time.zone.local(2026, 9, 20))
    seen = Time.zone.local(2026, 9, 17)
    PerfectBook::Booking.create!(perfectbook_id: 1, perfectbook_contact_id: 42, status: "confirmed",
      party_size: 2, paid_minor: 50_000, total_minor: 700_000, first_paid_at: seen, synced_at: seen)
    summary = WeeklyReport::Summary.new(week_start: WEEK)
    assert_equal 0, row(summary, "Google first").booked
    assert_equal 1, summary.rows.find { |entry| entry.source.nil? }.booked
    assert_equal 0, row(summary, "Meta return").booked
  end

  test "returning leads without a campaign do not inherit the client's campaign" do
    original = inquiry("Original", source: "google_ads", campaign: "EBC", perfectbook_contact_id: 42)
    client = travel_to(Time.zone.local(2026, 9, 15)) { original.convert_to_client! }
    returning = inquiry("Returning", source: "meta_ads", perfectbook_contact_id: 42)
    travel_to(Time.zone.local(2026, 9, 16)) { returning.convert_to_client! }
    assert_equal client, returning.reload.converted_client
    assert_equal "EBC", client.reload.campaign_name
    seen = Time.zone.local(2026, 9, 17)
    PerfectBook::Booking.create!(perfectbook_id: 1, perfectbook_contact_id: 42, status: "confirmed",
      party_size: 2, paid_minor: 50_000, total_minor: 700_000, first_paid_at: seen, synced_at: seen)

    BookingInquiryBinding.link!(PerfectBook::Booking.find_by!(perfectbook_id: 1), lead: returning, actor: "test", evidence: "Reviewed returning inquiry")
    summary = WeeklyReport::Summary.new(week_start: WEEK)
    assert_equal 1, row(summary, "Meta").booked
    assert_equal 700_000, row(summary, "Meta").booked_value_minor
    assert_nil row(summary, "Meta EBC")
    assert_equal 0, row(summary, "Google EBC").booked
  end

  test "owner rejection survives automated reason changes and reopening" do
    lead = inquiry("Rejected", fit_band: "strong")
    travel_to(Time.zone.local(2026, 9, 16)) { Leads::Transition.call(lead, to: "lost", lost_reason: "not_a_fit") }
    event = lead.activity_events.find_by!(kind: "stage_change")
    assert_equal "not_a_fit", event.metadata["lost_reason"]
    travel_to(Time.zone.local(2026, 9, 17)) do
      Leads::Transition.call(lead, to: "lost", lost_reason: "dates", actor: :automation)
    end
    assert_equal({ agreed: 0, total: 1 }, WeeklyReport::Summary.new(week_start: WEEK).ai_agreement)
    move(lead, "chatting", at: Time.zone.local(2026, 9, 18), actor: :automation)
    assert_nil lead.reload.lost_reason
    assert_equal({ agreed: 0, total: 1 }, WeeklyReport::Summary.new(week_start: WEEK).ai_agreement)
  end

  test "legacy owner judgments use the current reason when no snapshot exists" do
    lead = inquiry("Legacy rejection", fit_band: "strong", status: "lost", lost_reason: "not_a_fit")
    lead.activity_events.create!(kind: "stage_change", summary: "Moved to Lost",
      occurred_at: Time.zone.local(2026, 9, 16), metadata: { "to" => "lost", "actor" => "captain" })
    assert_equal({ agreed: 0, total: 1 }, WeeklyReport::Summary.new(week_start: WEEK).ai_agreement)
  end

  test "AI agreement windows owner judgments instead of inquiry dates" do
    older = inquiry("Old inquiry recent call", at: Time.zone.local(2026, 7, 1), fit_band: "strong")
    expired = inquiry("Old call", at: Time.zone.local(2026, 7, 1), fit_band: "weak")
    future = inquiry("Future call", fit_band: "weak")
    move(older, "chatting", at: Time.zone.local(2026, 9, 16))
    move(expired, "chatting", at: Time.zone.local(2026, 8, 1))
    move(future, "chatting", at: Time.zone.local(2026, 9, 22))
    assert_equal({ agreed: 1, total: 1 }, WeeklyReport::Summary.new(week_start: WEEK).ai_agreement)
    travel_to(Time.zone.local(2026, 9, 22)) { Leads::Transition.call(older, to: "lost", lost_reason: "not_a_fit") }
    assert_equal({ agreed: 1, total: 1 }, WeeklyReport::Summary.new(week_start: WEEK).ai_agreement)
  end

  test "conversion judgments also use the report's four week window" do
    recent = inquiry("Recent conversion", at: Time.zone.local(2026, 7, 1), fit_band: "strong")
    expired = inquiry("Old conversion", at: Time.zone.local(2026, 7, 1), fit_band: "weak")
    future = inquiry("Future conversion", fit_band: "weak")
    travel_to(Time.zone.local(2026, 9, 16)) { recent.convert_to_client! }
    travel_to(Time.zone.local(2026, 8, 1)) { expired.convert_to_client! }
    travel_to(Time.zone.local(2026, 9, 22)) { future.convert_to_client! }
    assert_equal({ agreed: 1, total: 1 }, WeeklyReport::Summary.new(week_start: WEEK).ai_agreement)
  end

  test "every trip is listed and unknown timing is incomplete" do
    6.times do |i|
      inquiry("Trip #{i}", trip_title: "Trip #{i}", party_size: 2, timing_unknown: true)
    end
    inquiry("Complete", trip_title: "Seventh", party_size: 2, travel_month: 1)
    summary = WeeklyReport::Summary.new(week_start: WEEK)
    assert_equal 7, summary.trips.size
    assert_equal 1, summary.details_filled
  end

  test "goals milestones review dates and flags follow the approved schedule" do
    assert_equal 10, WeeklyReport::Summary.new(week_start: WEEK).travelers_goal
    assert_equal 100, WeeklyReport::Summary.new(week_start: Date.new(2027, 1, 4)).travelers_goal
    assert_nil WeeklyReport::Summary.new(week_start: Date.new(2028, 1, 3)).travelers_goal
    [ [ Date.new(2026, 10, 10), Date.new(2026, 10, 10) ],
      [ Date.new(2026, 10, 11), Date.new(2026, 10, 24) ],
      [ Date.new(2026, 10, 25), Date.new(2026, 11, 7) ],
      [ Date.new(2026, 11, 8), Date.new(2027, 1, 31) ],
      [ Date.new(2027, 2, 1), Date.new(2027, 2, 28) ],
      [ Date.new(2027, 2, 28), Date.new(2027, 2, 28) ] ].each do |today, expected|
      assert_equal expected, WeeklyReport::Summary.new(today: today).next_review
    end
    seen = Time.zone.local(2026, 10, 2)
    PerfectBook::Booking.create!(perfectbook_id: 1, perfectbook_contact_id: 99, status: "confirmed", party_size: 2,
      paid_minor: 50_000, first_paid_at: seen, synced_at: seen)
    summary = WeeklyReport::Summary.new(week_start: Date.new(2026, 9, 28), today: Date.new(2026, 10, 5))
    assert_equal({ deadline: Date.new(2026, 10, 31), target: 2, travelers: 2 }, summary.milestone)
    assert_includes summary.flags, "No spend entered for the week"
    lead = inquiry("Expensive", campaign: "EBC", fit_band: "strong")
    travel_to(Time.zone.local(2026, 9, 16)) { lead.mark_potential! }
    AdSpend.record!(week_start: WEEK, source: "google_ads", campaign_name: "EBC", amount_dollars: "301")
    flags = WeeklyReport::Summary.new(week_start: WEEK).flags
    assert_includes flags, "Google EBC cost per qualified inquiry over $300"
    assert_includes flags, "1 inquiry waiting over 24 h"
  end

  test "authoritative date-only receipts count in Pacific weeks instead of legacy sync dates" do
    lead = inquiry("Date-only booker", perfectbook_contact_id: 81)
    dates = [ WEEK - 1, WEEK, WEEK + 6, WEEK + 7 ]
    dates.each_with_index do |date, index|
      booking = PerfectBook::Booking.create!(perfectbook_id: 810 + index, perfectbook_contact_id: 81,
        first_received_on: date, first_received_precision: "date", first_paid_at: Time.zone.local(2026, 9, 16),
        paid_minor: 50_000, total_minor: 700_000, party_size: 3, status: "confirmed", synced_at: Time.current)
      BookingInquiryBinding.link!(booking, lead: lead, actor: "test", evidence: "Reviewed date")
    end
    summary = WeeklyReport::Summary.new(week_start: WEEK)
    google = row(summary, "Google")
    assert_equal 2, google.booked
    assert_equal 1_400_000, google.booked_value_minor
    assert_equal 9, summary.year_travelers
    assert_nil PerfectBook::Booking.find_by!(perfectbook_id: 811).first_received_at
  end
end
