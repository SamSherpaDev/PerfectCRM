require "test_helper"
require "capybara/selenium/driver"
require "capybara/selenium/nodes/chrome_node"

Capybara.enable_aria_label = true

# Chrome 156+ reports detached DOM nodes during CDP-backed read queries as
# Selenium::WebDriver::Error::UnknownError ("Node with given id does not belong
# to the document") instead of StaleElementReferenceError. Translate read-only
# node and finder inspections to StaleElementReferenceError so Capybara's own
# synchronize and SelectorQuery filter loops retry detached nodes automatically,
# while leaving mutating actions (click, set, send_keys) untouched so
# tolerate_submit_navigation never double-submits a form.
module DetachedNodeStaleGuard
  DETACHED_NODE_MESSAGE = "Node with given id does not belong to the document"

  def self.translate_for(*method_names)
    Module.new do
      method_names.each do |method_name|
        define_method(method_name) do |*args, **kwargs, &block|
          super(*args, **kwargs, &block)
        rescue Selenium::WebDriver::Error::UnknownError => error
          if error.message.include?(DETACHED_NODE_MESSAGE)
            raise Selenium::WebDriver::Error::StaleElementReferenceError, error.message
          end

          raise
        end
      end
    end
  end
end

Capybara::Selenium::ChromeNode.prepend(
  DetachedNodeStaleGuard.translate_for(
    :visible?, :visible_text, :all_text, :value, :style, :tag_name,
    :disabled?, :selected?, :multiple?, :readonly?, :content_editable?,
    :path, :rect, :find_xpath, :find_css
  )
)
Capybara::Selenium::Driver.prepend(
  DetachedNodeStaleGuard.translate_for(:find_xpath, :find_css)
)

# macOS Chrome enforces a 500px minimum outer window width, clamping
# resize_to(390, 844) to 500px. When the window manager clamps the width above
# the requested target, apply CDP Emulation.setDeviceMetricsOverride so 390px
# phone layout tests render at the exact target width, and clear it when
# resizing back to desktop widths.
module NarrowViewportResize
  def resize_to(width, height)
    target_width = Integer(width)
    rect = super(target_width, Integer(height))
    sync_viewport_override(rect["width"], target_width)
    rect
  end

  private

  def sync_viewport_override(actual_width, target_width)
    return unless @bridge.respond_to?(:send_command)

    if actual_width > target_width
      @bridge.send_command(
        cmd: "Emulation.setDeviceMetricsOverride",
        params: { width: target_width, height: 0, deviceScaleFactor: 1, mobile: false }
      )
      @viewport_overridden = true
    elsif @viewport_overridden
      @bridge.send_command(cmd: "Emulation.clearDeviceMetricsOverride", params: {})
      @viewport_overridden = false
    end
  end
end

Selenium::WebDriver::Window.prepend(NarrowViewportResize)

# Chrome 158+ rejects the wildcard origin Capybara 3.40 passes to
# Storage.clearDataForOrigin at the end of every session reset ("* is not a
# valid URL"). Clear the same data explicitly: all cookies, plus local storage
# for the app server's origin, which is the only origin the tests write to.
module ChromeWildcardStorageClear
  private

  def execute_cdp(cmd, params = {})
    return super unless cmd == "Storage.clearDataForOrigin" && params[:origin] == "*"

    super("Network.clearBrowserCookies")
    return unless params[:storageTypes].to_s.split(",").include?("local_storage")

    origin = Capybara.current_session.server&.base_url
    super(cmd, origin: origin, storageTypes: "local_storage") if origin
  end
end

Capybara::Selenium::Driver::ChromeDriver.prepend(ChromeWildcardStorageClear)

class ApplicationSystemTestCase < ActionDispatch::SystemTestCase
  DEFAULT_SCREEN_SIZE = [ 1400, 1400 ].freeze

  # Turbo navigations under a full parallel load (32 workers locally) can
  # take longer than Capybara's 2s default; wait up to 5s before calling a
  # missing element a failure. CI runs fewer workers and stays well inside it.
  Capybara.default_max_wait_time = 5

  # Cap parallel browser workers: every worker starts its own chromedriver
  # and startups serialize on chromedriver's single global locking port, so
  # a full core-count herd times out binding it (locking port 9514) and
  # every test in the herd errors. CI runners have few cores and keep
  # min(nprocessors) behavior unchanged.
  parallelize(workers: [ Etc.nprocessors, 8 ].min)

  # Chromedriver refuses to start as root or inside minimal containers without
  # these flags (see the release-readiness audit: ECONNREFUSED in sandbox).
  CONTAINER_CHROME_ARGS = %w[no-sandbox disable-dev-shm-usage].freeze

  def self.container_chrome?
    Process.uid.zero? ||
      ENV["CI"].present? ||
      ENV["CONTAINER"].present? ||
      File.exist?("/.dockerenv") ||
      File.exist?("/run/.containerenv")
  end

  driven_by :selenium, using: :headless_chrome, screen_size: DEFAULT_SCREEN_SIZE do |option|
    option.args.concat(CONTAINER_CHROME_ARGS) if container_chrome?
    option.args << "mute-audio"
  end

  setup do
    page.current_window.resize_to(*DEFAULT_SCREEN_SIZE)
  end

  # Runs an action (select, choose, or click) that submits a full-page POST.
  # When navigation commits before chromedriver
  # answers the action, it can report UnknownError
  # ("Node with given id does not belong to the document"), which Capybara
  # does not retry. The submit may already have executed, so control falls
  # through: the assertion that follows must verify post-navigation state
  # and fail when the submit never landed. Wait for re-rendered state such
  # as the updated description; checked controls or unchanged row counts
  # can match the pre-navigation DOM. Never retry the action itself here;
  # a second submit could duplicate the record.
  def tolerate_submit_navigation
    yield
  rescue Selenium::WebDriver::Error::UnknownError
    nil
  end

  # Re-runs a read-only, navigation-adjacent assertion once when it raises an
  # UnknownError that DetachedNodeStaleGuard does not translate; detached-node
  # reads already surface as StaleElementReferenceError, which Capybara
  # retries. A second error propagates. Only wrap reads here; a
  # mutating click retried after a lost response would duplicate the record
  # (see tolerate_submit_navigation).
  def tolerate_navigation_assertion
    yield
  rescue Selenium::WebDriver::Error::UnknownError
    yield
  end
end
