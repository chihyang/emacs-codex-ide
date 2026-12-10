;;; codex-ide-renderer-markdown-tests.el --- Tests for the markdown pipeline -*- lexical-binding: t; -*-

;;; Commentary:

;; Coverage for `codex-ide-renderer-markdown': inline passes, size
;; limits, rendering while streaming, and math in the pipeline.

;;; Code:

(require 'cl-lib)
(require 'ert)
(require 'subr-x)
(require 'codex-ide-test-fixtures)
(require 'codex-ide)

(defmacro codex-ide-renderer-markdown-test-with-agent-message-buffer (&rest body)
  "Run BODY in a temporary current-agent-message buffer.
BODY may refer to the lexical variable `session'."
  (declare (indent 0) (debug t))
  `(with-temp-buffer
     (let* ((codex-ide--session-metadata (make-hash-table :test 'eq))
            (session (make-codex-ide-session
                      :buffer (current-buffer)
                      :current-message-item-id "msg-1"
                      :current-message-prefix-inserted t
                      :item-states (make-hash-table :test 'equal))))
       (setf (codex-ide-session-current-message-start-marker session)
             (copy-marker (point-min)))
       (codex-ide--session-metadata-put
        session
        :agent-message-stream-render-start-marker
        (copy-marker (point-min)))
       ,@body)))

(ert-deftest codex-ide-renderer-markdown-renders-leading-underscore-inline-code ()
  (with-temp-buffer
    (insert "prefix `_x_yz` suffix")
    (codex-ide-renderer-markdown-render-region (point-min) (point-max))
    (goto-char (point-min))
    (search-forward "_x_yz")
    (let ((code-pos (match-beginning 0))
          (open-tick-pos (1- (match-beginning 0)))
          (close-tick-pos (match-end 0)))
      (should (eq (get-text-property code-pos 'face) 'font-lock-keyword-face))
      (should (get-text-property code-pos 'codex-ide-markdown))
      (should (equal (get-text-property open-tick-pos 'display) ""))
      (should (equal (get-text-property close-tick-pos 'display) ""))
      (should-not (memq 'italic
                        (ensure-list (get-text-property code-pos 'face)))))))

(ert-deftest codex-ide-renderer-markdown-renders-bold-containing-inline-code ()
  (with-temp-buffer
    (insert "**bold with `verbatim` and `_x_yz` inside**\n")
    (codex-ide-renderer-markdown-render-region (point-min) (point-max))
    (should (equal (buffer-string)
                   "bold with `verbatim` and `_x_yz` inside\n"))
    (goto-char (point-min))
    (search-forward "bold")
    (should (memq 'bold
                  (ensure-list (get-text-property (match-beginning 0) 'face))))
    (search-forward "verbatim")
    (let ((code-pos (match-beginning 0)))
      (should (get-text-property code-pos 'codex-ide-markdown))
      (should (memq 'font-lock-keyword-face
                    (ensure-list (get-text-property code-pos 'face))))
      (should (memq 'bold
                    (ensure-list (get-text-property code-pos 'face)))))
    (search-forward "_x_yz")
    (let ((code-pos (match-beginning 0)))
      (should (get-text-property code-pos 'codex-ide-markdown))
      (should (memq 'font-lock-keyword-face
                    (ensure-list (get-text-property code-pos 'face))))
      (should (memq 'bold
                    (ensure-list (get-text-property code-pos 'face))))
      (should-not (memq 'italic
                        (ensure-list (get-text-property code-pos 'face)))))))

(ert-deftest codex-ide-renderer-markdown-streaming-renders-completed-inline-markdown ()
  (codex-ide-renderer-markdown-test-with-agent-message-buffer
   (insert "Use `code` here.\n")
   (codex-ide--render-current-agent-message-markdown-streaming session "msg-1")
   (goto-char (point-min))
   (search-forward "code")
   (should (get-text-property (1- (point)) 'codex-ide-markdown))
   (should (eq (get-text-property (1- (point)) 'face)
               'font-lock-keyword-face))))

(ert-deftest codex-ide-renderer-markdown-streaming-holds-incomplete-inline-markdown ()
  (codex-ide-renderer-markdown-test-with-agent-message-buffer
   (let ((scheduled nil)
         (cancelled nil))
     (cl-letf (((symbol-function 'run-at-time)
                (lambda (seconds repeat function buffer)
                  (setq scheduled (list seconds repeat function buffer))
                  'codex-ide-renderer-test-timer))
               ((symbol-function 'timerp)
                (lambda (object)
                  (eq object 'codex-ide-renderer-test-timer)))
               ((symbol-function 'cancel-timer)
                (lambda (timer)
                  (setq cancelled timer))))
       (insert "Use `co")
       (codex-ide--render-current-agent-message-markdown-streaming session "msg-1")
       (goto-char (point-min))
       (search-forward "co")
       (should-not (get-text-property (1- (point)) 'codex-ide-markdown))
       (should (get-text-property (1- (point)) 'invisible))
       (should (equal (car scheduled) 3.0))
       (goto-char (point-max))
       (insert "de` here")
       (codex-ide--render-current-agent-message-markdown-streaming session "msg-1")
       (goto-char (point-min))
       (search-forward "code")
       (should (get-text-property (1- (point)) 'codex-ide-markdown))
       (should-not (get-text-property (1- (point)) 'invisible))
       (should (eq (get-text-property (1- (point)) 'face)
                   'font-lock-keyword-face))
       (should (eq cancelled 'codex-ide-renderer-test-timer))))))

(ert-deftest codex-ide-renderer-markdown-streaming-defers-incomplete-file-links ()
  (codex-ide-renderer-markdown-test-with-agent-message-buffer
   (cl-letf (((symbol-function 'run-at-time)
              (lambda (&rest _args)
                'codex-ide-renderer-test-timer))
             ((symbol-function 'timerp)
              (lambda (object)
                (eq object 'codex-ide-renderer-test-timer)))
             ((symbol-function 'cancel-timer)
              #'ignore))
     (insert "Open [`foo.el`](/tmp/foo.el:12")
     (codex-ide--render-current-agent-message-markdown-streaming session "msg-1")
     (goto-char (point-min))
     (search-forward "foo.el")
     (should (get-text-property (match-beginning 0) 'invisible))
     (goto-char (point-max))
     (insert ")")
     (codex-ide--render-current-agent-message-markdown-streaming session "msg-1")
     (goto-char (point-min))
     (search-forward "foo.el")
     (should-not (get-text-property (match-beginning 0) 'invisible))
     (should (eq (get-text-property (match-beginning 0) 'face) 'link)))))

(ert-deftest codex-ide-renderer-markdown-streaming-renders-completed-inline-code-on-current-line ()
  (codex-ide-renderer-markdown-test-with-agent-message-buffer
   (cl-letf (((symbol-function 'run-at-time)
              (lambda (&rest _args)
                (ert-fail "completed inline code should render immediately"))))
     (insert "Use `copy-marker`")
     (codex-ide--render-current-agent-message-markdown-streaming session "msg-1")
     (goto-char (point-min))
     (search-forward "copy-marker")
     (let ((code-pos (match-beginning 0)))
       (should (get-text-property code-pos 'codex-ide-markdown))
       (should (eq (get-text-property code-pos 'face)
                   'font-lock-keyword-face))
       (should-not (get-text-property code-pos 'invisible))))))

(ert-deftest codex-ide-renderer-markdown-streaming-renders-completed-file-link-on-current-line ()
  (codex-ide-renderer-markdown-test-with-agent-message-buffer
   (cl-letf (((symbol-function 'run-at-time)
              (lambda (&rest _args)
                (ert-fail "completed file link should render immediately"))))
     (insert "Open [`foo.el`](/tmp/foo.el:12)")
     (codex-ide--render-current-agent-message-markdown-streaming session "msg-1")
     (goto-char (point-min))
     (search-forward "foo.el")
     (let ((link-pos (match-beginning 0)))
       (should (get-text-property link-pos 'codex-ide-markdown))
       (should (eq (get-text-property link-pos 'face) 'link))
       (should-not (get-text-property link-pos 'invisible))))))

(ert-deftest codex-ide-renderer-markdown-streaming-renders-closed-fenced-code-block ()
  (codex-ide-renderer-markdown-test-with-agent-message-buffer
   (insert "```javascript\nconst x = 1;\n")
   (codex-ide--render-current-agent-message-markdown-streaming session "msg-1")
   (goto-char (point-min))
   (search-forward "```javascript")
   (should (equal (get-text-property (match-beginning 0) 'display) ""))
   (goto-char (point-min))
   (search-forward "const x")
   (let ((code-pos (match-beginning 0)))
     (should (memq 'fixed-pitch
                   (ensure-list (get-text-property code-pos 'face))))
     (should (memq 'font-lock-keyword-face
                   (ensure-list (get-text-property code-pos 'face))))
     (should-not (get-text-property code-pos 'invisible)))
   (goto-char (point-max))
   (insert "```\n")
   (codex-ide--render-current-agent-message-markdown-streaming session "msg-1")
   (goto-char (point-min))
   (search-forward "const x")
   (let ((code-pos (match-beginning 0)))
     (should (memq 'fixed-pitch
                   (ensure-list (get-text-property code-pos 'face))))
     (should (memq 'font-lock-keyword-face
                   (ensure-list (get-text-property code-pos 'face)))))))

(ert-deftest codex-ide-renderer-markdown-streaming-does-not-defer-fence-line ()
  (codex-ide-renderer-markdown-test-with-agent-message-buffer
   (cl-letf (((symbol-function 'run-at-time)
              (lambda (&rest _args)
                (ert-fail "triple-backtick fences should not be delayed"))))
     (insert "```javascript")
     (codex-ide--render-current-agent-message-markdown-streaming session "msg-1")
     (goto-char (point-min))
     (search-forward "```javascript")
     (should (equal (get-text-property (match-beginning 0) 'display) ""))
     (should-not (get-text-property (match-beginning 0) 'invisible)))))

(ert-deftest codex-ide-renderer-markdown-streaming-does-not-render-inline-code-inside-open-fence ()
  (codex-ide-renderer-markdown-test-with-agent-message-buffer
   (cl-letf (((symbol-function 'run-at-time)
              (lambda (&rest _args)
                (ert-fail "open fenced code blocks should not use inline delay"))))
     (insert "```text\nliteral `copy-marker`")
     (codex-ide--render-current-agent-message-markdown-streaming session "msg-1")
     (goto-char (point-min))
     (search-forward "copy-marker")
     (should (get-text-property (match-beginning 0) 'codex-ide-markdown))
     (should (memq 'fixed-pitch
                   (ensure-list
                    (get-text-property (match-beginning 0) 'face))))
     (should-not (memq 'font-lock-keyword-face
                       (ensure-list
                        (get-text-property (match-beginning 0) 'face))))
     (should-not (get-text-property (match-beginning 0) 'invisible)))))

(ert-deftest codex-ide-renderer-markdown-streaming-defers-trailing-table-until-following-text ()
  (codex-ide-renderer-markdown-test-with-agent-message-buffer
   (insert "| Name | Age |\n| --- | ---: |\n| Bob | 3 |\n")
   (codex-ide--render-current-agent-message-markdown-streaming session "msg-1")
   (goto-char (point-min))
   (search-forward "| Bob | 3 |")
   (should (get-text-property (match-beginning 0)
                              'codex-ide-markdown-deferred))
   (should (get-text-property (match-beginning 0) 'invisible))
   (goto-char (point-max))
   (insert "\nDone\n")
   (codex-ide--render-current-agent-message-markdown-streaming session "msg-1")
   (should (string-match-p (concat "^" (codex-ide-test-table-row-regexp "| Bob  |   3 |") "$") (buffer-string)))
   (goto-char (point-min))
   (re-search-forward (codex-ide-test-table-row-regexp "| Bob  |   3 |"))
   (should (get-text-property
            (match-beginning 0)
            'codex-ide-markdown-table-original))))

(ert-deftest codex-ide-renderer-markdown-streaming-hides-possible-table-header ()
  (codex-ide-renderer-markdown-test-with-agent-message-buffer
   (insert "| Feature | `Example` |\n")
   (codex-ide--render-current-agent-message-markdown-streaming session "msg-1")
   (goto-char (point-min))
   (search-forward "Example")
   (should (get-text-property (1- (point)) 'codex-ide-markdown-deferred))
   (should (get-text-property (1- (point)) 'invisible))
   (should-not (get-text-property (1- (point)) 'codex-ide-markdown))
   (goto-char (point-max))
   (insert "| --- | --- |\n| Inline | `copy-marker` |\n\nDone\n")
   (codex-ide--render-current-agent-message-markdown-streaming session "msg-1")
   (should (string-match-p (concat "^" (codex-ide-test-table-row-regexp "| Inline  | copy-marker |") "$") (buffer-string)))
   (goto-char (point-min))
   (re-search-forward (codex-ide-test-table-row-regexp "| Inline  | copy-marker |"))
   (should (get-text-property
            (match-beginning 0)
            'codex-ide-markdown-table-original))))

(ert-deftest codex-ide-renderer-markdown-streaming-wide-table-shrink-keeps-tail-cleanup-in-range ()
  (codex-ide-renderer-markdown-test-with-agent-message-buffer
   (let ((codex-ide-renderer-table-max-width 48)
         (codex-ide-renderer-table-max-cell-width 22)
         (codex-ide-renderer-table-min-cell-width 8))
     (insert "| File | Summary |\n")
     (insert "| --- | --- |\n")
     (insert "| [`foo.el`](/tmp/some/really/long/path/foo.el#L3C2) | This is a long streaming table cell that should render to less text than the original markdown source. |\n")
     (should
      (codex-ide--render-current-agent-message-markdown-streaming
       session
       "msg-1"))
     (goto-char (point-min))
     (search-forward "foo.el")
     (should (get-text-property (match-beginning 0)
                                'codex-ide-markdown-deferred))
     (codex-ide--render-current-agent-message-markdown session "msg-1" t)
     (should (string-prefix-p
              (if (codex-ide-renderer-table--unicode-box-safe-p)
                  "┌"
                "+")
              (buffer-string)))
     (goto-char (point-min))
     (search-forward "foo.el")
     (should (button-at (match-beginning 0))))))

(ert-deftest codex-ide-renderer-markdown-streaming-releases-pipe-line-when-not-table ()
  (codex-ide-renderer-markdown-test-with-agent-message-buffer
   (insert "| Not a `table` row |\n")
   (codex-ide--render-current-agent-message-markdown-streaming session "msg-1")
   (goto-char (point-min))
   (search-forward "table")
   (should-not (get-text-property (1- (point)) 'codex-ide-markdown))
   (goto-char (point-max))
   (insert "plain next line\n")
   (codex-ide--render-current-agent-message-markdown-streaming session "msg-1")
   (goto-char (point-min))
   (search-forward "table")
   (should (get-text-property (1- (point)) 'codex-ide-markdown))))

(ert-deftest codex-ide-renderer-markdown-streaming-hides-trailing-table-during-next-partial-row ()
  (codex-ide-renderer-markdown-test-with-agent-message-buffer
   (insert "| Name | Age |\n| --- | ---: |\n| Bob | 3 |\n")
   (codex-ide--render-current-agent-message-markdown-streaming session "msg-1")
   (goto-char (point-max))
   (insert "| S")
   (codex-ide--render-current-agent-message-markdown-streaming session "msg-1")
   (goto-char (point-min))
   (search-forward "| Bob | 3 |")
   (should (get-text-property (match-beginning 0)
                              'codex-ide-markdown-deferred))
   (goto-char (point-max))
   (search-backward "| S")
   (should (get-text-property (point) 'codex-ide-markdown-deferred))
   (goto-char (point-max))
   (insert "ue | 12 |\n")
   (codex-ide--render-current-agent-message-markdown-streaming session "msg-1")
   (goto-char (point-min))
   (search-forward "| Sue | 12 |")
   (should (get-text-property (match-beginning 0)
                              'codex-ide-markdown-deferred))))

(ert-deftest codex-ide-renderer-markdown-streaming-renders-deferred-table-after-following-text ()
  (codex-ide-renderer-markdown-test-with-agent-message-buffer
   (insert "| Name | Age |\n| --- | ---: |\n| Bob | 3 |\n")
   (codex-ide--render-current-agent-message-markdown-streaming session "msg-1")
   (goto-char (point-max))
   (insert "| S")
   (codex-ide--render-current-agent-message-markdown-streaming session "msg-1")
   (goto-char (point-max))
   (search-backward "| S")
   (should (get-text-property (point) 'codex-ide-markdown-deferred))
   (should (get-text-property (point) 'invisible))
   (goto-char (point-max))
   (insert "ue | 12 |\n\nDone\n")
   (codex-ide--render-current-agent-message-markdown-streaming session "msg-1")
   (goto-char (point-min))
   (re-search-forward (codex-ide-test-table-row-regexp "| Sue  |  12 |"))
   (should-not (get-text-property (match-beginning 0)
                                  'codex-ide-markdown-deferred))
   (should-not (get-text-property (match-beginning 0) 'invisible))))

(ert-deftest codex-ide-renderer-markdown-streaming-does-not-hide-lone-pipe-line ()
  (codex-ide-renderer-markdown-test-with-agent-message-buffer
   (insert "| just a partial thought")
   (codex-ide--render-current-agent-message-markdown-streaming session "msg-1")
   (goto-char (point-min))
   (should-not (get-text-property (point) 'codex-ide-markdown-deferred))
   (should-not (get-text-property (point) 'invisible))))

(ert-deftest codex-ide-renderer-markdown-streaming-notification-defers-table-until-completion ()
  (let ((project-dir (codex-ide-test--make-temp-project)))
    (codex-ide-test-with-fixture project-dir
				 (codex-ide-test-with-fake-processes
				  (let ((session (codex-ide--create-process-session)))
				    (codex-ide--handle-notification
				     session
				     '((method . "turn/started")
				       (params . ((turn . ((id . "turn-1")))))))
				    (codex-ide--handle-notification
				     session
				     '((method . "item/agentMessage/delta")
				       (params . ((itemId . "msg-1")
						  (delta . "| Name | Age |\n| --- | ---: |\n| Bob | 3 |\n")))))
				    (with-current-buffer (codex-ide-session-buffer session)
				      (goto-char (point-min))
				      (search-forward "| Bob | 3 |")
				      (should (get-text-property
					       (match-beginning 0)
					       'codex-ide-markdown-deferred)))
				    (codex-ide--handle-notification
				     session
				     '((method . "item/agentMessage/delta")
				       (params . ((itemId . "msg-1")
						  (delta . "| Sue | 12 |\n")))))
				    (with-current-buffer (codex-ide-session-buffer session)
				      (goto-char (point-min))
				      (search-forward "| Sue | 12 |")
				      (should (get-text-property
					       (match-beginning 0)
					       'codex-ide-markdown-deferred)))
				    (codex-ide--handle-notification
				     session
				     '((method . "item/completed")
				       (params . ((item . ((id . "msg-1")
							   (type . "agentMessage")
							   (status . "completed")))))))
				    (with-current-buffer (codex-ide-session-buffer session)
				      (should (string-match-p (concat "^" (codex-ide-test-table-row-regexp "| Bob  |   3 |") "$") (buffer-string)))
				      (should (string-match-p (concat "^" (codex-ide-test-table-row-regexp "| Sue  |  12 |") "$") (buffer-string)))
				      (goto-char (point-min))
				      (re-search-forward (codex-ide-test-table-row-regexp "| Sue  |  12 |"))
				      (should (get-text-property
					       (match-beginning 0)
					       'codex-ide-markdown-table-original))))))))

(ert-deftest codex-ide-renderer-markdown-completion-skips-over-size-limit ()
  (codex-ide-renderer-markdown-test-with-agent-message-buffer
   (let ((codex-ide-renderer-markdown-render-max-chars 10))
     (insert "This longer message has `code` here.\n")
     (codex-ide--render-current-agent-message-markdown-streaming session "msg-1")
     (codex-ide--render-current-agent-message-markdown session "msg-1" t)
     (goto-char (point-min))
     (search-forward "code")
     (should-not (get-text-property (1- (point)) 'codex-ide-markdown))
     (should-not (get-text-property (1- (point)) 'face)))))

(ert-deftest codex-ide-renderer-markdown-streaming-size-limit-applies-to-spans ()
  (codex-ide-renderer-markdown-test-with-agent-message-buffer
   (let ((codex-ide-renderer-markdown-render-max-chars 25))
     (insert "Use `a`.\n")
     (codex-ide--render-current-agent-message-markdown-streaming session "msg-1")
     (goto-char (point-max))
     (insert "This plain filler line is intentionally longer than the limit.\n")
     (codex-ide--render-current-agent-message-markdown-streaming session "msg-1")
     (goto-char (point-max))
     (insert "Use `b`.\n")
     (codex-ide--render-current-agent-message-markdown-streaming session "msg-1")
     (goto-char (point-min))
     (search-forward "a")
     (should (get-text-property (1- (point)) 'codex-ide-markdown))
     (search-forward "b")
     (should (get-text-property (1- (point)) 'codex-ide-markdown)))))

(ert-deftest codex-ide-renderer-markdown-completion-preserves-streamed-over-size-limit ()
  (codex-ide-renderer-markdown-test-with-agent-message-buffer
   (let ((codex-ide-renderer-markdown-render-max-chars 25))
     (insert "Use `a`.\n")
     (codex-ide--render-current-agent-message-markdown-streaming session "msg-1")
     (goto-char (point-min))
     (search-forward "a")
     (should (get-text-property (1- (point)) 'codex-ide-markdown))
     (goto-char (point-max))
     (insert "This trailing dirty span is intentionally longer than the limit.\n")
     (codex-ide--render-current-agent-message-markdown session "msg-1" t)
     (goto-char (point-min))
     (search-forward "a")
     (should (get-text-property (1- (point)) 'codex-ide-markdown)))))

(defun codex-ide-renderer-markdown-test--render-math (text)
  "Return TEXT rendered as a reply, as a string with its properties."
  (with-temp-buffer
    (insert text)
    (codex-ide-renderer-markdown-render-region (point-min) (point-max) t)
    (buffer-string)))

(ert-deftest codex-ide-renderer-markdown-math-rendering-keeps-source-text ()
  (let* ((text "Sum $a * b * c$ and **bold** and $$\nx*y*z\n$$\n")
         (rendered (codex-ide-renderer-markdown-test--render-math text)))
    (should (equal (substring-no-properties rendered)
                   "Sum $a * b * c$ and bold and $$\nx*y*z\n$$\n"))
    (should-not (text-property-any 0 (length rendered) 'display "" rendered))
    (let ((pos (string-search "a * b" rendered)))
      (should (get-text-property pos 'codex-ide-markdown-math rendered))
      (should-not (get-text-property pos 'face rendered)))))

(ert-deftest codex-ide-renderer-markdown-math-rendering-skips-code ()
  (let ((rendered (codex-ide-renderer-markdown-test--render-math
                   "Run `echo $HOME$` now.\n\n```sh\necho $a$\n```\n")))
    (should-not (text-property-not-all 0 (length rendered)
                                       'codex-ide-markdown-math nil
                                       rendered))))

(ert-deftest codex-ide-renderer-markdown-math-clearing-removes-only-marks ()
  (with-temp-buffer
    (insert "See $x*y$ and `code`.\n")
    (codex-ide-renderer-markdown-render-region (point-min) (point-max) t)
    (codex-ide-renderer-markdown--clear-properties (point-min) (point-max))
    (should (equal (buffer-string) "See $x*y$ and `code`.\n"))
    (should-not (text-property-not-all (point-min) (point-max)
                                       'codex-ide-markdown nil))
    (should-not (text-property-not-all (point-min) (point-max)
                                       'codex-ide-markdown-math nil))))

(ert-deftest codex-ide-renderer-markdown-math-streaming-holds-open-display-math ()
  (codex-ide-renderer-markdown-test-with-agent-message-buffer
   (insert "Before *it*\n$$\na*b*c\n")
   (codex-ide--render-current-agent-message-markdown-streaming session "msg-1")
   (should (string-prefix-p "Before it\n$$\na*b*c\n" (buffer-string)))
   (goto-char (point-max))
   (insert "$$\nafter\n")
   (codex-ide--render-current-agent-message-markdown-streaming session "msg-1")
   (should (equal (buffer-string) "Before it\n$$\na*b*c\n$$\nafter\n"))
   (should (equal (mapcar (lambda (f) (plist-get f :latex))
                          (codex-ide-renderer-math-in-region
                           (point-min) (point-max)))
                  '("\na*b*c\n")))))

(ert-deftest codex-ide-renderer-markdown-math-streaming-releases-after-blank-line ()
  (codex-ide-renderer-markdown-test-with-agent-message-buffer
   (insert "$$ costs\n\nThen *it*\n")
   (codex-ide--render-current-agent-message-markdown-streaming session "msg-1")
   (should (equal (buffer-string) "$$ costs\n\nThen it\n"))))

(ert-deftest codex-ide-renderer-markdown-math-streaming-ignores-delimiters-in-code ()
  (codex-ide-renderer-markdown-test-with-agent-message-buffer
   (insert "Use `$$` now.\nThen *it*\nmore")
   (codex-ide--render-current-agent-message-markdown-streaming session "msg-1")
   (should (string-prefix-p "Use `$$` now.\nThen it\n" (buffer-string)))))

(ert-deftest codex-ide-renderer-markdown-math-rerender-replaces-drawing ()
  (with-temp-buffer
    (insert "See $x$ here.\n")
    (let ((codex-ide-renderer-math-functions
           (list (lambda (start end _info)
                   (overlay-put (make-overlay start end)
                                'codex-ide-markdown-math t)))))
      (codex-ide-renderer-markdown-render-region (point-min) (point-max) t)
      (codex-ide-renderer-markdown-render-region (point-min) (point-max) t))
    (should (= 1 (length (overlays-in (point-min) (point-max)))))
    (should (equal (buffer-string) "See $x$ here.\n"))))

(defun codex-ide-renderer-markdown-test--copy (from to)
  "Copy the current buffer's text FROM to TO as a kill would."
  (filter-buffer-substring from to))

(ert-deftest codex-ide-renderer-markdown-renders-web-links-as-buttons ()
  (with-temp-buffer
    (insert "See [the docs](https://example.com/docs) and [notes](README.md).\n")
    (codex-ide-renderer-markdown-render-region (point-min) (point-max))
    ;; The source stays; the target shows as one character.
    (should (equal (buffer-string)
                   "See [the docs](https://example.com/docs) and [notes](README.md).\n"))
    (should (equal (codex-ide-test-shown-string)
                   (codex-ide-test-hidden-urls "See [the docs](∞) and [notes](README.md).\n")))
    (goto-char (point-min))
    (search-forward "the docs")
    (let ((button (button-at (match-beginning 0))))
      (should button)
      (should (equal (button-get button 'codex-ide-url)
                     "https://example.com/docs")))
    ;; Re-rendering leaves the link as it was.
    (codex-ide-renderer-markdown-render-region (point-min) (point-max))
    (should (equal (codex-ide-test-shown-string)
                   (codex-ide-test-hidden-urls "See [the docs](∞) and [notes](README.md).\n")))))

(ert-deftest codex-ide-renderer-markdown-link-targets-keep-balanced-parens ()
  (with-temp-buffer
    (insert "See [Lisp](https://en.wikipedia.org/wiki/Lisp_(language)) "
            "(or [docs](https://example.com)).\n")
    (codex-ide-renderer-markdown-render-region (point-min) (point-max))
    (should (equal (codex-ide-test-shown-string)
                   (codex-ide-test-hidden-urls "See [Lisp](∞) (or [docs](∞)).\n")))
    (goto-char (point-min))
    (search-forward "Lisp")
    (should (equal (get-text-property (match-beginning 0) 'codex-ide-url)
                   "https://en.wikipedia.org/wiki/Lisp_(language)"))
    (search-forward "docs")
    (should (equal (get-text-property (match-beginning 0) 'codex-ide-url)
                   "https://example.com"))))

(ert-deftest codex-ide-renderer-markdown-toggle-url-hiding-shows-targets ()
  (with-temp-buffer
    (insert "Read [`guide.el`](https://example.com/a_b_c) now.\n")
    (codex-ide-renderer-markdown-render-region (point-min) (point-max))
    (should (equal (codex-ide-test-shown-string)
                   (codex-ide-test-hidden-urls "Read [`guide.el`](∞) now.\n")))
    (codex-ide-renderer-toggle-url-hiding 'toggle)
    ;; The whole target shows, untouched by emphasis, and follows too.
    (should (equal (codex-ide-test-shown-string)
                   "Read [`guide.el`](https://example.com/a_b_c) now.\n"))
    (goto-char (point-min))
    (search-forward "example.com")
    (should (equal (get-text-property (match-beginning 0) 'codex-ide-url)
                   "https://example.com/a_b_c"))
    ;; From Lisp, a positive argument hides, as in markdown-mode.
    (codex-ide-renderer-toggle-url-hiding 1)
    (should (equal (codex-ide-test-shown-string)
                   (codex-ide-test-hidden-urls "Read [`guide.el`](∞) now.\n")))))

(ert-deftest codex-ide-renderer-markdown-links-copy-as-source ()
  (with-temp-buffer
    (insert "See [codex-ide-session.el](/tmp/codex-ide-session.el) and "
            "[issue](https://example.com/issues/1).\n")
    (codex-ide-renderer-markdown-render-region (point-min) (point-max))
    ;; Hidden targets copy in full, and the copy does not keep showing
    ;; them as one character.
    (dolist (hide '(1 -1))
      (codex-ide-renderer-toggle-url-hiding hide)
      (let ((copy (codex-ide-renderer-markdown-test--copy (point-min) (point-max))))
        (should (equal (substring-no-properties copy)
                       (concat "See [codex-ide-session.el](/tmp/codex-ide-session.el)"
                               " and [issue](https://example.com/issues/1).\n")))
        (should-not (text-property-not-all 0 (length copy) 'display nil copy))))))

(ert-deftest codex-ide-renderer-markdown-tables-copy-as-source ()
  (let ((source (concat "Intro [a](https://example.com/a).\n\n"
                        "| Page | Note |\n"
                        "| --- | --- |\n"
                        "| [docs](https://example.com/d) | ok |\n"
                        "\nAfter.\n")))
    (with-temp-buffer
      (insert source)
      (codex-ide-renderer-markdown-render-region (point-min) (point-max) t)
      (should-not (string-match-p "example\\.com/d" (buffer-string)))
      ;; Everything, a table included, copies as the markdown it was.
      (should (equal (substring-no-properties
                      (codex-ide-renderer-markdown-test--copy (point-min) (point-max)))
                     source))
      (let* ((table-start (text-property-not-all
                           (point-min) (point-max)
                           'codex-ide-markdown-table-original nil))
             (table-end (next-single-property-change
                         table-start 'codex-ide-markdown-table-original)))
        ;; A table copied but for its final newline gives the same.
        (should (equal (substring-no-properties
                        (codex-ide-renderer-markdown-test--copy
                         table-start (1- table-end)))
                       (concat "| Page | Note |\n"
                               "| --- | --- |\n"
                               "| [docs](https://example.com/d) | ok |")))
        (goto-char table-end)
        (search-backward "ok")
        ;; Part of a table copies as shown, with whole links as source.
        (let ((row (codex-ide-renderer-markdown-test--copy
                    (line-beginning-position) (line-end-position))))
          (should (string-match-p (regexp-quote "[docs](https://example.com/d)") row))
          (should (string-match-p "ok" row)))
        ;; Part of a link's label is only that text.
        (search-backward "docs")
        (should (equal (substring-no-properties
                        (codex-ide-renderer-markdown-test--copy
                         (point) (+ (point) 2)))
                       "do"))))))

(ert-deftest codex-ide-renderer-markdown-hidden-target-falls-back ()
  (cl-letf (((symbol-function 'char-displayable-p) #'ignore))
    (should (equal (cddr (codex-ide-renderer--hidden-url-display)) "..."))))

(ert-deftest codex-ide-renderer-markdown-clearing-unhides-links ()
  (with-temp-buffer
    (insert "See [docs](https://example.com).\n")
    (codex-ide-renderer-markdown-render-region (point-min) (point-max))
    (codex-ide-renderer-markdown--clear-properties (point-min) (point-max))
    (should-not (text-property-not-all (point-min) (point-max) 'display nil))
    (should-not (button-at (+ (point-min) 5)))
    (should (equal (codex-ide-test-shown-string)
                   "See [docs](https://example.com).\n"))))

(ert-deftest codex-ide-renderer-markdown-incomplete-link-inside-parens ()
  (should (= (codex-ide-renderer-markdown--incomplete-link-start
              "See [Lisp](https://w.org/Lisp_(lang")
             4))
  (should (= (codex-ide-renderer-markdown--incomplete-link-start
              "See [Lisp](https://w.org/Lisp_(lang)")
             4))
  (should-not (codex-ide-renderer-markdown--incomplete-link-start
               "See [Lisp](https://w.org/Lisp_(lang)) now")))

(provide 'codex-ide-renderer-markdown-tests)

;;; codex-ide-renderer-markdown-tests.el ends here
