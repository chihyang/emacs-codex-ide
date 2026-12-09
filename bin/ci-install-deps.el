;;; ci-install-deps.el --- Install codex-ide's dependencies for CI -*- lexical-binding: t; -*-

;;; Commentary:

;; Installs the packages codex-ide requires that this Emacs does not
;; provide in a recent enough version, into the directory named by the
;; first command line argument, and prints the `EMACSLOADPATH' that puts
;; them ahead of the built-in ones.  The tests run with -Q, so they find
;; the packages through that variable.
;;
;;   emacs -Q --batch -l bin/ci-install-deps.el DIRECTORY

;;; Code:

(require 'package)
(require 'seq)

(defconst ci-install-deps-requirements '((transient (0 9 0)))
  "Packages codex-ide requires, with their minimum versions.")

(let ((directory (expand-file-name (or (pop command-line-args-left)
                                       (error "No directory given")))))
  (setq package-user-dir directory
        package-archives '(("gnu" . "https://elpa.gnu.org/packages/")
                           ("nongnu" . "https://elpa.nongnu.org/nongnu/")))
  (package-initialize)
  (let ((missing (seq-remove (lambda (requirement)
                               (apply #'package-installed-p requirement))
                             ci-install-deps-requirements)))
    (when missing
      (package-refresh-contents)
      (dolist (requirement missing)
        (message "Installing %s" (car requirement))
        ;; A package description installs even over a built-in package.
        (package-install
         (cadr (assq (car requirement) package-archive-contents))))))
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
