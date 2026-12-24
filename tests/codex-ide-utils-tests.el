;;; codex-ide-utils-tests.el --- Tests for codex-ide utility helpers -*- lexical-binding: t; -*-

;;; Commentary:

;; Tests for `codex-ide-utils'.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'codex-ide-utils)

(ert-deftest codex-ide-short-turn-id-uses-last-dash-delimited-segment ()
  (should (equal (codex-ide-short-turn-id
                  "019e25d6-2b37-7550-a989-922b69c9c56a")
                 "922b69c9c56a"))
  (should (equal (codex-ide-short-turn-id "turn-1") "1"))
  (should (equal (codex-ide-short-turn-id "turn") "turn"))
  (should-not (codex-ide-short-turn-id "  ")))

(ert-deftest codex-ide-format-time-shows-ages-as-magit-does ()
  (let ((now 1700000000))
    (should (equal (codex-ide-format-time now 'age now) " 0 seconds"))
    (should (equal (codex-ide-format-time (- now 1) 'age now) " 1 second"))
    (should (equal (codex-ide-format-time (- now 125) 'age now) " 2 minutes"))
    (should (equal (codex-ide-format-time (- now (* 12 86400)) 'age now)
                   " 1 week"))
    (should (equal (codex-ide-format-time (- now (* 400 86400)) 'age now)
                   " 1 year"))
    (should (equal (codex-ide-format-time (- now (* 10 3600)) 'age now)
                   "10 hours"))
    ;; Abbreviated units are Magit's characters.
    (should (equal (codex-ide-format-time (- now (* 3 86400))
                                          'age-abbreviated now)
                   " 3d"))
    (should (equal (codex-ide-format-time (- now 120) 'age-abbreviated now)
                   " 2m"))
    (should (equal (codex-ide-format-time (- now (* 60 86400))
                                          'age-abbreviated now)
                   " 1M"))
    ;; Milliseconds and date strings are read too.
    (should (equal (codex-ide-format-time (* 1000 (- now 3600)) 'age now)
                   " 1 hour"))
    (should (equal (codex-ide-format-time
                    (format-time-string "%Y-%m-%dT%H:%M:%S%z" (- now 300))
                    'age now)
                   " 5 minutes"))
    (should-not (codex-ide-format-time nil 'age now))
    (should-not (codex-ide-format-time "not a time" 'age now))))

(ert-deftest codex-ide-format-time-follows-the-option ()
  (let ((time 1700000000))
    (let ((codex-ide-time-style "%Y-%m-%d %H:%M"))
      (should (equal (codex-ide-format-time time)
                     (format-time-string "%Y-%m-%d %H:%M" time))))
    (let ((codex-ide-time-style 'age-abbreviated))
      (should (equal (codex-ide-format-time time nil (+ time 7200)) " 2h")))))

(ert-deftest codex-ide-time-width-fits-every-time ()
  (let ((now 1700000000))
    (dolist (seconds '(0 1 59 3599 86399 604799 2629745 31556951 999999999))
      (dolist (style '(age age-abbreviated))
        (should (<= (string-width (codex-ide-format-time (- now seconds)
                                                         style now))
                    (codex-ide-time-width style))))))
  (should (= (codex-ide-time-width "%Y-%m-%d %H:%M") 16)))

(defvar global-linum-mode)
(defvar global-nlinum-mode)

(ert-deftest codex-ide-disable-line-numbers-follows-magit ()
  ;; Like Magit, each line-number mode is turned off only when its global
  ;; mode is on, and only when it exists.
  (let ((global-linum-mode nil)
        (global-nlinum-mode t)
        (codex-ide-disable-line-numbers t)
        calls)
    (cl-letf (((symbol-function 'linum-mode)
               (lambda (arg) (push (list 'linum arg) calls)))
              ((symbol-function 'nlinum-mode)
               (lambda (arg) (push (list 'nlinum arg) calls))))
      (with-temp-buffer
        (codex-ide-disable-line-numbers))
      (should (equal calls '((nlinum -1))))
      (setq calls nil)
      (let ((codex-ide-disable-line-numbers nil))
        (with-temp-buffer
          (codex-ide-disable-line-numbers)))
      (should-not calls))))

(provide 'codex-ide-utils-tests)

;;; codex-ide-utils-tests.el ends here
