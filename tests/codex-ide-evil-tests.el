;;; codex-ide-evil-tests.el --- Tests for the Evil leader key -*- lexical-binding: t; -*-

;;; Commentary:

;; The leader in every read-only mode, the keys that need none, and the
;; command menu under Evil.  Most need Evil and are skipped without it; put
;; it and its dependencies on `EMACSLOADPATH' to run them.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'codex-ide)
(require 'codex-ide-agent-detail)
(require 'codex-ide-agents)
(require 'codex-ide-evil)
(require 'codex-ide-help)
(require 'codex-ide-log)
(require 'codex-ide-plugins)
(require 'codex-ide-session-buffer-list)
(require 'codex-ide-session-log)
(require 'codex-ide-skills)

(declare-function evil-local-mode "evil-core")
(declare-function evil-motion-state "evil-states")
(declare-function evil-set-leader "evil-core")
(defvar evil-normal-state-map)

(defconst codex-ide-evil-test--modes
  '(codex-ide-agents-mode
    codex-ide-session-buffer-list-mode
    codex-ide-skills-mode
    codex-ide-skills-detail-mode
    codex-ide-plugins-mode
    codex-ide-plugins-detail-mode
    codex-ide-session-log-mode
    codex-ide-session-log-detail-mode
    codex-ide-agent-detail-mode
    codex-ide-diff-mode
    codex-ide-session-diff-mode
    codex-ide-log-mode))

(defmacro codex-ide-evil-test--in-mode (mode &rest body)
  "Run BODY in a buffer of MODE in Evil's normal state, or skip the test."
  (declare (indent 1))
  `(progn
     (skip-unless (require 'evil nil t))
     (with-temp-buffer
       (let ((codex-ide-help-show-hint nil))
         (funcall ,mode))
       (evil-local-mode 1)
       ,@body)))

(ert-deftest codex-ide-evil-leader-reaches-every-key-of-each-mode ()
  (dolist (mode codex-ide-evil-test--modes)
    (codex-ide-evil-test--in-mode mode
      (ert-info ((symbol-name mode))
        (dolist (char (append (number-sequence ?! ?~) '(?\s ?\d ?\t ?\r)))
          (let ((own (lookup-key (current-local-map) (vector char))))
            (when (commandp own)
              (should (eq (key-binding (vconcat (kbd ",") (vector char)))
                          own)))))))))

(ert-deftest codex-ide-evil-direct-keys-need-no-leader ()
  (dolist (mode codex-ide-evil-test--modes)
    (codex-ide-evil-test--in-mode mode
      (ert-info ((symbol-name mode))
        (dolist (key '("RET" "TAB" "q" "?"))
          ;; A key the mode does not have stays Evil's.
          (when-let* ((own (lookup-key (current-local-map) (kbd key))))
            (should (eq (key-binding (kbd key)) own))))
        (should (eq (key-binding "q") 'quit-window))
        (should (eq (key-binding "?") 'codex-ide-help))))))

(ert-deftest codex-ide-evil-keeps-evils-own-keys ()
  (codex-ide-evil-test--in-mode #'codex-ide-agents-mode
    (should (eq (key-binding "j") 'evil-next-line))
    (should (eq (key-binding "k") 'evil-previous-line))
    (should (eq (key-binding "gg") 'evil-goto-first-line))
    (should (eq (key-binding "d") 'evil-delete))))

(ert-deftest codex-ide-evil-leader-works-in-motion-state ()
  (codex-ide-evil-test--in-mode #'codex-ide-agents-mode
    (evil-motion-state)
    (should (eq (key-binding ",d") 'codex-ide-agents-mark-delete))
    (should (eq (key-binding "q") 'quit-window))))

(ert-deftest codex-ide-evil-leader-reaches-prefix-keys ()
  (codex-ide-evil-test--in-mode #'codex-ide-session-log-mode
    (should (eq (key-binding ",la") 'codex-ide-session-log-all))))

(ert-deftest codex-ide-evil-leader-follows-the-users-bindings ()
  (codex-ide-evil-test--in-mode #'codex-ide-agents-mode
    (use-local-map (make-composed-keymap nil (current-local-map)))
    (local-set-key "b" #'ignore)
    (local-set-key "q" #'ignore)
    (should (eq (key-binding ",b") 'ignore))
    (should (eq (key-binding "q") 'ignore))))

(ert-deftest codex-ide-evil-follows-evils-local-leader ()
  (codex-ide-evil-test--in-mode #'codex-ide-agents-mode
    (let ((old (lookup-key evil-normal-state-map "\\")))
      (unwind-protect
          (progn
            (evil-set-leader 'normal "\\" t)
            (should (eq (key-binding "\\d") 'codex-ide-agents-mark-delete)))
        (define-key evil-normal-state-map "\\" old)))))

(ert-deftest codex-ide-evil-leaves-session-buffers-alone ()
  (codex-ide-evil-test--in-mode #'codex-ide-session-mode
    (should (eq (key-binding ",") 'evil-repeat-find-char-reverse))
    (should-not (codex-ide-evil--help-note))))

(ert-deftest codex-ide-evil-menu-shows-keys-without-the-leader ()
  (codex-ide-evil-test--in-mode #'codex-ide-agents-mode
    (should (equal (codex-ide-help--key #'codex-ide-agents-mark-delete) "d"))
    (should (equal (codex-ide-help--key #'quit-window) "q"))
    (should (string-match-p "type , before" (codex-ide-evil--help-note)))
    (evil-local-mode -1)
    (should-not (codex-ide-evil--help-note))))

(ert-deftest codex-ide-evil-menu-runs-a-key-typed-after-it ()
  (codex-ide-evil-test--in-mode #'codex-ide-agents-mode
    (switch-to-buffer (current-buffer))
    (let (ran)
      (cl-letf (((symbol-function 'codex-ide-agents-mark-delete)
                 (lambda () (interactive) (setq ran t))))
        (execute-kbd-macro "?d"))
      (should ran))))

(ert-deftest codex-ide-evil-leader-none-leaves-evil-alone ()
  (skip-unless (require 'evil nil t))
  (let ((codex-ide-evil-leader nil)
        (map (make-sparse-keymap)))
    (codex-ide-evil--define-keys map)
    (should (equal map (make-sparse-keymap)))))

(ert-deftest codex-ide-evil-finds-the-configured-leader ()
  (let ((codex-ide-evil-leader 'auto))
    (should (equal (codex-ide-evil--leader) ","))
    (cl-progv '(dotspacemacs-major-mode-leader-key) '("-")
      (should (equal (codex-ide-evil--leader) "-")))
    (cl-progv '(doom-localleader-key) '("SPC m")
      (should (equal (codex-ide-evil--leader) "SPC m"))
      (let ((codex-ide-evil-leader "+"))
        (should (equal (codex-ide-evil--leader) "+"))))))

(provide 'codex-ide-evil-tests)

;;; codex-ide-evil-tests.el ends here
