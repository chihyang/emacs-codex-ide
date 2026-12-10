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
;; `codex-ide-renderer-math-images-mode', a global minor mode, is on by
;; default.  It draws only when `latex-to-svg-backend' is installed and a
;; frame can show SVG images; otherwise formulas stay as LaTeX.  Turning
;; the mode off shows every formula's LaTeX again.  Drawn formulas follow
;; theme changes (through the renderer's theme refresh), font changes,
;; text scaling, and frames created later.  A formula LaTeX rejects keeps
;; its source, and hovering over it shows why.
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
(require 'codex-ide-renderer-math)

(declare-function latex-to-svg-backend "ext:latex-to-svg-backend")

(defvar codex-ide-renderer-math-images-mode)

(defcustom codex-ide-renderer-math-images-display-scale 1.1
  "Size of display math images relative to inline math."
  :type 'number
  :group 'codex-ide)

;; Where and how formulas are drawn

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
       (require 'latex-to-svg-backend nil t)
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
LaTeX.  Turning the mode off shows every formula's LaTeX again."
  :global t
  :init-value t
  :group 'codex-ide
  (codex-ide-renderer-math-images-refresh))

(provide 'codex-ide-renderer-math-images)

;;; codex-ide-renderer-math-images.el ends here
