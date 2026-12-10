;;; ci-install-deps.el --- Install codex-ide's dependencies for CI -*- lexical-binding: t; -*-

;;; Commentary:

;; Installs the packages codex-ide requires into DIRECTORY and prints the
;; `EMACSLOADPATH' that puts them ahead of the built-in ones.  The tests
;; run with -Q, so they find the packages through that variable.
;;
;;   emacs -Q --batch -l bin/ci-install-deps.el DIRECTORY \
;;     [TRANSIENT-VERSION] [OPTIONAL-PACKAGES]
;;
;; Without TRANSIENT-VERSION, transient is installed from GNU ELPA only
;; when this Emacs's own is older than codex-ide requires.  With it, that
;; exact release is installed from its tag in transient's repository (GNU
;; ELPA keeps old releases only as lzip archives), so CI can test the
;; minimum version codex-ide declares.
;;
;; OPTIONAL-PACKAGES names, separated by spaces, packages codex-ide uses
;; when present but does not require, such as `latex-to-svg-backend'.
;; They are installed from MELPA, so tests checking how codex-ide calls
;; them can run; elsewhere those tests skip.

;;; Code:

(require 'package)
(require 'seq)
(require 'url)

(defconst ci-install-deps-requirements '((transient (0 9 0)))
  "Packages codex-ide requires, with their minimum versions.")

(defun ci-install-deps-transient-release (version)
  "Install transient release VERSION from its tag in transient's repository."
  (let ((file (expand-file-name "transient.el"
                                (make-temp-file "transient-" t))))
    (url-copy-file
     (format "https://raw.githubusercontent.com/magit/transient/v%s/lisp/transient.el"
             version)
     file)
    (message "Installing transient %s" version)
    ;; Installs the file's own requirements from the archives too.
    (package-install-file file)))

(let ((directory (expand-file-name (or (pop command-line-args-left)
                                       (error "No directory given"))))
      ;; An empty version means none, as in a CI matrix entry without one.
      (transient-version (let ((version (pop command-line-args-left)))
                           (and (not (equal version "")) version)))
      (optional (mapcar #'intern
                        (split-string (or (pop command-line-args-left) "")))))
  (setq package-user-dir directory
        package-archives `(("gnu" . "https://elpa.gnu.org/packages/")
                           ("nongnu" . "https://elpa.nongnu.org/nongnu/")
                           ,@(and optional
                                  '(("melpa" . "https://melpa.org/packages/")))))
  (package-initialize)
  (let ((missing (seq-remove (lambda (requirement)
                               (and (not (and transient-version
                                              (eq (car requirement)
                                                  'transient)))
                                    (apply #'package-installed-p requirement)))
                             ci-install-deps-requirements)))
    (when missing
      (package-refresh-contents)
      (dolist (requirement missing)
        (if (and transient-version (eq (car requirement) 'transient))
            (ci-install-deps-transient-release transient-version)
          (message "Installing %s" (car requirement))
          ;; A package description installs even over a built-in package.
          (package-install
           (cadr (assq (car requirement) package-archive-contents))))))
    (let ((optional (seq-remove #'package-installed-p optional)))
      (when optional
        (unless missing
          (package-refresh-contents))
        (dolist (package optional)
          (message "Installing %s (optional)" package)
          (package-install package)))))
  (princ (concat (mapconcat #'identity
                            ;; Each package's directory, without the
                            ;; archive cache and keyring.
                            (and (file-directory-p directory)
                                 (seq-filter
                                  #'file-directory-p
                                  (directory-files
                                   directory t
                                   "\\`[^.]+-[0-9][-.0-9]*\\'")))
                            ":")
                 ;; The trailing colon keeps the default load path.
                 ":\n")))

;;; ci-install-deps.el ends here
