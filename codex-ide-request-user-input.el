;;; codex-ide-request-user-input.el --- Native Codex question helpers -*- lexical-binding: t; -*-

;; Copyright (C) 2026

;; Author: Duncan Gillis

;;; Commentary:

;; Validation and response construction for app-server's experimental
;; `item/tool/requestUserInput' request.  Transcript presentation lives in
;; `codex-ide-transcript.el'.

;;; Code:

(require 'seq)
(require 'subr-x)

(defun codex-ide-request-user-input-questions (params)
  "Return normalized questions from request PARAMS, or signal an error."
  (let* ((raw (and (listp params) (alist-get 'questions params)))
         (questions (cond
                     ((vectorp raw) (append raw nil))
                     ((proper-list-p raw) raw)
                     (t nil)))
         (seen nil))
    (unless (and questions (<= (length questions) 3))
      (error "request_user_input requires one to three questions"))
    (mapcar
     (lambda (question)
       (let* ((id (and (listp question) (alist-get 'id question)))
              (header (and (listp question) (alist-get 'header question)))
              (text (and (listp question) (alist-get 'question question)))
              (raw-options (and (listp question) (alist-get 'options question)))
              (options (cond
                        ((vectorp raw-options) (append raw-options nil))
                        ((proper-list-p raw-options) raw-options)
                        (t nil))))
         (unless (and (stringp id) (not (string-empty-p id))
                      (stringp header) (stringp text))
           (error "Invalid request_user_input question: %S" question))
         (when (member id seen)
           (error "Duplicate request_user_input question id: %s" id))
         (push id seen)
         (dolist (option options)
           (unless (and (listp option)
                        (stringp (alist-get 'label option))
                        (not (string-empty-p (alist-get 'label option)))
                        (stringp (alist-get 'description option)))
             (error "Invalid request_user_input option: %S" option)))
         (list :id id
               :header header
               :question text
               :options (mapcar (lambda (option)
                                  (list :label (alist-get 'label option)
                                        :description
                                        (alist-get 'description option)))
                                options)
               :otherp (eq (alist-get 'isOther question) t)
               :secretp (eq (alist-get 'isSecret question) t))))
     questions)))

(defun codex-ide-request-user-input-response (answers)
  "Build a protocol response from ANSWERS keyed by question id.
Each ANSWERS value is a non-empty list of answers, each a string or
\(note . TEXT) for text the user wrote."
  `((answers
     . ,(mapcar
         (lambda (entry)
           (let ((id (car entry))
                 (values (mapcar (lambda (value)
                                   (if (eq (car-safe value) 'note)
                                       (concat "user_note: " (cdr value))
                                     value))
                                 (cdr entry))))
             (unless (and (stringp id)
                          (proper-list-p values)
                          values
                          (seq-every-p (lambda (value)
                                         (and (stringp value)
                                              (not (string-empty-p value))))
                                       values))
               (error "Invalid request_user_input answer: %S" entry))
             (cons id `((answers . ,(vconcat values))))))
         answers))))

(provide 'codex-ide-request-user-input)

;;; codex-ide-request-user-input.el ends here
