;;; codex-ide-renderer.el --- View rendering for codex-ide -*- lexical-binding: t; -*-

;; Copyright (C) 2026

;; Author: Duncan Gillis

;;; Commentary:

;; `codex-ide-renderer' owns the view layer for transcript presentation.
;; It is responsible for operations that act on explicit buffer state and
;; explicit inputs such as regions, markers, text properties, overlays, render
;; options, and insertion callbacks supplied by higher-level modules.  This
;; includes markdown rendering, prompt/transcript styling, separator formatting,
;; file-link activation, transcript block insertion helpers, command-output
;; presentation, approval/elicitation widgets, and lightweight status display
;; helpers.
;;
;; This file should stay usable as a view utility without requiring the rest of
;; codex-ide to be loaded.  It is the top of the renderer's modules, which
;; it requires so callers need only this one:
;;
;;   `codex-ide-renderer-core'      shared primitives, keymaps, file links
;;   `codex-ide-renderer-code'      code block fontification
;;   `codex-ide-renderer-table'     markdown tables
;;   `codex-ide-renderer-math'      finding math formulas
;;   `codex-ide-renderer-math-images'  drawing them, when LaTeX is available
;;   `codex-ide-renderer-markdown'  the markdown pipeline and streaming
;;
;; None of them depends on anything outside these modules.  In practice
;; that means this file should not depend on session objects, app-server
;; protocol payloads, project/session lookup helpers, or higher-level
;; controller modules.  It may depend on stock Emacs
;; libraries and buffer-local state, but callers should supply any session- or
;; application-specific meaning explicitly rather than having the renderer infer
;; it.
;;
;; Keep business logic out of this file.  Item interpretation, transcript
;; lifecycle, prompt management, insertion-position policy, error
;; classification, and replay decisions for stored thread data belong in
;; controller-oriented modules such as `codex-ide-transcript.el'.  When in
;; doubt, code belongs here only if it can be described as "take explicit
;; inputs plus current buffer state, then insert, update, or restyle the view".

;;; Code:

(require 'button)
(require 'cl-lib)
(require 'color)
(require 'seq)
(require 'subr-x)
(require 'codex-ide-renderer-core)
(require 'codex-ide-renderer-code)
(require 'codex-ide-renderer-table)
(require 'codex-ide-renderer-markdown)
(require 'codex-ide-renderer-math-images)

(defcustom codex-ide-renderer-command-output-fold-on-start t
  "When non-nil, command output blocks start folded while output streams."
  :type 'boolean
  :group 'codex-ide)

(defcustom codex-ide-renderer-command-output-max-rendered-lines 10
  "Maximum command output lines to insert into the transcript buffer."
  :type '(choice (const :tag "No limit" nil)
                 (integer :tag "Maximum lines"))
  :group 'codex-ide)

(defcustom codex-ide-renderer-command-output-max-rendered-chars 60000
  "Maximum command output characters to insert into the transcript buffer."
  :type '(choice (const :tag "No limit" nil)
                 (integer :tag "Maximum characters"))
  :group 'codex-ide)

(defface codex-ide-user-prompt-face
  '((t :inherit default :extend t))
  "Face used to distinguish submitted and active user prompts."
  :group 'codex-ide)

(defface codex-ide-prompt-placeholder-face
  '((t :inherit shadow :slant italic))
  "Face used for active prompt placeholder text."
  :group 'codex-ide)

(defface codex-ide-prompt-prefix-face
  '((t :inherit (codex-ide-prompt-placeholder-face codex-ide-user-prompt-face)))
  "Face used for the visible prompt prefix."
  :group 'codex-ide)

(defface codex-ide-shell-command-prefix-face
  '((t :inherit font-lock-keyword-face :weight bold))
  "Face used for the leading `!' of a local shell command."
  :group 'codex-ide)

(defface codex-ide-path-mention-face
  '((t :inherit link :weight semi-bold))
  "Face used for clickable file and directory path mentions."
  :group 'codex-ide)

(defface codex-ide-steering-prompt-face
  '((t :inherit (font-lock-comment-face codex-ide-user-prompt-face)))
  "Face used to distinguish steering input from top-level user prompts."
  :group 'codex-ide)

(defface codex-ide-steering-prompt-prefix-face
  '((t :inherit (font-lock-keyword-face codex-ide-user-prompt-face)))
  "Face used for the visible steering input prefix."
  :group 'codex-ide)

(defface codex-ide-output-separator-face
  '((t))
  "Face used for transcript separator rules."
  :group 'codex-ide)

(defface codex-ide-item-summary-face
  '((t :inherit font-lock-function-name-face))
  "Face used for item summary lines."
  :group 'codex-ide)

(defface codex-ide-item-detail-face
  '((t :inherit shadow))
  "Face used for item detail lines."
  :group 'codex-ide)

(defface codex-ide-usage-notification-face
  '((t :inherit codex-ide-item-detail-face))
  "Face used for transcript usage metadata notifications."
  :group 'codex-ide)

(defconst codex-ide-prompt-start-property 'codex-ide-prompt-start
  "Text property used to mark the first character of a user prompt.")

(defconst codex-ide-steering-prompt-start-property
  'codex-ide-steering-prompt-start
  "Text property used to mark the first character of steering input.")

(defface codex-ide-command-output-face
  '((t :inherit fixed-pitch :extend t))
  "Face used for command output blocks."
  :group 'codex-ide)

(defface codex-ide-result-rail-face
  '((t :inherit (shadow fringe)))
  "Face used for expanded transcript result extent markers in the fringe."
  :group 'codex-ide)

(defface codex-ide-approval-header-face
  '((t :inherit font-lock-warning-face :weight bold))
  "Face used for inline approval request headers."
  :group 'codex-ide)

(defface codex-ide-approval-label-face
  '((t :inherit font-lock-keyword-face :weight bold))
  "Face used for inline approval field labels."
  :group 'codex-ide)

(defface codex-ide-file-diff-header-face
  '((t :inherit font-lock-keyword-face))
  "Face used for file-change diff headers."
  :group 'codex-ide)

(defface codex-ide-file-diff-hunk-face
  '((t :inherit diff-hunk-header))
  "Face used for file-change diff hunk lines."
  :group 'codex-ide)

(defface codex-ide-file-diff-added-face
  '((t :inherit diff-added))
  "Face used for added lines in file-change diffs."
  :group 'codex-ide)

(defface codex-ide-file-diff-removed-face
  '((t :inherit diff-removed))
  "Face used for removed lines in file-change diffs."
  :group 'codex-ide)

(defface codex-ide-file-diff-context-face
  '((t :inherit fixed-pitch))
  "Face used for context lines in file-change diffs."
  :group 'codex-ide)

(defface codex-ide-header-line-face
  '((t :inherit (header-line font-lock-comment-face) :weight light :height 0.9))
  "Face used for the Codex session header line."
  :group 'codex-ide)

(defface codex-ide-status-running-face
  '((t :inherit mode-line-emphasis :weight bold))
  "Face used for a running Codex session in the mode line."
  :group 'codex-ide)

(defface codex-ide-status-idle-face
  '((t :inherit success :weight semibold))
  "Face used for an idle Codex session in the mode line."
  :group 'codex-ide)

(defface codex-ide-status-busy-face
  '((t :inherit warning :weight bold))
  "Face used for transitional Codex session states in the mode line."
  :group 'codex-ide)

(defface codex-ide-status-error-face
  '((t :inherit error :weight bold))
  "Face used for failed or disconnected Codex session states in the mode line."
  :group 'codex-ide)

(defconst codex-ide-log-marker-property 'codex-ide-log-marker
  "Text property storing the log marker for transcript text.")

(defconst codex-ide-agent-item-type-property 'codex-ide-agent-item-type
  "Text property storing the originating agent item type for transcript text.")

(defconst codex-ide-item-id-property 'codex-ide-item-id
  "Text property storing the id of the Codex item that transcript text shows.")

(defconst codex-ide-item-result-overlay-property
  'codex-ide-item-result-overlay
  "Text property storing an expandable item-result overlay.")

(define-fringe-bitmap 'codex-ide-result-rail
  [#b01000000
   #b00100000
   #b00010000
   #b00001000
   #b00010000
   #b00100000
   #b01000000
   #b00000000])

(defconst codex-ide-renderer--user-prompt-background-mix-light 0.05
  "Foreground mix fraction for prompt backgrounds on light themes.")

(defconst codex-ide-renderer--user-prompt-background-mix-dark 0.12
  "Foreground mix fraction for prompt backgrounds on dark themes.")

(defconst codex-ide-renderer--output-separator-foreground-mix-light 0.22
  "Foreground mix fraction for separators on light themes.")

(defconst codex-ide-renderer--output-separator-foreground-mix-dark 0.35
  "Foreground mix fraction for separators on dark themes.")

(defun codex-ide-renderer--color-defined-p (color)
  "Return non-nil when COLOR names a usable Emacs color."
  (and (stringp color)
       (ignore-errors
         (color-values color))))

(defun codex-ide-renderer--default-background-color ()
  "Return the current default background color, or a safe fallback."
  (let ((background (face-background 'default nil t)))
    (if (codex-ide-renderer--color-defined-p background)
        background
      "#000000")))

(defun codex-ide-renderer--default-foreground-color ()
  "Return the current default foreground color, or a safe fallback."
  (let ((foreground (face-foreground 'default nil t)))
    (if (codex-ide-renderer--color-defined-p foreground)
        foreground
      "#ffffff")))

(defun codex-ide-renderer--theme-dark-p ()
  "Return non-nil when the current default background is dark."
  (pcase-let ((`(,red ,green ,blue)
               (color-values (codex-ide-renderer--default-background-color))))
    (< (/ (+ red green blue) 3.0) (/ 65535.0 2))))

(defun codex-ide-renderer--blend-default-colors (amount)
  "Blend the default background toward the default foreground by AMOUNT."
  (let ((background (codex-ide-renderer--default-background-color))
        (foreground (codex-ide-renderer--default-foreground-color)))
    (pcase-let ((`(,fg-red ,fg-green ,fg-blue) (color-values foreground))
                (`(,bg-red ,bg-green ,bg-blue) (color-values background)))
      (format "#%02x%02x%02x"
              (round (/ (+ (* amount fg-red) (* (- 1 amount) bg-red)) 257.0))
              (round (/ (+ (* amount fg-green) (* (- 1 amount) bg-green)) 257.0))
              (round (/ (+ (* amount fg-blue) (* (- 1 amount) bg-blue)) 257.0))))))

(defun codex-ide-renderer--user-prompt-face-spec ()
  "Return the current face spec for `codex-ide-user-prompt-face'."
  `((t :inherit default
       :background
       ,(codex-ide-renderer--blend-default-colors
         (if (codex-ide-renderer--theme-dark-p)
             codex-ide-renderer--user-prompt-background-mix-dark
           codex-ide-renderer--user-prompt-background-mix-light))
       :extend t)))

(defun codex-ide-renderer--output-separator-face-spec ()
  "Return the current face spec for `codex-ide-output-separator-face'."
  `((t :foreground
       ,(codex-ide-renderer--blend-default-colors
         (if (codex-ide-renderer--theme-dark-p)
             codex-ide-renderer--output-separator-foreground-mix-dark
           codex-ide-renderer--output-separator-foreground-mix-light)))))

(defun codex-ide-renderer--command-output-face-spec ()
  "Return the current face spec for `codex-ide-command-output-face'."
  `((t :inherit fixed-pitch
       :extend t)))

(defun codex-ide-renderer--result-rail-face-spec ()
  "Return the current face spec for `codex-ide-result-rail-face'."
  '((t :inherit (shadow fringe))))

(defvar codex-ide-renderer--theme-refresh-timer nil
  "Timer used to coalesce deferred theme-sensitive face refreshes.")

(defun codex-ide-renderer-refresh-theme-faces ()
  "Reapply theme-sensitive renderer face specs.

This clears any stale concrete color attributes that may otherwise survive
theme switches or file reloads in a live Emacs session."
  (face-spec-set 'codex-ide-user-prompt-face
                 (codex-ide-renderer--user-prompt-face-spec))
  (face-spec-set 'codex-ide-output-separator-face
                 (codex-ide-renderer--output-separator-face-spec))
  (face-spec-set 'codex-ide-command-output-face
                 (codex-ide-renderer--command-output-face-spec))
  (face-spec-set 'codex-ide-result-rail-face
                 (codex-ide-renderer--result-rail-face-spec)))

(defun codex-ide-renderer--run-scheduled-theme-refresh ()
  "Run a deferred theme-sensitive face refresh."
  (setq codex-ide-renderer--theme-refresh-timer nil)
  (codex-ide-renderer-refresh-theme-faces)
  (when codex-ide-renderer-math-images-mode
    (codex-ide-renderer-math-images-refresh)))

(defun codex-ide-renderer-schedule-theme-refresh ()
  "Schedule a coalesced refresh of theme-sensitive renderer faces.

Theme packages and user configuration can continue mutating face attributes
inside the current theme hook chain.  Deferring the refresh lets those changes
settle before Codex samples `default' and stores derived concrete colors."
  (unless codex-ide-renderer--theme-refresh-timer
    (setq codex-ide-renderer--theme-refresh-timer
          (run-at-time 0 nil #'codex-ide-renderer--run-scheduled-theme-refresh))))

(codex-ide-renderer-refresh-theme-faces)

(defun codex-ide-renderer-status-label (status)
  "Return a display label for STATUS."
  (pcase (and (stringp status) (downcase status))
    ("running" "Running")
    ("idle" "Idle")
    ("starting" "Starting")
    ("approval" "Approval")
    ("interrupting" "Interrupting")
    ("submitted" "Submitted")
    ("disconnected" "Disconnected")
    ((pred stringp) (capitalize status))
    (_ "Disconnected")))

(defun codex-ide-renderer-status-face (status)
  "Return the face to use for STATUS."
  (let ((status (and (stringp status) (downcase status))))
    (cond
     ((equal status "idle") 'codex-ide-status-idle-face)
     ((member status '("running" "submitted")) 'codex-ide-status-running-face)
     ((member status '("starting" "interrupting" "approval")) 'codex-ide-status-busy-face)
     ((or (member status '("failed" "error" "disconnected" "finished" "killed"))
          (and status
               (string-match-p (rx (or "exit" "exited" "abnormally")) status)))
      'codex-ide-status-error-face)
     (t 'codex-ide-status-busy-face))))

(defun codex-ide-renderer-mode-line-status (&optional session)
  "Return the current modeline status segment for SESSION."
  (when session
    (let* ((status (if (fboundp 'codex-ide-session-status)
                       (or (codex-ide-session-status session) "disconnected")
                     "disconnected"))
           (label (codex-ide-renderer-status-label status))
           (face (codex-ide-renderer-status-face status)))
      (concat
       " "
       (propertize (if (fboundp 'codex-ide--agent-name)
                       (codex-ide--agent-name session)
                     "Codex")
                   'face 'mode-line-emphasis)
       ":"
       (propertize label 'face face)
       " "))))

(defun codex-ide-renderer-insert-prompt-prefix ()
  "Insert the user prompt prefix."
  (insert
   (propertize
    "> "
    'face 'codex-ide-prompt-prefix-face
    'field 'codex-ide-prompt-prefix
    codex-ide-prompt-start-property t
    'read-only t
    'rear-nonsticky `(field read-only ,codex-ide-prompt-start-property)
    'front-sticky '(field read-only))))

(defun codex-ide-renderer-insert-steering-prompt-prefix (&optional block-p)
  "Insert the steering input prefix.
When BLOCK-P is non-nil, insert a block label without trailing space."
  (let ((start (point)))
    (insert (if block-p "  ↳ steer:" "  ↳ steer: "))
    (set-text-properties start (point) nil)
    (set-text-properties
     start (point)
     `(,codex-ide-steering-prompt-start-property t
						 face codex-ide-steering-prompt-prefix-face
						 read-only t
						 rear-nonsticky (read-only ,codex-ide-steering-prompt-start-property)
						 front-sticky (read-only)))))

(defun codex-ide-renderer--insert-steering-body-line (line)
  "Insert a steering body LINE with block indentation."
  (let ((start (point)))
    (insert "    " line)
    (set-text-properties
     start (point) '(face codex-ide-steering-prompt-face))))

(defun codex-ide-renderer-replace-prompt-with-steering
    (prompt-start input-start input-end)
  "Replace prompt text from PROMPT-START to INPUT-END with steering display.
INPUT-START is the start of the submitted prompt body.
Return the first steering body position."
  (let ((text (buffer-substring-no-properties input-start input-end))
        body-start)
    (goto-char prompt-start)
    (delete-region prompt-start input-end)
    (if (string-match-p "\n" text)
        (let ((lines (split-string text "\n")))
          (codex-ide-renderer-insert-steering-prompt-prefix t)
          (insert "\n")
          (setq body-start (point))
          (while lines
            (codex-ide-renderer--insert-steering-body-line (pop lines))
            (when lines
              (insert "\n"))))
      (codex-ide-renderer-insert-steering-prompt-prefix)
      (setq body-start (point))
      (let ((body-start-marker (point)))
        (insert text)
        (set-text-properties
         body-start-marker
         (point)
         '(face codex-ide-steering-prompt-face))))
    body-start))

(defun codex-ide-renderer-insert-steering-context-summary (text)
  "Insert indented steering context summary TEXT and return (START . END)."
  (let ((start (point)))
    (unless (bolp)
      (insert "\n"))
    (insert
     (propertize
      (mapconcat (lambda (line) (concat "    " line))
                 (split-string text "\n")
                 "\n")
      'face 'codex-ide-item-detail-face))
    (cons start (point))))

(defun codex-ide-renderer-line-has-prompt-start-p (&optional pos)
  "Return non-nil when POS is on a line beginning with a prompt."
  (save-excursion
    (when pos
      (goto-char pos))
    (beginning-of-line)
    (and (get-text-property (point) codex-ide-prompt-start-property)
         (not (get-text-property
               (point)
               codex-ide-steering-prompt-start-property))
         (or (bobp)
             (not (get-text-property (1- (point))
                                     codex-ide-prompt-start-property))))))

(defun codex-ide-renderer-style-user-prompt-region (start end)
  "Apply user prompt styling from START to END."
  (when (< start end)
    (add-text-properties start end '(face codex-ide-user-prompt-face))
    (let ((position start))
      (while (< position end)
        (let ((next (or (next-single-property-change
                         position 'codex-ide-mention-kind nil end)
                        end)))
          (when (get-text-property position 'codex-ide-mention-kind)
            (add-text-properties
             position next
             '(face (codex-ide-path-mention-face
                     codex-ide-user-prompt-face))))
          (setq position next))))
    (save-excursion
      (goto-char start)
      (add-text-properties (line-beginning-position) (1+ (line-beginning-position))
                           `(,codex-ide-prompt-start-property t)))))

(defun codex-ide-renderer-style-steering-prompt-region (start end)
  "Apply steering input styling from START to END."
  (when (< start end)
    (add-text-properties start end '(face codex-ide-steering-prompt-face))))

(defun codex-ide-renderer-style-steering-prompt-display
    (prompt-start body-start input-end)
  "Apply final steering styling to PROMPT-START..INPUT-END.
BODY-START is the first body character returned by
`codex-ide-renderer-replace-prompt-with-steering'."
  (when (< prompt-start input-end)
    (remove-list-of-text-properties
     prompt-start
     input-end
     (list codex-ide-prompt-start-property))
    (save-excursion
      (goto-char prompt-start)
      (let ((prefix-end (min body-start (line-end-position))))
        (put-text-property
         prompt-start
         prefix-end
         'face
         'codex-ide-steering-prompt-prefix-face)
        (put-text-property
         prompt-start
         prefix-end
         codex-ide-steering-prompt-start-property
         t)))
    (when (< body-start input-end)
      (put-text-property
       body-start
       input-end
       'face
       'codex-ide-steering-prompt-face))))

(defun codex-ide-renderer-insert-user-prompt-top-padding ()
  "Insert the face-bearing padding line before a user prompt.
Return (START . END)."
  (let ((start (point)))
    (insert (propertize "\n"
                        'face 'codex-ide-user-prompt-face
                        'read-only t))
    (cons start (point))))

(defun codex-ide-renderer-insert-user-prompt-bottom-padding ()
  "Insert the face-bearing padding after a user prompt.
Return (START . END)."
  (let ((start (point)))
    (insert (propertize "\n\n"
                        'face 'codex-ide-user-prompt-face
                        'read-only t))
    (cons start (point))))

(defun codex-ide-renderer-insert-input-prompt (&optional initial-text separate-output-p)
  "Insert a writable prompt at point and return prompt markers.
When INITIAL-TEXT is non-nil, seed the editable region with it.
When SEPARATE-OUTPUT-P is non-nil, insert a blank line before the prompt and
return an active-boundary marker in the result plist.

Return a plist containing `:transcript-start', `:active-boundary',
`:prompt-start', and `:input-start' markers."
  (let (transcript-start
        active-boundary
        prompt-start
        input-start)
    (setq transcript-start (copy-marker (point)))
    (unless (or (= (point) (point-min))
                (bolp))
      (insert "\n"))
    (when separate-output-p
      (setq active-boundary (copy-marker (point)))
      (insert "\n"))
    (setq prompt-start (copy-marker (point)))
    (codex-ide-renderer-insert-prompt-prefix)
    (setq input-start (copy-marker (point)))
    (when initial-text
      (insert initial-text))
    (list :transcript-start transcript-start
          :active-boundary active-boundary
          :prompt-start prompt-start
          :input-start input-start)))

(defun codex-ide-renderer-insert-context-summary (text)
  "Insert context summary TEXT on its own line and return (START . END)."
  (let ((start (point)))
    (insert "\n")
    (insert (propertize text 'face 'codex-ide-item-detail-face))
    (cons start (point))))

(defun codex-ide-renderer-insert-running-input-list (text)
  "Insert running-input summary TEXT at point-max and return its markers.
Return a plist containing `:delete-start', `:boundary', and `:end' markers."
  (let (delete-start boundary end)
    (setq delete-start (copy-marker (point) t))
    (unless (or (= (point) (point-min))
                (bolp))
      (insert "\n"))
    (setq boundary (copy-marker (point)))
    (insert "\n")
    (insert (propertize text 'face 'codex-ide-item-detail-face))
    (setq end (copy-marker (point)))
    (list :delete-start delete-start
          :boundary boundary
          :end end)))

(defun codex-ide-renderer--append-face (text face)
  "Return TEXT with FACE appended to existing face properties."
  (setq text (copy-sequence text))
  (add-face-text-property 0 (length text) face 'append text)
  text)

(defun codex-ide-renderer-insert-session-header (working-dir)
  "Insert the initial session header for WORKING-DIR and return (START . END)."
  (codex-ide-renderer-insert-read-only
   (concat
    (propertize "*** Welcome to Codex-IDE ***" 'face 'bold)
    "\n"
    (codex-ide-renderer--append-face
     (format "Project: %s" (abbreviate-file-name working-dir))
     'font-lock-comment-face)
    "\n"
    (codex-ide-renderer--append-face
     (substitute-command-keys "Press \\[describe-mode] for help.")
     'font-lock-comment-face)
    "\n\n")))

(defun codex-ide-renderer-output-separator-string ()
  "Return the separator rule used between transcript sections."
  (concat (make-string 72 ?-) "\n"))

(defun codex-ide-renderer-restored-transcript-separator-string ()
  "Return the separator used after restored transcript content."
  (let* ((label "[restored transcript]")
         (width (length (string-trim-right
                         (codex-ide-renderer-output-separator-string))))
         (available (max 0 (- width (length label) 2)))
         (left (/ available 2))
         (right (- available left)))
    (concat
     (make-string left ?-)
     " "
     label
     " "
     (make-string right ?-)
     "\n")))

(defun codex-ide-renderer-insert-action-button
    (label callback &optional help-echo keymap properties)
  "Insert a button labeled LABEL that invokes CALLBACK.
HELP-ECHO, KEYMAP, and PROPERTIES are applied to the created button."
  (let ((button-keymap (if keymap
                           (make-composed-keymap
                            keymap
                            codex-ide-renderer-action-button-keymap)
                         codex-ide-renderer-action-button-keymap)))
    (apply
     #'make-text-button
     (point)
     (progn (insert (format "[%s]" label)) (point))
     (append
      (list 'follow-link t
            'keymap button-keymap
            'help-echo (or help-echo label)
            'action (lambda (_button)
                      (funcall callback)))
      properties))))

(defun codex-ide-renderer-insert-approval-label (label)
  "Insert an emphasized approval field LABEL."
  (insert (propertize label 'face 'codex-ide-approval-label-face)))

(defun codex-ide-renderer-insert-approval-diff (text face-fn)
  "Insert approval diff TEXT using FACE-FN for each line."
  (let ((trimmed (and (stringp text) (string-trim-right text))))
    (when (and trimmed (not (string-empty-p trimmed)))
      (codex-ide-renderer-insert-approval-label "Proposed changes:")
      (insert "\n\n")
      (dolist (line (split-string trimmed "\n"))
        (insert (propertize (concat line "\n")
                            'face
                            (funcall face-fn line))))
      (insert "\n"))))

(cl-defun codex-ide-renderer-insert-item-result-header
    (overlay prefix-text toggle-fn open-fn
             &key keymap overlay-property toggle-help-echo
             toggle-button-help open-button-label open-button-help
             open-button-keymap)
  "Insert an expandable item-result header for OVERLAY using PREFIX-TEXT.
TOGGLE-FN and OPEN-FN receive OVERLAY when invoked."
  (let ((prefix-start (point)))
    (insert prefix-text)
    (add-text-properties
     prefix-start
     (point)
     (list 'face 'codex-ide-item-detail-face
           'keymap keymap
           'help-echo (or toggle-help-echo "RET toggles this section")
           overlay-property overlay))
    (codex-ide-renderer-insert-action-button
     (if (overlay-get overlay :folded) "expand" "fold")
     (lambda ()
       (funcall toggle-fn overlay))
     (or toggle-button-help "Toggle this section")
     keymap
     (list overlay-property overlay))
    (when open-button-label
      (insert " ")
      (codex-ide-renderer-insert-action-button
       open-button-label
       (lambda ()
         (funcall open-fn overlay))
       open-button-help
       open-button-keymap
       (list overlay-property overlay)))
    (insert "\n")))

(cl-defun codex-ide-renderer-insert-command-output-header
    (overlay prefix-text toggle-fn open-fn
             &key keymap overlay-property)
  "Insert a command-output header for OVERLAY using PREFIX-TEXT.
TOGGLE-FN and OPEN-FN receive OVERLAY when invoked."
  (codex-ide-renderer-insert-item-result-header
   overlay prefix-text toggle-fn open-fn
   :keymap keymap
   :overlay-property overlay-property
   :toggle-help-echo "RET toggles command output"
   :toggle-button-help "Toggle command output"
   :open-button-label (and (overlay-get overlay :truncated) "full output")
   :open-button-help "Open full command output in a separate buffer"))

(cl-defun codex-ide-renderer-insert-read-only
    (text &optional face properties)
  "Insert TEXT at point as frozen transcript text.
When FACE is non-nil, apply it to the inserted text.  PROPERTIES is appended
to the inserted region.  Return (START . END)."
  (let ((start (point)))
    (insert text)
    (unless (or face
                (plist-member properties 'face)
                (text-property-not-all 0 (length text) 'face nil text))
      (remove-text-properties start (point) '(face nil)))
    (when (or face properties)
      (add-text-properties
       start
       (point)
       (append (when face (list 'face face))
               properties)))
    (codex-ide-renderer-freeze-region start (point))
    (cons start (point))))

(defun codex-ide-renderer-insert-read-only-newlines (count)
  "Insert COUNT newline characters at point as frozen transcript text.
Return (START . END)."
  (codex-ide-renderer-insert-read-only (make-string count ?\n)))

(cl-defun codex-ide-renderer-append-to-buffer
    (text &key insertion-point face properties restore-point
          preserve-point move-point-to-end after-insert)
  "Insert frozen transcript TEXT into the current buffer.
When INSERTION-POINT is non-nil, insert there; otherwise insert at point.
When FACE is non-nil, apply it to the inserted text.  PROPERTIES is appended
to the inserted region.

When RESTORE-POINT is a marker, restore point to it and clear it after
insertion.  When PRESERVE-POINT is non-nil and RESTORE-POINT is nil, restore
point to its original location after insertion.  When MOVE-POINT-TO-END is
non-nil and neither restoration mode is used, move point to `point-max'.

When AFTER-INSERT is non-nil, call it with three arguments: START, END, and
the resolved insertion position.

Return (START . END)."
  (codex-ide-renderer--without-undo-recording
   (let* ((inhibit-read-only t)
          (resolved-insertion-point (or insertion-point (point)))
          (original-point (and preserve-point
                               (not (markerp restore-point))
                               (copy-marker (point) t)))
          range)
     (goto-char resolved-insertion-point)
     (setq range
           (codex-ide-renderer-insert-read-only text face properties))
     (when after-insert
       (funcall after-insert
                (car range)
                (cdr range)
                resolved-insertion-point))
     (cond
      ((markerp restore-point)
       (when (marker-buffer restore-point)
         (goto-char restore-point))
       (set-marker restore-point nil))
      (original-point
       (goto-char original-point)
       (set-marker original-point nil))
      (move-point-to-end
       (goto-char (point-max))))
     range)))

(defun codex-ide-renderer-insert-output-spacing ()
  "Insert the transcript spacing needed before a new output block.
Return (START . END)."
  (let ((start (point)))
    (cond
     ((= (point) (point-min)))
     ((and (eq (char-before (point)) ?\n)
           (save-excursion
             (forward-char -1)
             (or (bobp)
                 (eq (char-before (point)) ?\n)))))
     ((eq (char-before (point)) ?\n)
      (insert "\n"))
     (t
      (insert "\n\n")))
    (codex-ide-renderer-freeze-region start (point))
    (cons start (point))))

(defun codex-ide-renderer-insert-status-block (heading details)
  "Insert a status block with HEADING and DETAILS.
HEADING is rendered with `codex-ide-item-summary-face'.  DETAILS are rendered
as transcript detail rows with `codex-ide-item-detail-face'.  Return

(START . END)."
  (let ((start (point)))
    (codex-ide-renderer-insert-read-only
     heading
     'codex-ide-item-summary-face)
    (dolist (detail details)
      (codex-ide-renderer-insert-read-only
       (format "\n  └ %s" detail)
       'codex-ide-item-detail-face))
    (codex-ide-renderer-insert-read-only "\n\n")
    (cons start (point))))

(defun codex-ide-renderer-insert-metadata-line (text &optional face)
  "Insert a muted transcript metadata line with TEXT.
FACE defaults to `codex-ide-item-detail-face'.  Return (START . END)."
  (let ((start (point)))
    (codex-ide-renderer-insert-read-only
     text
     (or face 'codex-ide-item-detail-face))
    (codex-ide-renderer-insert-read-only "\n\n")
    (cons start (point))))

(defun codex-ide-renderer-insert-output-separator (&optional properties)
  "Insert the standard transcript separator at point.
PROPERTIES is appended to the inserted region.  Return (START . END)."
  (codex-ide-renderer-insert-read-only
   (codex-ide-renderer-output-separator-string)
   'codex-ide-output-separator-face
   properties))

(defun codex-ide-renderer-insert-restored-transcript-separator (&optional properties)
  "Insert the restored-transcript separator at point.
PROPERTIES is appended to the inserted region.  Return (START . END)."
  (codex-ide-renderer-insert-read-only
   (codex-ide-renderer-restored-transcript-separator-string)
   'codex-ide-output-separator-face
   properties))

(defun codex-ide-renderer-insert-pending-indicator (text)
  "Insert pending-indicator TEXT at point and return (START . END INSERTED-TEXT)."
  (let* ((inserted-text
          (concat (if (or (= (point) (point-min)) (bolp))
                      ""
                    "\n")
                  text))
         (range (codex-ide-renderer-insert-read-only inserted-text 'shadow)))
    (list (car range) (cdr range) inserted-text)))

(defun codex-ide-renderer-delete-matching-text (start text)
  "Delete TEXT at START when it matches exactly.
Return non-nil when deletion occurred."
  (when (and start
             (<= start (point-max)))
    (save-excursion
      (goto-char start)
      (when (looking-at (regexp-quote text))
        (delete-region start (match-end 0))
        t))))

(cl-defun codex-ide-renderer-replace-region
    (start end text &optional face properties)
  "Replace the region from START to END with TEXT.
When FACE is non-nil, apply it to the inserted text.  PROPERTIES is appended
to the inserted region.  Return (START . END)."
  (delete-region start end)
  (goto-char start)
  (let ((insert-start (point)))
    (insert text)
    (when (or face properties)
      (add-text-properties
       insert-start
       (point)
       (append (when face (list 'face face))
               properties)))
    (cons insert-start (point))))

(defun codex-ide-renderer-replace-marker-region (start-marker end-marker text)
  "Replace text between START-MARKER and END-MARKER with TEXT.
Return (START . END) for the inserted text."
  (let ((range (codex-ide-renderer-replace-region
                (marker-position start-marker)
                (marker-position end-marker)
                text)))
    (set-marker end-marker (cdr range))
    range))

(defun codex-ide-renderer-clear-result-rail-overlays (overlay)
  "Delete fringe rail overlays previously attached to OVERLAY."
  (when (overlayp overlay)
    (mapc #'delete-overlay (overlay-get overlay :result-rail-overlays))
    (overlay-put overlay :result-rail-overlays nil)))

(defun codex-ide-renderer--result-rail-string ()
  "Return a fringe rail display string."
  (propertize " "
              'display
              '(left-fringe codex-ide-result-rail codex-ide-result-rail-face)))

(defun codex-ide-renderer-add-result-rail-overlays
    (start end &optional parent-overlay)
  "Add fringe rail overlays from START to END.
When PARENT-OVERLAY is non-nil, remember the rail overlays on it so callers can
clear them before replacing or folding the body."
  (when (< start end)
    (let ((rail-overlays nil))
      (save-excursion
        (goto-char start)
        (while (< (point) end)
          (let ((rail (make-overlay (point)
                                    (min (1+ (point)) end)
                                    nil t t)))
            (overlay-put rail
                         'before-string
                         (codex-ide-renderer--result-rail-string))
            (overlay-put rail 'evaporate t)
            (push rail rail-overlays))
          (forward-line 1)))
      (setq rail-overlays (nreverse rail-overlays))
      (when (overlayp parent-overlay)
        (overlay-put parent-overlay
                     :result-rail-overlays
                     (append (overlay-get parent-overlay :result-rail-overlays)
                             rail-overlays)))
      rail-overlays)))

(cl-defun codex-ide-renderer-insert-item-result-body
    (display-text &key keymap overlay overlay-property properties face help-echo)
  "Insert DISPLAY-TEXT as a frozen expandable body.
KEYMAP is applied to the body text.  OVERLAY is attached via OVERLAY-PROPERTY.
PROPERTIES is appended to the inserted region.  Return (START . END)."
  (let ((range
         (codex-ide-renderer-insert-read-only
          display-text
          (or face 'codex-ide-command-output-face)
          (append
           (list 'keymap keymap
                 'help-echo (or help-echo "RET toggles this section")
                 overlay-property overlay)
           properties))))
    (codex-ide-renderer-add-result-rail-overlays
     (car range) (cdr range) overlay)
    range))

(cl-defun codex-ide-renderer-insert-command-output-body
    (display-text &key keymap overlay overlay-property properties)
  "Insert DISPLAY-TEXT as a frozen command-output body.
KEYMAP is applied to the body text.  OVERLAY is attached via OVERLAY-PROPERTY.
PROPERTIES is appended to the inserted region.  Return (START . END)."
  (codex-ide-renderer-insert-item-result-body
   display-text
   :keymap keymap
   :overlay overlay
   :overlay-property overlay-property
   :properties properties
   :face 'codex-ide-command-output-face
   :help-echo "RET toggles command output"))

(defun codex-ide-renderer-insert-shell-command-detail (command &optional properties)
  "Insert COMMAND as an indented shell-highlighted detail line.
PROPERTIES is appended to the inserted region.  Return (START . END)."
  (let ((start (point))
        command-start
        command-end)
    (insert "  $ ")
    (remove-text-properties start (point) '(face nil))
    (setq command-start (point))
    (insert command)
    (setq command-end (point))
    (insert "\n")
    (add-text-properties
     start
     (point)
     (append (list 'face 'codex-ide-item-detail-face)
             properties))
    (let ((inhibit-message t)
          (message-log-max nil))
      (codex-ide-renderer-code-fontify-region
       command-start command-end "sh"))
    (codex-ide-renderer-freeze-region start (point))
    (cons start (point))))

(defun codex-ide-renderer-insert-restored-user-message (text)
  "Insert restored user TEXT at point and return (START . END)."
  (codex-ide-renderer-insert-output-spacing)
  (let ((display-start (point))
        prompt-start)
    (codex-ide-renderer-insert-user-prompt-top-padding)
    (setq prompt-start (point))
    (codex-ide-renderer-insert-prompt-prefix)
    (insert text)
    (codex-ide-renderer-style-user-prompt-region prompt-start (point))
    (codex-ide-renderer-freeze-region display-start (point))
    (codex-ide-renderer-insert-user-prompt-bottom-padding)
    (codex-ide-renderer-freeze-region display-start (point))
    (cons prompt-start (point))))

(defun codex-ide-renderer-insert-interactive-request-shell (title render-body)
  "Insert a standard interactive-request shell with TITLE.
RENDER-BODY is called to insert request-specific body content.
Return (START STATUS END RENDER-STATE)."
  (let ((start (point))
        render-state
        status
        end)
    (codex-ide-renderer-insert-output-spacing)
    (codex-ide-renderer-insert-output-separator)
    (codex-ide-renderer-insert-read-only "\n")
    (codex-ide-renderer-insert-read-only title 'codex-ide-approval-header-face)
    (codex-ide-renderer-insert-read-only "\n\n")
    (setq render-state (funcall render-body))
    (setq status (point))
    (setq end (point))
    (list start status end render-state)))

(defun codex-ide-renderer-insert-approval-resolution (label)
  "Insert a resolved approval LABEL line and return (START . END)."
  (let ((start (point)))
    (insert (propertize "Selected: "
                        'face
                        'codex-ide-approval-label-face))
    (insert label)
    (insert "\n")
    (cons start (point))))

(defun codex-ide-renderer-insert-approval-detail (detail &optional diff-face-fn)
  "Insert one formatted approval DETAIL at point.
When DETAIL is a diff block, use DIFF-FACE-FN to choose faces."
  (pcase (plist-get detail :kind)
    ('command
     (codex-ide-renderer-insert-approval-label "Run the following command?")
     (insert "\n\n    ")
     (insert (propertize (or (plist-get detail :text) "")
                         'face
                         'codex-ide-item-summary-face))
     (insert "\n\n"))
    ('diff
     (codex-ide-renderer-insert-approval-diff
      (plist-get detail :text)
      (or diff-face-fn #'ignore)))
    (_
     (when-let* ((label (plist-get detail :label)))
       (codex-ide-renderer-insert-approval-label (format "%s: " label)))
     (insert (or (plist-get detail :text) ""))
     (insert "\n"))))

(defun codex-ide-renderer-insert-elicitation-text-field (default writable-ranges)
  "Insert a writable elicitation text field with DEFAULT.
Extend WRITABLE-RANGES and return (START END UPDATED-RANGES)."
  (let ((start nil)
        (end nil))
    (insert "    ")
    (setq start (copy-marker (point)))
    (when default
      (insert (format "%s" default)))
    (insert "\n")
    (setq end (copy-marker (point)))
    (push (cons start end) writable-ranges)
    (list start end writable-ranges)))

(defun codex-ide-renderer-insert-elicitation-choice-field
    (initial choices set-choice-fn button-keymap)
  "Insert an elicitation choice field at point.
INITIAL is the current display label.  CHOICES is an alist of label/value pairs.
SET-CHOICE-FN is called with LABEL and VALUE when a choice is selected.
BUTTON-KEYMAP is passed to the rendered action buttons.

Return (DISPLAY-START DISPLAY-END)."
  (let (display-start display-end)
    (insert "    Selected: ")
    (setq display-start (copy-marker (point)))
    (insert initial)
    (setq display-end (copy-marker (point) t))
    (insert "\n")
    (dolist (choice choices)
      (let ((label (car choice))
            (value (cdr choice)))
        (codex-ide-renderer-insert-action-button
         label
         (lambda ()
           (funcall set-choice-fn label value))
         nil
         button-keymap)
        (insert " ")))
    (insert "\n")
    (list display-start display-end)))

(defun codex-ide-renderer-insert-elicitation-field
    (prompt type initial choices writable-ranges set-choice-fn button-keymap)
  "Insert one elicitation field at point and return its view state.
PROMPT is the user-facing label.  TYPE is either `choice' or `text'.  INITIAL
is the initial display value or default field content.  CHOICES is used for
choice fields.  WRITABLE-RANGES is extended for text fields.  SET-CHOICE-FN
and BUTTON-KEYMAP are used for choice buttons.

Return a plist containing inserted markers and updated writable ranges."
  (codex-ide-renderer-insert-approval-label (concat prompt ":"))
  (insert "\n")
  (let ((result
         (pcase type
           ('choice
            (pcase-let ((`(,display-start ,display-end)
                         (codex-ide-renderer-insert-elicitation-choice-field
                          initial choices set-choice-fn button-keymap)))
              (list :display-start-marker display-start
                    :display-end-marker display-end
                    :writable-ranges writable-ranges)))
           (_
            (pcase-let ((`(,start ,end ,new-ranges)
                         (codex-ide-renderer-insert-elicitation-text-field
                          initial writable-ranges)))
              (list :start-marker start
                    :end-marker end
                    :writable-ranges new-ranges))))))
    (insert "\n")
    result))

(provide 'codex-ide-renderer)

;;; codex-ide-renderer.el ends here
