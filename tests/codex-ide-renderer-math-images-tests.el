;;; codex-ide-renderer-math-images-tests.el --- Tests for math images -*- lexical-binding: t; -*-

;;; Commentary:

;; Coverage for drawing math formulas as images.  `latex-to-svg-backend'
;; is stubbed: batch Emacs cannot show images, and tests must not run
;; LaTeX.

;;; Code:

(require 'cl-lib)
(require 'ert)
(require 'codex-ide-test-fixtures)
(require 'codex-ide)

(defvar latex-to-svg-backend-version)
(require 'codex-ide-renderer-math-images)

(defvar codex-ide-renderer-math-images-test--requests nil
  "Requests the stub backend received, as (LATEX . PLIST), newest first.")

(defvar codex-ide-renderer-math-images-test--ready nil
  "Non-nil when the stub backend has the requested images cached.")

(defun codex-ide-renderer-math-images-test--image (latex)
  "Return the stub image for LATEX."
  (list 'image :type 'svg :data latex))

(defmacro codex-ide-renderer-math-images-test--with-backend (&rest body)
  "Run BODY with drawing available and a stubbed backend."
  (declare (indent 0) (debug t))
  `(let ((codex-ide-renderer-math-images-test--requests nil)
         (codex-ide-renderer-math-images-test--ready t)
         (codex-ide-renderer-math-images-mode t))
     (cl-letf (((symbol-function 'codex-ide-renderer-math-images-available-p)
                (lambda (_frame) t))
               ((symbol-function 'codex-ide-renderer-math-images--x-height)
                (lambda (_pos _frame) 10))
               ((symbol-function 'latex-to-svg-backend)
                (lambda (latex &rest plist)
                  (push (cons latex plist)
                        codex-ide-renderer-math-images-test--requests)
                  (and codex-ide-renderer-math-images-test--ready
                       (codex-ide-renderer-math-images-test--image latex)))))
       ,@body)))

(defun codex-ide-renderer-math-images-test--displays ()
  "Return each formula's LaTeX paired with its `display' property."
  (mapcar (lambda (formula)
            (cons (plist-get formula :latex)
                  (get-text-property (plist-get formula :start) 'display)))
          (codex-ide-renderer-math-in-region (point-min) (point-max))))

(ert-deftest codex-ide-renderer-math-images-draws-cached-images-with-delimiters ()
  (codex-ide-renderer-math-images-test--with-backend
    (with-temp-buffer
      (insert "Inline $x^2$ and\n$$\ny\n$$\n")
      (codex-ide-renderer-markdown-render-region (point-min) (point-max) t)
      (should (equal (codex-ide-renderer-math-images-test--displays)
                     `(("x^2" . ,(codex-ide-renderer-math-images-test--image
                                  "\\(x^2\\)"))
                       ("\ny\n" . ,(codex-ide-renderer-math-images-test--image
                                    "\\[\ny\n\\]")))))
      (should (equal (buffer-string) "Inline $x^2$ and\n$$\ny\n$$\n"))
      (should (equal (get-text-property 8 'help-echo) "$x^2$"))
      (should (equal (plist-get (cdr (assoc "\\[\ny\n\\]"
                                            codex-ide-renderer-math-images-test--requests))
                                :rescale-by)
                     codex-ide-renderer-math-images-display-scale)))))

(ert-deftest codex-ide-renderer-math-images-places-image-when-compiled ()
  (codex-ide-renderer-math-images-test--with-backend
    (setq codex-ide-renderer-math-images-test--ready nil)
    (with-temp-buffer
      (insert "See $a$ here.\n")
      (codex-ide-renderer-markdown-render-region (point-min) (point-max) t)
      (should-not (cdr (car (codex-ide-renderer-math-images-test--displays))))
      ;; The compile finishes: the callback re-queries, now from cache.
      (setq codex-ide-renderer-math-images-test--ready t)
      (funcall (plist-get (cdr (car codex-ide-renderer-math-images-test--requests))
                          :callback)
               nil)
      (should (equal (cdr (car (codex-ide-renderer-math-images-test--displays)))
                     (codex-ide-renderer-math-images-test--image "\\(a\\)"))))))

(ert-deftest codex-ide-renderer-math-images-keeps-latex-after-failure ()
  (codex-ide-renderer-math-images-test--with-backend
    (setq codex-ide-renderer-math-images-test--ready nil)
    (with-temp-buffer
      (insert "See $\\bad$ here.\n")
      (codex-ide-renderer-markdown-render-region (point-min) (point-max) t)
      (funcall (plist-get (cdr (car codex-ide-renderer-math-images-test--requests))
                          :callback)
               '(:kind formula :message "Undefined control sequence"))
      (should-not (cdr (car (codex-ide-renderer-math-images-test--displays))))
      (should (equal (buffer-string) "See $\\bad$ here.\n"))
      (should (equal (get-text-property 5 'help-echo)
                     "Formula not drawn: Undefined control sequence")))))

(ert-deftest codex-ide-renderer-math-images-does-nothing-when-unavailable ()
  (codex-ide-renderer-math-images-test--with-backend
    (cl-letf (((symbol-function 'codex-ide-renderer-math-images-available-p)
               #'ignore))
      (with-temp-buffer
        (insert "See $a$ here.\n")
        (codex-ide-renderer-markdown-render-region (point-min) (point-max) t)
        (should-not codex-ide-renderer-math-images-test--requests)
        (should-not (cdr (car (codex-ide-renderer-math-images-test--displays))))))))

(ert-deftest codex-ide-renderer-math-images-mode-toggles-existing-formulas ()
  (codex-ide-renderer-math-images-test--with-backend
    (with-temp-buffer
      (insert "See $a$ here.\n")
      (codex-ide-renderer-markdown-render-region (point-min) (point-max) t)
      (let ((was codex-ide-renderer-math-images-mode))
       (unwind-protect
          (progn
            (codex-ide-renderer-math-images-mode -1)
            (should-not (cdr (car (codex-ide-renderer-math-images-test--displays))))
            (should-not (text-property-not-all (point-min) (point-max)
                                               'help-echo nil))
            (codex-ide-renderer-math-images-mode 1)
            (should (cdr (car (codex-ide-renderer-math-images-test--displays)))))
        (codex-ide-renderer-math-images-mode (if was 1 -1)))))))

(ert-deftest codex-ide-renderer-math-images-rerender-redraws-once ()
  (codex-ide-renderer-math-images-test--with-backend
    (with-temp-buffer
      (insert "See $a$ here.\n")
      (codex-ide-renderer-markdown-render-region (point-min) (point-max) t)
      (codex-ide-renderer-markdown-render-region (point-min) (point-max) t)
      (should (equal (buffer-string) "See $a$ here.\n"))
      (should (equal (cdr (car (codex-ide-renderer-math-images-test--displays)))
                     (codex-ide-renderer-math-images-test--image "\\(a\\)"))))))

(ert-deftest codex-ide-renderer-math-images-refresh-redraws-with-current-color ()
  (codex-ide-renderer-math-images-test--with-backend
    (with-temp-buffer
      (insert "See $a$ here.\n")
      (cl-letf (((symbol-function 'codex-ide-renderer-math-images--color)
                 (lambda (_frame) "#000000")))
        (codex-ide-renderer-markdown-render-region (point-min) (point-max) t))
      (cl-letf (((symbol-function 'codex-ide-renderer-math-images--color)
                 (lambda (_frame) "#ffffff")))
        (codex-ide-renderer-math-images-refresh (list (current-buffer))))
      (should (equal (plist-get (cdr (car codex-ide-renderer-math-images-test--requests))
                                :color)
                     "#ffffff"))
      (should (cdr (car (codex-ide-renderer-math-images-test--displays)))))))

(ert-deftest codex-ide-renderer-math-images-text-scale-refreshes-buffer ()
  (let ((refreshed nil))
    (with-temp-buffer
      (insert "See $a$ here.\n")
      (codex-ide-renderer-math-mark-region (point-min) (point-max))
      (cl-letf (((symbol-function 'codex-ide-renderer-math-images-refresh)
                 (lambda (&optional buffers) (setq refreshed buffers))))
        (let ((codex-ide-renderer-math-images-mode t))
          (run-hooks 'text-scale-mode-hook))
        (should (equal refreshed (list (current-buffer))))))))

(ert-deftest codex-ide-renderer-math-images-theme-refresh-redraws-math ()
  (let ((refreshed nil)
        (codex-ide-renderer-math-images-mode t))
    (cl-letf (((symbol-function 'codex-ide-renderer-refresh-theme-faces) #'ignore)
              ((symbol-function 'codex-ide-renderer-math-images-refresh)
               (lambda (&optional _buffers) (setq refreshed t))))
      (codex-ide-renderer--run-scheduled-theme-refresh)
      (should refreshed))))

(ert-deftest codex-ide-renderer-math-images-frame-prefers-one-showing-buffer ()
  (let ((frames '((tty-window . tty-frame) (gui-window . gui-frame)
                  (other-window . other-frame))))
    (cl-letf (((symbol-function 'window-frame)
               (lambda (window) (alist-get window frames)))
              ((symbol-function 'display-images-p)
               (lambda (frame) (memq frame '(gui-frame other-frame)))))
      ;; A terminal window is listed first; the graphical one showing the
      ;; buffer still wins over an unrelated graphical frame.
      (cl-letf (((symbol-function 'get-buffer-window-list)
                 (lambda (&rest _) '(tty-window gui-window)))
                ((symbol-function 'frame-list)
                 (lambda () '(other-frame tty-frame gui-frame))))
        (should (eq (codex-ide-renderer-math-images--frame) 'gui-frame)))
      ;; Shown only on a terminal: any frame that shows images.
      (cl-letf (((symbol-function 'get-buffer-window-list)
                 (lambda (&rest _) '(tty-window)))
                ((symbol-function 'frame-list)
                 (lambda () '(tty-frame other-frame))))
        (should (eq (codex-ide-renderer-math-images--frame) 'other-frame))))
    (cl-letf (((symbol-function 'get-buffer-window-list) #'ignore)
              ((symbol-function 'frame-list) (lambda () '(tty-frame)))
              ((symbol-function 'display-images-p) #'ignore))
      (should-not (codex-ide-renderer-math-images--frame)))))

(ert-deftest codex-ide-renderer-math-images-copied-formulas-yank-as-latex ()
  (codex-ide-renderer-math-images-test--with-backend
    (with-temp-buffer
      (insert "Energy $E = mc^2$ here.\n")
      (codex-ide-renderer-markdown-render-region (point-min) (point-max) t)
      (should (get-text-property 9 'display))
      (let ((copied (filter-buffer-substring (point-min) (point-max))))
        (should (equal (substring-no-properties copied)
                       "Energy $E = mc^2$ here.\n"))
        (with-temp-buffer
          (insert-for-yank copied)
          (should (equal (buffer-string) "Energy $E = mc^2$ here.\n"))
          (should-not (text-property-not-all (point-min) (point-max)
                                             'display nil))
          (should-not (text-property-not-all (point-min) (point-max)
                                             'codex-ide-markdown-math nil)))))))

(ert-deftest codex-ide-renderer-math-images-drops-callbacks-from-before-refresh ()
  (codex-ide-renderer-math-images-test--with-backend
    (setq codex-ide-renderer-math-images-test--ready nil)
    (with-temp-buffer
      (insert "See $a$ here.\n")
      (cl-letf (((symbol-function 'codex-ide-renderer-math-images--color)
                 (lambda (_frame) "#000000")))
        (codex-ide-renderer-markdown-render-region (point-min) (point-max) t))
      (let ((old-callback (plist-get (cdr (car codex-ide-renderer-math-images-test--requests))
                                     :callback)))
        (cl-letf (((symbol-function 'codex-ide-renderer-math-images--color)
                   (lambda (_frame) "#ffffff")))
          (codex-ide-renderer-math-images-refresh (list (current-buffer)))
          (setq codex-ide-renderer-math-images-test--ready t)
          ;; The newer request completes first, then the older one.
          (funcall (plist-get (cdr (car codex-ide-renderer-math-images-test--requests))
                              :callback)
                   nil))
        (let ((drawn (cdr (car (codex-ide-renderer-math-images-test--displays)))))
          (setq codex-ide-renderer-math-images-test--requests nil)
          (cl-letf (((symbol-function 'codex-ide-renderer-math-images--color)
                     (lambda (_frame) "#000000")))
            (funcall old-callback nil))
          (should-not codex-ide-renderer-math-images-test--requests)
          (should (eq (cdr (car (codex-ide-renderer-math-images-test--displays)))
                      drawn)))))))

(ert-deftest codex-ide-renderer-math-images-failed-redraw-shows-latex ()
  (codex-ide-renderer-math-images-test--with-backend
    (with-temp-buffer
      (insert "See $a$ here.\n")
      (codex-ide-renderer-markdown-render-region (point-min) (point-max) t)
      (should (cdr (car (codex-ide-renderer-math-images-test--displays))))
      (setq codex-ide-renderer-math-images-test--ready nil)
      (codex-ide-renderer-math-images-refresh (list (current-buffer)))
      (funcall (plist-get (cdr (car codex-ide-renderer-math-images-test--requests))
                          :callback)
               '(:kind setup :message "latex not found"))
      (should-not (cdr (car (codex-ide-renderer-math-images-test--displays))))
      (should (equal (get-text-property 5 'help-echo)
                     "Formula not drawn: latex not found")))))

(ert-deftest codex-ide-renderer-math-images-tooltip-shows-latex-literally ()
  (codex-ide-renderer-math-images-test--with-backend
    (with-temp-buffer
      (insert "See \\[f'(x) = \\{a\\}\\] here.\n")
      (codex-ide-renderer-markdown-render-region (point-min) (point-max) t)
      (should (equal (substitute-command-keys (get-text-property 5 'help-echo))
                     "\\[f'(x) = \\{a\\}\\]")))))

(cl-defmacro codex-ide-renderer-math-images-test--with-hint
    ((&key frame missing (hint t) mode available) &rest body)
  "Render math with the given state, then run BODY.
FRAME is the frame found, MISSING what is not installed, HINT the hint
option, MODE the mode, and AVAILABLE whether drawing is possible.  BODY
may refer to `messages', those shown."
  (declare (indent 1) (debug t))
  `(let ((codex-ide-renderer-math-images-mode ,mode)
         (codex-ide-renderer-math-images-hint ,hint)
         (codex-ide-renderer-math-images--hinted nil)
         (messages nil))
     (cl-letf (((symbol-function 'codex-ide-renderer-math-images--frame)
                (lambda (&rest _) ,frame))
               ((symbol-function 'codex-ide-renderer-math-images-available-p)
                (lambda (_frame) ,available))
               ((symbol-function 'codex-ide-renderer-math-images--missing)
                (lambda () ,missing))
               ((symbol-function 'latex-to-svg-backend)
                (lambda (&rest _) (error "Drew a formula")))
               ((symbol-function 'image-type-available-p) (lambda (_type) t))
               ((symbol-function 'message)
                (lambda (format &rest args)
                  (push (apply #'format format args) messages))))
       (with-temp-buffer
         (insert "See $a$ and $b$.\n")
         (codex-ide-renderer-markdown-render-region (point-min) (point-max) t))
       (unless (version<= "29.1" emacs-version)
         (setq messages nil))
       ,@body)))

(ert-deftest codex-ide-renderer-math-images-hints-once-what-is-missing ()
  (codex-ide-renderer-math-images-test--with-hint
      (:frame 'gui-frame :mode t
       :missing '("the latex-to-svg-backend package (MELPA)" "dvisvgm"))
    (when (version<= "29.1" emacs-version)
      (should (= 1 (length messages)))
      (should (string-match-p
               "install the latex-to-svg-backend package (MELPA), dvisvgm\\."
               (car messages))))))

(ert-deftest codex-ide-renderer-math-images-hint-says-to-turn-on-when-off ()
  ;; Something missing: install it, then turn the mode on.
  (codex-ide-renderer-math-images-test--with-hint
      (:frame 'gui-frame :missing '("latex"))
    (when (version<= "29.1" emacs-version)
      (should (= 1 (length messages)))
      (should (string-match-p
               "install latex, then turn on `codex-ide-renderer-math-images-mode'"
               (car messages)))))
  ;; All installed: the hint asks for consent, and nothing is drawn.
  (codex-ide-renderer-math-images-test--with-hint
      (:frame 'gui-frame :available t)
    (when (version<= "29.1" emacs-version)
      (should (= 1 (length messages)))
      (should (string-match-p "running LaTeX.*M-x codex-ide-renderer-math-images-mode"
                              (car messages))))))

(ert-deftest codex-ide-renderer-math-images-hint-stays-quiet-when-it-cannot-help ()
  ;; No graphical frame.
  (codex-ide-renderer-math-images-test--with-hint (:missing '("latex"))
    (should-not messages))
  ;; Mode on, package recent: the backend reports a missing program itself.
  (codex-ide-renderer-math-images-test--with-hint (:frame 'gui-frame :mode t)
    (should-not messages))
  ;; Hint turned off, whether the mode is on or off.
  (codex-ide-renderer-math-images-test--with-hint
      (:frame 'gui-frame :missing '("latex") :hint nil)
    (should-not messages))
  (codex-ide-renderer-math-images-test--with-hint
      (:frame 'gui-frame :available t :hint nil)
    (should-not messages)))

(ert-deftest codex-ide-renderer-math-images-requires-recent-backend ()
  (cl-letf (((symbol-function 'require) (lambda (&rest _) t))
            ((symbol-function 'image-type-available-p) (lambda (_type) t)))
    ;; Releases before 0.16.1 have no version; nil stands for that.
    (dolist (old '(nil "0.16.0"))
      (let ((latex-to-svg-backend-version old))
        (should-not (codex-ide-renderer-math-images-available-p 'gui-frame))
        (should (string-match-p
                 (regexp-quote (format "latex-to-svg-backend %s or newer"
                                       codex-ide-renderer-math-images-backend-minimum))
                 (car (codex-ide-renderer-math-images--missing))))))
    (let ((latex-to-svg-backend-version
           codex-ide-renderer-math-images-backend-minimum))
      (should (codex-ide-renderer-math-images-available-p 'gui-frame))
      (should-not (codex-ide-renderer-math-images--missing)))))

(ert-deftest codex-ide-renderer-math-images-backend-accepts-our-keywords ()
  "Every keyword our request passes is one the installed backend declares.
Checks how codex-ide calls `latex-to-svg-backend', not what it draws."
  (unless (require 'latex-to-svg-backend nil t)
    (ert-skip "latex-to-svg-backend is not installed"))
  (let* ((usage (car (help-split-fundoc
                      (documentation 'latex-to-svg-backend t)
                      'latex-to-svg-backend)))
         (declared (and usage
                        (string-match "&key \\([^)]*\\)" usage)
                        (mapcar (lambda (name) (intern (concat ":" (downcase name))))
                                (split-string (match-string 1 usage)))))
         (passed nil))
    (should declared)
    (cl-letf (((symbol-function 'latex-to-svg-backend)
               (lambda (_latex &rest plist)
                 (while plist
                   (push (pop plist) passed)
                   (pop plist)))))
      (codex-ide-renderer-math-images--request
       '(:latex "x" :display t) "#000000" 10 #'ignore))
    (should passed)
    (dolist (keyword passed)
      (should (memq keyword declared)))))

(provide 'codex-ide-renderer-math-images-tests)

;;; codex-ide-renderer-math-images-tests.el ends here
