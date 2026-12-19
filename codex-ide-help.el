;;; codex-ide-help.el --- Command menus for Codex buffers -*- lexical-binding: t; -*-

;;; Commentary:

;; `?' in a Codex buffer (`C-c ?' in buffers that take typing) opens a
;; transient menu of the commands that act on the buffer, grouped and
;; described, like `magit-dispatch'.
;;
;; Each mode registers its groups with `codex-ide-help-define', next to the
;; commands themselves.  The keys are not written down: they are looked up
;; in the buffer's keymaps when the menu opens, so the menu shows the keys
;; that actually work, including the user's own bindings, and leaves out
;; commands that have no key.  Keymaps laid over the buffer's, as Evil's
;; are, do not count, since the open menu goes before them.  A mode's menu
;; also has the groups of the modes it derives from, so every section
;; buffer lists the section keys. A mode without groups gets a menu made
;; from its own bindings.

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'subr-x)
(require 'transient)

(defcustom codex-ide-help-show-hint t
  "Whether to say how to open the command menu in a new kind of Codex buffer.
The hint is shown once per mode in each Emacs session."
  :type 'boolean
  :group 'codex-ide)

(defvar codex-ide-help-note-function nil
  "Function that returns a line to show above the command menu, or nil.
It is called without arguments in the buffer the menu is for.")

(defvar codex-ide-help--menus nil
  "Alist of (MODE . GROUPS); see `codex-ide-help-define'.")

(defconst codex-ide-help--buffer-group
  '("Buffer"
    (revert-buffer "refresh")
    (scroll-up-command "scroll up")
    (scroll-down-command "scroll down")
    (quit-window "quit window")
    (describe-mode "describe mode"))
  "Group of the usual buffer commands, shown when they have keys.")

(defun codex-ide-help--available-p (command)
  "Return non-nil when COMMAND can do something in this buffer.
`revert-buffer' is bound in every special buffer, but only refreshes one
that knows how to re-read itself."
  (or (not (eq command 'revert-buffer))
      buffer-file-name
      (not (eq revert-buffer-function #'revert-buffer--default))))

(defvar codex-ide-help--hinted-modes nil
  "Modes whose command menu hint was already shown.")

(defun codex-ide-help-define (mode groups)
  "Register GROUPS as the command menu of MODE.
GROUPS is a list of (TITLE (COMMAND DESCRIPTION)...).  Modes derived from
MODE show these groups after their own."
  (setf (alist-get mode codex-ide-help--menus) groups)
  (add-hook (derived-mode-hook-name mode) #'codex-ide-help--hint))

(defun codex-ide-help--mode-chain (mode)
  "Return MODE followed by the modes it derives from."
  (let (chain)
    (while mode
      (push mode chain)
      (setq mode (get mode 'derived-mode-parent)))
    (nreverse chain)))

(defun codex-ide-help--usable-key-p (key)
  "Return non-nil when KEY is typed on a keyboard, not a mouse or menu."
  (not (seq-some (lambda (event)
                   (or (mouse-event-p event)
                       (memq event '(menu-bar tool-bar remap))
                       (and (symbolp event)
                            (string-match-p "mouse\\|fringe"
                                            (symbol-name event)))))
                 key)))

(defun codex-ide-help--key (command)
  "Return the key that runs COMMAND in this buffer, as a string, or nil.
Global bindings are left out: the menu lists what this buffer adds.  The
shortest key wins, then the one with fewer modifiers and function keys,
so DEL is preferred to S-SPC and RET to <return>."
  (when-let* ((keys (seq-filter
                     #'codex-ide-help--usable-key-p
                     (where-is-internal
                      command
                      (delq (current-global-map)
                            ;; Not the keys of Evil's states: they hide the
                            ;; buffer's own, but not in the menu.
                            (let ((emulation-mode-map-alists nil))
                              (current-active-maps)))))))
    (key-description
     (car (sort keys
                (lambda (a b)
                  (let ((weight
                         (lambda (key)
                           (+ (* 10 (length key))
                              (seq-reduce (lambda (sum event)
                                            (+ sum (length (event-modifiers event))
                                               (if (symbolp event) 1 0)))
                                          key 0)))))
                    (< (funcall weight a) (funcall weight b)))))))))

(defun codex-ide-help--command-summary (command)
  "Return the first line of COMMAND's docstring, without its final period."
  (let ((doc (or (ignore-errors (documentation command t)) "")))
    (string-remove-suffix "." (car (split-string doc "\n")))))

(defun codex-ide-help--own-group (mode)
  "Return a group of the commands MODE's own keymap binds, or nil."
  (let ((map (and (boundp (derived-mode-map-name mode))
                  (symbol-value (derived-mode-map-name mode))))
        commands)
    (when (keymapp map)
      (map-keymap
       (lambda (_event binding)
         (when (and (symbolp binding) (commandp binding)
                    (not (eq binding 'codex-ide-help))
                    (string-prefix-p "codex-ide" (symbol-name binding)))
           (cl-pushnew binding commands)))
       map))
    (when commands
      (cons (format-mode-line mode-name)
            (mapcar (lambda (command)
                      (list command (codex-ide-help--command-summary command)))
                    ;; `map-keymap' walks the newest binding first, and
                    ;; pushing reverses that back into binding order.
                    commands)))))

(defun codex-ide-help--merge-groups (groups)
  "Merge GROUPS that share a title, in the order the titles first appear.
GROUPS run from the most derived mode to its ancestors, so a merged group
lists an ancestor's general commands, such as opening a row, first."
  (let (merged)
    (dolist (group groups)
      (if-let* ((existing (assoc (car group) merged)))
          (setcdr existing (append (cdr group) (cdr existing)))
        (push (cons (car group) (copy-sequence (cdr group))) merged)))
    (nreverse merged)))

(defun codex-ide-help--groups ()
  "Return the menu groups of this buffer, with their keys resolved.
Each group is (TITLE (KEY DESCRIPTION COMMAND)...).  Groups of the same
title from a mode and the modes it derives from are merged.  A command
appears once, under the first group that lists it; commands without a key
and groups left empty are dropped."
  (let* ((registered (codex-ide-help--merge-groups
                      (seq-mapcat (lambda (mode)
                                    (alist-get mode codex-ide-help--menus))
                                  (codex-ide-help--mode-chain major-mode))))
         (groups (append (or registered
                             (delq nil (list (codex-ide-help--own-group
                                              major-mode))))
                         (list codex-ide-help--buffer-group)))
         (seen nil))
    (delq nil
          (mapcar
           (lambda (group)
             (when-let* ((suffixes
                          (delq nil
                                (mapcar
                                 (pcase-lambda (`(,command ,description))
                                   (when-let* (((not (memq command seen)))
                                               ((codex-ide-help--available-p
                                                 command))
                                               (key (codex-ide-help--key command)))
                                     (push command seen)
                                     (list key description command)))
                                 (cdr group)))))
               (cons (car group) suffixes)))
           groups))))

(defun codex-ide-help--layout (groups &optional note)
  "Return the transient layout of GROUPS: rows of up to three columns.
NOTE, if non-nil, is a line to show above them."
  (let ((rows (mapcar (lambda (row)
                        (mapcar (lambda (group)
                                  (vconcat (list (car group)) (cdr group)))
                                row))
                      (seq-partition groups 3))))
    (when (and note rows)
      ;; A string before the columns is the heading of the row.
      (push note (car rows)))
    (mapcar #'vconcat rows)))

;;;###autoload
(defun codex-ide-help ()
  "Show the commands of this Codex buffer in a transient menu.
Typing a key in the menu runs its command, as typing it in the buffer
would."
  (interactive)
  (let ((layout (codex-ide-help--layout
                 (codex-ide-help--groups)
                 (and codex-ide-help-note-function
                      (funcall codex-ide-help-note-function)))))
    (unless layout
      (user-error "No commands to show here"))
    ;; The menu depends on the buffer, so it is defined anew each time.
    (eval `(transient-define-prefix codex-ide-help--menu ()
             "The commands of the current Codex buffer."
             ,@layout)
          t)
    (call-interactively #'codex-ide-help--menu)))

(defun codex-ide-help--hint ()
  "Arrange to say how to open the command menu, once per mode.
The hint waits for the end of the command that made this buffer, so it
is the last message, and is shown only if the buffer is then in the
selected window."
  (when (and codex-ide-help-show-hint
             (not (memq major-mode codex-ide-help--hinted-modes)))
    (add-hook 'post-command-hook #'codex-ide-help--show-hint nil t)))

(defun codex-ide-help--show-hint ()
  "Show the command menu hint if this buffer is selected, then stop trying."
  (when (eq (window-buffer (selected-window)) (current-buffer))
    (remove-hook 'post-command-hook #'codex-ide-help--show-hint t)
    (unless (memq major-mode codex-ide-help--hinted-modes)
      (push major-mode codex-ide-help--hinted-modes)
      (message "%s" (substitute-command-keys
                     "Type \\[codex-ide-help] for the commands of this buffer")))))

(provide 'codex-ide-help)

;;; codex-ide-help.el ends here
