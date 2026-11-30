require "test_helper"

class LeadsSpamSignalsTest < ActiveSupport::TestCase
  Signals = Leads::SpamSignals
  REAL_MESSAGE = "Two of us, first time in Nepal, thinking spring. Is the Everest base camp trek right for beginners?"

  def content(name: "Anna Lindqvist", email: "anna@example.com", message: REAL_MESSAGE)
    Signals.content_hits(name: name, email: email, message: message)
  end

  test "an ordinary inquiry raises no sign" do
    assert_empty content
    assert_empty content(message: "")
    assert_empty content(name: "Seán O'Brien-McDonald", message: nil)
    assert_empty Signals.delivery_hits(email: "anna@example.com", message: REAL_MESSAGE, received_at: Time.current,
      timing: form_timing, user_agent: IntakeFormSend::BROWSER_AGENT)
  end

  test "link_only: an outside link with next to nothing written around it" do
    assert_equal [ :link_only ], content(message: "https://cheap-deals.example/win")
    assert_equal [ :link_only ], content(message: "check this www.cheap-deals.example/offer now")
    assert_equal [ :link_only ], content(message: "cheap-deals.example/offer")
    assert_empty content(message: "#{REAL_MESSAGE} We saw it on https://blog.example/everest-guide")
    assert_empty content(message: "https://www.sherpaholidays.com/products/everest-base-camp")
    assert_empty content(message: "This one: sherpaholidays.com/pages/contact")
    assert_empty content(message: "Dates 24/7 or 10/12, a.m./p.m. either way")
  end

  test "advert_message: sales wording outweighs trip talk, or one sales phrase rides an outside link" do
    advert = "We offer SEO and web design. Boost your traffic and get on the first page of Google."
    assert_equal [ :advert_message ], content(message: advert)
    assert_equal [ :advert_message ], content(message: "Free audit of your online presence at https://agency.example/audit for every new client this month")
    assert_empty content(message: "Does your business run private tours? We offer to pay the deposit now for our family trek to Everest in Nepal.")
    assert_empty content(message: "We provide our own gear. #{REAL_MESSAGE}")
    assert_empty content(message: "I found you through a search engine and want a trek in Nepal. Details at https://blog.example/our-plan")
    assert_empty content(message: "Seoul to Kathmandu flights, then a loan-free budget of 5k")
  end

  test "gibberish_name: random letters, never an ordinary or non-Latin name" do
    assert_equal [ :gibberish_name ], content(name: "kQzVbWpLmTrXnDfGh")
    assert_equal [ :gibberish_name ], content(name: "John xkcdvbnmqwrt")
    [ "Anna Lindqvist", "Hans Schwartzkopf", "Aleksandra Szczepanska", "Rhys Llywelyn", "DeAndre McDonald",
      "MARY ANN KNIGHT", "Pasang Lhamu Sherpa", "山田 太郎", "Zoë Müller", "J R R Tolkien" ].each do |name|
      assert_empty content(name: name), name
    end
  end

  test "gibberish_message: at least half the words are random letters" do
    assert_equal [ :gibberish_message ], content(message: "hGtRwQpLmNbVcXz")
    assert_equal [ :gibberish_message ], content(message: "qwrtpsdfghjkl zxcvbnmlkjhg ok")
    assert_empty content(message: "The Knightsbridge group wants strengths and rhythms explained.")
    assert_empty content(message: "ok")
  end

  test "disposable_domain: the vendored list, its subdomains, and the built-in few" do
    %w[x@mailinator.com x@sub.mailinator.com x@tempmail.com x@YOPMAIL.com x@0-mail.com].each do |email|
      assert_equal [ :disposable_domain ], content(email: email), email
    end
    %w[anna@gmail.com anna@icloud.com anna@outlook.com anna@proton.me anna@example.com anna@mailinator.example.com].each do |email|
      assert_empty content(email: email), email
    end
    assert_operator Signals.disposable_domains.size, :>, 5_000
    assert_not Signals.disposable_domain?("")
    assert_not Signals.disposable_domain?(nil)
  end

  test "repeated_message: the same long message already sent by two other senders" do
    advert = "Hello, we are a leading provider and would love to talk about a partnership with you."
    Lead.create!(name: "One", email: "one@example.com", message: advert, received_at: 2.days.ago)
    assert_not Signals.repeated_message?(email: "three@example.com", message: advert)

    Lead.create!(name: "Two", email: "TWO@example.com", message: "#{advert.upcase}!!", received_at: 1.day.ago)
    assert Signals.repeated_message?(email: "three@example.com", message: advert)
    assert_not Signals.repeated_message?(email: "two@example.com", message: advert), "the sender's own copies do not count"
    assert_not Signals.repeated_message?(email: "three@example.com", message: "A different question about the same trek to Everest base camp.")
    assert_not Signals.repeated_message?(email: "three@example.com", message: advert, now: 40.days.from_now)

    short = "Please call me about Nepal"
    2.times { |n| Lead.create!(name: "Short #{n}", email: "short#{n}@example.com", message: short, received_at: 1.day.ago) }
    assert_not Signals.repeated_message?(email: "three@example.com", message: short), "short messages repeat honestly"

    hits = Signals.delivery_hits(email: "three@example.com", message: advert, received_at: Time.current, browser: false)
    assert_equal [ :repeated_message ], hits
    assert_empty Signals.delivery_hits(email: "three@example.com", message: advert, received_at: Time.current, browser: false, templated: true)
  end

  test "timing is checked against the server clock" do
    now = Time.zone.local(2026, 11, 15, 9, 0, 0)
    stamps = ->(started, submitted) { { "started_at" => started.utc.iso8601, "submitted_at" => submitted.utc.iso8601 } }

    assert_empty Signals.timing_hits(stamps.call(now - 40, now - 2), received_at: now)
    assert_empty Signals.timing_hits(stamps.call(now - 3.days, now + 9.minutes), received_at: now), "a slow fill and a clock a few minutes off are fine"
    assert_equal [ :timing_mismatch ], Signals.timing_hits(stamps.call(now - 2.hours - 40, now - 2.hours), received_at: now)
    assert_equal [ :timing_mismatch ], Signals.timing_hits(stamps.call(now + 11.minutes, now + 12.minutes), received_at: now)
    [ nil, {}, "soon", { "started_at" => "not-a-timestamp", "submitted_at" => now.iso8601 }, { "started_at" => now.iso8601 } ].each do |timing|
      assert_equal [ :timing_missing ], Signals.timing_hits(timing, received_at: now), timing.inspect
    end
  end

  test "automated_client: no browser name, or a script or automated browser" do
    [ nil, "", "curl/8.7.1", "python-requests/2.32.0", "Ruby", "node",
      "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) HeadlessChrome/141.0.0.0 Safari/537.36",
      "Mozilla/5.0 (compatible; SomeBot/1.0; +https://bot.example)",
      "Mozilla/5.0 (compatible; Googlebot/2.1; +http://www.google.com/bot.html)" ].each do |agent|
      assert Signals.automated_client?(agent), agent.inspect
    end
    [ IntakeFormSend::BROWSER_AGENT,
      "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/141.0.0.0 Safari/537.36",
      "Mozilla/5.0 (iPhone; CPU iPhone OS 18_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/22F76 [FBAN/FBIOS;FBAV/520.0.0;FBDV/iPhone15,3]",
      "Mozilla/5.0 (Linux; Android 15; Pixel 9) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/141.0.0.0 Mobile Safari/537.36 Instagram 390.0.0",
      "Mozilla/5.0 (Linux; Android 10; CUBOT X30) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/141.0.0.0 Mobile Safari/537.36" ].each do |agent|
      assert_not Signals.automated_client?(agent), agent
    end
  end

  test "browser-only signs never apply to a signed relay" do
    assert_equal [ :timing_missing, :automated_client ],
      Signals.delivery_hits(email: "anna@example.com", message: REAL_MESSAGE, received_at: Time.current, timing: nil, user_agent: "curl/8.7.1")
    assert_empty Signals.delivery_hits(email: "anna@example.com", message: REAL_MESSAGE, received_at: Time.current, timing: nil,
      user_agent: "n8n", browser: false)
  end
end
