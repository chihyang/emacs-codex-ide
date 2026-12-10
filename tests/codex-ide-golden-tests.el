;;; codex-ide-golden-tests.el --- Whole-buffer snapshot tests -*- lexical-binding: t; -*-

;;; Commentary:

;; Golden snapshots guard refactors that must not change behavior.  Each
;; scenario drives a scripted session through the same entry points the app
;; server reaches, then serializes everything a user or the server could see:
;; buffer text, text properties, overlays, point, the requests sent, echo-area
;; messages, and the session log.  The result is compared with a snapshot
;; recorded from known-good code under tests/fixtures/golden/.
;;
;; The input is synthetic, written from the app-server schema.
;;
;; To record snapshots, run the suite with CODEX_IDE_GOLDEN_UPDATE=1.  Only do
;; that when a behavior change is intended, and review the fixture diff.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'json)
(require 'seq)
(require 'subr-x)
(require 'codex-ide)
(require 'codex-ide-session-log)
(require 'codex-ide-test-fixtures)

;;;; Serialization

(defconst codex-ide-golden--fixture-directory
  (expand-file-name "tests/fixtures/golden" codex-ide-test--root-directory)
  "Directory holding the golden snapshots.")

(defvar codex-ide-golden--replacements nil
  "Alist of (STRING . PLACEHOLDER) applied to every serialized string.
Machine-specific strings, such as the temporary project directory, are
replaced so snapshots are identical on every run.")

(defun codex-ide-golden--normalize (string)
  "Return STRING with machine-specific parts replaced by placeholders."
  (let ((case-fold-search nil))
    (dolist (replacement codex-ide-golden--replacements string)
      (setq string (string-replace (car replacement) (cdr replacement)
                                   string)))))

(defun codex-ide-golden--sort-plist (plist)
  "Return PLIST's pairs serialized and sorted by property name."
  (let (pairs)
    (while plist
      (push (cons (car plist) (codex-ide-golden--value (cadr plist))) pairs)
      (setq plist (cddr plist)))
    (sort pairs (lambda (a b)
                  (string< (format "%S" (car a)) (format "%S" (car b)))))))

(defun codex-ide-golden--string (string)
  "Serialize STRING, keeping its text properties as runs."
  (let ((text (codex-ide-golden--normalize
               (substring-no-properties string))))
    (if (next-property-change 0 string)
        (list 'propertized text (codex-ide-golden--runs string))
      (if (text-properties-at 0 string)
          (list 'propertized text (codex-ide-golden--runs string))
        text))))

(defun codex-ide-golden--value (value &optional depth)
  "Serialize VALUE into a stable, readable form.
Objects without a stable printed form become type tags; DEPTH bounds
nesting."
  (setq depth (or depth 0))
  (cond
   ((> depth 12) 'deep)
   ((null value) nil)
   ((eq value t) t)
   ((symbolp value) value)
   ((numberp value) value)
   ((stringp value) (codex-ide-golden--string value))
   ((markerp value) (list 'marker (marker-position value)))
   ((overlayp value) 'overlay)
   ((bufferp value)
    (list 'buffer (and (buffer-live-p value)
                       (codex-ide-golden--normalize (buffer-name value)))))
   ((processp value) 'process)
   ((windowp value) 'window)
   ((framep value) 'frame)
   ((hash-table-p value) 'hash-table)
   ((byte-code-function-p value) 'function)
   ((and (consp value) (memq (car value) '(closure lambda))) 'function)
   ((and (fboundp 'interpreted-function-p) (interpreted-function-p value))
    'function)
   ((and (consp value) (eq (car value) 'keymap)) 'keymap)
   ((char-table-p value) 'char-table)
   ((bool-vector-p value) 'bool-vector)
   ((recordp value) (list 'record (type-of value)))
   ((vectorp value)
    (apply #'vector (mapcar (lambda (element)
                              (codex-ide-golden--value element (1+ depth)))
                            value)))
   ((consp value)
    (let ((result nil)
          (count 0))
      (while (and (consp value) (< count 2000))
        (push (codex-ide-golden--value (car value) (1+ depth)) result)
        (setq value (cdr value)
              count (1+ count)))
      (let ((list (nreverse result)))
        (if value
            (append list (codex-ide-golden--value value (1+ depth)))
          list))))
   (t (list 'object (type-of value)))))

(defun codex-ide-golden--runs (object)
  "Return the text property runs of OBJECT, a string or the current buffer.
Each run is (START END PROPERTIES), with PROPERTIES sorted by name;
adjacent runs with equal properties are merged."
  (let* ((string-p (stringp object))
         (start (if string-p 0 (point-min)))
         (end (if string-p (length object) (point-max)))
         (runs nil))
    (while (< start end)
      (let* ((next (or (next-property-change start (and string-p object) end)
                       end))
             (props (codex-ide-golden--sort-plist
                     (text-properties-at start (and string-p object)))))
        (if (and runs (equal (nth 2 (car runs)) props)
                 (= (nth 1 (car runs)) start))
            (setcar runs (list (nth 0 (car runs)) next props))
          (push (list start next props) runs))
        (setq start next)))
    (seq-remove (lambda (run) (null (nth 2 run))) (nreverse runs))))

(defun codex-ide-golden--overlays ()
  "Return the current buffer's overlays as sorted (START END PROPERTIES)."
  (sort
   (mapcar (lambda (overlay)
             (list (overlay-start overlay)
                   (overlay-end overlay)
                   (codex-ide-golden--sort-plist
                    (overlay-properties overlay))))
           (overlays-in (point-min) (point-max)))
   (lambda (a b)
     (let ((ka (format "%S" a))
           (kb (format "%S" b)))
       (string< ka kb)))))

(defun codex-ide-golden--buffer (buffer)
  "Serialize BUFFER: name, text, property runs, overlays, and point."
  (if (not (buffer-live-p buffer))
      '(:dead-buffer t)
    (with-current-buffer buffer
      (save-restriction
        (widen)
        (list :name (codex-ide-golden--normalize (buffer-name))
              :mode major-mode
              :text (codex-ide-golden--normalize
                     (buffer-substring-no-properties (point-min) (point-max)))
              :runs (codex-ide-golden--runs (current-buffer))
              :overlays (codex-ide-golden--overlays)
              :point (point)
              :header-line (codex-ide-golden--value
                            (format-mode-line header-line-format)))))))

(defun codex-ide-golden--log-text (session)
  "Return SESSION's log text with timestamps replaced."
  (when-let* ((buffer (codex-ide-test--log-buffer session)))
    (with-current-buffer buffer
      (codex-ide-golden--normalize
       (replace-regexp-in-string
        "^\\[[0-9-]+ [0-9:]+\\] " "[TIME] "
        (buffer-substring-no-properties (point-min) (point-max)))))))

(defun codex-ide-golden--sent (process)
  "Return the JSON messages sent to PROCESS, parsed."
  (mapcar (lambda (string)
            (codex-ide-golden--value
             (condition-case nil
                 (json-parse-string string :object-type 'alist
                                    :array-type 'list :null-object nil
                                    :false-object :json-false)
               (error string))))
          (and process (codex-ide-test-process-sent-strings process))))

;;;; Comparing with snapshots

(defun codex-ide-golden--fixture-file (name)
  "Return the snapshot file for scenario NAME."
  (expand-file-name (concat name ".eld") codex-ide-golden--fixture-directory))

(defun codex-ide-golden--write (name snapshot)
  "Record SNAPSHOT as scenario NAME's golden snapshot."
  (make-directory codex-ide-golden--fixture-directory t)
  (with-temp-file (codex-ide-golden--fixture-file name)
    (let ((print-length nil)
          (print-level nil)
          (print-escape-newlines t))
      (insert ";; Golden snapshot; see tests/codex-ide-golden-tests.el.\n")
      (dolist (part snapshot)
        (prin1 part (current-buffer))
        (insert "\n")))))

(defun codex-ide-golden--read (name)
  "Return scenario NAME's golden snapshot as a list of parts."
  (with-temp-buffer
    (insert-file-contents (codex-ide-golden--fixture-file name))
    (goto-char (point-min))
    (let (parts)
      (condition-case nil
          (while t (push (read (current-buffer)) parts))
        (end-of-file nil))
      (nreverse parts))))

(defun codex-ide-golden--check (name snapshot)
  "Compare SNAPSHOT with scenario NAME's golden snapshot, or record it.
SNAPSHOT is a list of (LABEL . VALUE) parts, compared part by part so a
failure names the first part that differs."
  (setq snapshot (read (let ((print-length nil)
                             (print-level nil))
                         (prin1-to-string snapshot))))
  (if (getenv "CODEX_IDE_GOLDEN_UPDATE")
      (codex-ide-golden--write name snapshot)
    (let ((expected (codex-ide-golden--read name)))
      (should (equal (mapcar #'car expected) (mapcar #'car snapshot)))
      (cl-loop for want in expected
               for got in snapshot
               do (should (equal (cons (car want) (cdr want))
                                 (cons (car got) (cdr got))))))))

;;;; Sandbox

(defconst codex-ide-golden--foreign-messages
  '("\\`Setting up indent for shell type "
    "\\`Indentation variables are now local\\.\\'"
    "\\`Indentation setup for shell type ")
  "Regexps matching echo-area messages that come from other packages.
`sh-mode' announces its indentation setup only the first time it runs in
an Emacs session, so whether these appear depends on earlier tests.")

(defun codex-ide-golden--foreign-message-p (text)
  "Return non-nil when TEXT is a message from another package's setup."
  (seq-some (lambda (regexp) (string-match-p regexp text))
            codex-ide-golden--foreign-messages))

(defconst codex-ide-golden--now 1765000000
  "The fixed current time, in seconds, while a scenario runs.")

(defmacro codex-ide-golden--with-sandbox (&rest body)
  "Run BODY with a fixed clock and time zone, immediate timers, and stubs.
Tables are drawn in ASCII whatever the language environment.
Bind `messages' to the list of echo-area messages, newest first."
  (declare (indent 0) (debug t))
  `(let ((messages nil)
         (orig-float-time (symbol-function 'float-time))
         (orig-current-time (symbol-function 'current-time))
         (orig-format-time-string (symbol-function 'format-time-string))
         (now (seconds-to-time codex-ide-golden--now)))
     (ignore orig-current-time)
     (cl-letf* (((symbol-function 'float-time)
                 (lambda (&optional time)
                   (funcall orig-float-time (or time now))))
                ((symbol-function 'current-time) (lambda () now))
                ;; Whether tables are drawn with box characters depends on
                ;; the language environment; snapshots are drawn in ASCII.
                ((symbol-function 'codex-ide-renderer-table--unicode-box-safe-p)
                 #'ignore)
                ((symbol-function 'time-since)
                 (lambda (time) (time-subtract now time)))
                ((symbol-function 'format-time-string)
                 (lambda (format &optional time _zone)
                   (funcall orig-format-time-string format (or time now) t)))
                ((symbol-function 'run-at-time)
                 (lambda (_time repeat function &rest args)
                   (unless repeat (apply function args))
                   nil))
                ((symbol-function 'run-with-timer)
                 (lambda (_time repeat function &rest args)
                   (unless repeat (apply function args))
                   nil))
                ((symbol-function 'run-with-idle-timer)
                 (lambda (_time repeat function &rest args)
                   (unless repeat (apply function args))
                   nil))
                ((symbol-function 'codex-ide-display-buffer)
                 (lambda (&rest _) (selected-window)))
                ((symbol-function 'message)
                 (lambda (format &rest args)
                   (when format
                     (let ((text (apply #'format-message format args)))
                       (unless (codex-ide-golden--foreign-message-p text)
                         (push (codex-ide-golden--normalize text)
                               messages))))
                   nil))
                ((symbol-function 'ding) #'ignore))
       ,@body)))

;;;; Synthetic thread

(defconst codex-ide-golden--thread-id "thr-golden"
  "The scenario thread's id.")

(defun codex-ide-golden--items-turn-1 ()
  "Return the completed items of the first scenario turn."
  `(((id . "u1") (type . "userMessage")
     (content . [((type . "text") (text . "Fix the parser and explain it"))]))
    ((id . "r1") (type . "reasoning")
     (summary . ["**Reading the parser**\n\nThe tokenizer drops quotes."])
     (content . []))
    ((id . "p1") (type . "plan")
     (text . "1. Read parser.el\n2. Fix quoting\n3. Run tests"))
    ((id . "c1") (type . "commandExecution") (status . "completed")
     (command . "/bin/bash -lc 'sed -n 1,40p src/parser.el'")
     (cwd . "/golden/project")
     (commandActions . [((type . "read") (command . "sed -n 1,40p src/parser.el")
                         (name . "parser.el") (path . "src/parser.el"))])
     (aggregatedOutput . "(defun parse (s)\n  (split-string s))\n")
     (exitCode . 0) (durationMs . 12))
    ((id . "c2") (type . "commandExecution") (status . "completed")
     (command . "/bin/bash -lc 'rg -n quote src'")
     (cwd . "/golden/project")
     (commandActions . [((type . "search") (command . "rg -n quote src")
                         (query . "quote") (path . "src"))])
     (aggregatedOutput . "src/parser.el:2:  (split-string s))\n")
     (exitCode . 0) (durationMs . 30))
    ((id . "c3") (type . "commandExecution") (status . "failed")
     (command . "/bin/bash -lc 'make test'")
     (cwd . "/golden/elsewhere")
     (commandActions . [((type . "unknown") (command . "make test"))])
     (aggregatedOutput . "FAIL parser-quote\n1 unexpected\n")
     (exitCode . 2) (durationMs . 2100))
    ((id . "f1") (type . "fileChange") (status . "completed")
     (changes . [((path . "src/parser.el")
                  (kind . ((type . "update")))
                  (diff . "@@ -1,2 +1,2 @@\n (defun parse (s)\n-  (split-string s))\n+  (split-string-and-unquote s))\n"))
                 ((path . "tests/parser-test.el")
                  (kind . ((type . "add")))
                  (diff . "(ert-deftest parser-quote ()\n  (should t))\n"))]))
    ((id . "m1") (type . "mcpToolCall") (status . "completed")
     (server . "emacs") (tool . "buffer_text")
     (arguments . ((buffer . "parser.el")))
     (result . ((content . [((type . "text") (text . "buffer contents"))])))
     (durationMs . 5))
    ((id . "d1") (type . "dynamicToolCall") (status . "completed")
     (tool . "lookup") (arguments . ((key . "x")))
     (success . t)
     (contentItems . [((type . "inputText") (text . "found x"))]))
    ((id . "w1") (type . "webSearch") (query . "elisp split-string-and-unquote")
     (action . ((type . "search")
                (query . "elisp split-string-and-unquote")
                (queries . ["elisp split-string-and-unquote"]))))
    ((id . "w2") (type . "webSearch") (query . "")
     (action . ((type . "openPage") (url . "https://example.com/doc"))))
    ((id . "s1") (type . "collabAgentToolCall") (status . "completed")
     (tool . "spawnAgent") (senderThreadId . ,codex-ide-golden--thread-id)
     (receiverThreadIds . ["thr-child-1"])
     (prompt . "Check the other callers")
     (agentsStates . ((thr-child-1 . ((status . "completed")
                                      (message . "No other callers."))))))
    ((id . "i1") (type . "imageView") (path . "/golden/project/shot.png"))
    ((id . "a1") (type . "agentMessage")
     (text . "Fixed the parser.\n\n| Case | Before | After |\n| --- | --- | --- |\n| `\"a b\"` | split | kept |\n\n```elisp\n(split-string-and-unquote s)\n```\n\nSee [parser.el](src/parser.el:2)."))))

(defun codex-ide-golden--items-turn-2 ()
  "Return the completed items of the second scenario turn."
  '(((id . "u2") (type . "userMessage")
     (content . [((type . "text") (text . "Now review it"))]))
    ((id . "v1") (type . "enteredReviewMode") (review . "current changes"))
    ((id . "k1") (type . "contextCompaction"))
    ((id . "h1") (type . "hookPrompt")
     (fragments . [((hookRunId . "hook-1") (text . "Run the linter first"))]))
    ((id . "o1") (type . "functionCallOutput") (name . "lint")
     (namespace . "local") (output . "no warnings"))
    ((id . "g1") (type . "subAgentActivity") (agentPath . "reviewer")
     (agentThreadId . "thr-child-2") (kind . "started") (model . "gpt-5.4"))
    ((id . "z1") (type . "sleep") (durationMs . 1500))
    ((id . "n1") (type . "imageGeneration") (status . "completed")
     (generationId . "gen-1") (revisedPrompt . "a parser diagram")
     (savedPath . "/golden/project/diagram.png"))
    ((id . "v2") (type . "exitedReviewMode") (review . "current changes"))
    ((id . "a2") (type . "agentMessage") (text . "Looks good."))))

(defun codex-ide-golden--thread-read ()
  "Return a `thread/read' response for the scenario thread."
  (codex-ide-golden--wire (codex-ide-golden--thread-read-data)))

(defun codex-ide-golden--thread-read-data ()
  "Return the scenario thread's `thread/read' response before encoding."
  `((thread
     (id . ,codex-ide-golden--thread-id)
     (name . "Fix the parser")
     (preview . "Fix the parser and explain it")
     (cwd . "/golden/project")
     (status . ((type . "idle")))
     (createdAt . 1764990000) (updatedAt . 1764999000)
     (turns
      . [((id . "turn-1") (status . "completed")
          (startedAt . 1764990000) (durationMs . 61000)
          (items . ,(apply #'vector (codex-ide-golden--items-turn-1))))
         ((id . "turn-2") (status . "completed")
          (startedAt . 1764999000) (durationMs . 3000)
          (items . ,(apply #'vector (codex-ide-golden--items-turn-2))))]))))

(defun codex-ide-golden--started-form (item)
  "Return ITEM as `item/started' reports it: in progress, without results."
  (let ((started (copy-alist item)))
    (dolist (key '(aggregatedOutput exitCode durationMs result contentItems
                                    success text summary))
      (setq started (assq-delete-all key started)))
    (when (assq 'status started)
      (setf (alist-get 'status started) "inProgress"))
    (when (equal (alist-get 'type item) "agentMessage")
      (setf (alist-get 'text started) ""))
    (when (equal (alist-get 'type item) "plan")
      (setf (alist-get 'text started) ""))
    (when (equal (alist-get 'type item) "reasoning")
      (setf (alist-get 'summary started) []))
    started))

(defun codex-ide-golden--chunks (string)
  "Split STRING into two streamed deltas."
  (let ((middle (/ (length string) 2)))
    (list (substring string 0 middle) (substring string middle))))

(defun codex-ide-golden--item-stream (turn-id item)
  "Return the notifications that stream ITEM in TURN-ID."
  (let* ((id (alist-get 'id item))
         (type (alist-get 'type item))
         (base `((threadId . ,codex-ide-golden--thread-id)
                 (turnId . ,turn-id)
                 (itemId . ,id))))
    (append
     (unless (equal type "userMessage")
       (list `((method . "item/started")
               (params . ((threadId . ,codex-ide-golden--thread-id)
                          (turnId . ,turn-id)
                          (item . ,(codex-ide-golden--started-form item)))))))
     (pcase type
       ("agentMessage"
        (mapcar (lambda (delta)
                  `((method . "item/agentMessage/delta")
                    (params . (,@base (delta . ,delta)))))
                (codex-ide-golden--chunks (alist-get 'text item))))
       ("reasoning"
        (mapcar (lambda (delta)
                  `((method . "item/reasoning/summaryTextDelta")
                    (params . (,@base (summaryIndex . 0) (delta . ,delta)))))
                (codex-ide-golden--chunks (aref (alist-get 'summary item) 0))))
       ("plan"
        (mapcar (lambda (delta)
                  `((method . "item/plan/delta")
                    (params . (,@base (delta . ,delta)))))
                (codex-ide-golden--chunks (alist-get 'text item))))
       ("commandExecution"
        (mapcar (lambda (delta)
                  `((method . "item/commandExecution/outputDelta")
                    (params . (,@base (delta . ,delta)))))
                (codex-ide-golden--chunks (alist-get 'aggregatedOutput item))))
       ("fileChange"
        (list `((method . "item/fileChange/outputDelta")
                (params . (,@base (delta . "Success. Updated the files.\n")))))))
     (unless (equal type "userMessage")
       (list `((method . "item/completed")
               (params . ((threadId . ,codex-ide-golden--thread-id)
                          (turnId . ,turn-id)
                          (item . ,item)))))))))

;;;; Scenarios

(defmacro codex-ide-golden--with-session (&rest body)
  "Run BODY in a sandboxed fixture with a fake-process session bound.
Bind `session', `process', `project', `messages', and `requests', the
`codex-ide--request-sync' calls made, newest first."
  (declare (indent 0) (debug t))
  `(let* ((project (file-name-as-directory
                    ;; Snapshots record buffer positions, which move with
                    ;; the length of the project path the transcript shows:
                    ;; make it the same wherever TMPDIR is.
                    (let ((temporary-file-directory "/tmp/"))
                      (codex-ide-test--make-temp-project))))
          (codex-ide-golden--replacements
           (list (cons (directory-file-name project) "<project>")
                 (cons (directory-file-name (abbreviate-file-name project))
                       "<project>")
                 (cons (file-name-nondirectory (directory-file-name project))
                       "<project-name>")))
          (requests nil))
     (codex-ide-test--make-project-file project "src/parser.el"
                                        "(defun parse (s)\n  (split-string s))\n")
     (codex-ide-test-with-fixture project
       (codex-ide-test-with-fake-processes
         (codex-ide-golden--with-sandbox
           (cl-letf (((symbol-function 'codex-ide--request-sync)
                      (lambda (_session method params)
                        (push (list method params) requests)
                        (pcase method
                          ("turn/start"
                           `((turn . ((id . ,(format "turn-%d"
                                                     (length requests)))))))
                          (_ nil)))))
             (let* ((session (codex-ide--create-process-session))
                    (process (codex-ide-session-process session)))
               (ignore process)
               ,@body)))))))

(defun codex-ide-golden--wire (data)
  "Return DATA as the app server delivers it: encoded and parsed as JSON."
  (json-parse-string (json-encode data)
                     :object-type 'alist
                     :array-type 'list
                     :null-object nil
                     :false-object :json-false))

(defun codex-ide-golden--deliver (session message)
  "Deliver MESSAGE to SESSION as one line from the app server."
  (codex-ide--process-message-1 session (json-encode message)))

(defun codex-ide-golden--notify (session messages)
  "Deliver notification MESSAGES to SESSION in order."
  (dolist (message messages)
    (codex-ide-golden--deliver session message)))

(defun codex-ide-golden--session-snapshot (session process messages requests)
  "Return the snapshot parts for SESSION."
  (list (cons 'transcript
              (codex-ide-golden--buffer (codex-ide-session-buffer session)))
        (cons 'status (codex-ide-session-status session))
        (cons 'sent (codex-ide-golden--sent process))
        (cons 'requests (codex-ide-golden--value (reverse requests)))
        (cons 'messages (reverse messages))
        (cons 'log (codex-ide-golden--log-text session))))

(defun codex-ide-golden--push-button-labeled (buffer label)
  "Push the last button labeled LABEL in BUFFER, the newest request's."
  (with-current-buffer buffer
    (goto-char (point-max))
    (search-backward label)
    (forward-char 1)
    (push-button)))

(ert-deftest codex-ide-golden-live-turn-stream ()
  "A live session: every notification, every item type, streamed deltas."
  (codex-ide-golden--with-session
    (let ((thread codex-ide-golden--thread-id))
      (codex-ide-golden--notify
       session
       `(((method . "thread/started")
          (params . ((thread . ((id . ,thread) (cwd . "/golden/project")
                                (model . "gpt-5.4")
                                (reasoningEffort . "medium"))))))
         ((method . "thread/settings/updated")
          (params . ((threadId . ,thread)
                     (threadSettings . ((model . "gpt-5.4")
                                        (reasoningEffort . "high"))))))
         ((method . "thread/status/changed")
          (params . ((threadId . ,thread) (status . ((type . "idle"))))))))
      (with-current-buffer (codex-ide-session-buffer session)
        (codex-ide--insert-input-prompt session "Fix the parser and explain it")
        (codex-ide--submit-prompt))
      (codex-ide-golden--notify
       session
       `(((method . "turn/started")
          (params . ((threadId . ,thread)
                     (turn . ((id . "turn-1") (status . "inProgress"))))))
         ((method . "thread/status/changed")
          (params . ((threadId . ,thread)
                     (status . ((type . "active") (activeFlags . []))))))
         ,@(mapcan (lambda (item)
                     (codex-ide-golden--item-stream "turn-1" item))
                   (codex-ide-golden--items-turn-1))
         ((method . "thread/tokenUsage/updated")
          (params . ((threadId . ,thread) (turnId . "turn-1")
                     (tokenUsage
                      . ((total . ((totalTokens . 12345) (inputTokens . 10000)
                                   (cachedInputTokens . 4000)
                                   (outputTokens . 2345)
                                   (reasoningOutputTokens . 300)))
                         (last . ((totalTokens . 2345) (inputTokens . 2000)
                                  (cachedInputTokens . 1000)
                                  (outputTokens . 345)
                                  (reasoningOutputTokens . 30)))
                         (modelContextWindow . 272000))))))
         ((method . "account/rateLimits/updated")
          (params . ((rateLimits
                      . ((primary . ((usedPercent . 42)
                                     (windowDurationMins . 300)
                                     (resetsAt . 1765003600)))
                         (secondary . ((usedPercent . 7)
                                       (windowDurationMins . 10080)
                                       (resetsAt . 1765500000)))
                         (planType . "plus"))))))
         ((method . "error")
          (params . ((threadId . ,thread) (turnId . "turn-1")
                     (willRetry . t)
                     (error . ((message . "Reconnecting... 1/5")
                               (codexErrorInfo . nil))))))
         ((method . "turn/completed")
          (params . ((threadId . ,thread)
                     (turn . ((id . "turn-1") (status . "completed"))))))
         ((method . "thread/status/changed")
          (params . ((threadId . ,thread) (status . ((type . "idle"))))))
         ((method . "skills/changed") (params . nil))
         ((method . "thread/name/updated")
          (params . ((threadId . ,thread) (threadName . "Fix the parser"))))
         ((method . "item/started")
          (params . ((threadId . "thr-someone-else") (turnId . "turn-x")
                     (item . ((id . "x1") (type . "agentMessage")
                              (text . ""))))))))
      ;; A second turn, ending in a final error.
      (with-current-buffer (codex-ide-session-buffer session)
        (codex-ide--insert-input-prompt session "Now review it")
        (codex-ide--submit-prompt))
      (codex-ide-golden--notify
       session
       `(((method . "turn/started")
          (params . ((threadId . ,thread) (turn . ((id . "turn-2"))))))
         ,@(mapcan (lambda (item)
                     (codex-ide-golden--item-stream "turn-2" item))
                   (codex-ide-golden--items-turn-2))
         ((method . "error")
          (params . ((threadId . ,thread) (turnId . "turn-2")
                     (willRetry . :json-false)
                     (error . ((message . "stream disconnected")
                               (additionalDetails . "idle timeout")
                               (codexErrorInfo . nil))))))
         ((method . "turn/completed")
          (params . ((threadId . ,thread)
                     (turn . ((id . "turn-2") (status . "failed"))))))
         ((method . "mcpServer/elicitation/complete")
          (params . ((elicitationId . "el-9") (serverName . "emacs"))))
         ;; The legacy method name for an elicitation's completion.
         ((method . "notifications/elicitation/complete")
          (params . ((elicitationId . "el-10") (serverName . "emacs"))))
         ((method . "thread/deleted")
          (params . ((threadId . "thr-old"))))))
      (codex-ide-golden--check
       "live-turn-stream"
       (codex-ide-golden--session-snapshot session process messages
                                           requests)))))

(ert-deftest codex-ide-golden-server-requests ()
  "Approvals, elicitations, and a question, rendered and answered."
  (codex-ide-golden--with-session
    (let ((thread codex-ide-golden--thread-id)
          (buffer (codex-ide-session-buffer session)))
      (codex-ide-golden--notify
       session
       `(((method . "thread/started")
          (params . ((thread . ((id . ,thread))))))
         ((method . "turn/started")
          (params . ((threadId . ,thread) (turn . ((id . "turn-1"))))))))
      (codex-ide-golden--deliver
       session
       `((id . 41) (method . "item/commandExecution/requestApproval")
         (params . ((threadId . ,thread) (turnId . "turn-1") (itemId . "c9")
                    (command . "git push") (cwd . "/golden/project")
                    (reason . "needs network")
                    (proposedExecpolicyAmendment . ["git" "push"])))))
      (codex-ide-golden--push-button-labeled buffer "[1 - accept]")
      (codex-ide-golden--notify
       session
       (codex-ide-golden--item-stream
        "turn-1"
        '((id . "f9") (type . "fileChange") (status . "inProgress")
          (changes . [((path . "src/parser.el") (kind . ((type . "update")))
                       (diff . "@@ -1 +1 @@\n-old\n+new\n"))]))))
      (codex-ide-golden--deliver
       session
       `((id . 42) (method . "item/fileChange/requestApproval")
         (params . ((threadId . ,thread) (turnId . "turn-1") (itemId . "f9")
                    (reason . "edit outside workspace")))))
      (codex-ide-golden--push-button-labeled buffer "[3 - decline]")
      (codex-ide-golden--deliver
       session
       `((id . 43) (method . "item/permissions/requestApproval")
         (params . ((threadId . ,thread) (turnId . "turn-1") (itemId . "c10")
                    (reason . "network access")
                    (permissions . ((network . ((enabled . t)))))))))
      (codex-ide-golden--push-button-labeled buffer "[3 - decline]")
      (codex-ide-golden--deliver
       session
       '((id . 44) (method . "mcpServer/elicitation/request")
         (params . ((serverName . "docs")
                    (request . ((mode . "url")
                                (message . "Authenticate")
                                (url . "https://example.com/auth")))))))
      (cl-letf (((symbol-function 'browse-url) #'ignore))
        (codex-ide-golden--push-button-labeled buffer "[open and continue]"))
      (codex-ide-golden--deliver
       session
       `((id . 45) (method . "item/tool/requestUserInput")
         (params . ((threadId . ,thread) (turnId . "turn-1") (itemId . "q1")
                    (questions
                     . [((id . "target") (header . "Target")
                         (question . "Which target?") (isOther . t)
                         (options . [((label . "Core")
                                      (description . "Inspect core"))
                                     ((label . "TUI")
                                      (description . "Inspect TUI"))]))])))))
      (codex-ide-golden--push-button-labeled buffer "[Core]")
      (codex-ide-golden--push-button-labeled buffer "[submit]")
      ;; The legacy method name for an elicitation request.
      (codex-ide-golden--deliver
       session
       '((id . 47) (method . "elicitation/create")
         (params . ((serverName . "docs")
                    (request . ((mode . "url")
                                (message . "Sign in again")
                                (url . "https://example.com/again")))))))
      (codex-ide-golden--push-button-labeled buffer "[decline]")
      (codex-ide-golden--deliver
       session
       '((id . 46) (method . "item/unknown/request") (params . nil)))
      (codex-ide-golden--check
       "server-requests"
       (codex-ide-golden--session-snapshot session process messages
                                           requests)))))

(ert-deftest codex-ide-golden-restore-thread ()
  "Restoring the scenario thread from a `thread/read' response."
  (codex-ide-golden--with-session
    (setf (codex-ide-session-thread-id session) codex-ide-golden--thread-id)
    (codex-ide--restore-thread-read-transcript
     session (codex-ide-golden--thread-read))
    (codex-ide-golden--check
     "restore-thread"
     (codex-ide-golden--session-snapshot session process messages
                                         requests))))

(ert-deftest codex-ide-golden-session-log ()
  "The session log of the scenario thread, its fork graph, and entry pages."
  (codex-ide-golden--with-session
    (let* ((graph (codex-ide-graph-from-thread-read
                   (codex-ide-golden--thread-read)))
           (fork (codex-ide-golden--wire
                  '((thread
                    (id . "thr-fork") (name . "Use a regexp instead")
                    (forkedFromId . "thr-golden") (cwd . "/golden/other/")
                    (turns
                     . [((id . "turn-1") (items . []))
                        ((id . "turn-3") (status . "completed")
                         (startedAt . 1764995000) (durationMs . 2000)
                         (items
                          . [((id . "u3") (type . "userMessage")
                              (content . [((type . "text")
                                           (text . "Use a regexp"))]))
                             ((id . "a3") (type . "agentMessage")
                              (text . "Done."))]))])))))
           (codex-ide-session-log-expand-turns t)
           (parts nil)
           (log nil))
      (save-window-excursion
        (setq log (codex-ide-session-log-show-thread
                   codex-ide-golden--thread-id project graph))
        (push (cons 'log (codex-ide-golden--buffer log)) parts)
        (with-current-buffer log
          (goto-char (point-min))
          (search-forward "sed -n 1,40p")
          (codex-ide-session-log--show-entry)
          (push (cons 'command-entry
                      (codex-ide-golden--buffer
                       (get-buffer codex-ide-session-log--detail-buffer-name)))
                parts)
          (goto-char (point-min))
          (search-forward "+ src/parser.el")
          (codex-ide-session-log--show-entry)
          (push (cons 'file-change-entry
                      (codex-ide-golden--buffer
                       (get-buffer codex-ide-session-log--detail-buffer-name)))
                parts)
          (goto-char (point-min))
          (search-forward "> Fix the parser")
          (codex-ide-session-log--show-entry)
          (push (cons 'turn-entry
                      (codex-ide-golden--buffer
                       (get-buffer codex-ide-session-log--detail-buffer-name)))
                parts)
          (cl-letf (((symbol-function 'codex-ide-session-log--request-session)
                     (lambda (&rest _) session))
                    ((symbol-function 'codex-ide-session-log--read-family)
                     (lambda (_session _thread-id)
                       (cons (codex-ide-graph-from-thread-read
                              fork (codex-ide-graph-from-thread-read
                                    (codex-ide-golden--thread-read)))
                             '("thr-golden" "thr-fork")))))
            (codex-ide-session-log-all))
          (push (cons 'fork-graph (codex-ide-golden--buffer log)) parts)))
      (push (cons 'messages (reverse messages)) parts)
      (codex-ide-golden--check "session-log" (nreverse parts)))))

(provide 'codex-ide-golden-tests)

;;; codex-ide-golden-tests.el ends here
