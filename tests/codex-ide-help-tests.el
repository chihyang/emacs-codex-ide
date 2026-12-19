;;; codex-ide-help-tests.el --- Tests for Codex buffer command menus -*- lexical-binding: t; -*-

;;; Commentary:

;; The `?' command menu: key lookup, group inheritance and merging, the
;; menu built from a mode's own bindings, the transient it opens, and the
;; bindings in every Codex mode.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'codex-ide)
(require 'codex-ide-agents)
(require 'codex-ide-help)
(require 'codex-ide-loop)
(require 'codex-ide-plugins)
(require 'codex-ide-session-buffer-list)
(require 'codex-ide-session-log)
(require 'codex-ide-skills)

(defun codex-ide-help-test--first ()
  "Test command."
  (interactive))

(defun codex-ide-help-test--second ()
  "Second test command.
More text."
  (interactive))

(defun codex-ide-help-test--unbound ()
  "Test command without a key."
  (interactive))

(defvar codex-ide-help-test-parent-mode-map
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "a") #'codex-ide-help-test--first)
    (define-key map (kbd "b") #'codex-ide-help-test--second)
    map))

(define-derived-mode codex-ide-help-test-parent-mode special-mode "Parent")

(defvar codex-ide-help-test-child-mode-map
  (let ((map (make-sparse-keymap)))
    ;; Shadows the parent's `a'.
    (define-key map (kbd "a") #'codex-ide-help-test--second)
    (define-key map (kbd "S-SPC") #'codex-ide-help-test--first)
    (define-key map (kbd "DEL") #'codex-ide-help-test--first)
    (define-key map (kbd "<mouse-1>") #'codex-ide-help-test--first)
    map))

(define-derived-mode codex-ide-help-test-child-mode
  codex-ide-help-test-parent-mode "Child")

(defmacro codex-ide-help-test--with-menus (menus &rest body)
  "Run BODY with only MENUS registered."
  (declare (indent 1))
  `(let ((codex-ide-help--menus ,menus)
         (codex-ide-help-show-hint nil))
     ,@body))

(ert-deftest codex-ide-help-finds-the-working-key ()
  (with-temp-buffer
    (codex-ide-help-test-child-mode)
    ;; DEL over S-SPC, and never a mouse event.
    (should (equal (codex-ide-help--key #'codex-ide-help-test--first) "DEL"))
    ;; `b' still runs the second command; the shadowed parent `a' does not
    ;; run the first.
    (should (member (codex-ide-help--key #'codex-ide-help-test--second)
                    '("a" "b")))
    (should-not (codex-ide-help--key #'codex-ide-help-test--unbound))
    ;; Global bindings are not this buffer's.
    (should-not (codex-ide-help--key #'execute-extended-command))))

(ert-deftest codex-ide-help-merges-groups-from-parent-modes ()
  (codex-ide-help-test--with-menus
      '((codex-ide-help-test-child-mode
         ("Act" (codex-ide-help-test--second "second")))
        (codex-ide-help-test-parent-mode
         ("Act" (codex-ide-help-test--first "first")
          (codex-ide-help-test--unbound "unbound"))
         ("More" (codex-ide-help-test--second "listed twice"))))
    (with-temp-buffer
      (codex-ide-help-test-child-mode)
      (let ((groups (codex-ide-help--groups)))
        ;; One "Act" group, the parent's entry first; the unbound command,
        ;; the repeated one, and the group left empty are dropped.
        (should (equal (assoc "Act" groups)
                       '("Act" ("DEL" "first" codex-ide-help-test--first)
                         ("a" "second" codex-ide-help-test--second))))
        (should-not (assoc "More" groups))
        ;; The buffer's own keys: `g' is left out, since this buffer
        ;; cannot re-read itself.
        (should (equal (mapcar #'car (cdr (assoc "Buffer" groups)))
                       '("SPC" "q" "h")))
        (setq-local revert-buffer-function #'ignore)
        (should (assoc "g" (cdr (assoc "Buffer" (codex-ide-help--groups)))))))))

(ert-deftest codex-ide-help-builds-menu-from-own-bindings ()
  (codex-ide-help-test--with-menus nil
    (with-temp-buffer
      (codex-ide-help-test-parent-mode)
      (local-set-key (kbd "?") #'codex-ide-help)
      (let ((group (car (codex-ide-help--groups))))
        (should (equal (cdr group)
                       '(("a" "Test command" codex-ide-help-test--first)
                         ("b" "Second test command"
                          codex-ide-help-test--second))))))))

(ert-deftest codex-ide-help-opens-a-transient-running-the-same-keys ()
  (codex-ide-help-test--with-menus
      '((codex-ide-help-test-child-mode
         ("Act" (codex-ide-help-test--first "first")
          (codex-ide-help-test--second "second"))))
    (with-temp-buffer
      (switch-to-buffer (current-buffer))
      (codex-ide-help-test-child-mode)
      (unwind-protect
          (progn
            (codex-ide-help)
            (let ((map (transient--make-transient-map)))
              (should (eq (lookup-key map (kbd "DEL"))
                          #'codex-ide-help-test--first))
              (should (eq (lookup-key map (kbd "a"))
                          #'codex-ide-help-test--second))))
        (transient--emergency-exit)))))

(ert-deftest codex-ide-help-looks-under-emulation-keymaps ()
  ;; As Evil's states do, a keymap laid over the buffer's hides its keys,
  ;; but not in the open menu.
  (with-temp-buffer
    (codex-ide-help-test-parent-mode)
    (let ((emulation-mode-map-alists
           (list (list (cons t (let ((map (make-sparse-keymap)))
                                 (define-key map "a" #'ignore)
                                 map))))))
      (should (eq (key-binding "a") #'ignore))
      (should (equal (codex-ide-help--key #'codex-ide-help-test--first)
                     "a")))))

(ert-deftest codex-ide-help-shows-a-note-above-the-groups ()
  (let ((groups '(("Act" ("a" "first" ignore)))))
    (should (equal (codex-ide-help--layout groups)
                   '([["Act" ("a" "first" ignore)]])))
    (should (equal (codex-ide-help--layout groups "Note")
                   '(["Note" ["Act" ("a" "first" ignore)]])))))

(ert-deftest codex-ide-help-is-on-every-codex-buffer ()
  ;; Read-only buffers use `?'; buffers that take typing use `C-c ?'.
  (dolist (map '(codex-ide-section-mode-map
                 codex-ide-session-list-mode-map
                 codex-ide-agents-mode-map
                 codex-ide-plugins-mode-map
                 codex-ide-plugins-detail-mode-map
                 codex-ide-skills-mode-map
                 codex-ide-skills-detail-mode-map
                 codex-ide-agent-detail-mode-map
                 codex-ide-session-buffer-list-mode-map
                 codex-ide-diff-mode-map
                 codex-ide-session-diff-mode-map
                 codex-ide-session-log-mode-map
                 codex-ide-session-log-detail-mode-map
                 codex-ide-log-mode-map))
    (should (eq (lookup-key (symbol-value map) (kbd "?")) #'codex-ide-help)))
  (dolist (map '(codex-ide-session-mode-map codex-ide-loop-mode-map))
    (should (eq (lookup-key (symbol-value map) (kbd "C-c ?"))
                #'codex-ide-help))))

(ert-deftest codex-ide-help-lists-every-registered-command-with-a-key ()
  ;; Registered commands exist, and in a fresh buffer of their mode the
  ;; menu lists the mode's own commands; this catches renamed commands.
  (dolist (entry codex-ide-help--menus)
    (dolist (group (cdr entry))
      (dolist (suffix (cdr group))
        (should (fboundp (car suffix)))
        (should (stringp (cadr suffix))))))
  (with-temp-buffer
    (codex-ide-session-log-mode)
    (let ((commands (mapcar #'caddr (seq-mapcat #'cdr (codex-ide-help--groups)))))
      (dolist (command '(codex-ide-session-log-visit
                         codex-ide-session-log-show-or-scroll-up
                         codex-ide-session-log-copy
                         codex-ide-session-log-diff
                         codex-ide-session-log-fork
                         codex-ide-section-toggle-all
                         codex-ide-session-log-refresh))
        (should (memq command commands))))))

(ert-deftest codex-ide-help-hints-once-per-mode ()
  (let ((codex-ide-help-show-hint t)
        (codex-ide-help--hinted-modes nil)
        messages)
    (cl-letf (((symbol-function 'message)
               (lambda (format &rest args)
                 (push (apply #'format format args) messages))))
      (with-temp-buffer
        (switch-to-buffer (current-buffer))
        (codex-ide-help-test-parent-mode)
        (local-set-key (kbd "?") #'codex-ide-help)
        (codex-ide-help--hint)
        ;; After the command that showed the buffer, the hint is shown once.
        (run-hooks 'post-command-hook)
        (run-hooks 'post-command-hook)
        (should (equal messages '("Type ? for the commands of this buffer")))
        (should-not (memq #'codex-ide-help--show-hint post-command-hook))
        ;; Another buffer of the same mode gets no hint.
        (codex-ide-help--hint)
        (should-not (memq #'codex-ide-help--show-hint post-command-hook))))))

(provide 'codex-ide-help-tests)

;;; codex-ide-help-tests.el ends here
