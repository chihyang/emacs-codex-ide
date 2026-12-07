;;; codex-ide-core-tests.el --- Tests for codex-ide-core -*- lexical-binding: t; -*-

;;; Commentary:

;; Focused tests for core session and workspace primitives.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'codex-ide-core)

(ert-deftest codex-ide-get-working-directory-uses-default-directory ()
  (let* ((project-directory (make-temp-file "codex-ide-project-" t))
         (working-directory (expand-file-name "notes/example" project-directory))
         (default-directory (file-name-as-directory working-directory)))
    (unwind-protect
        (progn
          (make-directory working-directory t)
          (cl-letf (((symbol-function 'project-current)
                     (lambda (&rest _) 'project))
                    ((symbol-function 'project-root)
                     (lambda (_project) project-directory)))
            (should
             (equal (codex-ide--get-working-directory)
                    (codex-ide--normalize-directory working-directory)))))
      (delete-directory project-directory t))))

(ert-deftest codex-ide-with-deferred-gc-only-raises-threshold ()
  (let ((gc-cons-threshold 800000))
    (should (= (codex-ide--with-deferred-gc nil gc-cons-threshold) 800000))
    (should (= (codex-ide--with-deferred-gc t gc-cons-threshold)
               codex-ide--deferred-gc-threshold))
    (let ((gc-cons-threshold (* 2 codex-ide--deferred-gc-threshold)))
      (should (= (codex-ide--with-deferred-gc t gc-cons-threshold)
                 (* 2 codex-ide--deferred-gc-threshold))))
    (should (= gc-cons-threshold 800000))))

(defmacro codex-ide-core-test--with-gc-deferral-state (&rest body)
  "Run BODY with isolated GC deferral state and a stubbed timer."
  (declare (indent 0) (debug t))
  `(let ((codex-ide--gc-deferral-count 0)
         (codex-ide--gc-deferral-saved-threshold nil)
         (codex-ide--gc-deferral-timer nil)
         (saved-global (default-toplevel-value 'gc-cons-threshold)))
     (unwind-protect
         (cl-letf (((symbol-function 'run-at-time)
                    (lambda (&rest _) 'fake-timer))
                   ((symbol-function 'timerp) (lambda (_) nil)))
           (set-default-toplevel-value 'gc-cons-threshold 800000)
           ,@body)
       (set-default-toplevel-value 'gc-cons-threshold saved-global))))

(ert-deftest codex-ide-gc-deferral-nests-and-restores-global-threshold ()
  (codex-ide-core-test--with-gc-deferral-state
    (codex-ide--gc-deferral-begin)
    (codex-ide--gc-deferral-begin)
    (should (= (default-toplevel-value 'gc-cons-threshold)
               codex-ide--deferred-gc-threshold))
    (codex-ide--gc-deferral-end)
    (should (= (default-toplevel-value 'gc-cons-threshold)
               codex-ide--deferred-gc-threshold))
    (codex-ide--gc-deferral-end)
    (should (= (default-toplevel-value 'gc-cons-threshold) 800000))
    ;; Extra ends are harmless.
    (codex-ide--gc-deferral-end)
    (should (= (default-toplevel-value 'gc-cons-threshold) 800000))))

(ert-deftest codex-ide-gc-deferral-restores-global-value-inside-let ()
  (codex-ide-core-test--with-gc-deferral-state
    (codex-ide--gc-deferral-begin)
    ;; Ending inside a dynamic binding, as in a process filter, must still
    ;; restore the global value rather than the let-bound one.
    (let ((gc-cons-threshold 12345))
      (codex-ide--gc-deferral-end)
      (should (= gc-cons-threshold 12345)))
    (should (= (default-toplevel-value 'gc-cons-threshold) 800000))))

(ert-deftest codex-ide-gc-deferral-keeps-user-changes ()
  (codex-ide-core-test--with-gc-deferral-state
    (codex-ide--gc-deferral-begin)
    (set-default-toplevel-value 'gc-cons-threshold 4000000)
    (codex-ide--gc-deferral-end)
    (should (= (default-toplevel-value 'gc-cons-threshold) 4000000))))

(ert-deftest codex-ide-gc-deferral-safety-reset-ends-all-deferrals ()
  (codex-ide-core-test--with-gc-deferral-state
    (codex-ide--gc-deferral-begin)
    (codex-ide--gc-deferral-begin)
    (codex-ide--gc-deferral-reset)
    (should (zerop codex-ide--gc-deferral-count))
    (should (= (default-toplevel-value 'gc-cons-threshold) 800000))))

(provide 'codex-ide-core-tests)

;;; codex-ide-core-tests.el ends here
