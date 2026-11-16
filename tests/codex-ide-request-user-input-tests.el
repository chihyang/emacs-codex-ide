;;; codex-ide-request-user-input-tests.el --- Native question tests -*- lexical-binding: t; -*-

;;; Code:

(require 'ert)
(require 'codex-ide)
(require 'codex-ide-test-fixtures)

(ert-deftest codex-ide-request-user-input-normalizes-and-builds-response ()
  (let ((questions
         (codex-ide-request-user-input-questions
          '((questions
             . [((id . "target")
                 (header . "Target")
                 (question . "Which target?")
                 (isOther . t)
                 (options . [((label . "Core")
                              (description . "Inspect core"))]))])))))
    (should (= (length questions) 1))
    (should (equal (plist-get (car questions) :id) "target"))
    (should (plist-get (car questions) :otherp)))
  (should
   (equal
    (codex-ide-request-user-input-response
     '(("target" . ("Core"))))
    '((answers . (("target" . ((answers . ["Core"])))))))))

(ert-deftest codex-ide-request-user-input-rejects-invalid-questions ()
  (should-error
   (codex-ide-request-user-input-questions '((questions . [])))
   :type 'error)
  (should-error
   (codex-ide-request-user-input-questions
    '((questions . [((id . "same") (header . "A") (question . "A?"))
                    ((id . "same") (header . "B") (question . "B?"))])))
   :type 'error))

(ert-deftest codex-ide-handle-request-user-input-renders-and-submits-answers ()
  (let ((project-dir (codex-ide-test--make-temp-project)))
    (codex-ide-test-with-fixture project-dir
      (codex-ide-test-with-fake-processes
        (let* ((session (codex-ide--create-process-session))
               (process (codex-ide-session-process session)))
          (setf (codex-ide-session-current-turn-id session) "turn-question-1"
                (codex-ide-session-status session) "running")
          (cl-letf (((symbol-function 'run-at-time)
                     (lambda (_time _repeat function &rest args)
                       (apply function args)))
                    ((symbol-function 'codex-ide-display-buffer)
                     (lambda (_buffer &optional _action) (selected-window)))
                    ((symbol-function 'message) (lambda (&rest _) nil)))
            (codex-ide--handle-server-request
             session
             '((id . 71)
               (method . "item/tool/requestUserInput")
               (params
                . ((threadId . "thread-1")
                   (turnId . "turn-question-1")
                   (itemId . "item-1")
                   (isBlocking . t)
                   (questions
                    . [((id . "target")
                        (header . "Target")
                        (question . "Which target?")
                        (isOther . t)
                        (options
                         . [((label . "Core")
                             (description . "Inspect core"))
                            ((label . "TUI")
                             (description . "Inspect TUI"))]))
                       ((id . "details")
                        (header . "Details")
                        (question . "Anything else?"))
                       ((id . "token")
                        (header . "Token")
                        (question . "Secret value?")
                        (isSecret . t))]))))))
          (let* ((record (codex-ide-approvals-data-get session 71))
                 (questions (codex-ide-approvals-data-view-get
                             record :questions))
                 (target (car questions))
                 (details (cadr questions)))
            (should (eq (plist-get record :kind) 'user-input))
            (with-current-buffer (codex-ide-session-buffer session)
              (should-not codex-ide-session-approval-minor-mode)
              (should (string-match-p "\\[Question\\]" (buffer-string)))
              (codex-ide--set-request-user-input-choice target "Core" "Core")
              (let ((inhibit-read-only t))
                (goto-char (marker-position
                            (plist-get (plist-get details :text-field)
                                       :start-marker)))
                (insert "keep the API stable"))
              (should
               (equal (codex-ide--request-user-input-text
                       (plist-get details :text-field))
                      "keep the API stable"))
              (goto-char (point-min))
              (search-forward "[enter secret]")
              (backward-char 1)
              (cl-letf (((symbol-function 'read-passwd)
                         (lambda (&rest _) "swordfish")))
                (push-button))
              (should-not (string-match-p "swordfish" (buffer-string))))
            (codex-ide--submit-buffer-request-user-input session 71))
          (let* ((payload
                  (seq-find
                   (lambda (candidate) (= (or (alist-get 'id candidate) -1) 71))
                   (mapcar
                    (lambda (text)
                      (json-parse-string text :object-type 'alist
                                        :array-type 'list))
                    (codex-ide-test-process-sent-strings process))))
                 (answers (alist-get 'answers (alist-get 'result payload))))
            (should (= (alist-get 'id payload) 71))
            (should (equal (alist-get 'answers (alist-get 'target answers))
                           '("Core")))
            (should (equal (alist-get 'answers (alist-get 'details answers))
                           '("user_note: keep the API stable")))
            (should (equal (alist-get 'answers (alist-get 'token answers))
                           '("user_note: swordfish")))))))))

(provide 'codex-ide-request-user-input-tests)

;;; codex-ide-request-user-input-tests.el ends here
