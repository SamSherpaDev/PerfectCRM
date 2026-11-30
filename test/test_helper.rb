ENV["RAILS_ENV"] ||= "test"
# Microsoft Graph stub credentials: mail tests inject FakeGraphTransport, so
# these only satisfy Mail::GraphAuth.configured?, never real endpoints.
ENV["MS_GRAPH_CLIENT_ID"] ||= "test-client-id"
ENV["MS_GRAPH_CLIENT_SECRET"] ||= "test-client-secret"
ENV["MS_GRAPH_TENANT_ID"] ||= "test-tenant"
require_relative "../config/environment"
require "rails/test_help"

# What a real website form send looks like to the spam rules
# (Leads::SpamSignals): a browser name and form stamps that agree with the
# server clock.
module IntakeFormSend
  BROWSER_AGENT = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_5 like Mac OS X) AppleWebKit/605.1.15 " \
    "(KHTML, like Gecko) Version/18.5 Mobile/15E148 Safari/604.1"

  def form_timing(seconds = 43)
    now = Time.current
    { "started_at" => (now - seconds).utc.iso8601, "submitted_at" => now.utc.iso8601 }
  end
end

module ActiveSupport
  class TestCase
    include IntakeFormSend

    # Run tests in parallel with specified workers
    parallelize(workers: :number_of_processors)

    # Setup all fixtures in test/fixtures/*.yml for all tests in alphabetical order.
    fixtures :all

    # Add more helper methods to be used by all tests here...
  end
end
