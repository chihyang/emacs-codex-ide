;;; codex-ide-evil.el --- Leader key for Evil users -*- lexical-binding: t; -*-

;;; Commentary:

;; Makes codex-ide's read-only buffers (lists, logs, diffs, and detail
;; pages) usable with Evil.  Evil is optional: nothing here loads it, and
;; nothing happens until something else does.
;;
;; Those buffers open in Evil's normal state, whose keys hide theirs.  Evil
;; keeps its keys, and all the buffer's own are typed after a leader: where
;; `d' is bound, `, d' runs it.  RET, TAB, `q', and `?' need no leader.
;;
;; The leader is Evil's local leader, the one for a major mode's commands;
;; see `codex-ide-evil-leader'.
;;
;; No key is listed twice.  The bindings made here look the buffer's own
;; keymap up when they are used, so they follow the modes and the user's
;; bindings, and one binding in a parent mode serves the modes derived
;; from it.

;;; Code:

(require 'codex-ide-help)

(declare-function evil-define-key* "evil-core")
(defvar doom-localleader-key)
(defvar dotspacemacs-major-mode-leader-key)
(defvar evil-local-mode)
(defvar evil-state)

;;;###autoload
(defcustom codex-ide-evil-leader 'auto
  "Key before codex-ide's own keys in its read-only buffers, under Evil.
It is used in Evil's normal and motion states.

`auto' means the local leader of your configuration: Doom's
`doom-localleader-key', Spacemacs's `dotspacemacs-major-mode-leader-key',
or else a comma.  A string is a key as `kbd' reads it.  With either, a
local leader set with `evil-set-leader' works too.  nil leaves Evil's keys
alone.

Set this before both Evil and codex-ide are loaded."
  :type '(choice (const :tag "The configuration's local leader" auto)
                 (string :tag "Key")
                 (const :tag "None" nil))
  :group 'codex-ide)

(defconst codex-ide-evil--keymaps
  '((codex-ide-section . codex-ide-section-mode-map)
    (codex-ide-session-list . codex-ide-session-list-mode-map)
    (codex-ide-skills . codex-ide-skills-detail-mode-map)
    (codex-ide-plugins . codex-ide-plugins-detail-mode-map)
    (codex-ide-log . codex-ide-log-mode-map))
  "Alist of (FEATURE . KEYMAP) of the modes that get the leader.
Modes derived from these get it from them.")

(defconst codex-ide-evil--direct-keys '("RET" "TAB" "q" "?")
  "Keys that run the buffer's own commands without the leader.")

(defun codex-ide-evil--leader ()
  "Return the key `codex-ide-evil-leader' stands for, or nil for none."
  (if (eq codex-ide-evil-leader 'auto)
      (or (bound-and-true-p doom-localleader-key)
          (bound-and-true-p dotspacemacs-major-mode-leader-key)
          ",")
    codex-ide-evil-leader))

(defun codex-ide-evil--binding (function)
  "Return a binding to what FUNCTION returns when the key is looked up."
  `(menu-item "" nil :filter ,(lambda (_) (funcall function))))

(defun codex-ide-evil--define-keys (keymap)
  "Give KEYMAP's buffers the leader and the direct keys under Evil."
  (when-let* ((leader (codex-ide-evil--leader)))
    (let ((states '(normal motion))
          (own-keys (codex-ide-evil--binding #'current-local-map)))
      (evil-define-key* states keymap
        (kbd leader) own-keys
        ;; What a key set with `evil-set-leader' looks up.
        [localleader] own-keys)
      (dolist (key codex-ide-evil--direct-keys)
        (evil-define-key* states keymap
          (kbd key)
          (codex-ide-evil--binding
           (lambda () (lookup-key (current-local-map) (kbd key)))))))))

(defun codex-ide-evil--help-note ()
  "Return what the command menu says about the leader here, or nil."
  (when-let* (((bound-and-true-p evil-local-mode))
              ((memq evil-state '(normal motion)))
              (leader (codex-ide-evil--leader))
              ;; Only the buffers that have the leader have this key.
              ((eq (key-binding (kbd "?")) #'codex-ide-help)))
    (format "Outside this menu, type %s before these keys, except %s"
            leader (string-join codex-ide-evil--direct-keys " "))))

(defun codex-ide-evil--setup ()
  "Set up the leader in each mode, once the mode is loaded."
  (setq codex-ide-help-note-function #'codex-ide-evil--help-note)
  (pcase-dolist (`(,feature . ,keymap) codex-ide-evil--keymaps)
    (with-eval-after-load feature
      (codex-ide-evil--define-keys (symbol-value keymap)))))

(with-eval-after-load 'evil
  (codex-ide-evil--setup))

(provide 'codex-ide-evil)

;;; codex-ide-evil.el ends here
