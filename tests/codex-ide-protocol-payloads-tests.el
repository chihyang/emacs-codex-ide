;;; codex-ide-protocol-payloads-tests.el --- Tests for Codex payload converters -*- lexical-binding: t; -*-

;;; Commentary:

;; The plain data views read instead of Codex's payloads.

;;; Code:

(require 'ert)
(require 'codex-ide-protocol-payloads)

(ert-deftest codex-ide-protocol-payloads-token-usage ()
  (should (equal (codex-ide-protocol-payloads-token-usage
                  '((total . ((totalTokens . 900) (inputTokens . 800)))
                    (last . ((totalTokens . 120)))
                    (modelContextWindow . 1000)))
                 '(:context-tokens 120 :total-tokens 900 :context-window 1000)))
  ;; Without a last request, the context is the total's.
  (should (equal (plist-get (codex-ide-protocol-payloads-token-usage
                             '((total . ((totalTokens . 900)))))
                            :context-tokens)
                 900))
  (should-not (codex-ide-protocol-payloads-token-usage nil)))

(ert-deftest codex-ide-protocol-payloads-rate-limits ()
  (should (equal (codex-ide-protocol-payloads-rate-limits
                  '((primary . ((usedPercent . 42) (windowDurationMins . 300)
                                (resetsAt . 1765003600)))
                    (planType . "plus")
                    (rateLimitReachedType . "primary")))
                 '(:primary (:used-percent 42 :window-minutes 300
                                           :resets-at 1765003600)
                            :secondary nil
                            :plan-type "plus"
                            :reached-type "primary")))
  (should-not (codex-ide-protocol-payloads-rate-limits nil)))

(provide 'codex-ide-protocol-payloads-tests)

;;; codex-ide-protocol-payloads-tests.el ends here
