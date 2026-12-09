;;; codex-ide-renderer-tests.el --- Tests for codex-ide renderer -*- lexical-binding: t; -*-

;;; Commentary:

;; Coverage for the transcript view: prompts, insertion, approvals,
;; elicitations, command output, and theme faces.  Each renderer module
;; has its own test file.

;;; Code:

(require 'cl-lib)
(require 'ert)
(require 'subr-x)
(require 'codex-ide-test-fixtures)
(require 'codex-ide)

(ert-deftest codex-ide-renderer-user-prompt-keeps-path-mention-button-face ()
  (with-temp-buffer
    (insert (propertize "prefix " 'face 'default))
    (let ((start (point)))
      (insert-text-button
       "@README.md"
       'codex-ide-mention-kind 'file
       'face 'codex-ide-path-mention-face
       'action #'ignore)
      (codex-ide-renderer-style-user-prompt-region
       (point-min) (point-max))
      (should (equal (get-text-property start 'face)
                     '(codex-ide-path-mention-face
                       codex-ide-user-prompt-face)))
      (should (button-at start)))))

(ert-deftest codex-ide-renderer-theme-face-specs-follow-default-colors ()
  (cl-letf (((symbol-function 'face-background)
             (lambda (face &optional _frame _inherit)
               (when (eq face 'default)
                 "#101010")))
            ((symbol-function 'face-foreground)
             (lambda (face &optional _frame _inherit)
               (when (eq face 'default)
                 "#f0f0f0"))))
    (should (equal (plist-get (cdr (car (codex-ide-renderer--user-prompt-face-spec)))
                              :background)
                   "#1f1f1f"))
    (should (equal (plist-get (cdr (car (codex-ide-renderer--output-separator-face-spec)))
                              :foreground)
                   "#595959"))
    (should-not (plist-member
                 (cdr (car (codex-ide-renderer--command-output-face-spec)))
                 :background))))

(ert-deftest codex-ide-renderer-refresh-theme-faces-reapplies-session-face-specs ()
  (let (seen)
    (cl-letf (((symbol-function 'face-spec-set)
               (lambda (face spec &optional _spec-type)
                 (push (cons face spec) seen)))
              ((symbol-function 'face-background)
               (lambda (face &optional _frame _inherit)
                 (when (eq face 'default)
                   "#ffffff")))
              ((symbol-function 'face-foreground)
               (lambda (face &optional _frame _inherit)
                 (when (eq face 'default)
                   "#000000"))))
      (codex-ide-renderer-refresh-theme-faces))
    (should (equal seen
                   (list
                    (cons 'codex-ide-result-rail-face
                          '((t :inherit (shadow fringe))))
                    (cons 'codex-ide-command-output-face
                          '((t :inherit fixed-pitch
                               :extend t)))
                    (cons 'codex-ide-output-separator-face
                          '((t :foreground "#c7c7c7")))
                    (cons 'codex-ide-user-prompt-face
                          '((t :inherit default
                               :background "#f2f2f2"
                               :extend t))))))))

(ert-deftest codex-ide-renderer-schedule-theme-refresh-defers-and-coalesces ()
  (let ((codex-ide-renderer--theme-refresh-timer nil)
        (scheduled-count 0)
        (refresh-count 0)
        scheduled-callback)
    (cl-letf (((symbol-function 'run-at-time)
               (lambda (_secs _repeat function &rest _args)
                 (setq scheduled-count (1+ scheduled-count)
                       scheduled-callback function)
                 :timer))
              ((symbol-function 'codex-ide-renderer-refresh-theme-faces)
               (lambda ()
                 (setq refresh-count (1+ refresh-count)))))
      (codex-ide-renderer-schedule-theme-refresh)
      (codex-ide-renderer-schedule-theme-refresh)
      (should (= scheduled-count 1))
      (should (= refresh-count 0))
      (funcall scheduled-callback)
      (should (= refresh-count 1))
      (should-not codex-ide-renderer--theme-refresh-timer)
      (codex-ide-renderer-schedule-theme-refresh)
      (should (= scheduled-count 2)))))

(ert-deftest codex-ide-renderer-replaces-marker-region ()
  (with-temp-buffer
    (insert "Selected: old\n")
    (let ((start (copy-marker 11))
          (end (copy-marker 14 t)))
      (codex-ide-renderer-replace-marker-region start end "new")
      (should (equal (buffer-string) "Selected: new\n"))
      (should (= (marker-position end) 14)))))

(ert-deftest codex-ide-renderer-replaces-region ()
  (with-temp-buffer
    (insert "prefix old suffix")
    (let ((range (codex-ide-renderer-replace-region 8 11 "new")))
      (should (equal (buffer-string) "prefix new suffix"))
      (should (equal range '(8 . 11)))
      (should-not (get-text-property 8 'read-only)))))

(ert-deftest codex-ide-renderer-inserts-read-only-newlines ()
  (with-temp-buffer
    (insert "Agent output")
    (let ((range (codex-ide-renderer-insert-read-only-newlines 2)))
      (should (equal (buffer-string) "Agent output\n\n"))
      (should (equal range '(13 . 15)))
      (should (get-text-property 13 'read-only))
      (should (get-text-property 14 'read-only)))))

(ert-deftest codex-ide-renderer-inserts-input-prompt-with-separator ()
  (with-temp-buffer
    (insert "Agent output")
    (let* ((result (codex-ide-renderer-insert-input-prompt "draft" t))
           (transcript-start (plist-get result :transcript-start))
           (active-boundary (plist-get result :active-boundary))
           (prompt-start (plist-get result :prompt-start))
           (input-start (plist-get result :input-start)))
      (should (equal (buffer-string) "Agent output\n\n> draft"))
      (should (= (marker-position transcript-start) 13))
      (should (= (marker-position active-boundary) 14))
      (should (= (marker-position prompt-start) 15))
      (should (= (marker-position input-start) 17))
      (should (get-text-property (marker-position prompt-start)
                                 'codex-ide-prompt-start)))))

(ert-deftest codex-ide-renderer-input-text-does-not-inherit-prompt-start ()
  (with-temp-buffer
    (let* ((result (codex-ide-renderer-insert-input-prompt "draft"))
           (input-start (marker-position (plist-get result :input-start))))
      (should-not (get-text-property input-start 'codex-ide-prompt-start)))))

(ert-deftest codex-ide-renderer-line-prompt-start-ignores-continuation-lines ()
  (with-temp-buffer
    (insert "> first line\nsecond line\n")
    (add-text-properties (point-min) (point-max)
                         '(codex-ide-prompt-start t))
    (goto-char (point-min))
    (should (codex-ide-renderer-line-has-prompt-start-p))
    (forward-line 1)
    (should-not (codex-ide-renderer-line-has-prompt-start-p))))

(ert-deftest codex-ide-renderer-input-prompt-prefix-is-read-only ()
  (with-temp-buffer
    (let* ((result (codex-ide-renderer-insert-input-prompt "draft"))
           (prompt-start (marker-position (plist-get result :prompt-start)))
           (input-start (marker-position (plist-get result :input-start))))
      (should (get-text-property prompt-start 'read-only))
      (goto-char input-start)
      (should-error (delete-backward-char 1) :type 'text-read-only)
      (should (equal (buffer-string) "> draft")))))

(ert-deftest codex-ide-renderer-inserts-running-input-list ()
  (with-temp-buffer
    (insert "Transcript")
    (let* ((result (codex-ide-renderer-insert-running-input-list
                    "Queued turns:\n  > draft\n"))
           (delete-start (plist-get result :delete-start))
           (boundary (plist-get result :boundary))
           (end (plist-get result :end)))
      (should (equal (buffer-string) "Transcript\n\nQueued turns:\n  > draft\n"))
      (should (markerp delete-start))
      (should (= (marker-position boundary) 12))
      (should (= (marker-position end) (point-max))))))

(ert-deftest codex-ide-renderer-inserts-context-summary ()
  (with-temp-buffer
    (insert "> prompt")
    (let ((range (codex-ide-renderer-insert-context-summary "focus: foo.el:12")))
      (should (equal (buffer-string) "> prompt\nfocus: foo.el:12"))
      (should (= (car range) 9))
      (should (eq (get-text-property 10 'face) 'codex-ide-item-detail-face)))))

(ert-deftest codex-ide-renderer-inserts-session-header ()
  (with-temp-buffer
    (let ((range (codex-ide-renderer-insert-session-header "/tmp/project")))
      (should (equal (substring-no-properties (buffer-string))
                     (concat
                      "*** Welcome to Codex-IDE ***\n"
                      "Project: /tmp/project\n"
                      (substitute-command-keys "Press \\[describe-mode] for help.")
                      "\n\n")))
      (should (= (car range) (point-min)))
      (should (eq (get-text-property (point-min) 'face) 'bold))
      (goto-char (point-min))
      (search-forward "C-h m")
      (let ((key-face (get-text-property (match-beginning 0) 'face)))
        (should (memq 'help-key-binding key-face))
        (should (memq 'font-lock-comment-face key-face))
        (should (eq (get-text-property (match-beginning 0) 'font-lock-face)
                    'help-key-binding)))
      (should (get-text-property (point-min) 'read-only)))))

(ert-deftest codex-ide-renderer-inserts-approval-resolution ()
  (with-temp-buffer
    (let ((range (codex-ide-renderer-insert-approval-resolution
                  "accept for session")))
      (should (equal (buffer-string) "Selected: accept for session\n"))
      (should (= (car range) (point-min)))
      (should (eq (get-text-property (point-min) 'face)
                  'codex-ide-approval-label-face)))))

(ert-deftest codex-ide-renderer-inserts-approval-detail-command ()
  (with-temp-buffer
    (codex-ide-renderer-insert-approval-detail
     '(:kind command :text "git status"))
    (should (string-match-p "Run the following command?" (buffer-string)))
    (should (string-match-p "git status" (buffer-string)))
    (goto-char (point-min))
    (search-forward "git status")
    (should (eq (get-text-property (match-beginning 0) 'face)
                'codex-ide-item-summary-face))))

(ert-deftest codex-ide-renderer-inserts-command-output-body ()
  (with-temp-buffer
    (let* ((overlay (make-overlay (point-min) (point-min)))
           (range (codex-ide-renderer-insert-command-output-body
                   "line 1\nline 2\n"
                   :keymap codex-ide-renderer-link-keymap
                   :overlay overlay
                   :overlay-property 'codex-ide-command-output-overlay
                   :properties '(mouse-face highlight))))
      (should (equal (buffer-string) "line 1\nline 2\n"))
      (should (eq (get-text-property (car range) 'face)
                  'codex-ide-command-output-face))
      (should (eq (get-text-property (car range) 'keymap)
                  codex-ide-renderer-link-keymap))
      (should (eq (get-text-property (car range) 'mouse-face) 'highlight))
      (should (eq (get-text-property (car range)
                                     'codex-ide-command-output-overlay)
                  overlay))
      (let* ((rails (overlay-get overlay :result-rail-overlays))
             (rail-string (overlay-get (car rails) 'before-string)))
        (should (= (length rails) 2))
        (should (equal (get-text-property 0 'display rail-string)
                       '(left-fringe codex-ide-result-rail
                                     codex-ide-result-rail-face))))
      (should (get-text-property (car range) 'read-only)))))

(ert-deftest codex-ide-renderer-clears-result-rail-overlays ()
  (with-temp-buffer
    (let ((overlay (make-overlay (point-min) (point-min))))
      (insert "line 1\nline 2\n")
      (codex-ide-renderer-add-result-rail-overlays
       (point-min) (point-max) overlay)
      (let ((rails (overlay-get overlay :result-rail-overlays)))
        (should (= (length rails) 2))
        (codex-ide-renderer-clear-result-rail-overlays overlay)
        (should-not (overlay-get overlay :result-rail-overlays))
        (dolist (rail rails)
          (should-not (overlay-buffer rail)))))))

(ert-deftest codex-ide-renderer-inserts-elicitation-text-field ()
  (with-temp-buffer
    (let* ((result (codex-ide-renderer-insert-elicitation-field
                    "Name" 'text "Ada" nil nil nil nil))
           (start (plist-get result :start-marker))
           (end (plist-get result :end-marker))
           (ranges (plist-get result :writable-ranges)))
      (should (equal (buffer-string)
                     "Name:\n    Ada\n\n"))
      (should (= (marker-position start) 11))
      (should (= (marker-position end) 15))
      (should (= (length ranges) 1)))))

(ert-deftest codex-ide-renderer-inserts-elicitation-choice-field ()
  (with-temp-buffer
    (let ((chosen nil))
      (let ((result (codex-ide-renderer-insert-elicitation-field
                     "Mode"
                     'choice
                     "true"
                     '(("true" . t) ("false" . :json-false))
                     nil
                     (lambda (label value)
                       (setq chosen (cons label value)))
                     nil)))
        (should (string-match-p "Mode:\n    Selected: true\n" (buffer-string)))
        (goto-char (point-min))
        (search-forward "[false]")
        (button-activate (button-at (match-beginning 0)))
        (should (equal chosen '("false" . :json-false)))
        (should (markerp (plist-get result :display-start-marker)))
        (should (markerp (plist-get result :display-end-marker)))))))

(provide 'codex-ide-renderer-tests)

;;; codex-ide-renderer-tests.el ends here
