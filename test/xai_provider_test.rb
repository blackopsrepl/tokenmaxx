# frozen_string_literal: true

require_relative "test_helper"

class XaiProviderTest < Minitest::Test
  WEEKLY_PAYLOAD = {
    config: {
      creditUsagePercent: 42.5,
      isUnifiedBillingUser: true,
      currentPeriod: {
        start: "2027-01-01T00:00:00Z",
        end: "2027-01-08T00:00:00Z",
        type: "USAGE_PERIOD_TYPE_WEEKLY"
      }
    }
  }.freeze

  def test_unified_weekly_pool_maps_to_the_primary_lane
    result = fetch_with(WEEKLY_PAYLOAD)

    assert_nil result[:error]
    assert_equal "xai", result[:provider]
    assert_equal "xai-oauth", result[:source]

    usage = result[:usage]
    assert_equal 42.5, usage.dig(:primary, :usedPercent)
    assert_equal "Weekly", usage.dig(:primary, :label)
    assert_equal "W", usage.dig(:primary, :shortLabel)
    assert_equal 10_080, usage.dig(:primary, :windowMinutes)
    assert_equal "2027-01-08T00:00:00Z", usage.dig(:primary, :resetsAt)
    assert_nil usage[:secondary]
    assert_equal "xai", usage.dig(:identity, :providerID)
    assert_match(/^Grok/, usage.dig(:identity, :loginMethod))
    assert_empty result[:notes]
  end

  def test_legacy_monthly_shape_maps_used_against_the_limit
    result = fetch_with(
      { config: {
        used: { val: 250 },
        monthlyLimit: { val: 1000 },
        currentPeriod: { start: "2027-01-01T00:00:00Z", end: "2027-01-29T00:00:00Z" }
      } }
    )

    assert_nil result[:error]
    assert_equal 25.0, result[:usage].dig(:primary, :usedPercent)
    assert_equal "Monthly", result[:usage].dig(:primary, :label)
    assert_equal "mo", result[:usage].dig(:primary, :shortLabel)
    assert_equal 40_320, result[:usage].dig(:primary, :windowMinutes)
    assert_equal "2027-01-29T00:00:00Z", result[:usage].dig(:primary, :resetsAt)
  end

  def test_bare_monthly_zeros_are_not_a_reading
    result = fetch_with({ config: { used: { val: 0 }, monthlyLimit: { val: 0 } } })

    assert_match(/did not include a usable quota reading/, result[:error])
    assert_nil result[:usage]
  end

  def test_payload_without_a_percent_is_an_error_not_zero
    result = fetch_with({ config: { isUnifiedBillingUser: true, productUsage: [] } })

    assert_match(/did not include a usable quota reading/, result[:error])
    assert_nil result[:usage]
  end

  def test_percent_is_clamped_to_0_100
    low = fetch_with({ config: { creditUsagePercent: -5 } })
    assert_equal 0.0, low[:usage].dig(:primary, :usedPercent)

    high = fetch_with({ config: { creditUsagePercent: 140 } })
    assert_equal 100.0, high[:usage].dig(:primary, :usedPercent)
  end

  def test_period_boundaries_set_the_window_length_and_reset_time
    result = fetch_with(
      { config: {
        creditUsagePercent: 10,
        currentPeriod: { start: "2027-01-01T06:00:00Z", end: "2027-01-06T18:00:00Z" }
      } }
    )

    assert_equal 7920, result[:usage].dig(:primary, :windowMinutes)
    assert_equal "2027-01-06T18:00:00Z", result[:usage].dig(:primary, :resetsAt)
  end

  def test_settings_failure_still_reports_the_quota
    result = nil
    with_login(access_token: make_jwt(exp: Time.now.utc.to_i + 3600)) do
      responses = [
        http_response(200, JSON.generate(WEEKLY_PAYLOAD)),
        http_response(503, "{}")
      ]
      TokenMaxx::Core::Http.stub(:request, ->(_method, url, **_) { responses[settings_call_index(url)] }) do
        result = TokenMaxx::Providers::Xai.fetch({})
      end
    end

    assert_nil result[:error]
    assert_equal "Grok", result[:usage].dig(:identity, :loginMethod)
  end

  def test_subscription_tier_becomes_the_login_method
    result = fetch_with(WEEKLY_PAYLOAD, settings: { subscription_tier_display: "SuperGrok" })

    assert_equal "Grok (SuperGrok)", result[:usage].dig(:identity, :loginMethod)
  end

  def test_http_error_returns_error
    response = http_response(500, "boom")

    result = nil
    with_login(access_token: make_jwt(exp: Time.now.utc.to_i + 3600)) do
      TokenMaxx::Core::Http.stub(:request, response) do
        result = TokenMaxx::Providers::Xai.fetch({})
      end
    end

    assert_equal "xAI billing request failed with HTTP 500.", result[:error]
    assert_nil result[:usage]
  end

  def test_auth_rejection_does_not_retry_or_refresh
    response = http_response(401, "")

    result = nil
    calls = 0
    with_login(access_token: make_jwt(exp: Time.now.utc.to_i + 3600)) do
      TokenMaxx::Core::Http.stub(:request, ->(*_) { calls += 1; response }) do
        result = TokenMaxx::Providers::Xai.fetch({})
      end
    end

    assert_match(/login rejected \(HTTP 401\)/, result[:error])
    assert_equal 1, calls
  end

  def test_missing_auth_file_is_a_distinct_error
    Dir.mktmpdir("tokenmaxx-xai") do |dir|
      path = File.join(dir, "auth.json")
      with_env("TOKENMAXX_HERMES_AUTH" => path) do
        result = TokenMaxx::Providers::Xai.fetch({})
        assert_match(/no Hermes auth file/, result[:error])
        assert_nil result[:usage]

        File.write(path, JSON.generate("providers" => { "other" => {} }))
        result = TokenMaxx::Providers::Xai.fetch({})
        assert_match(/no xai-oauth entry/, result[:error])
      end
    end
  end

  def test_expired_token_is_reported_not_used
    result = nil
    with_login(access_token: make_jwt(exp: Time.now.utc.to_i - 60)) do
      TokenMaxx::Core::Http.stub(:request, ->(*_) { raise "must not be called" }) do
        result = TokenMaxx::Providers::Xai.fetch({})
      end
    end

    assert_match(/access token expired/, result[:error])
    assert_nil result[:usage]
  end

  def test_pool_token_with_a_later_expiry_wins
    pool = make_jwt(exp: Time.now.utc.to_i + 5000)
    seen = []

    result = nil
    with_login(access_token: make_jwt(exp: Time.now.utc.to_i + 600), pool_token: pool) do
      TokenMaxx::Core::Http.stub(:request, lambda do |_method, url, headers:, **_|
        seen << headers["Authorization"]
        response_for(url, WEEKLY_PAYLOAD, nil)
      end) do
        result = TokenMaxx::Providers::Xai.fetch({})
      end
    end

    assert_nil result[:error]
    assert_equal "Bearer #{pool}", seen.compact.uniq.first
  end

  def test_malformed_auth_json_raises_a_message_without_contents
    Dir.mktmpdir("tokenmaxx-xai") do |dir|
      path = File.join(dir, "auth.json")
      File.write(path, "{not json with a sk-secret-inside")
      with_env("TOKENMAXX_HERMES_AUTH" => path) do
        error = assert_raises(StandardError) { TokenMaxx::Providers::Xai.read_login }
        refute_match(/sk-secret/, error.message)
        assert_match(/not readable JSON/, error.message)
      end
    end
  end

  def test_proxy_headers_are_sent_on_every_request
    seen = []
    with_login(access_token: make_jwt(exp: Time.now.utc.to_i + 3600)) do
      TokenMaxx::Core::Http.stub(:request, ->(_method, url, headers:, **_) do
        seen << [url, headers]
        http_response(200, JSON.generate(WEEKLY_PAYLOAD))
      end) do
        TokenMaxx::Providers::Xai.fetch({})
      end
    end

    assert_equal 2, seen.length
    seen.each do |url, headers|
      assert_includes url, "cli-chat-proxy.grok.com"
      assert_equal "xai-grok-cli", headers["X-XAI-Token-Auth"]
      assert_equal "headless", headers["x-grok-client-mode"]
      assert_equal "grok-shell", headers["x-grok-client-identifier"]
    end
  end

  def test_resolve_access_token_returns_nil_without_a_login
    Dir.mktmpdir("tokenmaxx-xai") do |dir|
      with_env("TOKENMAXX_HERMES_AUTH" => File.join(dir, "auth.json")) do
        assert_nil TokenMaxx::Providers::Xai.resolve_access_token
      end
    end
  end

  def test_default_auth_path_resolves_without_hermes_environment
    Dir.mktmpdir("tokenmaxx-xai-home") do |home|
      with_env("TOKENMAXX_HERMES_AUTH" => nil, "HERMES_HOME" => nil, "HOME" => home) do
        assert_equal File.join(home, ".hermes", "auth.json"), TokenMaxx::Providers::Xai.auth_path
      end
    end
  end

  def test_xai_is_not_mapped_in_the_hermes_usage_map
    refute_includes TokenMaxx::Runtime::HermesUsage::PROVIDER_MAP.keys, "xai"
    refute_includes TokenMaxx::Runtime::HermesUsage::PROVIDER_MAP.values, "xai"
  end

  def test_xai_has_no_peak_schedule
    schedules = TokenMaxx::Core::Peak::SCHEDULES.flat_map { |schedule| schedule[:providers] || [] }
    refute_includes schedules, "xai"
  end

  private

  def fetch_with(payload, settings: nil)
    result = nil
    with_login(access_token: make_jwt(exp: Time.now.utc.to_i + 3600)) do
      TokenMaxx::Core::Http.stub(:request, ->(_method, url, **_) { response_for(url, payload, settings) }) do
        result = TokenMaxx::Providers::Xai.fetch({})
      end
    end
    result
  end

  def response_for(url, payload, settings)
    return http_response(200, JSON.generate(settings || {})) if url == TokenMaxx::Providers::Xai::SETTINGS_URL

    http_response(200, JSON.generate(payload))
  end

  def settings_call_index(url)
    url == TokenMaxx::Providers::Xai::SETTINGS_URL ? 1 : 0
  end

  def http_response(status, body)
    TokenMaxx::Core::Http::Response.new(status: status, body: body, headers: {})
  end

  def make_jwt(exp:, payload: {})
    header = Base64.urlsafe_encode64('{"alg":"RS256"}')
    body = Base64.urlsafe_encode64(JSON.generate(payload.merge("exp" => exp)))
    "#{header}.#{body}.signature"
  end

  def with_login(access_token:, pool_token: nil)
    auth = {
      "providers" => { "xai-oauth" => { "tokens" => { "access_token" => access_token, "refresh_token" => "rt" } } }
    }
    auth["credential_pool"] = { "xai-oauth" => [{ "tokens" => { "access_token" => pool_token || access_token } }] }
    Dir.mktmpdir("tokenmaxx-xai") do |dir|
      path = File.join(dir, "auth.json")
      File.write(path, JSON.generate(auth))
      with_env("TOKENMAXX_HERMES_AUTH" => path) do
        yield path
      end
    end
  end

  def with_env(values)
    previous = values.transform_values { |_| nil }
    values.each_key { |name| previous[name] = ENV[name] }
    values.each { |name, value| value.nil? ? ENV.delete(name) : ENV[name] = value }
    yield
  ensure
    previous.each { |name, value| value.nil? ? ENV.delete(name) : ENV[name] = value }
  end
end
