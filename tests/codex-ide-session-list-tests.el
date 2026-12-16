;;; codex-ide-session-list-tests.el --- Tests for shared session lists -*- lexical-binding: t; -*-

;;; Code:

(require 'ert)
(require 'codex-ide-session-list)
(require 'codex-ide-agents)

(ert-deftest codex-ide-session-list-current-row-face-follows-hl-line ()
  (should (equal (get 'codex-ide-session-list-current-row-face
                      'face-defface-spec)
                 '((t :inherit hl-line :extend t))))
  (should (eq (face-attribute 'codex-ide-session-list-current-row-face
                              :inherit nil 'default)
              'hl-line))
  (should (eq (face-attribute 'codex-ide-session-list-current-row-face
                              :extend nil 'default)
              t)))

(ert-deftest codex-ide-session-list-highlight-face-stays-buffer-local ()
  (let ((hl-line-face 'highlight)
        (buffer-name " *codex-ide-session-list-face-test*")
        buffer)
    (unwind-protect
        (progn
          (setq buffer
                (codex-ide-session-list--setup
                 buffer-name
                 #'codex-ide-session-list-mode
                 [("Session" 20 t)]
                 (lambda () nil)
                 #'ignore))
          (should (eq hl-line-face 'highlight))
          (with-current-buffer buffer
            (should (local-variable-p 'hl-line-face))
            (should (eq hl-line-face
                        'codex-ide-session-list-current-row-face)))
          (with-temp-buffer
            (should (eq hl-line-face 'highlight))))
      (when (buffer-live-p buffer)
        (kill-buffer buffer)))))

(ert-deftest codex-ide-session-list-space-shows-then-scrolls-details ()
  (let ((details (get-buffer-create " *codex-ide-test-details*"))
        shown scrolled)
    (unwind-protect
        (save-window-excursion
          (delete-other-windows)
          (with-temp-buffer
            (codex-ide-session-list-mode)
            (setq tabulated-list-format [("Name" 10 t)]
                  tabulated-list-entries
                  (list (list 'one (vector "one")) (list 'two (vector "two"))))
            (tabulated-list-init-header)
            (tabulated-list-print)
            (goto-char (point-min))
            (setq-local codex-ide-session-list-detail-function
                        (lambda ()
                          (interactive)
                          (push (tabulated-list-get-id) shown)
                          (pop-to-buffer details)))
            (let ((list-window (selected-window)))
              (cl-letf (((symbol-function 'scroll-up-command)
                         (lambda (&rest _) (push (current-buffer) scrolled))))
                ;; SPC shows the row's details and keeps point in the list ...
                (codex-ide-session-list-show-or-scroll-up)
                (should (equal shown '(one)))
                (should (eq (selected-window) list-window))
                (should (get-buffer-window details))
                ;; ... then scrolls them while they show that row.
                (codex-ide-session-list-show-or-scroll-up)
                (should (equal shown '(one)))
                (should (equal scrolled (list details)))
                ;; n and p update the visible details, as in the log.
                (should (eq (key-binding (kbd "n"))
                            #'codex-ide-session-list-next))
                (codex-ide-session-list-next)
                (should (equal shown '(two one)))
                (should (eq (selected-window) list-window))
                (codex-ide-session-list-previous)
                (should (equal shown '(one two one)))
                ;; Without a visible details window, n only moves.
                (delete-other-windows)
                (codex-ide-session-list-next)
                (should (equal (tabulated-list-get-id) 'two))
                (should (equal shown '(one two one)))))))
      (kill-buffer details))))

(ert-deftest codex-ide-session-list-put-mark-skips-rows-silently ()
  (with-temp-buffer
    (codex-ide-session-list-mode)
    (setq tabulated-list-format [("Name" 10 t)]
          tabulated-list-padding 2
          tabulated-list-entries
          (list (list 'one (vector "one")) (list 'two (vector "two"))))
    (tabulated-list-init-header)
    (tabulated-list-print)
    (goto-char (point-min))
    (codex-ide-session-list-put-mark nil ?K)
    (should (equal (tabulated-list-get-id) 'two))
    (goto-char (point-min))
    (should (eq (char-after) ?\s))
    (codex-ide-session-list-put-mark t ?K)
    (goto-char (point-min))
    (should (eq (char-after) ?K))))

(ert-deftest codex-ide-session-list-modes-turn-off-global-line-numbers ()
  (require 'codex-ide-plugins)
  (require 'codex-ide-skills)
  (let ((was-on global-display-line-numbers-mode))
    (unwind-protect
        (progn
          (global-display-line-numbers-mode 1)
          ;; Lists and the plugin and skill pages number nothing useful.
          (dolist (mode '(codex-ide-session-list-mode
                          codex-ide-agents-mode
                          codex-ide-plugins-detail-mode
                          codex-ide-skills-detail-mode))
            (with-temp-buffer
              (funcall mode)
              (should-not display-line-numbers-mode))))
      (global-display-line-numbers-mode (if was-on 1 -1)))))

(defmacro codex-ide-session-list-test--with-filterable-list (&rest body)
  "Run BODY in a list of three fruit rows, counting fetches in `fetches'."
  (declare (indent 0) (debug t))
  `(let ((fetches 0)
         buffer)
     (unwind-protect
         (progn
           (setq buffer
                 (codex-ide-session-list--setup
                  " *codex-ide-session-list-filter-test*"
                  #'codex-ide-session-list-mode
                  [("Name" 10 t) ("Kind" 10 t)]
                  (lambda ()
                    (setq fetches (1+ fetches))
                    (list (list "apple" (vector "Apple" "fruit"))
                          (list "banana" (vector "Banana" "fruit"))
                          (list "carrot" (vector "Carrot" "vegetable"))))
                  #'ignore
                  '("Name" . nil)))
           (with-current-buffer buffer
             (goto-char (point-min))
             ,@body))
       (when (buffer-live-p buffer)
         (kill-buffer buffer)))))

(defun codex-ide-session-list-test--shown ()
  "Return the ids of the rows the current list shows."
  (let (ids)
    (save-excursion
      (goto-char (point-min))
      (while (not (eobp))
        (when-let* ((id (tabulated-list-get-id)))
          (push id ids))
        (forward-line 1)))
    (nreverse ids)))

(ert-deftest codex-ide-session-list-filter-replaces-and-reuses-entries ()
  (codex-ide-session-list-test--with-filterable-list
    (should (= fetches 1))
    (cl-letf (((symbol-function 'read-regexp) (lambda (&rest _) "FRUIT")))
      (codex-ide-session-list-filter-by-column "Kind"))
    ;; Matching ignores case.
    (should (equal (codex-ide-session-list-test--shown) '("apple" "banana")))
    (cl-letf (((symbol-function 'read-regexp) (lambda (&rest _) "^c")))
      (codex-ide-session-list-filter-by-column "Name"))
    ;; A new filter applies to all fetched rows, not only the visible ones.
    (should (equal (codex-ide-session-list-test--shown) '("carrot")))
    (should (equal (substring-no-properties
                    (codex-ide-session-list-mode-line-filters))
                   " [name:^c]"))
    (codex-ide-session-list-clear-filters)
    (should (equal (codex-ide-session-list-test--shown)
                   '("apple" "banana" "carrot")))
    (should-not (codex-ide-session-list-mode-line-filters))
    ;; Filtering never asks for the rows again; a refresh does.
    (should (= fetches 1))
    (tabulated-list-print t)
    (should (= fetches 2))))

(ert-deftest codex-ide-session-list-filter-completes-values-or-accepts-regexp ()
  (codex-ide-session-list-test--with-filterable-list
    (cl-letf (((symbol-function 'completing-read)
               (lambda (prompt choices _predicate require-match &rest _)
                 (should (equal prompt
                                "Filter by Kind (choose or regexp): "))
                 (should (equal choices '("fruit" "vegetable")))
                 (should-not require-match)
                 "fruit")))
      (codex-ide-session-list-filter-by-column "Kind" t))
    (should (equal (codex-ide-session-list-test--shown) '("apple" "banana")))
    (cl-letf (((symbol-function 'completing-read)
               (lambda (&rest _) "^veg")))
      (codex-ide-session-list-filter-by-column "Kind" t))
    (should (equal (codex-ide-session-list-test--shown) '("carrot")))
    (cl-letf (((symbol-function 'completing-read)
               (lambda (&rest _) "[")))
      (should-error (codex-ide-session-list-filter-by-column "Kind" t)
                    :type 'user-error))
    (should (equal (codex-ide-session-list-test--shown) '("carrot")))))

(ert-deftest codex-ide-session-list-hidden-marks-come-back-with-their-rows ()
  (codex-ide-session-list-test--with-filterable-list
    (tabulated-list-put-tag "D" t)      ; apple
    (forward-line 1)
    (tabulated-list-put-tag ">")        ; carrot
    (cl-letf (((symbol-function 'read-regexp) (lambda (&rest _) "vegetable")))
      (codex-ide-session-list-filter-by-column "Kind"))
    (should (equal (codex-ide-session-list-test--shown) '("carrot")))
    (should (equal (codex-ide-session-list-capture-marks)
                   '(("carrot" . ?>) ("apple" . ?D))))
    ;; A refresh keeps the marks of rows a filter hides.
    (let ((marks (codex-ide-session-list-capture-marks)))
      (tabulated-list-print t)
      (codex-ide-session-list-restore-marks marks))
    (codex-ide-session-list-clear-filters)
    (should (equal (codex-ide-session-list--row-marks)
                   '(("apple" . ?D) ("carrot" . ?>))))
    ;; Only the marked rows.
    (codex-ide-session-list-filter-marked)
    (should (equal (codex-ide-session-list-test--shown) '("apple" "carrot")))
    (should (equal (substring-no-properties
                    (codex-ide-session-list-mode-line-filters))
                   " [marked:2]"))))

(ert-deftest codex-ide-session-list-filter-marked-needs-marks ()
  (codex-ide-session-list-test--with-filterable-list
    (should-error (codex-ide-session-list-filter-marked) :type 'user-error)))

(ert-deftest codex-ide-session-list-forgets-hidden-marks-of-gone-rows ()
  (codex-ide-session-list-test--with-filterable-list
    (tabulated-list-put-tag "D")
    (cl-letf (((symbol-function 'read-regexp) (lambda (&rest _) "carrot")))
      (codex-ide-session-list-filter-by-column "Name"))
    (should (equal codex-ide-session-list--hidden-marks '(("apple" . ?D))))
    ;; The row no longer exists after a refresh, so neither does its mark.
    (setq codex-ide-session-list--all-entries
          (seq-remove (lambda (entry) (equal (car entry) "apple"))
                      codex-ide-session-list--all-entries))
    (codex-ide-session-list-restore-marks
     (codex-ide-session-list-capture-marks))
    (should-not codex-ide-session-list--hidden-marks)
    (should (= (codex-ide-session-list-forget-hidden-marks) 0))))

(ert-deftest codex-ide-session-list-rows-are-one-line ()
  (should (equal (substring-no-properties
                  (codex-ide-session-list-cell "One.  \n\n  Two.\r\nThree" nil))
                 "One. Two. Three")))

(ert-deftest codex-ide-session-list-allows-line-numbers-beside-long-rows ()
  (let ((default (default-value 'line-number-display-limit-width)))
    (with-temp-buffer
      (codex-ide-session-list-mode)
      (should (> line-number-display-limit-width 10000)))
    (should (= (default-value 'line-number-display-limit-width) default))))

(provide 'codex-ide-session-list-tests)

;;; codex-ide-session-list-tests.el ends here
