# frozen_string_literal: true

require_relative "test_helper"

class CodexProviderTest < Minitest::Test
  def test_rpc_uses_current_non_interactive_read_only_command
    assert_equal [
      "codex",
      "--sandbox", "read-only",
      "--ask-for-approval", "never",
      "app-server", "--stdio"
    ], TokenMaxx::Providers::Codex::RpcClient.command
  end

  def test_rate_limit_windows_are_classified_by_duration
    five_hour = { usedPercent: 12, windowDurationMins: 300 }
    weekly = { usedPercent: 34, windowDurationMins: 10_080 }
    response = {
      rateLimits: { primary: weekly, secondary: nil },
      rateLimitsByLimitId: {
        codex: { primary: weekly, secondary: five_hour }
      }
    }

    windows = TokenMaxx::Providers::Codex.rate_limit_windows(response)

    assert_same five_hour, windows[:primary]
    assert_same weekly, windows[:secondary]
  end

  def test_lone_weekly_window_does_not_become_the_five_hour_window
    weekly = { usedPercent: 7, windowDurationMins: 10_080 }

    windows = TokenMaxx::Providers::Codex.rate_limit_windows(
      rateLimits: { primary: weekly, secondary: nil }
    )

    assert_nil windows[:primary]
    assert_same weekly, windows[:secondary]
  end

  def test_non_pro_chatgpt_plan_marks_an_unreported_five_hour_window_unavailable
    windows = { primary: nil, secondary: { usedPercent: 7, windowDurationMins: 10_080 } }

    assert_equal ["primary"], TokenMaxx::Providers::Codex.unavailable_windows(windows, "plus")
  end

  def test_pro_plan_does_not_invent_an_unreported_five_hour_window
    windows = { primary: nil, secondary: { usedPercent: 7, windowDurationMins: 10_080 } }

    assert_empty TokenMaxx::Providers::Codex.unavailable_windows(windows, "pro")
  end

  def test_pro_lite_plan_does_not_invent_an_unreported_five_hour_window
    windows = { primary: nil, secondary: { usedPercent: 7, windowDurationMins: 10_080 } }

    assert_empty TokenMaxx::Providers::Codex.unavailable_windows(windows, "prolite")
  end

  def test_credits_are_absent_when_account_has_no_credit_balance
    response = {
      rateLimits: {
        credits: { hasCredits: false, unlimited: false, balance: "0" }
      }
    }

    assert_nil TokenMaxx::Providers::Codex.make_credits(response)
  end

  def test_credits_use_the_codex_limit_bucket
    response = {
      rateLimits: { credits: { hasCredits: false, balance: "0" } },
      rateLimitsByLimitId: {
        codex: { credits: { hasCredits: true, balance: "2.5" } }
      }
    }

    credits = TokenMaxx::Providers::Codex.make_credits(response)

    assert_equal 2.5, credits[:remaining]
  end

  # The app-server can leave a descendant holding stderr open after TERM, so
  # the stderr drain is still blocked in IO#read when shutdown closes pipes.
  class StderrHoldingClient < TokenMaxx::Providers::Codex::RpcClient
    def self.command
      ["sh", "-c", "sleep 3 & wait"]
    end
  end

  def test_shutdown_stops_the_stderr_drain_without_a_thread_exception
    client = StderrHoldingClient.new
    sleep 0.2

    _stdout, stderr = capture_io do
      client.shutdown
      sleep 0.2
    end

    refute_match(/IOError|stream closed/, stderr)
  end
end
