;;; codex-ide-section.el --- Local collapsible sections for codex-ide -*- lexical-binding: t; -*-

;;; Commentary:

;; Foldable sections, as in Magit, for the session log and detail pages.

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'subr-x)
(require 'codex-ide-help)
(require 'codex-ide-utils)

(cl-defstruct (codex-ide-section
               (:constructor codex-ide-section--create))
  type
  value
  keymap
  interactive-heading
  parent
  children
  heading-start
  heading-end
  body-start
  end
  hidden
  overlay
  indicator-overlay
  ellipsis
  ellipsis-overlay)

(defvar-local codex-ide-section--root-sections nil
  "Top-level sections in the current buffer.")

(defvar-local codex-ide-section--section-stack nil
  "Stack of sections being rendered in the current buffer.")

(defvar-local codex-ide-section--highlight-overlay nil
  "Overlay used to highlight the current line within the active section.")

(defvar-local codex-ide-section--highlighted-section nil
  "Section containing the current line highlight.")

(defface codex-ide-section-highlight
  '((t :inherit highlight :extend t))
  "Face used to highlight the current section heading."
  :group 'codex-ide)

(define-fringe-bitmap 'codex-ide-section-fringe-bitmap-closed
  [#b01100000
   #b00110000
   #b00011000
   #b00001100
   #b00011000
   #b00110000
   #b01100000
   #b00000000])

(define-fringe-bitmap 'codex-ide-section-fringe-bitmap-open
  [#b00000000
   #b10000010
   #b11000110
   #b01101100
   #b00111000
   #b00010000
   #b00000000
   #b00000000])

(defvar codex-ide-section-heading-map
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "<double-mouse-1>") #'codex-ide-section-mouse-toggle-section)
    (define-key map (kbd "<double-mouse-2>") #'codex-ide-section-mouse-toggle-section)
    map)
  "Keymap active on all Codex section headings.")

(defvar codex-ide-section-mode-map
  (let ((map (make-sparse-keymap)))
    (set-keymap-parent map special-mode-map)
    map)
  "Parent keymap for modes derived from `codex-ide-section-mode'.")

(define-key codex-ide-section-mode-map (kbd "<left-fringe> <mouse-1>") #'codex-ide-section-mouse-toggle-section)
(define-key codex-ide-section-mode-map (kbd "<left-fringe> <mouse-2>") #'codex-ide-section-mouse-toggle-section)
(define-key codex-ide-section-mode-map (kbd "t") #'codex-ide-section-toggle-at-point)
(define-key codex-ide-section-mode-map (kbd "T") #'codex-ide-section-toggle-siblings-at-point)
;; Binding "(" for consistency with direds binding for toggling expanded directory detail.
(define-key codex-ide-section-mode-map (kbd "(") #'codex-ide-section-toggle-siblings-at-point)
(define-key codex-ide-section-mode-map (kbd "TAB") #'codex-ide-section-toggle-at-point)
;; Modes with something to visit bind RET themselves.
(define-key codex-ide-section-mode-map (kbd "RET") #'codex-ide-section-visit-or-toggle)
;; S-TAB folds the whole buffer, as in Magit, Org, and outline-mode.
(define-key codex-ide-section-mode-map (kbd "<backtab>") #'codex-ide-section-toggle-all)
(define-key codex-ide-section-mode-map (kbd "<S-tab>") #'codex-ide-section-toggle-all)
(define-key codex-ide-section-mode-map (kbd "^") #'codex-ide-section-up)
(define-key codex-ide-section-mode-map (kbd "p") #'codex-ide-section-backward)
(define-key codex-ide-section-mode-map (kbd "n") #'codex-ide-section-forward)
(define-key codex-ide-section-mode-map (kbd "M-p") #'codex-ide-section-backward-sibling)
(define-key codex-ide-section-mode-map (kbd "M-n") #'codex-ide-section-forward-sibling)

(define-derived-mode codex-ide-section-mode special-mode "Codex-Sections"
  "Parent major mode for buffers with Codex expandable sections."
  (setq-local truncate-lines t)
  (setq-local buffer-invisibility-spec '(t))
  (setq-local line-move-visual t)
  (make-local-variable 'text-property-default-nonsticky)
  (push (cons 'keymap t) text-property-default-nonsticky)
  (add-hook 'post-command-hook #'codex-ide-section-post-command-hook nil t)
  (codex-ide-disable-line-numbers))

(defun codex-ide-section-reset ()
  "Clear section state in the current buffer."
  (remove-overlays (point-min) (point-max) 'codex-ide-section-hidden t)
  (remove-overlays (point-min) (point-max) 'codex-ide-section-indicator t)
  (when-let* ((overlay codex-ide-section--highlight-overlay))
    (delete-overlay overlay))
  (setq codex-ide-section--root-sections nil
        codex-ide-section--section-stack nil
        codex-ide-section--highlight-overlay nil
        codex-ide-section--highlighted-section nil))

(defun codex-ide-section-at-point (&optional pos)
  "Return the section at POS or point."
  (setq pos (or pos (point)))
  (or (get-text-property pos 'codex-ide-section)
      (and (> pos (point-min))
           (get-text-property (1- pos) 'codex-ide-section))))

(defun codex-ide-section-heading-at-point (&optional pos)
  "Return the section whose heading contains POS or point."
  (setq pos (or pos (point)))
  (when-let* ((section (codex-ide-section-at-point pos)))
    (when (and (<= (codex-ide-section-heading-start section) pos)
               (< pos (codex-ide-section-heading-end section)))
      section)))

(defun codex-ide-section-containing-point (&optional pos)
  "Return the deepest section containing POS or point."
  (setq pos (or pos (point)))
  (cl-labels ((find-in (sections)
                (cl-find-if
                 #'identity
                 (mapcar
                  (lambda (section)
                    (when (and (<= (codex-ide-section-heading-start section) pos)
                               (< pos (codex-ide-section-end section)))
                      (or (find-in (codex-ide-section-children section))
                          section)))
                  sections))))
    (find-in codex-ide-section--root-sections)))

(defun codex-ide-section--current ()
  "Return the current section for navigation."
  (or (codex-ide-section-at-point)
      (codex-ide-section-containing-point)
      (user-error "No section at point")))

(defun codex-ide-section--visible-p (section)
  "Return non-nil when SECTION's heading is visible."
  (not (invisible-p (codex-ide-section-heading-start section))))

(defun codex-ide-section--all-sections ()
  "Return all sections in depth-first order."
  (let (sections)
    (cl-labels ((walk (section)
                  (push section sections)
                  (dolist (child (codex-ide-section-children section))
                    (walk child))))
      (dolist (section codex-ide-section--root-sections)
        (walk section)))
    (nreverse sections)))

(defun codex-ide-section-map (fn)
  "Call FN for every section in the current buffer."
  (cl-labels ((walk (section)
                (funcall fn section)
                (dolist (child (codex-ide-section-children section))
                  (walk child))))
    (dolist (section codex-ide-section--root-sections)
      (walk section))))

(defun codex-ide-section-path (section identity-fn)
  "Return SECTION's stable path from the root section list.
IDENTITY-FN is called with each section in the path and should return a value
that can be compared with `equal' across rerenders."
  (let (path)
    (while section
      (push (funcall identity-fn section) path)
      (setq section (codex-ide-section-parent section)))
    path))

(defun codex-ide-section-find-by-path (path identity-fn)
  "Return the section identified by PATH using IDENTITY-FN, or nil."
  (let ((sections codex-ide-section--root-sections)
        section)
    (while (and path
                (setq section
                      (cl-find-if
                       (lambda (candidate)
                         (equal (funcall identity-fn candidate)
                                (car path)))
                       sections)))
      (setq sections (codex-ide-section-children section)
            path (cdr path)))
    (and (null path) section)))

(defun codex-ide-section-capture-view-state (identity-fn)
  "Capture fold and point state for sections in the current buffer.
IDENTITY-FN is used to produce stable section path elements across rerenders."
  (let* ((display-window (get-buffer-window (current-buffer) 0))
         ;; `with-current-buffer' does not make this buffer's window selected,
         ;; so preserve the visible cursor location when available.
         (capture-point (if (window-live-p display-window)
                            (window-point display-window)
                          (point)))
         (section nil)
         (hidden nil))
    (codex-ide-section-map
     (lambda (candidate)
       (push (cons (codex-ide-section-path candidate identity-fn)
                   (codex-ide-section-hidden candidate))
             hidden)))
    (save-excursion
      (goto-char capture-point)
      (setq section (codex-ide-section-containing-point))
      `((hidden . ,hidden)
        (point-path . ,(and section
                            (codex-ide-section-path section identity-fn)))
        (point-offset . ,(and section
                              (- capture-point
                                 (codex-ide-section-heading-start section))))
        (point . ,capture-point)))))

(defun codex-ide-section-restore-view-state (state identity-fn)
  "Restore section view STATE after rerendering.
IDENTITY-FN must produce the same identities used when STATE was captured."
  (let ((target nil))
    (dolist (entry (alist-get 'hidden state))
      (when-let* ((section (codex-ide-section-find-by-path (car entry)
                                                           identity-fn)))
        (if (cdr entry)
            (codex-ide-section-hide section)
          (codex-ide-section-show section))))
    (setq target
          (if-let* ((path (alist-get 'point-path state))
                    (section (codex-ide-section-find-by-path path identity-fn)))
              (let ((offset (max 0 (or (alist-get 'point-offset state) 0))))
                (min (+ (codex-ide-section-heading-start section) offset)
                     (max (codex-ide-section-heading-start section)
                          (1- (codex-ide-section-end section)))))
            (min (or (alist-get 'point state) (point-min))
                 (point-max))))
    (goto-char target)
    (dolist (window (get-buffer-window-list (current-buffer) nil 0))
      (when (window-live-p window)
        (set-window-point window target)))))

(defun codex-ide-section-preserve-view-state (identity-fn render-fn)
  "Run RENDER-FN while preserving matching section view state.
IDENTITY-FN is used to match old and new sections across the rerender."
  (let ((state (codex-ide-section-capture-view-state identity-fn)))
    (prog1 (funcall render-fn)
      (codex-ide-section-restore-view-state state identity-fn))))

(defun codex-ide-section--move-to (section)
  "Move point to SECTION's heading start and return SECTION."
  (goto-char (codex-ide-section-heading-start section))
  section)

(defun codex-ide-section--siblings (section)
  "Return SECTION's siblings in display order."
  (if-let* ((parent (codex-ide-section-parent section)))
      (codex-ide-section-children parent)
    codex-ide-section--root-sections))

(defun codex-ide-section-up ()
  "Move point to the parent section heading."
  (interactive)
  (if-let* ((parent (codex-ide-section-parent (codex-ide-section--current))))
      (codex-ide-section--move-to parent)
    (user-error "No parent section")))

(defun codex-ide-section-forward ()
  "Move point to the next visible section heading."
  (interactive)
  (let* ((current (codex-ide-section--current))
         (sections (seq-filter #'codex-ide-section--visible-p
                               (codex-ide-section--all-sections)))
         (tail (memq current sections)))
    (if-let* ((next (cadr tail)))
        (codex-ide-section--move-to next)
      (user-error "No next section"))))

(defun codex-ide-section-backward ()
  "Move point to the previous visible section heading."
  (interactive)
  (let* ((current (codex-ide-section--current))
         (sections (seq-filter #'codex-ide-section--visible-p
                               (codex-ide-section--all-sections)))
         (tail (memq current sections))
         (previous (car (last (butlast sections (length tail))))))
    (if previous
        (codex-ide-section--move-to previous)
      (user-error "No previous section"))))

(defun codex-ide-section-forward-sibling ()
  "Move point to the next visible sibling section heading."
  (interactive)
  (let* ((current (codex-ide-section--current))
         (siblings (seq-filter #'codex-ide-section--visible-p
                               (codex-ide-section--siblings current)))
         (tail (memq current siblings)))
    (if-let* ((next (cadr tail)))
        (codex-ide-section--move-to next)
      (user-error "No next sibling section"))))

(defun codex-ide-section-backward-sibling ()
  "Move point to the previous visible sibling section heading."
  (interactive)
  (let* ((current (codex-ide-section--current))
         (siblings (seq-filter #'codex-ide-section--visible-p
                               (codex-ide-section--siblings current)))
         (tail (memq current siblings))
         (previous (car (last (butlast siblings (length tail))))))
    (if previous
        (codex-ide-section--move-to previous)
      (user-error "No previous sibling section"))))

(defun codex-ide-section--indicator-before-string (section)
  "Return the before-string used to indicate SECTION visibility.
As in Magit, a section with nothing to fold gets no indicator: it would
claim to be open while its folded siblings show they are closed.  In a
terminal it gets blanks instead, so its heading stays aligned."
  (cond
   ((and (codex-ide-section-end section)
         (not (codex-ide-section--foldable-p section)))
    (unless (display-graphic-p) "  "))
   ((display-graphic-p)
    (propertize
     " "
     'display `(left-fringe
                ,(if (codex-ide-section-hidden section)
                     'codex-ide-section-fringe-bitmap-closed
                   'codex-ide-section-fringe-bitmap-open)
                fringe)))
   (t
    (propertize
     (if (codex-ide-section-hidden section) "> " "v ")
     'face 'shadow))))

(defun codex-ide-section--set-heading-properties (section start end)
  "Tag SECTION heading text from START to END."
  (when (codex-ide-section-interactive-heading section)
    (let ((map (if-let* ((section-map (codex-ide-section-keymap section)))
                   (make-composed-keymap
                    (list section-map codex-ide-section-heading-map))
                 codex-ide-section-heading-map)))
      ;; Folding retags headings in read-only buffers, and tagging is not
      ;; an edit.
      (with-silent-modifications
        (add-text-properties
         start end
         `(codex-ide-section ,section
                             keymap ,map
                             rear-nonsticky (codex-ide-section
                                             keymap
                                             help-echo)
                             help-echo "t: toggle section"))))))

(defun codex-ide-section--update-ellipsis (section)
  "Show \"…\" after SECTION's heading while it is folded, if it asks for it."
  (if (and (codex-ide-section-ellipsis section)
           (codex-ide-section-hidden section))
      (unless (codex-ide-section-ellipsis-overlay section)
        ;; An empty overlay just before the heading's newline, so the "…"
        ;; ends the heading line.
        (let* ((eol (1- (codex-ide-section-heading-end section)))
               (overlay (make-overlay eol eol nil t nil)))
          (overlay-put overlay 'before-string
                       (propertize " …" 'face 'shadow))
          (setf (codex-ide-section-ellipsis-overlay section) overlay)))
    (when-let* ((overlay (codex-ide-section-ellipsis-overlay section)))
      (delete-overlay overlay)
      (setf (codex-ide-section-ellipsis-overlay section) nil))))

(defun codex-ide-section--update-indicator (section)
  "Refresh SECTION's visible indicator."
  (codex-ide-section--update-ellipsis section)
  (if (codex-ide-section-interactive-heading section)
      (let ((overlay (or (codex-ide-section-indicator-overlay section)
                         (make-overlay (codex-ide-section-heading-start section)
                                       (codex-ide-section-heading-end section)
                                       nil t t))))
        (overlay-put overlay 'evaporate t)
        (overlay-put overlay 'codex-ide-section-indicator t)
        (overlay-put overlay 'before-string
                     (codex-ide-section--indicator-before-string section))
        (setf (codex-ide-section-indicator-overlay section) overlay)
        (codex-ide-section--set-heading-properties
         section
         (codex-ide-section-heading-start section)
         (codex-ide-section-heading-end section)))
    (when-let* ((overlay (codex-ide-section-indicator-overlay section)))
      (delete-overlay overlay)
      (setf (codex-ide-section-indicator-overlay section) nil))))

(defun codex-ide-section--delete-highlight-overlay ()
  "Delete the current section highlight overlay."
  (when-let* ((overlay codex-ide-section--highlight-overlay))
    (delete-overlay overlay))
  (setq codex-ide-section--highlight-overlay nil))

(defun codex-ide-section--current-line-bounds ()
  "Return `(START . END)' covering the current line."
  (cons (line-beginning-position)
        (min (point-max) (1+ (line-end-position)))))

(defun codex-ide-section-update-highlight (&optional force)
  "Update the highlighted line in the current buffer.
When FORCE is non-nil, repaint even if the highlighted section and line did not change."
  (let* ((section (or (codex-ide-section-heading-at-point)
                      (codex-ide-section-containing-point)))
         (line-bounds (and section (codex-ide-section--current-line-bounds)))
         (line-start (car-safe line-bounds))
         (line-end (cdr-safe line-bounds))
         (overlay codex-ide-section--highlight-overlay))
    (when (or force
              (not (eq section codex-ide-section--highlighted-section))
              (and section
                   (or (not overlay)
                       (/= (overlay-start overlay) line-start)
                       (/= (overlay-end overlay) line-end))))
      (codex-ide-section--delete-highlight-overlay)
      (setq codex-ide-section--highlighted-section section)
      (when section
        (setq overlay (make-overlay line-start line-end nil t t))
        (overlay-put overlay 'evaporate t)
        (overlay-put overlay 'priority '(nil . 1))
        (overlay-put overlay 'face 'codex-ide-section-highlight)
        (setq codex-ide-section--highlight-overlay overlay)))))

(defun codex-ide-section-post-command-hook ()
  "Track point movement and highlight the current line."
  (codex-ide-section-update-highlight))

(defun codex-ide-section-show (section)
  "Show SECTION body."
  (when-let* ((overlay (codex-ide-section-overlay section)))
    (delete-overlay overlay)
    (setf (codex-ide-section-overlay section) nil))
  (setf (codex-ide-section-hidden section) nil)
  (codex-ide-section--update-indicator section)
  section)

(defun codex-ide-section-hide (section)
  "Hide SECTION body."
  (unless (codex-ide-section-overlay section)
    (let* ((body-start (codex-ide-section-body-start section))
           (overlay (make-overlay body-start
                                  (codex-ide-section-end section)
                                  nil nil nil)))
      (overlay-put overlay 'invisible t)
      (overlay-put overlay 'cursor-intangible t)
      (overlay-put overlay 'isearch-open-invisible #'delete-overlay)
      (overlay-put overlay 'codex-ide-section-hidden t)
      (setf (codex-ide-section-overlay section) overlay)))
  (setf (codex-ide-section-hidden section) t)
  (codex-ide-section--update-indicator section)
  section)

(defun codex-ide-section-toggle (section)
  "Toggle SECTION visibility."
  (if (codex-ide-section-hidden section)
      (codex-ide-section-show section)
    (codex-ide-section-hide section)))

(defun codex-ide-section-toggle-at-point ()
  "Toggle the section at point."
  (interactive)
  (if-let* ((section (codex-ide-section-at-point)))
      (codex-ide-section-toggle section)
    (user-error "No section at point")))

(defun codex-ide-section-toggle-siblings-at-point ()
  "Toggle all sibling sections for the heading at point.
If every sibling is collapsed, expand them all.  Otherwise, collapse them all."
  (interactive)
  (let* ((section (codex-ide-section-heading-at-point))
         (siblings (if section
                       (codex-ide-section--siblings section)
                     codex-ide-section--root-sections))
         (action (if (seq-every-p #'codex-ide-section-hidden siblings)
                     #'codex-ide-section-show
                   #'codex-ide-section-hide)))
    (unless siblings
      (user-error "No section at point"))
    (mapc action siblings)))

(defun codex-ide-section-toggle-heading-at-point ()
  "Fold or unfold the section whose heading point is on.
Return the section, or nil when point is not on a heading."
  (when-let* ((section (codex-ide-section-heading-at-point)))
    (codex-ide-section-toggle section)))

(defun codex-ide-section-visit-or-toggle ()
  "Follow the button at point, or fold the section whose heading point is on.
This is what \\`RET' does on an ibuffer filter group heading.  In Magit,
\\`RET' only visits, and only \\`TAB' folds."
  (interactive)
  (cond
   ((button-at (point)) (push-button))
   ((codex-ide-section-toggle-heading-at-point))
   (t (user-error "Nothing to visit here"))))

(defun codex-ide-section--foldable-p (section)
  "Return non-nil when SECTION has a body to fold."
  (< (codex-ide-section-body-start section) (codex-ide-section-end section)))

(defun codex-ide-section--top (section)
  "Return the top-level section that contains SECTION."
  (while (codex-ide-section-parent section)
    (setq section (codex-ide-section-parent section)))
  section)

(defun codex-ide-section-toggle-all ()
  "Collapse every top-level section, or expand them all when all are collapsed.
Works from any line.  When the line at point gets hidden, point moves to
the heading of its top-level section."
  (interactive)
  (let ((sections (or (seq-filter #'codex-ide-section--foldable-p
                                  codex-ide-section--root-sections)
                      (user-error "No sections to fold")))
        (current (when-let* ((section (codex-ide-section-at-point
                                       (line-beginning-position))))
                   (codex-ide-section--top section))))
    (mapc (if (seq-every-p #'codex-ide-section-hidden sections)
              #'codex-ide-section-show
            #'codex-ide-section-hide)
          sections)
    (when (and current (invisible-p (point)))
      (goto-char (codex-ide-section-heading-start current)))))

(defun codex-ide-section-mouse-toggle-section (event)
  "Toggle the section clicked in EVENT."
  (interactive "e")
  (let* ((pos (event-start event))
         (section (codex-ide-section-at-point (posn-point pos))))
    (when section
      (goto-char (codex-ide-section-heading-start section))
      (codex-ide-section-toggle section))))

(defun codex-ide-section-insert
    (type value title body-fn &optional hidden keymap properties)
  "Insert a section with TYPE, VALUE, TITLE, and BODY-FN.
BODY-FN is called with the new section object inserted as current parent.
When HIDDEN is non-nil, initially hide the section body.
When KEYMAP is non-nil, compose it with `codex-ide-section-heading-map'.
PROPERTIES is a plist of section options.  Supported keys:
`:interactive-heading' controls whether the heading is toggleable.
`:ellipsis', when non-nil, shows \"…\" after the heading while the section
is folded, as Magit's ellipsis indicator does, for a heading whose text
goes on in the body."
  (let ((inhibit-read-only t))
    (let* ((parent (car codex-ide-section--section-stack))
           (interactive-heading
            (if (plist-member properties :interactive-heading)
                (plist-get properties :interactive-heading)
              t))
           (section (codex-ide-section--create
                     :type type
                     :value value
                     :keymap keymap
                     :interactive-heading interactive-heading
                     :ellipsis (plist-get properties :ellipsis)
                     :parent parent
                     :children nil
                     :hidden nil))
           (heading-start (point))
           (heading-end nil))
      (if parent
          (setf (codex-ide-section-children parent)
                (append (codex-ide-section-children parent) (list section)))
        (setq codex-ide-section--root-sections
              (append codex-ide-section--root-sections (list section))))
      (insert title)
      (insert "\n")
      (setq heading-end (point))
      (setf (codex-ide-section-heading-start section) heading-start
            (codex-ide-section-heading-end section) heading-end
            (codex-ide-section-body-start section) (point))
      (codex-ide-section--update-indicator section)
      (let ((codex-ide-section--section-stack
             (cons section codex-ide-section--section-stack)))
        (funcall body-fn section))
      (setf (codex-ide-section-end section) (point))
      (if hidden
          (codex-ide-section-hide section)
        ;; Now that the body is known, drop the indicator if it is empty.
        (codex-ide-section--update-indicator section))
      section)))

;;; Detail pages

;; Pages that describe one thing, such as a session log entry or an agent,
;; are laid out like a Magit revision buffer: a heading over aligned
;; "Label: value" fields, then a foldable section for each part.

(defface codex-ide-section-heading
  '((t :inherit (bold font-lock-type-face)))
  "Face for the titles of sections, such as \"Output\", on detail pages."
  :group 'codex-ide)

(defface codex-ide-section-field-label
  '((t :inherit font-lock-keyword-face))
  "Face for field labels, such as \"Status:\", on detail pages."
  :group 'codex-ide)

(defun codex-ide-section-fields-text (fields &optional label-face)
  "Return FIELDS as aligned \"Label: value\" lines.
FIELDS is a list of (LABEL . VALUE), where VALUE is a string of one or more
lines, possibly with buttons and faces, or nil.  Fields without a value are
left out, and the later lines of a value are indented under its first.
LABEL-FACE, when non-nil, is the face of the labels."
  (let* ((fields (seq-filter (lambda (field)
                               (and (stringp (cdr field))
                                    (not (string-empty-p (cdr field)))))
                             fields))
         (width (+ 2 (apply #'max 0 (mapcar (lambda (field)
                                              (length (car field)))
                                            fields))))
         (indent (concat "\n" (make-string width ?\s))))
    (mapconcat (lambda (field)
                 (concat (let ((label (string-pad (concat (car field) ":") width)))
                           (if label-face
                               (propertize label 'face label-face)
                             label))
                         (string-replace "\n" indent (cdr field))))
               fields "\n")))

(defun codex-ide-section-title (title)
  "Return TITLE with its first letter upcased, keeping its text properties.
Section titles on detail pages all start with a capital, as in Magit:
\"Shell command\", \"Edited ~/src/a.el\", \"Output\"."
  (let ((title (copy-sequence title)))
    ;; Change the character in place: `upcase' on a substring would drop
    ;; its text properties.
    (unless (string-empty-p title)
      (aset title 0 (upcase (aref title 0))))
    title))

(defun codex-ide-section-insert-page-section (type title body-fn)
  "Insert a foldable detail page section of TYPE headed TITLE.
TITLE starts with a capital, as `codex-ide-section-title' makes it.
BODY-FN inserts the body; a blank line then separates it from the next
section."
  (codex-ide-section-insert
   type title (propertize (codex-ide-section-title title)
                          'face 'codex-ide-section-heading)
   (lambda (section)
     (funcall body-fn section)
     (insert "\n"))))

(defun codex-ide-section-insert-fields (title fields)
  "Insert FIELDS as a foldable section headed TITLE, unless all are empty.
FIELDS is as for `codex-ide-section-fields-text'."
  (let ((text (codex-ide-section-fields-text
               fields 'codex-ide-section-field-label)))
    (unless (string-empty-p text)
      (codex-ide-section-insert-page-section
       'fields title (lambda (_section) (insert text "\n"))))))

(defun codex-ide-section-insert-text (title text)
  "Insert TEXT as a foldable section headed TITLE, unless TEXT is empty."
  (when (and (stringp text) (not (string-empty-p (string-trim text))))
    (codex-ide-section-insert-page-section
     'content title
     (lambda (_section) (insert (string-trim-right text) "\n")))))

;;; Command menu

(define-key codex-ide-section-mode-map (kbd "?") #'codex-ide-help)

(codex-ide-help-define
 'codex-ide-section-mode
 '(("Sections"
    (codex-ide-section-forward "next section")
    (codex-ide-section-backward "previous section")
    (codex-ide-section-forward-sibling "next sibling")
    (codex-ide-section-backward-sibling "previous sibling")
    (codex-ide-section-up "parent section")
    (codex-ide-section-toggle-at-point "fold section")
    (codex-ide-section-toggle-siblings-at-point "fold siblings")
    (codex-ide-section-toggle-all "fold all")
    (codex-ide-section-visit-or-toggle "visit or fold"))))

(provide 'codex-ide-section)

;;; codex-ide-section.el ends here
