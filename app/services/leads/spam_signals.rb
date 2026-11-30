# frozen_string_literal: true

module Leads
  # Soft spam signs for website inquiries (see docs/leads-intake.md,
  # "Bot and spam scoring"). One sign only flags the inquiry for a look;
  # two or more soft signs together archive it as spam
  # (Leads.auto_archive?), while Leads::FLAG_ONLY_HITS only ever flag.
  # Nothing here rejects a request, and every archived inquiry stays
  # restorable.
  module SpamSignals
    DISPOSABLE_LIST = Rails.root.join("config/disposable_email_domains.txt")
    OWN_DOMAIN = "sherpaholidays.com"
    URL_TOKEN = %r{(?:https?://|www\.)[^\s<>"']+|\b[a-z0-9][a-z0-9.-]*\.[a-z]{2,}/[^\s<>"']+}i
    LINK_ONLY_TEXT_CHARS = 20
    ADVERT_PHRASES = [
      /\bseo\b/, /search engines?/, /back ?links?/, /guest posts?/, /link building/,
      /web ?(?:site)? (?:design|redesign|development|traffic|ranking)/, /digital marketing/,
      /marketing (?:agency|services?|campaigns?)/, /lead generation/, /our services/, /we (?:offer|provide|specialize)/,
      /free (?:quote|audit|consultation|trial|demo)/, /(?:increase|boost|grow) your/, /your (?:business|brand|online presence)/,
      /first page of google/, /rank(?:ing)? (?:higher|on google)/, /app development/, /virtual assistants?/,
      /outsourc/, /\bcrypto/, /\bbitcoin\b/, /\bforex\b/, /investment opportunit/, /\bloans?\b/, /\bcasino\b/,
      /\bbetting\b/, /unsubscribe/, /opt out/, /click here/, /limited time/, /wholesale/, /manufacturers?\b/,
      /factory price/, /bulk orders?/, /dropship/, /business proposal/, /partnership opportunit/
    ].freeze
    TRIP_WORDS = /\b(?:trek(?:s|king)?|trips?|tours?|travel(?:ing|ling)?|nepal|everest|annapurna|himalayas?|kathmandu|
      pokhara|chitwan|langtang|manaslu|mustang|bhutan|tibet|itinerary|hik(?:e|es|ing)|honeymoon|vacation|flights?|
      visa|altitude|lodges?|base\ camp|safari)\b/x
    GIBBERISH_CASE_SWITCHES = 3
    GIBBERISH_CONSONANT_RUN = /[b-df-hj-np-tv-xz]{7,}/i
    REPEAT_WINDOW = 30.days
    REPEAT_MIN_CHARS = 40
    REPEAT_OTHER_SENDERS = 2
    # Real sends arrive within seconds of the browser's own send stamp; ten
    # minutes leaves room for a badly set device clock.
    CLOCK_TOLERANCE = 10.minutes
    AUTOMATION_AGENTS = /headless|phantomjs|selenium|puppeteer|playwright|curl|wget|python|scrapy|
      httpclient|okhttp|go-http|java\/|libwww|node-fetch|axios|undici|postman|insomnia|httpie|guzzle|aiohttp|
      bot[\/;]|spider|crawl/ix

    module_function

    # Signs read from the words alone.
    def content_hits(name:, email:, message:)
      hits = []
      hits << :link_only if link_only?(message)
      hits << :advert_message if advert_message?(message)
      hits << :gibberish_name if gibberish_name?(name)
      hits << :gibberish_message if gibberish_message?(message)
      hits << :disposable_domain if disposable_domain?(email)
      hits
    end

    # Signs read from how and when the inquiry arrived. The clock is the
    # server's: `received_at` is when the request landed here. Timing and
    # client signs apply to browser sends only; a signed relay posts from its
    # own server on its own schedule.
    def delivery_hits(email:, message:, received_at:, timing: nil, user_agent: nil, browser: true, templated: false)
      hits = []
      hits << :repeated_message if !templated && repeated_message?(email: email, message: message, now: received_at)
      return hits unless browser

      hits.concat(timing_hits(timing, received_at: received_at))
      hits << :automated_client if automated_client?(user_agent)
      hits
    end

    def disposable_domain?(email)
      labels = email.to_s.split("@", 2).last.to_s.strip.downcase.split(".")
      (0..labels.size - 2).any? { |index| disposable_domains.include?(labels[index..].join(".")) }
    end

    def disposable_domains
      @disposable_domains ||= begin
        listed = File.readlines(DISPOSABLE_LIST, chomp: true).map(&:strip).reject { |line| line.empty? || line.start_with?("#") }
        (::Leads::DISPOSABLE_DOMAINS + listed).map(&:downcase).to_set.freeze
      end
    end

    def links(message)
      message.to_s.scan(URL_TOKEN)
    end

    # Links to anywhere but the company's own site.
    def foreign_links(message)
      links(message).reject do |link|
        host = link.sub(%r{\Ahttps?://}i, "").split(%r{[/?#:]}, 2).first.to_s.downcase.delete_suffix(".")
        host == OWN_DOMAIN || host.end_with?(".#{OWN_DOMAIN}")
      end
    end

    # A link with next to nothing written around it.
    def link_only?(message)
      return false if foreign_links(message).empty?

      message.to_s.gsub(URL_TOKEN, " ").scan(/[[:alnum:]]/).size < LINK_ONLY_TEXT_CHARS
    end

    # Sales wording that outweighs any talk of a trip, or one sales phrase
    # next to an outside link with almost no trip talk.
    def advert_message?(message)
      text = message.to_s.downcase
      phrases = ADVERT_PHRASES.count { |phrase| text.match?(phrase) }
      return false if phrases.zero?

      trip_words = text.scan(TRIP_WORDS).uniq.size
      (phrases >= 2 && phrases > trip_words) || (trip_words <= 1 && foreign_links(message).any?)
    end

    # Random letters: several lower-to-upper switches inside one word, or a
    # long run with no vowel (y counts as a vowel). Latin letters only, so
    # names in other scripts are never judged.
    def gibberish_token?(token)
      token = token.to_s
      return false unless token.match?(/\A[A-Za-z]+\z/)

      token.scan(/[a-z][A-Z]/).size >= GIBBERISH_CASE_SWITCHES || token.match?(GIBBERISH_CONSONANT_RUN)
    end

    def gibberish_name?(name)
      name.to_s.split(/[\s\-'.]+/).any? { |token| gibberish_token?(token) }
    end

    # At least half the words are random letters.
    def gibberish_message?(message)
      words = message.to_s.gsub(URL_TOKEN, " ").scan(/[A-Za-z]+/)
      gibberish = words.count { |word| gibberish_token?(word) }
      gibberish.positive? && gibberish * 2 >= words.size
    end

    # The same written message already sent by at least two other senders.
    def repeated_message?(email:, message:, now: Time.current)
      normalized = ::Leads.normalize_message_for_duplicate(message)
      return false if normalized.length < REPEAT_MIN_CHARS

      senders = ::Lead.where("COALESCE(received_at, leads.created_at) >= ?", now - REPEAT_WINDOW)
        .where("length(message) >= ?", REPEAT_MIN_CHARS).where.not(email: [ nil, "" ])
        .pluck(:email, :message)
        .select { |_, other| ::Leads.normalize_message_for_duplicate(other) == normalized }
        .map { |sender, _| sender.downcase }.uniq
      (senders - [ email.to_s.strip.downcase ]).size >= REPEAT_OTHER_SENDERS
    end

    def parse_time(value)
      Time.zone.parse(value.to_s)
    rescue ArgumentError
      nil
    end

    # The browser's send stamp must agree with the moment the request landed
    # here, which ties the form's own fill time (and the under-3-seconds rule)
    # to the server clock. No stamps at all is a sign too: the real form
    # always sends them.
    def timing_hits(timing, received_at: Time.current)
      timing = {} unless timing.is_a?(Hash)
      started = parse_time(timing["started_at"])
      submitted = parse_time(timing["submitted_at"])
      return [ :timing_missing ] unless started && submitted

      (submitted - received_at).abs > CLOCK_TOLERANCE ? [ :timing_mismatch ] : []
    end

    # No browser name, or the name of a script or automated browser.
    def automated_client?(user_agent)
      agent = user_agent.to_s.strip
      !agent.start_with?("Mozilla/") || agent.match?(AUTOMATION_AGENTS)
    end
  end
end
