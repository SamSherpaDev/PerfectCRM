require "test_helper"

class LeadsTest < ActiveSupport::TestCase
  test "only kid supplies the relay caller name" do
    secret = "test-secret"
    signature = Leads.sign_relay_body("{}", secret)
    assert_equal "relay", Leads.verify_relay_signature("{}", "#{signature},k=panda", secret: secret)
    assert_equal "panda", Leads.verify_relay_signature("{}", "#{signature},kid=panda", secret: secret)
    assert_nil Leads.verify_relay_signature("{}", "#{signature},invalid", secret: secret)
  end

  test "suspicion_hits auto-archives honeypot, fast submits, and any two soft signs; one soft sign or flag-only signs only flag" do
    score, hits = Leads.suspicion_hits(name: "Anna Lindqvist", email: "anna@example.com", message: "Spring trek", seconds_to_submit: 12.4)
    assert_equal [ 0, [] ], [ score, hits ]
    assert_not Leads.auto_archive?(hits)

    score, hits = Leads.suspicion_hits(name: "Anna Lindqvist", email: "anna@example.com", message: "Spring trek", seconds_to_submit: nil)
    assert_equal [ 0, [] ], [ score, hits ]

    score, hits = Leads.suspicion_hits(name: "Annalindqvist", email: "annalindqvist@example.com", message: "Spring trek", seconds_to_submit: 12.4)
    assert_equal [ 25, [ :name_matches_email ] ], [ score, hits ]
    assert_not Leads.auto_archive?(hits)

    score, hits = Leads.suspicion_hits(name: "Annalindqvist", email: "annalindqvist@mailinator.com", message: "Spring trek", seconds_to_submit: 12.4)
    assert_equal [ 50, [ :name_matches_email, :disposable_domain ] ], [ score, hits ]
    assert Leads.auto_archive?(hits)
    assert_equal "Name matches email, Disposable email domain", Leads.spam_reason(hits)

    score, hits = Leads.suspicion_hits(name: "Anna Lindqvist", email: "anna@example.com", message: "Spring trek", seconds_to_submit: 12.4,
      delivery: [ :timing_missing, "automated_client", :timing_missing ])
    assert_equal [ 50, [ :timing_missing, :automated_client ] ], [ score, hits ]
    assert_not Leads.auto_archive?(hits.map(&:to_s)), "flag-only signs never archive"
    assert_equal "No form timing sent, Sent by a script or automated browser", Leads.spam_reason(hits)
    assert_not Leads.auto_archive?(%w[timing_missing automated_client gibberish_message name_matches_email])
    assert_not Leads.auto_archive?(%w[timing_mismatch name_matches_email]), "a stale send stamp never archives"
    assert Leads.auto_archive?(%w[automated_client timing_mismatch name_matches_email disposable_domain])
    assert_not Leads.auto_archive?(%w[name_matches_email name_matches_email]), "one sign counted twice is still one sign"
    assert_not Leads.auto_archive?(nil)

    score, hits = Leads.suspicion_hits(name: "Anna Lindqvist", email: "anna@example.com", message: "Spring trek", seconds_to_submit: 1.5)
    assert_equal [ 25, [ :too_fast ] ], [ score, hits ]
    assert Leads.auto_archive?(hits)
    assert_equal "Submitted under 3s", Leads.spam_reason(hits)

    score, hits = Leads.suspicion_hits(name: "Anna Lindqvist", email: "anna@example.com", message: "Spring trek", seconds_to_submit: 12.4, honeypot: "x")
    assert_equal [ 25, [ :honeypot ] ], [ score, hits ]
    assert Leads.auto_archive?(hits.map(&:to_s))
    assert_equal "Hidden field filled", Leads.spam_reason(hits)
  end

  test "suspicion_hits counts each link once, flagging only more than two" do
    two = "See https://www.sherpaholidays.com/a and www.sherpaholidays.com/b"
    assert_equal [ 0, [] ], Leads.suspicion_hits(name: "Anna Lindqvist", email: "anna@example.com", message: two, seconds_to_submit: 12.4)

    three = "Our plan is in these, please read them: #{two} and http://example.com/c"
    assert_equal [ 25, [ :many_links ] ], Leads.suspicion_hits(name: "Anna Lindqvist", email: "anna@example.com", message: three, seconds_to_submit: 12.4)

    bare = "#{two} and http://example.com/c"
    score, hits = Leads.suspicion_hits(name: "Anna Lindqvist", email: "anna@example.com", message: bare, seconds_to_submit: 12.4)
    assert_equal [ 50, [ :many_links, :link_only ] ], [ score, hits ]
    assert Leads.auto_archive?(hits)
  end

  test "every spam sign has a plain label" do
    signs = %i[honeypot too_fast many_links name_matches_email link_only advert_message repeated_message gibberish_name
      gibberish_message disposable_domain timing_missing timing_mismatch automated_client]
    assert_equal signs.map(&:to_s).sort, Leads::SPAM_HIT_LABELS.keys.sort
  end
end

class LeadsRateLimitTest < ActiveSupport::TestCase
  self.use_transactional_tests = false

  setup do
    LeadRateLimitEntry.delete_all
  end

  teardown do
    LeadRateLimitEntry.delete_all
  end

  test "concurrent admissions cannot exceed the window limit" do
    now = Time.current
    9.times { assert_nil Leads.rate_limit_exceeded?("concurrent", limit: 10, window: 600, now: now) }
    ready = Queue.new
    start = Queue.new
    workers = 2.times.map do
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          ready << true
          start.pop
          Leads.rate_limit_exceeded?("concurrent", limit: 10, window: 600, now: now)
        end
      end
    end
    2.times { ready.pop }
    2.times { start << true }
    results = workers.map(&:value)
    assert_equal 1, results.count(nil)
    assert_equal 1, results.count { |result| result.is_a?(Integer) && result.positive? }
    assert_equal 10, LeadRateLimitEntry.where(key: "concurrent").count
    assert_nil Leads.rate_limit_exceeded?("concurrent", limit: 10, window: 600, now: now + 601)
    assert_equal 1, LeadRateLimitEntry.where(key: "concurrent").count
  end
end
