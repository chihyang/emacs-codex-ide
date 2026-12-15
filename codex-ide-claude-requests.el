;;; codex-ide-claude-requests.el --- Claude's permission requests -*- lexical-binding: t; -*-

;; Copyright (C) 2026

;;; Commentary:

;; Claude Code asks before it uses a tool with one request, `can_use_tool',
;; which names the tool and its input.  This module reads such a request as
;; one of the kinds codex-ide-protocol-requests.el describes, with what its
;; prompt shows, and turns the user's answer into Claude's response.  It is
;; pure: keeping a request until it is answered, and sending, is the
;; caller's work.
;;
;;   Edit, Write        file-change
;;   AskUserQuestion    user-input
;;   ExitPlanMode       user-input, asking whether to carry out the plan
;;   any other tool     command, showing the command, or the tool and what
;;                      it would work on
;;
;; What the answers allow.  Claude suggests permissions with a request, and
;; an answer can grant some with it:
;;
;;   accept                  this call alone
;;   accept-for-session      for this session: the same shell command; the
;;                           rules Claude suggests for another tool, or that
;;                           tool; or all file edits, for an edit, with
;;                           Claude's acceptEdits mode, which also lets
;;                           simple file commands such as touch run
;;   accept-with-amendment   the rules Claude suggests, kept where Claude
;;                           suggests; the prompt shows them
;;   decline                 not this call; Claude goes on
;;   cancel                  not this call; the turn stops
;;
;; A command that writes outside the session's directory is asked about
;; again even when accepted for the session: Claude checks directories apart
;; from commands, and allowing a directory would allow more than the prompt
;; shows.

;;; Code:

(require 'cl-lib)
(require 'json)
(require 'seq)
(require 'subr-x)
(require 'codex-ide-claude-items)

(defun codex-ide-claude-requests-kind (params)
  "Return the kind of the can_use_tool request with PARAMS."
  (pcase (alist-get 'tool_name params)
    ((or "Edit" "Write") 'file-change)
    ((or "AskUserQuestion" "ExitPlanMode") 'user-input)
    (_ 'command)))

;;;; What a prompt shows

(defconst codex-ide-claude-requests--plan-question
  "Carry out this plan?"
  "The question asked when Claude has finished a plan.")

(defconst codex-ide-claude-requests--plan-options
  '(("Yes" . "With the permissions this session had before")
    ("Yes, accept edits" . "Edit files without asking in this session")
    ("No" . "Keep planning"))
  "Answers to `codex-ide-claude-requests--plan-question', and their meaning.")

(defun codex-ide-claude-requests--questions (params)
  "Return the questions that the user-input request with PARAMS asks.
Every question can also be answered in the user's own words."
  (if (equal (alist-get 'tool_name params) "ExitPlanMode")
      (list (list :id codex-ide-claude-requests--plan-question
                  :header "Plan"
                  :question codex-ide-claude-requests--plan-question
                  :options (mapcar (lambda (option)
                                     (list :label (car option)
                                           :description (cdr option)))
                                   codex-ide-claude-requests--plan-options)
                  :otherp t))
    (mapcar
     (lambda (question)
       (let ((text (alist-get 'question question)))
         ;; Claude takes answers by the question's text.
         (list :id text
               :header (or (alist-get 'header question) "Question")
               :question text
               :options (mapcar
                         (lambda (option)
                           (list :label (alist-get 'label option)
                                 :description
                                 (or (alist-get 'description option) "")))
                         (alist-get 'options question))
               :otherp t)))
     (alist-get 'questions (alist-get 'input params)))))

(defun codex-ide-claude-requests--command (params)
  "Return the command that the prompt for the request with PARAMS shows."
  (let ((tool (alist-get 'tool_name params))
        (input (alist-get 'input params)))
    (if (equal tool "Bash")
        (alist-get 'command input)
      (string-join
       (delq nil
             (list tool
                   (or (seq-some (lambda (key)
                                   (let ((value (alist-get key input)))
                                     (and (stringp value) value)))
                                 '(file_path notebook_path url query pattern
                                   path))
                       (and input (json-encode input)))))
       " "))))

(defun codex-ide-claude-requests--suggested-rules (params)
  "Return the suggestions in PARAMS that add rules allowing tools."
  (seq-filter (lambda (suggestion)
                (and (equal (alist-get 'type suggestion) "addRules")
                     (equal (alist-get 'behavior suggestion) "allow")))
              (alist-get 'permission_suggestions params)))

(defun codex-ide-claude-requests--amendment (params)
  "Return the rules Claude suggests in PARAMS, as a list of strings."
  (mapcar (lambda (rule)
            (let ((tool (alist-get 'toolName rule))
                  (content (alist-get 'ruleContent rule)))
              (if content (format "%s(%s)" tool content) tool)))
          (seq-mapcat (lambda (suggestion) (alist-get 'rules suggestion))
                      (codex-ide-claude-requests--suggested-rules params))))

(defun codex-ide-claude-requests-read (params)
  "Return what a prompt for the can_use_tool request with PARAMS shows.
The plist is the one `codex-ide-protocol-requests-read' describes for the
request's kind."
  (let ((reason (or (alist-get 'decision_reason params)
                    ;; For other tools, this repeats what is shown anyway.
                    (and (equal (alist-get 'tool_name params) "Bash")
                         (alist-get 'description params)))))
    (pcase (codex-ide-claude-requests-kind params)
      ('file-change
       (list :reason reason
             :item-id (alist-get 'tool_use_id params)
             :file-change-items
             (list (codex-ide-claude-items-start
                    `((id . ,(alist-get 'tool_use_id params))
                      (name . ,(alist-get 'tool_name params))
                      (input . ,(alist-get 'input params)))))))
      ('user-input
       (list :questions (codex-ide-claude-requests--questions params)))
      (_
       (list :command (codex-ide-claude-requests--command params)
             :reason reason
             :amendment (codex-ide-claude-requests--amendment params))))))

;;;; Answers

(defun codex-ide-claude-requests--allow (&optional permissions input)
  "Return the response allowing a tool call.
PERMISSIONS are permission updates to make with it, and INPUT, when
non-nil, replaces the tool's input."
  `((behavior . "allow")
    ,@(when input `((updatedInput . ,input)))
    ,@(when permissions `((updatedPermissions . ,(vconcat permissions))))))

(defun codex-ide-claude-requests--deny (message &optional interrupt)
  "Return the response refusing a tool call, telling Claude MESSAGE.
When INTERRUPT is non-nil, the turn stops too."
  `((behavior . "deny")
    (message . ,message)
    ,@(when interrupt '((interrupt . t)))))

(defconst codex-ide-claude-requests--accept-edits
  '((type . "setMode") (mode . "acceptEdits") (destination . "session"))
  "Permission update that accepts all file edits in the session.")

(defun codex-ide-claude-requests--session-permissions (params)
  "Return the permission updates allowing PARAMS's call for the session."
  (let ((tool (alist-get 'tool_name params))
        (command (alist-get 'command (alist-get 'input params))))
    (cl-flet ((allow (rule)
                `(((type . "addRules") (rules . [,rule])
                   (behavior . "allow") (destination . "session")))))
      (cond
       ((member tool '("Edit" "Write"))
        (list codex-ide-claude-requests--accept-edits))
       ((equal tool "Bash")
        ;; Claude reads * in a rule as a wildcard, so a command with one
        ;; would allow others too; such a command is asked about again.
        (unless (string-search "*" command)
          (allow `((toolName . ,tool) (ruleContent . ,command)))))
       ((mapcar (lambda (suggestion)
                  (cons '(destination . "session")
                        (assq-delete-all 'destination
                                         (copy-sequence suggestion))))
                (codex-ide-claude-requests--suggested-rules params)))
       (t (allow `((toolName . ,tool))))))))

(defun codex-ide-claude-requests--answer-text (values)
  "Return the answer VALUES to one question as a string.
Each is a string (a chosen option) or (note . TEXT)."
  (mapconcat (lambda (value)
               (if (eq (car-safe value) 'note) (cdr value) value))
             values ", "))

(defun codex-ide-claude-requests--plan-answer (text)
  "Return the response to a plan that the user answered with TEXT."
  (pcase text
    ("Yes" (codex-ide-claude-requests--allow))
    ("Yes, accept edits"
     (codex-ide-claude-requests--allow
      (list codex-ide-claude-requests--accept-edits)))
    ("No" (codex-ide-claude-requests--deny
           "The user wants to keep planning."))
    (_ (codex-ide-claude-requests--deny
        (format "The user wants changes to the plan: %s" text)))))

(defun codex-ide-claude-requests-response (params value)
  "Return Claude's response to the request with PARAMS, answered VALUE.
VALUE is one of codex-ide-protocol-requests.el's answers to a request of
its kind."
  (pcase value
    ('accept (codex-ide-claude-requests--allow))
    ('accept-for-session
     (codex-ide-claude-requests--allow
      (codex-ide-claude-requests--session-permissions params)))
    ('accept-with-amendment
     (codex-ide-claude-requests--allow
      (codex-ide-claude-requests--suggested-rules params)))
    ('decline (codex-ide-claude-requests--deny
               "The user declined this tool call."))
    ('cancel (codex-ide-claude-requests--deny
              "The user stopped the turn." t))
    ((pred consp)
     (if (equal (alist-get 'tool_name params) "ExitPlanMode")
         (codex-ide-claude-requests--plan-answer
          (codex-ide-claude-requests--answer-text (cdar value)))
       (codex-ide-claude-requests--allow
        nil
        `((answers
           . ,(mapcar (lambda (answer)
                        (cons (car answer)
                              (codex-ide-claude-requests--answer-text
                               (cdr answer))))
                      value))
          ,@(alist-get 'input params)))))
    (_ (error "Unknown answer: %S" value))))

(provide 'codex-ide-claude-requests)

;;; codex-ide-claude-requests.el ends here
