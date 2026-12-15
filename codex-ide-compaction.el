;;; codex-ide-compaction.el --- Compact Codex session context -*- lexical-binding: t; -*-

;; Copyright (C) 2026

;; Author: Duncan Gillis

;;; Commentary:

;; This module owns explicit conversation compaction for a live Codex session.
;; The app server reports the resulting turn and context-compaction item through
;; the normal notification stream, which the transcript controller renders.

;;; Code:

(require 'subr-x)
(require 'codex-ide-core)
(require 'codex-ide-protocol)

;;;###autoload
(defun codex-ide-compact ()
  "Request first-class context compaction for the current Codex session."
  (interactive)
  (let* ((session
          (or (codex-ide--get-default-session-for-current-buffer)
              (user-error "No Codex session available")))
         (thread-id (codex-ide-session-thread-id session)))
    (unless (and (stringp thread-id) (not (string-empty-p thread-id)))
      (user-error "The current Codex session has no thread yet"))
    (when (codex-ide-session-current-turn-id session)
      (user-error "Cannot compact while a Codex turn is active"))
    (unless (process-live-p (codex-ide-session-process session))
      (user-error "The current Codex session is not running"))
    (codex-ide--start-thread-compaction session thread-id)
    (message "%s context compaction started" (codex-ide--agent-name session))
    ;; Tell the transcript slash-command controller that app-server will emit
    ;; a turn for this operation.  It must leave prompt restoration to that
    ;; turn instead of inserting an idle prompt in the meantime.
    :codex-ide-slash-command-started-turn))

(provide 'codex-ide-compaction)

;;; codex-ide-compaction.el ends here
