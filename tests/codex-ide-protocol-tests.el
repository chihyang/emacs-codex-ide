;;; codex-ide-protocol-tests.el --- Tests for codex-ide protocol helpers -*- lexical-binding: t; -*-

;;; Commentary:

;; Focused tests for app-server request construction and pagination.

;;; Code:

(require 'ert)
(require 'seq)
(require 'codex-ide-test-fixtures)
(require 'codex-ide)

(ert-deftest codex-ide-set-thread-name-sends-official-request ()
  (let ((request nil))
    (cl-letf (((symbol-function 'codex-ide--request-sync)
               (lambda (session method params)
                 (setq request (list session method params))
                 '((threadName . "New name")))))
      (should
       (equal (codex-ide--set-thread-name
               'query-session "thread-1" "New name")
              '((threadName . "New name"))))
      (should
       (equal request
              '(query-session
                "thread/name/set"
                ((threadId . "thread-1")
                 (name . "New name"))))))))

(ert-deftest codex-ide-set-thread-name-rejects-empty-values ()
  (should-error
   (codex-ide--set-thread-name 'query-session "" "New name")
   :type 'error)
  (should-error
   (codex-ide--set-thread-name 'query-session "thread-1" "")
   :type 'error))

(ert-deftest codex-ide-start-thread-compaction-sends-official-request ()
  (let (request)
    (cl-letf (((symbol-function 'codex-ide--request-sync)
               (lambda (session method params)
                 (setq request (list session method params))
                 '())))
      (should-not
       (codex-ide--start-thread-compaction 'session "thread-compact-1"))
      (should
       (equal request
              '(session
                "thread/compact/start"
                ((threadId . "thread-compact-1"))))))))

(ert-deftest codex-ide-start-thread-compaction-rejects-empty-id ()
  (should-error
   (codex-ide--start-thread-compaction 'session "")
   :type 'error))

(ert-deftest codex-ide-list-collaboration-modes-sends-official-request ()
  (let (request)
    (cl-letf (((symbol-function 'codex-ide--request-sync)
               (lambda (session method params)
                 (setq request (list session method params))
                 '((data . [((name . "Plan") (mode . "plan"))])))))
      (should
       (equal (codex-ide--list-collaboration-modes 'query-session)
              '((:name "Plan" :mode plan :model nil :reasoning-effort nil))))
      (should (eq (nth 0 request) 'query-session))
      (should (equal (nth 1 request) "collaborationMode/list"))
      (should (hash-table-p (nth 2 request)))
      (should (= (hash-table-count (nth 2 request)) 0)))))

(ert-deftest codex-ide-list-collaboration-modes-validates-response ()
  (cl-letf (((symbol-function 'codex-ide--request-sync)
             (lambda (&rest _) '((data . "invalid")))))
    (should-error
     (codex-ide--list-collaboration-modes 'query-session)
     :type 'error)))

(ert-deftest codex-ide-set-skill-enabled-sends-official-request ()
  (let (requests)
    (cl-letf (((symbol-function 'codex-ide--request-sync)
               (lambda (session method params)
                 (push (list session method params) requests))))
      (codex-ide--set-skill-enabled
       'query-session "/tmp/example/SKILL.md" t)
      (codex-ide--set-skill-enabled
       'query-session "/tmp/example/SKILL.md" nil))
    (should
     (equal
      (nreverse requests)
      '((query-session "skills/config/write"
                       ((path . "/tmp/example/SKILL.md") (enabled . t)))
        (query-session "skills/config/write"
                       ((path . "/tmp/example/SKILL.md")
                        (enabled . :json-false))))))))

(ert-deftest codex-ide-set-skill-enabled-rejects-empty-path ()
  (should-error (codex-ide--set-skill-enabled 'query-session "" t)
                :type 'error))

(ert-deftest codex-ide-list-plugins-sends-official-request ()
  (let ((session (make-codex-ide-session :directory "/tmp/project/"))
        request)
    (cl-letf (((symbol-function 'codex-ide--request-sync)
               (lambda (request-session method params)
                 (setq request (list request-session method params))
                 '((marketplaces . [])))))
      (should (equal (codex-ide--list-plugins session t)
                     '(:plugins nil :errors nil)))
      (should (equal request
                     `(,session "plugin/list"
                                ((cwds . ["/tmp/project/"])
                                 (forceRefetch . t))))))))

(ert-deftest codex-ide-list-plugins-async-sends-official-request ()
  (let ((session (make-codex-ide-session :directory "/tmp/project/"))
        request)
    (cl-letf (((symbol-function 'codex-ide--request-async)
               (lambda (request-session method params callback)
                 (setq request
                       (list request-session method params callback))
                 42)))
      (let* (received
             (callback (lambda (result error)
                         (setq received (list result error)))))
        (should (= (codex-ide--list-plugins-async session t callback) 42))
        (should (eq (nth 0 request) session))
        (should (equal (nth 1 request) "plugin/list"))
        (should (equal (nth 2 request)
                       '((cwds . ["/tmp/project/"])
                         (forceRefetch . t))))
        ;; The callback receives the listing converted, or the error alone.
        (funcall (nth 3 request)
                 '((marketplaces . [((name . "m")
                                     (plugins . [((name . "p"))]))]))
                 nil)
        (should (equal (plist-get (car (plist-get (car received) :plugins))
                                  :name)
                       "p"))
        (funcall (nth 3 request) nil '((message . "failed")))
        (should (equal received '(nil ((message . "failed")))))))))

(ert-deftest codex-ide-plugin-installed-request-sends-official-params ()
  (let ((session (make-codex-ide-session :directory "/tmp/project/"))
        requests)
    (cl-letf (((symbol-function 'codex-ide--request-async)
               (lambda (request-session method params callback)
                 (push (list request-session method params callback) requests)
                 (length requests))))
      (codex-ide--installed-plugins-async session #'ignore)
      (should (equal (seq-take (car requests) 3)
                     `(,session "plugin/installed"
                                ((cwds . ["/tmp/project/"]))))))))

(ert-deftest codex-ide-handle-response-bounds-callback-errors ()
  (let* ((session (make-codex-ide-session
                   :pending-requests (make-hash-table :test 'equal)))
         (huge (make-list 100000 '((name . "plugin"))))
         logged messages)
    (puthash 7 (lambda (result _error) (aref result 0))
             (codex-ide-session-pending-requests session))
    (cl-letf (((symbol-function 'codex-ide-log-message)
               (lambda (_session format-string &rest args)
                 (push (apply #'format format-string args) logged)))
              ((symbol-function 'message)
               (lambda (format-string &rest args)
                 (push (apply #'format format-string args) messages))))
      (let ((debug-on-error nil))
        (codex-ide--handle-response
         session `((id . 7) (result . ,huge)))))
    (should (= (length messages) 1))
    (should (string-match-p "wrong-type-argument" (car messages)))
    (should (< (length (car messages)) 700))
    (should (seq-every-p (lambda (line) (< (length line) 700)) logged))))

(ert-deftest codex-ide-thread-start-and-resume-record-reported-config ()
  (let ((codex-ide--session-metadata (make-hash-table :test 'eq))
        (session (make-codex-ide-session))
        (results
         '(("thread/start"
            . ((thread . ((id . "thread-1") (model . "gpt-start")))
               (reasoningEffort . "low")))
           ("thread/resume"
            . ((thread . ((id . "thread-1") (model . "gpt-resume")))
               (reasoningEffort . "high")
               (collaborationMode . ((mode . "plan"))))))))
    (cl-letf (((symbol-function 'codex-ide--request-sync)
               (lambda (_session method _params)
                 (cdr (assoc method results))))
              ((symbol-function 'codex-ide--thread-start-params) #'ignore)
              ((symbol-function 'codex-ide--thread-resume-params) #'ignore)
              ((symbol-function 'codex-ide-session-buffer)
               (lambda (_session) (current-buffer))))
      ;; Starting forgets the previous model and returns the thread id.
      (codex-ide--session-metadata-put session :model-name-requested t)
      (should (equal (codex-ide--start-thread session) "thread-1"))
      (should-not (codex-ide--session-metadata-get
                   session :model-name-requested))
      (should (equal (codex-ide--session-metadata-get session :model-name)
                     "gpt-start"))
      (should (equal (codex-ide--session-metadata-get
                      session :reasoning-effort)
                     "low"))
      ;; Resuming adopts the reported mode over a pending local choice.
      (codex-ide-plan-set-mode 'default session)
      (codex-ide--resume-thread session "thread-1")
      (should (equal (codex-ide--session-metadata-get session :model-name)
                     "gpt-resume"))
      (should (equal (codex-ide--session-metadata-get
                      session :reasoning-effort)
                     "high"))
      (should (codex-ide-plan-mode-p session))
      ;; A read thread's model replaces the remembered one, even when absent.
      (codex-ide--remember-thread-model
       session '((thread . ((id . "thread-1") (model . "gpt-read")))))
      (should (equal (codex-ide--session-metadata-get session :model-name)
                     "gpt-read"))
      (codex-ide--remember-thread-model session nil)
      (should-not (codex-ide--session-metadata-get session :model-name)))))

(ert-deftest codex-ide-user-input-items-convert-each-part ()
  (should (equal (codex-ide--user-input-items
                  '((:type text :text "hi")
                    (:type image :path "/a.png")
                    (:type image :path "/b.png" :detail "high")
                    (:type skill :name "s" :path "/s/SKILL.md")))
                 [((type . "text") (text . "hi"))
                  ((type . "localImage") (path . "/a.png"))
                  ((type . "localImage") (path . "/b.png") (detail . "high"))
                  ((type . "skill") (name . "s") (path . "/s/SKILL.md"))]))
  ;; Codex requires a path, which other agents' skills do not have.
  (should (equal (codex-ide--user-input-items
                  '((:type text :text "$a:b x")
                    (:type skill :name "a:b" :reference "a:b")))
                 [((type . "text") (text . "$a:b x"))]))
  (should (equal (codex-ide--user-input-items nil) []))
  (should-error (codex-ide--user-input-items '((:type video)))))

(ert-deftest codex-ide-thread-listings-follow-every-page ()
  (let ((session (make-codex-ide-session))
        calls)
    (cl-letf (((symbol-function 'codex-ide--list-threads-page)
               (lambda (_session &rest args)
                 (push args calls)
                 (pcase (plist-get args :cursor)
                   ('nil '((data . [((id . "a"))]) (nextCursor . "c1")))
                   ("c1" '((data . [((id . "b"))]) (nextCursor . nil)))))))
      (should (equal (mapcar (lambda (thread) (alist-get 'id thread))
                             (codex-ide--list-threads-across-directories
                              session :limit 5 :archived t))
                     '("a" "b")))
      (should (equal (plist-get (car calls) :cursor) "c1"))
      (should (equal (plist-get (car calls) :limit) 5))
      (should (plist-get (car calls) :archived))
      (setq calls nil)
      (should (= (length (codex-ide--list-child-threads session "parent"))
                 2))
      (should (equal (plist-get (car calls) :parent-thread-id) "parent")))))

(ert-deftest codex-ide-thread-listings-stop-on-a-repeated-cursor ()
  (let ((session (make-codex-ide-session)))
    (cl-letf (((symbol-function 'codex-ide--list-threads-page)
               (lambda (&rest _) '((data . []) (nextCursor . "same")))))
      (should (string-match-p
               "Codex thread listing returned a repeated pagination cursor"
               (cadr (should-error
                      (codex-ide--list-threads-across-directories session)))))
      (should (string-match-p
               "Codex child thread listing returned a repeated"
               (cadr (should-error
                      (codex-ide--list-child-threads session "p")))))
      (should-error (codex-ide--list-child-threads session "")))))

(ert-deftest codex-ide-thread-resume-params-are-start-params-with-the-thread ()
  (let ((session (make-codex-ide-session :directory "/tmp/w/")))
    (cl-letf (((symbol-function 'codex-ide--get-working-directory)
               (lambda () "/tmp/w/"))
              ((symbol-function 'codex-ide-config-effective-value)
               (lambda (setting _session)
                 (pcase setting
                   ('approval-policy "never")
                   ('sandbox-mode "read-only")
                   ('model "m")
                   ('fast "on"))))
              ((symbol-function 'codex-ide-config-effective-reasoning-effort)
               (lambda (_session) "high"))
              ((symbol-function 'codex-ide-mcp-bridge-thread-config)
               #'ignore))
      (let ((start (codex-ide--thread-start-params session)))
        (should (equal (alist-get 'model start) "m"))
        (should (equal (alist-get 'serviceTier start) "priority"))
        (should (equal (codex-ide--thread-resume-params "t" session)
                       (cons '(threadId . "t") start)))))))

(ert-deftest codex-ide-resolved-model-name-tells-the-ui ()
  (let ((codex-ide--session-metadata (make-hash-table :test 'eq))
        (buffer (generate-new-buffer " *codex model test*"))
        events)
    (unwind-protect
        (let ((session (make-codex-ide-session :buffer buffer))
              (codex-ide-protocol-receive-event-function
               (lambda (_session event data) (push (cons event data) events))))
          (cl-letf (((symbol-function 'codex-ide-log-message) #'ignore))
            (codex-ide--handle-server-model-name-resolved session "gpt-x")
            (should (equal events '((model-changed :model "gpt-x"))))
            (should (equal (codex-ide--server-model-name session) "gpt-x"))
            ;; Without a live buffer there is nothing to show it in.
            (kill-buffer buffer)
            (codex-ide--handle-server-model-name-resolved session nil)
            (should (= (length events) 1))
            (should (equal (codex-ide--server-model-name session) "unknown"))))
      (when (buffer-live-p buffer) (kill-buffer buffer)))))

(ert-deftest codex-ide-available-models-ask-the-registered-session ()
  (let ((codex-ide--model-list-interaction-cache (make-hash-table :test 'equal))
        asked)
    (cl-letf (((symbol-function 'codex-ide--list-models)
               (lambda (session) (list (list (cons 'model session))))))
      (let ((codex-ide-protocol-query-session-function
             (lambda (directory) (setq asked directory) 'query-session)))
        (should (equal (codex-ide--available-models
                        (make-codex-ide-session :directory "/tmp/p/"))
                       '(((model . query-session)))))
        (should (equal asked "/tmp/p/")))
      ;; Without a session to ask there are no models.
      (clrhash codex-ide--model-list-interaction-cache)
      (let ((codex-ide-protocol-query-session-function #'ignore))
        (should-not (codex-ide--available-models
                     (make-codex-ide-session :directory "/tmp/q/")))))))

(ert-deftest codex-ide-plugin-location-params-support-local-and-remote ()
  (should
   (equal (codex-ide--plugin-location-params
           '(:name "local-plugin")
           '(:name "local-market" :path "/tmp/marketplace.json"))
          '((pluginName . "local-plugin")
            (marketplacePath . "/tmp/marketplace.json"))))
  (should
   (equal (codex-ide--plugin-location-params
           '(:name "remote-plugin" :remote-id "remote-id")
           '(:name "remote-market"))
          '((pluginName . "remote-id")
            (remoteMarketplaceName . "remote-market")))))

(ert-deftest codex-ide-plugin-operations-send-official-requests ()
  (let (requests)
    (cl-letf (((symbol-function 'codex-ide--request-sync)
               (lambda (session method params)
                 (push (list session method params) requests)
                 '((status . "ok")))))
      (codex-ide--read-plugin
       'session '(:name "example")
       '(:name "market" :path "/tmp/marketplace.json"))
      (codex-ide--install-plugin
       'session '(:name "example" :remote-id "remote-example")
       '(:name "remote-market"))
      (codex-ide--uninstall-plugin 'session "example@market")
      (codex-ide--set-plugin-enabled 'session "example@market" nil))
    (should
     (equal
      (nreverse requests)
      '((session "plugin/read"
                 ((pluginName . "example")
                  (marketplacePath . "/tmp/marketplace.json")))
        (session "plugin/install"
                 ((pluginName . "remote-example")
                  (remoteMarketplaceName . "remote-market")))
        (session "plugin/uninstall" ((pluginId . "example@market")))
        (session "config/value/write"
                 ((keyPath . "plugins.example@market.enabled")
                  (value . :json-false)
                  (mergeStrategy . "replace"))))))))

(ert-deftest codex-ide-plugin-async-operations-send-official-requests ()
  (let (requests callbacks)
    (cl-letf (((symbol-function 'codex-ide--request-async)
               (lambda (session method params callback)
                 (push (list session method params) requests)
                 (push callback callbacks)
                 (length requests))))
      (codex-ide--read-plugin-async
       'session '(:name "example")
       '(:name "market" :path "/tmp/marketplace.json") #'ignore)
      (codex-ide--install-plugin-async
       'session '(:name "remote" :remote-id "remote-id")
       '(:name "remote-market") #'ignore)
      (codex-ide--uninstall-plugin-async 'session "example@market" #'ignore)
      (codex-ide--set-plugin-enabled-async
       'session "example@market" t #'ignore))
    (should
     (equal
      (mapcar #'cadr (nreverse requests))
      '("plugin/read" "plugin/install" "plugin/uninstall"
        "config/value/write")))
    (should (seq-every-p #'functionp callbacks))))

(ert-deftest codex-ide-plugin-id-operations-reject-empty-id ()
  (should-error (codex-ide--uninstall-plugin 'session "") :type 'error)
  (should-error (codex-ide--set-plugin-enabled 'session "" t) :type 'error))

(ert-deftest codex-ide-set-plugin-enabled-rejects-overridden-write ()
  (cl-letf (((symbol-function 'codex-ide--request-sync)
             (lambda (&rest _)
               '((status . "okOverridden")
                 (overriddenMetadata . ((source . "admin")))))))
    (should-error
     (codex-ide--set-plugin-enabled 'session "example@market" t)
     :type 'error)))

(ert-deftest codex-ide-delete-thread-sends-official-request ()
  (let (request)
    (cl-letf (((symbol-function 'codex-ide--request-sync)
               (lambda (session method params)
                 (setq request (list session method params))
                 '())))
      (should-not (codex-ide--delete-thread 'query-session "thread-1"))
      (should
       (equal request
              '(query-session
                "thread/delete"
                ((threadId . "thread-1"))))))))

(ert-deftest codex-ide-delete-thread-rejects-empty-id ()
  (should-error (codex-ide--delete-thread 'query-session "") :type 'error))

(defun codex-ide-protocol-test--read-thread (preview)
  "Read a thread whose turns Codex cannot list, with metadata PREVIEW.
Return (RESULT-OR-ERROR . REQUESTED-PARAMS)."
  (let (requests)
    (cl-letf (((symbol-function 'codex-ide--request-sync)
               (lambda (_session _method params)
                 (push params requests)
                 (if (alist-get 'includeTurns params)
                     (error "Codex app-server request thread/read failed: \
list_turns is not supported yet")
                   `((thread (id . "thread-1") (preview . ,preview)
                             (turns)))))))
      (cons (condition-case err
                (codex-ide--read-thread 'session "thread-1" t)
              (error (error-message-string err)))
            (nreverse requests)))))

(ert-deftest codex-ide-read-thread-returns-no-turns-before-first-message ()
  ;; Before its first message, Codex cannot list a thread's turns.
  (pcase-let ((`(,result . ,requests)
               (codex-ide-protocol-test--read-thread "")))
    (should (equal result '((thread (id . "thread-1") (preview . "")
                                    (turns)))))
    (should (equal requests '(((threadId . "thread-1") (includeTurns . t))
                              ((threadId . "thread-1")))))))

(ert-deftest codex-ide-read-thread-keeps-turn-errors-of-started-threads ()
  (pcase-let ((`(,result . ,_)
               (codex-ide-protocol-test--read-thread "Fix the bug")))
    (should (stringp result))
    (should (string-match-p "list_turns" result))))

(ert-deftest codex-ide-fork-thread-sends-official-request ()
  (let (request)
    (cl-letf (((symbol-function 'codex-ide--request-sync)
               (lambda (session method params)
                 (setq request (list session method params))
                 '((thread . ((id . "forked-thread")))))))
      (should
       (equal (codex-ide--fork-thread 'query-session "source-thread")
              '((thread . ((id . "forked-thread"))))))
      (should
       (equal request
              '(query-session
                "thread/fork"
                ((threadId . "source-thread")
                 (excludeTurns . t))))))))

(ert-deftest codex-ide-fork-thread-can-change-working-directory ()
  (let (request)
    (cl-letf (((symbol-function 'codex-ide--request-sync)
               (lambda (session method params)
                 (setq request (list session method params))
                 '((thread . ((id . "moved-thread")))))))
      (should
       (equal (codex-ide--fork-thread
               'query-session "source-thread" :directory "/tmp/destination")
              '((thread . ((id . "moved-thread"))))))
      (should
       (equal request
              '(query-session
                "thread/fork"
                ((threadId . "source-thread")
                 (cwd . "/tmp/destination")
                 (excludeTurns . t))))))))

(ert-deftest codex-ide-fork-thread-can-stop-at-a-turn ()
  (let (request)
    (cl-letf (((symbol-function 'codex-ide--request-sync)
               (lambda (_session method params)
                 (setq request (list method params))
                 '((thread . ((id . "forked-thread")))))))
      (codex-ide--fork-thread 'query-session "source-thread"
                              :last-turn-id "turn-2")
      (should (equal request
                     '("thread/fork"
                       ((threadId . "source-thread")
                        (lastTurnId . "turn-2")
                        (excludeTurns . t))))))))

(ert-deftest codex-ide-fork-thread-rejects-empty-id ()
  (should-error (codex-ide--fork-thread 'query-session "") :type 'error))

(ert-deftest codex-ide-fork-thread-id-extracts-and-validates-result ()
  (cl-letf (((symbol-function 'codex-ide--fork-thread)
             (lambda (session thread-id &rest keys)
               (should (eq session 'query-session))
               (should (equal thread-id "source-thread"))
               (should-not (plist-get keys :directory))
               (should (equal (plist-get keys :last-turn-id) "turn-2"))
               '((thread . ((id . "forked-thread")))))))
    (should (equal (codex-ide--fork-thread-id
                    'query-session "source-thread" :last-turn-id "turn-2")
                   "forked-thread")))
  (cl-letf (((symbol-function 'codex-ide--fork-thread)
             (lambda (&rest _) '((thread . ())))))
    (should-error (codex-ide--fork-thread-id
                   'query-session "source-thread")
                  :type 'error)))

(ert-deftest codex-ide-set-thread-archived-uses-official-methods ()
  (let (requests)
    (cl-letf (((symbol-function 'codex-ide--request-sync)
               (lambda (session method params)
                 (push (list session method params) requests))))
      (codex-ide--set-thread-archived 'query-session "thread-1" t)
      (codex-ide--set-thread-archived 'query-session "thread-2" nil))
    (should (equal (nreverse requests)
                   '((query-session "thread/archive" ((threadId . "thread-1")))
                     (query-session "thread/unarchive" ((threadId . "thread-2"))))))
    (should-error (codex-ide--set-thread-archived 'query-session "" t)
                  :type 'error)))

(defun codex-ide-protocol-test--list-turns (turn-ids &rest args)
  "List the turns of a thread with TURN-IDS, oldest first, passing ARGS.
The fake server pages them newest first.  Return (TURN-IDS . LIMITS), the
ids returned and the page sizes requested."
  (let (limits)
    (cl-letf (((symbol-function 'codex-ide--request-sync)
               (lambda (_session method params)
                 (should (equal method "thread/turns/list"))
                 (should (equal (alist-get 'sortDirection params) "desc"))
                 (should (equal (alist-get 'itemsView params) "full"))
                 (let* ((limit (alist-get 'limit params))
                        (start (string-to-number
                                (or (alist-get 'cursor params) "0")))
                        (newest-first (reverse turn-ids))
                        (page (seq-take (nthcdr start newest-first) limit))
                        (next (+ start limit)))
                   (push limit limits)
                   `((data . ,(vconcat (mapcar (lambda (id) `((id . ,id)))
                                               page)))
                     (nextCursor . ,(and (< next (length turn-ids))
                                         (number-to-string next))))))))
      (cons (mapcar (lambda (turn) (alist-get 'id turn))
                    (apply #'codex-ide--list-thread-turns
                           'session "thread-1" args))
            (nreverse limits)))))

(ert-deftest codex-ide-list-thread-turns-pages-newest-first ()
  (let ((ids (mapcar #'number-to-string (number-sequence 1 10))))
    ;; Every turn, oldest first, in growing pages.
    (should (equal (codex-ide-protocol-test--list-turns ids)
                   (cons ids '(4 8))))
    ;; Reading stops at the first turn UNTIL accepts, which is returned.
    (should (equal (codex-ide-protocol-test--list-turns
                    ids :until (lambda (turn)
                                 (equal (alist-get 'id turn) "5")))
                   '(("5" "6" "7" "8" "9" "10") 4 8)))
    (should (equal (codex-ide-protocol-test--list-turns
                    ids :until (lambda (turn)
                                 (equal (alist-get 'id turn) "9")))
                   '(("9" "10") 4)))))

(ert-deftest codex-ide-list-fork-sources-reads-each-thread-once ()
  ;; `thread/list' sends forkedFromId as null, so each thread is read once.
  (let ((codex-ide--fork-source-cache
         (make-hash-table :test #'equal))
        (reads nil)
        (fail nil))
    (cl-letf (((symbol-function 'codex-ide--list-threads-across-directories)
               (lambda (&rest _)
                 '(((id . "t1") (forkedFromId))
                   ((id . "t2") (forkedFromId))
                   ((id . "t3") (forkedFromId)))))
              ((symbol-function 'codex-ide--read-thread)
               (lambda (_session thread-id &optional _include-turns)
                 (push thread-id reads)
                 (when (and fail (equal thread-id "t3"))
                   (error "Unreadable"))
                 `((thread (id . ,thread-id)
                           (forkedFromId . ,(and (equal thread-id "t2")
                                                 "t1")))))))
      (setq fail t)
      (should (equal (codex-ide--list-fork-sources 'session)
                     '(("t2" . "t1"))))
      (setq fail nil
            reads nil)
      (should (equal (codex-ide--list-fork-sources 'session)
                     '(("t2" . "t1"))))
      ;; Only the thread that failed is read again.
      (should (equal reads '("t3"))))))

(ert-deftest codex-ide-list-fork-threads-lists-direct-forks ()
  (let ((codex-ide--fork-source-cache (make-hash-table :test #'equal)))
    (puthash "t2" "t1" codex-ide--fork-source-cache)
    (puthash "t3" "t2" codex-ide--fork-source-cache)
    (puthash "t4" "t1" codex-ide--fork-source-cache)
    (puthash "t1" 'none codex-ide--fork-source-cache)
    (cl-letf (((symbol-function 'codex-ide--list-threads-across-directories)
               (lambda (&rest _)
                 '(((id . "t1")) ((id . "t2")) ((id . "t3")) ((id . "t4")))))
              ((symbol-function 'codex-ide--read-thread)
               (lambda (&rest _) (error "Should use the cache"))))
      (should (equal (mapcar (lambda (thread) (alist-get 'id thread))
                             (codex-ide--list-fork-threads 'session "t1"))
                     '("t2" "t4")))
      (should-not (codex-ide--list-fork-threads 'session "t4")))))

(ert-deftest codex-ide-list-threads-across-directories-omits-cwd-and-paginates ()
  (let ((project-dir (codex-ide-test--make-temp-project))
        (requests nil))
    (codex-ide-test-with-fixture project-dir
      (codex-ide-test-with-fake-processes
        (let ((session (codex-ide--create-process-session)))
          (cl-letf (((symbol-function 'codex-ide--request-sync)
                     (lambda (_session method params)
                       (push (cons method params) requests)
                       (if (alist-get 'cursor params)
                           '((data . [((id . "thread-2"))]))
                         '((data . [((id . "thread-1"))])
                           (nextCursor . "page-2"))))))
            (should
             (equal
              (codex-ide--list-threads-across-directories
               session
               :limit 25)
              '(((id . "thread-1"))
                ((id . "thread-2")))))
            (setq requests (nreverse requests))
            (should
             (equal requests
                    '(("thread/list"
                       (limit . 25)
                       (sortKey . "updated_at"))
                      ("thread/list"
                       (limit . 25)
                       (sortKey . "updated_at")
                       (cursor . "page-2")))))
            (should-not
             (seq-some
              (lambda (request) (assq 'cwd (cdr request)))
              requests))))))))

(ert-deftest codex-ide-list-threads-across-directories-rejects-repeated-cursor ()
  (let ((project-dir (codex-ide-test--make-temp-project)))
    (codex-ide-test-with-fixture project-dir
      (codex-ide-test-with-fake-processes
        (let ((session (codex-ide--create-process-session)))
          (cl-letf (((symbol-function 'codex-ide--request-sync)
                     (lambda (&rest _)
                       '((data . []) (nextCursor . "same")))))
            (should-error
             (codex-ide--list-threads-across-directories session)
             :type 'error)))))))

(ert-deftest codex-ide-list-archived-threads-across-directories-paginates ()
  (let (requests)
    (cl-letf (((symbol-function 'codex-ide--request-sync)
               (lambda (_session method params)
                 (push (cons method params) requests)
                 (if (alist-get 'cursor params)
                     '((data . [((id . "archived-2"))]))
                   '((data . [((id . "archived-1"))])
                     (nextCursor . "next"))))))
      (should (equal (mapcar (lambda (thread) (alist-get 'id thread))
                             (codex-ide--list-threads-across-directories
                              'query-session :archived t))
                     '("archived-1" "archived-2")))
      (should (= (length requests) 2))
      (dolist (request requests)
        (should (equal (car request) "thread/list"))
        (should (eq (alist-get 'archived (cdr request)) t))))))

(ert-deftest codex-ide-list-child-threads-filters-by-parent-and-paginates ()
  (let ((project-dir (codex-ide-test--make-temp-project))
        (requests nil))
    (codex-ide-test-with-fixture project-dir
      (codex-ide-test-with-fake-processes
        (let ((session (codex-ide--create-process-session)))
          (cl-letf (((symbol-function 'codex-ide--request-sync)
                     (lambda (_session method params)
                       (push (cons method params) requests)
                       (if (alist-get 'cursor params)
                           '((data . [((id . "child-2"))]))
                         '((data . [((id . "child-1"))])
                           (nextCursor . "page-2"))))))
            (should
             (equal
              (codex-ide--list-child-threads
               session "parent-1" :limit 25)
              '(((id . "child-1"))
                ((id . "child-2")))))
            (should
             (equal
              (nreverse requests)
              '(("thread/list"
                 (parentThreadId . "parent-1")
                 (limit . 25)
                 (sortKey . "updated_at"))
                ("thread/list"
                 (parentThreadId . "parent-1")
                 (limit . 25)
                 (sortKey . "updated_at")
                 (cursor . "page-2")))))))))))

(ert-deftest codex-ide-protocol-backend-functions-send-their-requests ()
  ;; Each backend operation the UI calls sends exactly this request.
  (let ((requests nil)
        (codex-ide--session-metadata (make-hash-table :test 'eq)))
    (cl-letf (((symbol-function 'codex-ide--request-sync)
               (lambda (_session method params)
                 (push (cons method params) requests)
                 nil))
              ((symbol-function 'codex-ide--request-async)
               (lambda (_session method params callback)
                 (push (list method params callback) requests))))
      (with-temp-buffer
        (let ((session (make-codex-ide-session :thread-id "t"
                                               :buffer (current-buffer))))
          (codex-ide--unsubscribe-thread session "old")
          (codex-ide--steer-turn session "t" "u" '((:type text :text "hi")))
          (codex-ide--interrupt-turn session "u")
          (codex-ide--read-rate-limits session #'ignore)
          (codex-ide--initialize-app-server session)
          (codex-ide--start-thread session)
          (codex-ide--resume-thread session "t"))))
    (setq requests (nreverse requests))
    (should (equal (nth 0 requests)
                   '("thread/unsubscribe" (threadId . "old"))))
    (should (equal (nth 1 requests)
                   '("turn/steer" (threadId . "t") (expectedTurnId . "u")
                     (input . [((type . "text") (text . "hi"))]))))
    (should (equal (nth 2 requests)
                   '("turn/interrupt" (threadId . "t") (turnId . "u"))))
    (should (equal (seq-take (nth 3 requests) 2)
                   '("account/rateLimits/read" nil)))
    (should (equal (car (nth 4 requests)) "initialize"))
    (should (equal (car (nth 5 requests)) "thread/start"))
    (should (equal (car (nth 6 requests)) "thread/resume"))
    (should (equal (alist-get 'threadId (cdr (nth 6 requests))) "t"))))

(provide 'codex-ide-protocol-tests)

;;; codex-ide-protocol-tests.el ends here
