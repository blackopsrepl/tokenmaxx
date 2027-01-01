# frozen_string_literal: true

require "base64"
require "json"
require "time"

module TokenMaxx
  module Providers
    # Grok subscription allowance (SpaceXSI, the vendor formerly branded xAI).
    #
    # The login is owned by Hermes Agent: the xai-oauth device-code OAuth entry
    # in ~/.hermes/auth.json, with the resident Hermes gateway renewing its
    # six-hour access tokens. TokenMaxx only reads that file, never refreshes
    # and never writes it — two refreshers rotating one refresh token can
    # invalidate the login, so renewal stays Hermes' alone. An expired token is
    # reported as a distinct stale-login error instead of being used or
    # refreshed.
    #
    # The quota surface is the Grok Build proxy's billing endpoint. It is
    # undocumented and reverse-engineered from the Grok CLI client, and it
    # requires the proxy's client header set: a request without them is
    # rejected with HTTP 426 before authentication is evaluated. Unified
    # billing accounts (current SuperGrok plans) report one weekly credit pool
    # as config.creditUsagePercent; legacy monthly accounts report
    # config.used.val against config.monthlyLimit.val. Product rows, on-demand
    # caps, prepaid balances, and reset grants are different quantities, so
    # they are deliberately not metered. A payload without a usable reading is
    # an error, never 0%. There is no local usage source: the subscription is
    # driven through Hermes, which books no xAI meter yet.
    module Xai
      BILLING_URL = "https://cli-chat-proxy.grok.com/v1/billing?format=credits"
      SETTINGS_URL = "https://cli-chat-proxy.grok.com/v1/settings"
      WEEKLY_MINUTES = 10_080
      MONTHLY_MINUTES = 43_200

      # Headers cli-chat-proxy.grok.com requires on every request.
      PROXY_HEADERS = {
        "X-XAI-Token-Auth" => "xai-grok-cli",
        "x-authenticateresponse" => "authenticate-response",
        "x-grok-client-mode" => "headless",
        "x-grok-client-version" => "1.0.67",
        "x-grok-client-identifier" => "grok-shell"
      }.freeze

      module_function

      def fetch(_config)
        source = "xai-oauth"
        login = read_login
        raise login_error(login) if login[:state] != :ok

        payload = get_json(BILLING_URL, login[:token])
        config = payload[:config].is_a?(Hash) ? payload[:config] : {}
        weekly = weekly_window(config)
        monthly = monthly_window(config)
        raise "xAI billing response did not include a usable quota reading." if weekly.nil? && monthly.nil?

        {
          provider: "xai",
          source: source,
          usage: {
            primary: weekly || monthly,
            secondary: nil,
            updatedAt: Time.now.utc.iso8601,
            identity: {
              providerID: "xai",
              loginMethod: plan_label(login[:token])
            }
          },
          notes: []
        }
      rescue StandardError => e
        {
          provider: "xai",
          source: source,
          notes: [],
          error: e.message
        }
      end

      # Usable access token for status checks: nil when no login is present or
      # every stored token is expired.
      def resolve_access_token
        login = read_login
        login[:state] == :ok ? login[:token] : nil
      end

      # Authorization header set for cli-chat-proxy.grok.com: the proxy
      # headers plus the Hermes-owned bearer token.
      def request_headers(token)
        PROXY_HEADERS.merge(
          "Authorization" => "Bearer #{token}",
          "Accept" => "application/json",
          "User-Agent" => "tokenmaxx-linux/1.0"
        )
      end

      def get_json(url, token)
        response = Core::Http.request("GET", url, headers: request_headers(token))
        case response.status
        when 401, 403
          raise "xAI login rejected (HTTP #{response.status}); the Hermes gateway refreshes the xai-oauth login."
        when 200..299
          Core::Http.parse_json(response)
        else
          raise "xAI billing request failed with HTTP #{response.status}."
        end
      end

      def weekly_window(config)
        percent = config[:creditUsagePercent]
        return nil unless numeric?(percent)

        period = config[:currentPeriod].is_a?(Hash) ? config[:currentPeriod] : {}
        {
          label: "Weekly",
          shortLabel: "W",
          usedPercent: clamp(percent.to_f, 0.0, 100.0),
          windowMinutes: period_minutes(period) || WEEKLY_MINUTES,
          resetsAt: valid_reset_time(period[:end]),
          resetDescription: nil
        }
      end

      def monthly_window(config)
        used = config.dig(:used, :val)
        limit = config.dig(:monthlyLimit, :val)
        return nil unless numeric?(used) && numeric?(limit) && limit.to_f.positive?

        period = config[:currentPeriod].is_a?(Hash) ? config[:currentPeriod] : {}
        {
          label: "Monthly",
          shortLabel: "mo",
          usedPercent: clamp((used.to_f / limit.to_f) * 100.0, 0.0, 100.0),
          windowMinutes: period_minutes(period) || MONTHLY_MINUTES,
          resetsAt: valid_reset_time(period[:end]),
          resetDescription: nil
        }
      end

      def plan_label(token)
        response = Core::Http.request("GET", SETTINGS_URL, headers: request_headers(token))
        return "Grok" unless response.status.between?(200, 299)

        tier = Core::Http.parse_json(response)[:subscription_tier_display]
        tier = tier.to_s.strip
        tier.empty? ? "Grok" : "Grok (#{tier})"
      rescue StandardError
        "Grok"
      end

      # Reads the Hermes-owned xai-oauth login without ever touching the
      # refresh token. The provider record and each credential pool row carry
      # their own tokens; the token with the latest parsable expiry wins, and
      # an opaque (unparsable) token still counts as usable.
      def read_login
        path = auth_path
        parsed = parse_auth_file(path)
        return { path: path, state: :missing_file, token: nil } unless parsed.is_a?(Hash)

        states = login_states(parsed)
        return { path: path, state: :missing_login, token: nil } if states.empty?

        usable = states.select { |entry| entry[:state] != :expired }
        return expired_login(path) if usable.empty?

        best = usable.max_by { |entry| entry[:exp] || -Float::INFINITY }
        { path: path, state: :ok, token: best[:token] }
      end

      def login_states(parsed)
        states = []
        provider_record = parsed[:providers].is_a?(Hash) ? parsed[:providers][:"xai-oauth"] : nil
        states << token_state(provider_record) if provider_record.is_a?(Hash)
        pool = parsed[:credential_pool].is_a?(Hash) ? parsed[:credential_pool][:"xai-oauth"] : nil
        Array(pool).each do |entry|
          next unless entry.is_a?(Hash)

          state = token_state(entry)
          states << state if state
        end
        states.compact
      end

      def token_state(entry)
        tokens = entry[:tokens].is_a?(Hash) ? entry[:tokens] : entry
        token = tokens[:access_token]
        return nil unless token.is_a?(String) && !token.strip.empty?

        exp = jwt_exp(token)
        if exp && exp <= Time.now.utc.to_i
          { token: token, exp: exp, state: :expired }
        else
          { token: token, exp: exp, state: :ok }
        end
      end

      def jwt_exp(token)
        payload = token.split(".")[1]
        return nil if payload.nil?

        claims = JSON.parse(Base64.urlsafe_decode64(payload))
        claims.is_a?(Hash) && claims["exp"].is_a?(Numeric) ? claims["exp"].to_i : nil
      rescue ArgumentError, JSON::ParserError
        nil
      end

      def login_error(login)
        case login[:state]
        when :missing_file
          "xAI Grok login not found; no Hermes auth file at #{login[:path]}."
        when :missing_login
          "xAI Grok login not found; no xai-oauth entry in #{login[:path]}."
        when :expired
          "xAI access token expired; the Hermes gateway refreshes the xai-oauth login."
        else
          "xAI Grok login unavailable."
        end
      end

      def expired_login(path)
        { path: path, state: :expired, token: nil }
      end

      def parse_auth_file(path)
        JSON.parse(File.read(path, encoding: Encoding::UTF_8), symbolize_names: true)
      rescue Errno::ENOENT, Errno::EACCES
        nil
      rescue JSON::ParserError
        raise "xAI auth file at #{path} is not readable JSON."
      end

      def auth_path
        override = ENV["TOKENMAXX_HERMES_AUTH"].to_s.strip
        return override unless override.empty?

        hermes_home = ENV["HERMES_HOME"].to_s.strip
        return File.join(hermes_home, "auth.json") unless hermes_home.empty?

        File.join(Dir.home, ".hermes", "auth.json")
      end

      def period_minutes(period)
        from = parse_time(period[:start])
        until_time = parse_time(period[:end])
        return nil if from.nil? || until_time.nil?

        minutes = ((until_time - from) / 60.0).round
        minutes.positive? ? minutes : nil
      end

      def parse_time(value)
        Time.parse(value.to_s)
      rescue ArgumentError
        nil
      end

      def valid_reset_time(value)
        time = parse_time(value)
        return nil if time.nil? || time.year < 2000

        time.utc.iso8601
      end

      def numeric?(value)
        value.is_a?(Numeric)
      end

      def clamp(value, min, max)
        [[value.to_f, min].max, max].min
      end
    end
  end
end
