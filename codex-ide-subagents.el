;;; codex-ide-subagents.el --- Switch among Codex subagents -*- lexical-binding: t; -*-

;; Copyright (C) 2026

;; Author: Duncan Gillis

;;; Commentary:

;; This module discovers the complete agent tree containing the current
;; session and presents it as an Emacs completion list.  Selecting an existing
;; session reuses its buffer; selecting a stored thread resumes it through the
;; normal session lifecycle.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'codex-ide-core)
(require 'codex-ide-protocol)
(require 'codex-ide-threads)

(autoload 'codex-ide--show-or-resume-thread "codex-ide-session")

(defconst codex-ide-subagents--depth-key 'codex-ide-subagents-depth
  "Internal thread metadata key holding an agent's tree depth.")

(defun codex-ide-subagents--read-thread (session thread-id)
  "Read and validate THREAD-ID metadata using SESSION."
  (let ((thread
         (codex-ide--thread-read-response-thread
          (codex-ide--read-thread session thread-id nil))))
    (unless (and (listp thread)
                 (equal (alist-get 'id thread) thread-id))
      (error "Codex returned no metadata for thread %s" thread-id))
    thread))

(defun codex-ide-subagents--root-thread (session thread)
  "Return the root ancestor of THREAD using SESSION."
  (let ((seen (make-hash-table :test #'equal))
        (current thread))
    (while-let ((parent-id (alist-get 'parentThreadId current)))
      (unless (and (stringp parent-id) (not (string-empty-p parent-id)))
        (error "Codex returned an invalid parent thread id: %S" parent-id))
      (when (gethash parent-id seen)
        (error "Codex returned a cycle in the subagent tree at %s" parent-id))
      (puthash (alist-get 'id current) t seen)
      (setq current (codex-ide-subagents--read-thread session parent-id)))
    current))

(defun codex-ide-subagents--thread-with-depth (thread depth)
  "Return a copy of THREAD carrying tree DEPTH metadata."
  (cons (cons codex-ide-subagents--depth-key depth)
        (copy-alist thread)))

(defun codex-ide-subagents--thread-tree (session root)
  "Return ROOT and all its descendants in depth-first order using SESSION."
  (let ((seen (make-hash-table :test #'equal)))
    (cl-labels
        ((visit
          (thread depth)
          (let ((thread-id (alist-get 'id thread)))
            (unless (and (stringp thread-id) (not (string-empty-p thread-id)))
              (error "Codex returned a subagent without a thread id"))
            (when (gethash thread-id seen)
              (error "Codex returned a cycle in the subagent tree at %s"
                     thread-id))
            (puthash thread-id t seen)
            (cons
             (codex-ide-subagents--thread-with-depth thread depth)
             (mapcan (lambda (child) (visit child (1+ depth)))
                     (codex-ide--list-child-threads session thread-id))))))
      (visit root 0))))

(defun codex-ide-subagents--thread-label (thread)
  "Return a tree-aware completion label for THREAD."
  (let* ((depth (alist-get codex-ide-subagents--depth-key thread))
         (agent (or (alist-get 'agentNickname thread)
                    (alist-get 'agentRole thread)
                    (and (zerop depth) "main")
                    "subagent"))
         (raw-title (or (alist-get 'name thread)
                        (alist-get 'preview thread)
                        ""))
         (title (codex-ide--thread-choice-preview raw-title)))
    (format "%s%s"
            agent
            (if (string-empty-p title) "" (format " — %s" title)))))

(defun codex-ide-subagents--choices (threads)
  "Return completion choices for THREADS, preserving their metadata."
  (codex-ide--thread-choice-candidates
   (mapcar
    (lambda (thread)
      (cons (cons 'name (codex-ide-subagents--thread-label thread))
            (assq-delete-all 'name (copy-alist thread))))
    threads)))

(defun codex-ide-subagents--status (thread)
  "Return a display status for THREAD."
  (or (when-let* ((session
                   (codex-ide--session-for-thread-id-any
                    (alist-get 'id thread))))
        (codex-ide--normalize-session-status
         (codex-ide-session-status session)))
      (let ((status (codex-ide--normalize-session-status
                     (alist-get 'status thread))))
        (if (equal (downcase (or status "")) "notloaded")
            "stored"
          status))
      "stored"))

(defun codex-ide-subagents--affixation
    (candidates choices current-thread-id)
  "Annotate CANDIDATES from CHOICES, marking CURRENT-THREAD-ID."
  (mapcar
   (lambda (candidate)
     (let* ((thread (cdr (assoc candidate choices)))
            (current (equal (alist-get 'id thread) current-thread-id))
            (depth (alist-get codex-ide-subagents--depth-key thread)))
       (list candidate
             (concat (if current "* " "  ")
                     (make-string (* 2 depth) ?\s))
             (format "  [%s%s]"
                     (codex-ide-subagents--status thread)
                     (if current ", current" "")))))
   candidates))

(defun codex-ide-subagents--pick (threads current-thread-id)
  "Prompt for a thread from THREADS, marking CURRENT-THREAD-ID."
  (let* ((choices (codex-ide-subagents--choices threads))
         (completion-extra-properties
          `(:affixation-function
            ,(lambda (candidates)
               (codex-ide-subagents--affixation
                candidates choices current-thread-id))
            :display-sort-function identity
            :cycle-sort-function identity)))
    (cdr (assoc (completing-read "Switch to agent: " choices nil t)
                choices))))

;;;###autoload
(defun codex-ide-subagents ()
  "Switch among the current Codex session and all of its subagents."
  (interactive)
  (let* ((session
          (or (and (boundp 'codex-ide--session) codex-ide--session)
              (codex-ide--get-default-session-for-current-buffer)
              (user-error "No Codex session available")))
         (current-thread-id (codex-ide-session-thread-id session))
         (directory (codex-ide-session-directory session)))
    (unless (and (stringp current-thread-id)
                 (not (string-empty-p current-thread-id)))
      (user-error "The current Codex session has no thread yet"))
    (let* ((current
            (codex-ide-subagents--read-thread session current-thread-id))
           (root (codex-ide-subagents--root-thread session current))
           (selected
            (codex-ide-subagents--pick
             (codex-ide-subagents--thread-tree session root)
             current-thread-id))
           (selected-thread-id (alist-get 'id selected)))
      (unless (equal selected-thread-id current-thread-id)
        (codex-ide--show-or-resume-thread
         selected-thread-id
         (or (alist-get 'cwd selected) directory))))))

(provide 'codex-ide-subagents)

;;; codex-ide-subagents.el ends here
