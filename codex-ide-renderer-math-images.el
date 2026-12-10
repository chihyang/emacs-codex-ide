;;; codex-ide-renderer-math-images.el --- Draw math formulas as images -*- lexical-binding: t; -*-

;; Copyright (C) 2026

;;; Commentary:

;; Draws the formulas `codex-ide-renderer-math' marks as images typeset by
;; LaTeX, through the optional `latex-to-svg-backend' package.  Compiles
;; run asynchronously and are cached on disk, so a formula shows as LaTeX
;; until its image is ready, and each formula compiles once.  Images take
;; the default face's foreground color and the size of the text around
;; them; inline formulas sit on the line's baseline.
;;
;; `codex-ide-renderer-math-images-mode', a global minor mode, is off by
;; default: drawing runs LaTeX on text Codex writes, and LaTeX can read
;; local files, so turning it on is the user's consent.  It draws only
;; when `latex-to-svg-backend' is installed and a frame can show SVG
;; images; otherwise formulas stay as LaTeX.  Turning
;; the mode off shows every formula's LaTeX again.  Drawn formulas follow
;; theme changes (through the renderer's theme refresh), font changes,
;; text scaling, and frames created later.  A formula LaTeX rejects keeps
;; its source, and hovering over it shows why.  When a reply has math that
;; a graphical frame could show, a message says once per session what to
;; install, or, with everything installed but the mode off, how to turn
;; it on (`codex-ide-renderer-math-images-hint').
;;
;; Drawing follows the math hook's contract: only `display' and
;; `help-echo' on a formula's text, which `codex-ide-renderer-math-clear'
;; removes.  The source text stays, and copying strips the images
;; (`codex-ide-renderer-math-source-string'), so a copied formula yanks as
;; its LaTeX, in Emacs and outside it.
;;
;; It depends only on `codex-ide-renderer-math' among codex-ide files.

;;; Code:

(require 'cl-lib)
(require 'color)
(require 'seq)
(require 'subr-x)
(require 'codex-ide-renderer-math)

(declare-function latex-to-svg-backend "ext:latex-to-svg-backend")
(defvar latex-to-svg-backend-version)

(defconst codex-ide-renderer-math-images-backend-minimum "0.16.1"
  "The oldest `latex-to-svg-backend' release drawing works with.
Drawing needs `:x-height' (0.14.0) and a one-argument callback (0.15.0),
but releases before 0.16.1 lack `latex-to-svg-backend-version', the
backend's documented way to check what it has.  Releases without it are
treated as missing.")

(defun codex-ide-renderer-math-images--backend-p ()
  "Return non-nil when a recent enough `latex-to-svg-backend' loads."
  (and (require 'latex-to-svg-backend nil t)
       (boundp 'latex-to-svg-backend-version)
       (stringp latex-to-svg-backend-version)
       (version<= codex-ide-renderer-math-images-backend-minimum
                  latex-to-svg-backend-version)))

(defvar codex-ide-renderer-math-images-mode)

(defcustom codex-ide-renderer-math-images-display-scale 1.1
  "Size of display math images relative to inline math."
  :type 'number
  :group 'codex-ide)

;; Where and how formulas are drawn

(defcustom codex-ide-renderer-math-images-hint t
  "Whether to say once how to get formulas drawn, when they are not.
When a reply contains math that is not drawn although a graphical frame
could show it, a message names what to install (the
`latex-to-svg-backend' package, `latex', or `dvisvgm') or, when all is
installed, how to turn on `codex-ide-renderer-math-images-mode'.  It
appears once per Emacs session; nil turns it off."
  :type 'boolean
  :group 'codex-ide)

(defvar codex-ide-renderer-math-images--hinted nil
  "Non-nil once the hint about missing tools has been shown.")

(defun codex-ide-renderer-math-images--missing ()
  "Return what must be installed to draw formulas, as strings.
Nil when nothing is missing, or when the backend will name a missing
program itself because it is installed."
  (unless (codex-ide-renderer-math-images--backend-p)
    (cons (if (require 'latex-to-svg-backend nil t)
              (format "latex-to-svg-backend %s or newer (MELPA)"
                      codex-ide-renderer-math-images-backend-minimum)
            "the latex-to-svg-backend package (MELPA)")
          (seq-remove #'executable-find '("latex" "dvisvgm")))))

(defun codex-ide-renderer-math-images--hint-text (frame)
  "Return the hint for formulas not drawn on FRAME, or nil for none.
Name what to install; with everything installed and the mode off, say
how to turn it on.  Nil when nothing would help, or when the mode is on
and the backend will name a missing program itself."
  (let ((missing (codex-ide-renderer-math-images--missing))
        (off (not codex-ide-renderer-math-images-mode)))
    (cond
     (missing
      (format "Codex replies contain math; to see it typeset, install %s%s"
              (string-join missing ", ")
              (if off
                  ", then turn on `codex-ide-renderer-math-images-mode'"
                "")))
     ((and off (codex-ide-renderer-math-images-available-p frame))
      "Codex replies contain math, which can be typeset by running LaTeX \
on it; `M-x codex-ide-renderer-math-images-mode' turns that on"))))

(defun codex-ide-renderer-math-images--maybe-hint (frame)
  "Say once how to get formulas drawn, if FRAME could show them."
  (when (and codex-ide-renderer-math-images-hint
             (not codex-ide-renderer-math-images--hinted)
             frame
             (image-type-available-p 'svg)
             (version<= "29.1" emacs-version))
    (when-let* ((text (codex-ide-renderer-math-images--hint-text frame)))
      (setq codex-ide-renderer-math-images--hinted t)
      (message "%s.  See \"Math formulas\" in codex-ide's README; \
`codex-ide-renderer-math-images-hint' silences this"
               text))))

(defun codex-ide-renderer-math-images--frame (&optional buffer)
  "Return the frame on which BUFFER's formulas are measured, or nil.
Prefer a frame with a window showing BUFFER that can display images,
then any frame that can.  Nil means no frame can show images."
  (let ((window (seq-find (lambda (window)
                            (display-images-p (window-frame window)))
                          (get-buffer-window-list
                           (or buffer (current-buffer)) nil t))))
    (if window
        (window-frame window)
      (seq-find #'display-images-p (frame-list)))))

(defun codex-ide-renderer-math-images-available-p (frame)
  "Return non-nil when formulas can be drawn as images on FRAME."
  (and frame
       (image-type-available-p 'svg)
       (codex-ide-renderer-math-images--backend-p)
       t))

(defun codex-ide-renderer-math-images--color (frame)
  "Return FRAME's default foreground as a #rrggbb string, black if unknown."
  (let ((rgb (or (color-name-to-rgb
                  (or (face-foreground 'default frame t) "")
                  frame)
                 '(0.0 0.0 0.0))))
    (apply #'color-rgb-to-hex (append rgb '(2)))))

(defun codex-ide-renderer-math-images--x-height (pos frame)
  "Return the x-height in pixels of the text at POS as FRAME shows it.
Use the font at POS when a window on FRAME shows the buffer, so text
scaling counts, and FRAME's default font otherwise."
  (let* ((window (and frame (get-buffer-window (current-buffer) frame)))
         (font (or (and window (ignore-errors (font-at pos window)))
                   (and (frame-live-p frame)
                        (with-selected-frame frame
                          (car (internal-char-font nil ?x))))))
         (glyphs (and font (ignore-errors (font-get-glyphs font 0 1 "x"))))
         (glyph (and glyphs (aref glyphs 0))))
    (if glyph
        (aref glyph 7)
      (round (* 0.45 (frame-char-height frame))))))

(defun codex-ide-renderer-math-images--latex (info)
  "Return the LaTeX the backend typesets for formula INFO."
  (let ((body (plist-get info :latex)))
    (if (plist-get info :display)
        (format "\\[%s\\]" body)
      (format "\\(%s\\)" body))))

(defun codex-ide-renderer-math-images--request (info color x-height callback)
  "Request the image for formula INFO in COLOR at X-HEIGHT.
Return it when it is ready; otherwise return nil and call CALLBACK
with the backend's outcome once the compile ends."
  (latex-to-svg-backend
   (codex-ide-renderer-math-images--latex info)
   :color color
   :x-height x-height
   :rescale-by (if (plist-get info :display)
                   codex-ide-renderer-math-images-display-scale
                 1.0)
   :quiet t
   :callback callback))

(defvar-local codex-ide-renderer-math-images--generation 0
  "Drawing generation of the current buffer.
Each refresh starts a new one; an image or failure arriving for an older
generation is stale and dropped, so a slow compile cannot undo a newer
color or size.")

(defun codex-ide-renderer-math-images--still-there-p (start info)
  "Return non-nil when formula INFO still starts at START."
  (and start (eq (get-text-property start 'codex-ide-markdown-math) info)))

(defun codex-ide-renderer-math-images--copy-as-source ()
  "Make text copied from the current buffer carry formulas as LaTeX.
Without this, yanking a copied formula into another buffer would show
its image again."
  (add-function :filter-return (local 'filter-buffer-substring-function)
                #'codex-ide-renderer-math-source-string))

(defun codex-ide-renderer-math-images--help-echo (text)
  "Return TEXT as a `help-echo' string that shows literally.
Tooltips pass `help-echo' through `substitute-command-keys', which reads
LaTeX's \\=\\[ as a key binding and turns quotes curly, so each \\=\\,
\\=` and \\=' is quoted with \\==."
  (replace-regexp-in-string "[\\`']"
                            (lambda (char) (concat "\\=" char))
                            text t t))

(defun codex-ide-renderer-math-images--place (start end info image)
  "Show IMAGE over formula INFO from START to END, if it is still there."
  (when (and image
             codex-ide-renderer-math-images-mode
             (codex-ide-renderer-math-images--still-there-p start info))
    (codex-ide-renderer-math-images--copy-as-source)
    (with-silent-modifications
      (let ((inhibit-read-only t))
        (add-text-properties
         start end
         (list 'display image
               'help-echo (codex-ide-renderer-math-images--help-echo
                           (buffer-substring-no-properties start end))))))))

(defun codex-ide-renderer-math-images--note-failure (start end info outcome)
  "Explain on formula INFO, from START to END, why it was not drawn.
OUTCOME is the backend's failure plist.  The formula shows its LaTeX,
even if an earlier drawing of it succeeded."
  (when (codex-ide-renderer-math-images--still-there-p start info)
    (with-silent-modifications
      (let ((inhibit-read-only t))
        (remove-text-properties start end '(display nil))
        (put-text-property
         start end 'help-echo
         (codex-ide-renderer-math-images--help-echo
          (format "Formula not drawn: %s"
                  (or (plist-get outcome :message) "LaTeX failed"))))))))

(defun codex-ide-renderer-math-images-draw (start end info)
  "Draw formula INFO, from START to END, as an image.
Runs from `codex-ide-renderer-math-functions'."
  (let ((frame (codex-ide-renderer-math-images--frame)))
    (unless (and codex-ide-renderer-math-images-mode
                 (codex-ide-renderer-math-images-available-p frame))
      (codex-ide-renderer-math-images--maybe-hint frame))
    (when (and codex-ide-renderer-math-images-mode
               (codex-ide-renderer-math-images-available-p frame))
      (let* ((buffer (current-buffer))
             (generation codex-ide-renderer-math-images--generation)
             (start-marker (copy-marker start))
             (end-marker (copy-marker end))
             (color (codex-ide-renderer-math-images--color frame))
             (x-height (codex-ide-renderer-math-images--x-height start frame))
             (release (lambda ()
                        (set-marker start-marker nil)
                        (set-marker end-marker nil)))
             (image
              (codex-ide-renderer-math-images--request
               info color x-height
               (lambda (outcome)
                 (when (and (buffer-live-p buffer)
                            (marker-buffer start-marker)
                            (= generation
                               (buffer-local-value
                                'codex-ide-renderer-math-images--generation
                                buffer)))
                   (with-current-buffer buffer
                     (let ((start (marker-position start-marker))
                           (end (marker-position end-marker)))
                       (if outcome
                           (codex-ide-renderer-math-images--note-failure
                            start end info outcome)
                         (codex-ide-renderer-math-images--place
                          start end info
                          (codex-ide-renderer-math-images--request
                           info color x-height nil))))))
                 (funcall release)))))
        (when image
          (codex-ide-renderer-math-images--place start end info image)
          (funcall release))))))

(add-hook 'codex-ide-renderer-math-functions
          #'codex-ide-renderer-math-images-draw)

;; Keeping drawn formulas current

(defun codex-ide-renderer-math-images--buffers ()
  "Return the live buffers holding marked math."
  (seq-filter (lambda (buffer)
                (with-current-buffer buffer
                  (text-property-not-all (point-min) (point-max)
                                         'codex-ide-markdown-math nil)))
              (buffer-list)))

(defun codex-ide-renderer-math-images-refresh (&optional buffers)
  "Redraw the formulas in BUFFERS, or in every buffer holding math.
With the mode on, each formula is drawn again with the current color and
size, which the backend serves from its cache without recompiling.  With
the mode off, each formula's LaTeX is shown again."
  (dolist (buffer (or buffers (codex-ide-renderer-math-images--buffers)))
    (when (buffer-live-p buffer)
      (with-current-buffer buffer
        (cl-incf codex-ide-renderer-math-images--generation)
        (dolist (formula (codex-ide-renderer-math-in-region
                          (point-min) (point-max)))
          (let ((start (plist-get formula :start))
                (end (plist-get formula :end)))
            (if codex-ide-renderer-math-images-mode
                (codex-ide-renderer-math-images-draw
                 start end (get-text-property start 'codex-ide-markdown-math))
              (with-silent-modifications
                (let ((inhibit-read-only t))
                  (remove-text-properties
                   start end '(display nil help-echo nil)))))))))))

(defvar codex-ide-renderer-math-images--refresh-timer nil
  "Timer coalescing refreshes requested in quick succession.")

(defun codex-ide-renderer-math-images--run-scheduled-refresh ()
  "Run a refresh scheduled by `codex-ide-renderer-math-images-schedule-refresh'."
  (setq codex-ide-renderer-math-images--refresh-timer nil)
  (codex-ide-renderer-math-images-refresh))

(defun codex-ide-renderer-math-images-schedule-refresh (&rest _)
  "Refresh every drawn formula soon, once however often this is called.
Runs after a font change and when a frame is created, so a graphical
frame opened later draws formulas no frame could show before."
  (when (and codex-ide-renderer-math-images-mode
             (not codex-ide-renderer-math-images--refresh-timer))
    (setq codex-ide-renderer-math-images--refresh-timer
          (run-at-time 0.1 nil
                       #'codex-ide-renderer-math-images--run-scheduled-refresh))))

(defun codex-ide-renderer-math-images--refresh-current-buffer ()
  "Redraw the current buffer's formulas, after its text was rescaled."
  (when (and codex-ide-renderer-math-images-mode
             (text-property-not-all (point-min) (point-max)
                                    'codex-ide-markdown-math nil))
    (codex-ide-renderer-math-images-refresh (list (current-buffer)))))

(add-hook 'after-setting-font-hook
          #'codex-ide-renderer-math-images-schedule-refresh)
(add-hook 'after-make-frame-functions
          #'codex-ide-renderer-math-images-schedule-refresh)
(add-hook 'text-scale-mode-hook
          #'codex-ide-renderer-math-images--refresh-current-buffer)

(define-minor-mode codex-ide-renderer-math-images-mode
  "Draw math formulas in Codex replies as typeset images.
Images come from LaTeX through the `latex-to-svg-backend' package; when
it is not installed, or no frame can show SVG images, formulas stay as
LaTeX.  Turning the mode off shows every formula's LaTeX again.

The mode is off by default.  It runs LaTeX on formulas Codex writes,
without asking each time, and LaTeX can read local files, which then
appear in the image; Codex's replies can be steered by files and pages
it reads.  Turn it on only if you accept that."
  :global t
  :init-value nil
  :group 'codex-ide
  (codex-ide-renderer-math-images-refresh))

(provide 'codex-ide-renderer-math-images)

;;; codex-ide-renderer-math-images.el ends here
