;;; codex-ide-claude-payloads-tests.el --- Tests for Claude's payload converters -*- lexical-binding: t; -*-

;;; Commentary:

;; Claude's usage, limits, and models as plain plists.

;;; Code:

(require 'ert)
(require 'codex-ide-claude-payloads)

(ert-deftest codex-ide-claude-payloads-request-tokens ()
  (should (= (codex-ide-claude-payloads-request-tokens
              '((input_tokens . 1) (cache_creation_input_tokens . 20)
                (cache_read_input_tokens . 300) (output_tokens . 4000)))
             4321))
  (should (= (codex-ide-claude-payloads-request-tokens
              '((input_tokens . 5) (cache_read_input_tokens)))
             5)))

(ert-deftest codex-ide-claude-payloads-context-window-is-the-models-own ()
  (let ((usage '((claude-a . ((contextWindow . 200000)))
                 (claude-b . ((contextWindow . 1000000))))))
    (should (= (codex-ide-claude-payloads-context-window usage "claude-b")
               1000000))
    (should-not (codex-ide-claude-payloads-context-window usage "claude-c"))
    (should-not (codex-ide-claude-payloads-context-window usage nil))))

(ert-deftest codex-ide-claude-payloads-limits-agree-between-reports ()
  ;; The event gives fractions and seconds; get_usage percentages and dates.
  (let ((event (codex-ide-claude-payloads-rate-limit-event
                '((status . "allowed")
                  (unifiedWindows
                   . ((five_hour . ((utilization . 0.25)
                                    (resetsAt . 1797374400))))))))
        (usage (codex-ide-claude-payloads-usage
                '((subscription_type . "pro")
                  (rate_limits
                   . ((five_hour . ((utilization . 25)
                                    (resets_at
                                     . "2026-12-15T22:40:00+00:00")))))))))
    (dolist (limits (list event usage))
      (let ((primary (plist-get limits :primary)))
        (should (= (plist-get primary :used-percent) 25))
        (should (= (plist-get primary :window-minutes) 300))
        (should (= (plist-get primary :resets-at) 1797374400)))
      (should-not (plist-get limits :secondary))
      (should-not (plist-get limits :reached-type)))
    (should (equal (plist-get usage :plan-type) "pro")))
  (should-not (codex-ide-claude-payloads-usage nil)))

(ert-deftest codex-ide-claude-payloads-limit-reached ()
  (should (equal (plist-get (codex-ide-claude-payloads-rate-limit-event
                             '((status . "rejected")
                               (rateLimitType . "five_hour")
                               (unifiedWindows
                                . ((five_hour . ((utilization . 1)))))))
                            :reached-type)
                 "five_hour")))

(ert-deftest codex-ide-claude-payloads-models ()
  (let ((models (codex-ide-claude-payloads-models
                 '((models . (((value . "opus") (displayName . "Opus")
                               (supportedEffortLevels . ("low" "high")))
                              ((value . "haiku"))))))))
    (should (equal (plist-get (car models) :efforts) '("low" "high")))
    (should (equal (plist-get (cadr models) :name) "haiku"))))

(provide 'codex-ide-claude-payloads-tests)

;;; codex-ide-claude-payloads-tests.el ends here
