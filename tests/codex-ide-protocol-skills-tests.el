;;; codex-ide-protocol-skills-tests.el --- Tests for sessions' skills -*- lexical-binding: t; -*-

;;; Commentary:

;; Tests for `codex-ide-protocol-skills'.

;;; Code:

(require 'cl-lib)
(require 'ert)
(require 'codex-ide)
(require 'codex-ide-protocol-skills)
(require 'codex-ide-test-fixtures)

(defmacro codex-ide-protocol-skills-test--with-session (session requests &rest body)
  "Run BODY with SESSION live and REQUESTS collecting its skill requests.
Each request is (FORCE-RELOAD . CALLBACK), the latest first."
  (declare (indent 2))
  `(let ((codex-ide--session-metadata (make-hash-table :test 'eq))
         (,session (make-codex-ide-session :process 'process))
         ,requests)
     (cl-letf (((symbol-function 'process-live-p)
                (lambda (process) (eq process 'process)))
               ((symbol-function 'codex-ide-log-message) #'ignore)
               ((symbol-function 'codex-ide--list-skills-async)
                (lambda (_session force-reload callback)
                  (push (cons force-reload callback) ,requests))))
       ,@body)))

(defun codex-ide-protocol-skills-test--listing (&rest names)
  "Return a listing of enabled skills NAMES and a disabled one."
  (list :skills (append (mapcar (lambda (name) (list :name name :enabled t))
                                names)
                        '((:name "off" :enabled nil)))
        :errors nil))

(defun codex-ide-protocol-skills-test--names (session &optional no-refresh)
  "Return the names of SESSION's skills, read with NO-REFRESH."
  (mapcar (lambda (skill) (plist-get skill :name))
          (codex-ide--backend-skills session no-refresh)))

(ert-deftest codex-ide-protocol-skills-requests-a-missing-list-once ()
  (codex-ide-protocol-skills-test--with-session session requests
    (should-not (codex-ide--backend-skills session t))
    (should-not requests)
    (should-not (codex-ide--backend-skills session))
    (should-not (codex-ide--backend-skills session))
    (should (equal (mapcar #'car requests) '(nil)))
    (funcall (cdar requests)
             (codex-ide-protocol-skills-test--listing "one" "two") nil)
    (should (equal (codex-ide-protocol-skills-test--names session)
                   '("one" "two")))
    (should (= (length requests) 1))))

(ert-deftest codex-ide-protocol-skills-keeps-the-old-list-until-the-new-arrives ()
  (codex-ide-protocol-skills-test--with-session session requests
    (codex-ide--refresh-backend-skills session)
    (funcall (cdar requests)
             (codex-ide-protocol-skills-test--listing "old") nil)
    (codex-ide--backend-skills-changed session)
    (should (eq (caar requests) t))
    (should (equal (codex-ide-protocol-skills-test--names session) '("old")))
    (funcall (cdar requests) nil '((message . "failed")))
    (should (equal (codex-ide-protocol-skills-test--names session) '("old")))
    ;; A failed request is not repeated by reading.
    (should (= (length requests) 2))))

(ert-deftest codex-ide-protocol-skills-drops-answers-to-older-requests ()
  (codex-ide-protocol-skills-test--with-session session requests
    (codex-ide--refresh-backend-skills session)
    (codex-ide--refresh-backend-skills session)
    (funcall (cdr (car requests))
             (codex-ide-protocol-skills-test--listing "new") nil)
    (funcall (cdr (cadr requests))
             (codex-ide-protocol-skills-test--listing "old") nil)
    (should (equal (codex-ide-protocol-skills-test--names session) '("new")))))

(ert-deftest codex-ide-protocol-skills-waits-for-a-process-to-refresh ()
  (codex-ide-protocol-skills-test--with-session session requests
    (setf (codex-ide-session-process session) nil)
    (codex-ide--backend-skills-changed session)
    (should-not requests)
    (setf (codex-ide-session-process session) 'process)
    (codex-ide--backend-skills session)
    (should (equal (mapcar #'car requests) '(t)))))

(ert-deftest codex-ide-protocol-skills-changes-reach-promptable-sessions ()
  (codex-ide-protocol-skills-test--with-session session requests
    (let ((codex-ide--sessions
           (list session
                 (make-codex-ide-session :process 'process :query-only t)
                 (make-codex-ide-session :process nil))))
      (codex-ide--backend-skills-changed-everywhere)
      (should (equal (mapcar #'car requests) '(t))))))

(ert-deftest codex-ide-initialize-session-requests-skills ()
  (let ((project-dir (codex-ide-test--make-temp-project))
        requested)
    (codex-ide-test-with-fixture project-dir
      (codex-ide-test-with-fake-processes
       (let ((session (codex-ide--create-process-session)))
         (cl-letf (((symbol-function 'codex-ide--request-sync)
                    (lambda (_session method _params)
                      (should (equal method "initialize"))
                      '((ok . t))))
                   ((symbol-function 'codex-ide--refresh-backend-skills)
                    (lambda (target &optional force-reload)
                      (setq requested (list target force-reload)))))
           (codex-ide--initialize-session session)
           (should (equal requested (list session nil)))))))))

(ert-deftest codex-ide-skills-changed-refreshes-before-the-ui-hears ()
  (codex-ide-protocol-skills-test--with-session session requests
    (let* (requested-first
           (codex-ide-protocol-receive-event-function
            (lambda (_session event _data)
              (when (eq event 'skills-changed)
                (setq requested-first (and requests t))))))
      (codex-ide--handle-notification
       session '((method . "skills/changed") (params . nil)))
      (should requested-first)
      (should (equal (mapcar #'car requests) '(t))))))

(ert-deftest codex-ide-skills-changed-event-reaches-listeners ()
  (codex-ide-test-with-fixture temporary-file-directory
    (with-temp-buffer
      (let* ((session (make-codex-ide-session
                       :buffer (current-buffer)
                       :directory default-directory
                       :thread-id "thread-1"
                       :status "idle"))
             events
             (codex-ide-session-event-hook
              (list (lambda (event event-session _payload)
                      (push (list event event-session) events)))))
        (setq-local codex-ide--session session)
        (cl-letf (((symbol-function 'codex-ide-log-message) #'ignore))
          (codex-ide--handle-notification
           session '((method . "skills/changed") (params . nil))))
        (should (equal events (list (list 'skills-changed session))))))))

(provide 'codex-ide-protocol-skills-tests)

;;; codex-ide-protocol-skills-tests.el ends here
