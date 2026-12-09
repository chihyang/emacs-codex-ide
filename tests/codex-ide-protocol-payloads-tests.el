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

(ert-deftest codex-ide-protocol-payloads-skills ()
  (let* ((listing (codex-ide-protocol-payloads-skills
                   '((data . [((cwd . "/p/")
                               (skills
                                . [((name . "a") (enabled . :json-false)
                                    (path . "/p/a/SKILL.md")
                                    (interface . ((shortDescription . "Short")
                                                  (displayName . "A")))
                                    (dependencies
                                     . ((tools . [((value . "cal")
                                                   (type . "mcp"))]))))
                                   ((name . "") (path . "/p/unnamed"))])
                               (errors . [((message . "Bad")
                                           (path . "/p/bad"))]))]))))
         (skill (car (plist-get listing :skills)))
         (error (car (plist-get listing :errors))))
    ;; Unnamed skills are left out.
    (should (= (length (plist-get listing :skills)) 1))
    (should (equal (plist-get skill :name) "a"))
    (should-not (plist-get skill :enabled))
    (should (equal (plist-get skill :short-description) "Short"))
    (should (equal (plist-get skill :display-name) "A"))
    (should (equal (plist-get skill :cwd) "/p/"))
    (should (equal (plist-get (car (plist-get skill :tools)) :value) "cal"))
    (should (equal (plist-get error :message) "Bad"))
    (should (equal (alist-get 'codex-ide-cwd (plist-get error :raw)) "/p/"))))

(ert-deftest codex-ide-protocol-payloads-plugin ()
  (let ((plugin (codex-ide-protocol-payloads-plugin
                 '((id . "a@m") (name . "a") (installed . t)
                   (enabled . :json-false) (installPolicy . "NOT_AVAILABLE")
                   (source . ((path . "/tmp/a") (type . "local")))
                   (interface . ((displayName . "A")
                                 (developerName . "Dev"))))
                 '((name . "m") (interface . ((displayName . "Market")))
                   (plugins . [])))))
    (should (plist-get plugin :installed))
    (should-not (plist-get plugin :enabled))
    (should-not (plist-get plugin :available))
    ;; The source type leads its label.
    (should (equal (plist-get plugin :source-label) "local /tmp/a"))
    (should (equal (plist-get plugin :developer) "Dev"))
    (should (equal (plist-get plugin :marketplace)
                   '(:name "m" :path nil :display-name "Market")))))

(ert-deftest codex-ide-protocol-payloads-plugins-share-their-marketplace ()
  ;; A catalog lists tens of thousands of plugins in one marketplace, so
  ;; the marketplace is converted once, without its plugins, and shared.
  (let* ((plugins (plist-get
                   (codex-ide-protocol-payloads-plugins
                    '((marketplaces . [((name . "m")
                                        (plugins . [((name . "a"))
                                                    ((name . "b"))]))])))
                   :plugins))
         (marketplace (plist-get (car plugins) :marketplace)))
    (should (eq marketplace (plist-get (cadr plugins) :marketplace)))
    (should (equal marketplace '(:name "m" :path nil :display-name "m")))))

(ert-deftest codex-ide-protocol-payloads-plugin-detail ()
  (let ((detail (codex-ide-protocol-payloads-plugin-detail
                 '((plugin . ((summary . ((name . "a")))
                              (marketplaceName . "m")
                              (skills . [((name . "s1")) "s2"])
                              (hooks . [((key . "h"))])))))))
    (should (equal (plist-get (plist-get detail :summary) :name) "a"))
    (should (equal (plist-get detail :marketplace-name) "m"))
    (should (equal (plist-get detail :skills) '("s1" "s2")))
    (should (equal (plist-get detail :hooks) '("h")))
    (should-not (codex-ide-protocol-payloads-plugin-detail nil))))

(ert-deftest codex-ide-protocol-payloads-collaboration-modes ()
  (should (equal (codex-ide-protocol-payloads-collaboration-modes
                  [((name . "Plan") (mode . "PLAN") (model . "")
                    (reasoning_effort . "high"))
                   ((name . "Other") (mode . :json-null))
                   ((name . ""))])
                 '((:name "Plan" :mode plan :model nil
                    :reasoning-effort "high")
                   (:name "Other" :mode nil :model nil
                    :reasoning-effort nil))))
  ;; The mode may come directly, in thread settings, or in the thread.
  (should (eq (codex-ide-protocol-payloads-collaboration-mode
               '((thread . ((collaborationMode . ((mode . "plan")))))))
              'plan))
  (should-not (codex-ide-protocol-payloads-collaboration-mode
               '((collaborationMode . ((mode . "other"))))))
  (should (equal (codex-ide-protocol-payloads-plan-reasoning-effort
                  '((config . ((plan_mode_reasoning_effort . "low")))))
                 "low"))
  (should-not (codex-ide-protocol-payloads-plan-reasoning-effort
               '((config . ((plan_mode_reasoning_effort . :json-null)))))))

(provide 'codex-ide-protocol-payloads-tests)

;;; codex-ide-protocol-payloads-tests.el ends here
