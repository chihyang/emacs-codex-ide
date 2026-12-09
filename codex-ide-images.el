;;; codex-ide-images.el --- Local image input helpers for codex-ide -*- lexical-binding: t; -*-

;;; Commentary:

;; Commands and small helpers for attaching local image files to the current
;; Codex prompt.  The regular prompt submit path sends them as image parts
;; of the user input (see `codex-ide--user-input-items').  Clipboard images are saved to a temporary file
;; first: on macOS with a Swift helper, elsewhere with Emacs's own clipboard
;; access, as `yank-media' uses, or `wl-paste' or `xclip' when Emacs has none.
;; An image file copied in a file manager is attached as it is.

;;; Code:

(require 'dnd)
(require 'seq)
(require 'subr-x)
(require 'codex-ide-session)

(declare-function codex-ide-session-buffer "codex-ide-core" (session))
(declare-function codex-ide--add-pending-local-image "codex-ide-transcript"
                  (session path))
(declare-function codex-ide--ensure-input-prompt "codex-ide-transcript"
                  (&optional session initial-text))
(declare-function codex-ide--ensure-session-for-current-project "codex-ide-session" ())
(declare-function codex-ide--local-image-temp-prefix "codex-ide-transcript"
                  (&optional session))

(defconst codex-ide--clipboard-image-swift-helper-source
  (string-join
   '("import AppKit"
     "import Foundation"
     ""
     "func fail(_ message: String) -> Never {"
     "    if let data = (message + \"\\n\").data(using: .utf8) {"
     "        FileHandle.standardError.write(data)"
     "    }"
     "    exit(2)"
     "}"
     ""
     "let arguments = CommandLine.arguments"
     "guard arguments.count >= 2 else { fail(\"missing output path\") }"
     "let outputPath = arguments[1]"
     "let outputURL = URL(fileURLWithPath: outputPath)"
     "let pasteboard = NSPasteboard.general"
     "let imageExtensions: Set<String> = ["
     "    \"png\", \"jpg\", \"jpeg\", \"gif\", \"heic\", \"heif\","
     "    \"webp\", \"tiff\", \"tif\", \"bmp\""
     "]"
     ""
     "if let objects = pasteboard.readObjects("
     "    forClasses: [NSURL.self],"
     "    options: [.urlReadingFileURLsOnly: true]"
     ") {"
     "    for object in objects {"
     "        guard let url = object as? URL, url.isFileURL else { continue }"
     "        let path = url.path"
     "        guard FileManager.default.isReadableFile(atPath: path) else { continue }"
     "        let ext = url.pathExtension.lowercased()"
     "        if imageExtensions.contains(ext) || NSImage(contentsOf: url) != nil {"
     "            print(path)"
     "            exit(0)"
     "        }"
     "    }"
     "}"
     ""
     "if let data = pasteboard.data(forType: .png), data.count > 0 {"
     "    do {"
     "        try data.write(to: outputURL, options: .atomic)"
     "        print(outputPath)"
     "        exit(0)"
     "    } catch {"
     "        fail(\"failed to write PNG data: \\(error)\")"
     "    }"
     "}"
     ""
     "func writePNG(_ image: NSImage) -> Bool {"
     "    guard let tiff = image.tiffRepresentation,"
     "          let rep = NSBitmapImageRep(data: tiff),"
     "          let png = rep.representation(using: .png, properties: [:]) else {"
     "        return false"
     "    }"
     "    do {"
     "        try png.write(to: outputURL, options: .atomic)"
     "        print(outputPath)"
     "        return true"
     "    } catch {"
     "        fail(\"failed to write converted image data: \\(error)\")"
     "    }"
     "}"
     ""
     "if let data = pasteboard.data(forType: .tiff),"
     "   data.count > 0,"
     "   let image = NSImage(data: data),"
     "   writePNG(image) {"
     "    exit(0)"
     "}"
     ""
     "if let image = NSImage(pasteboard: pasteboard), writePNG(image) {"
     "    exit(0)"
     "}"
     ""
     "fail(\"clipboard does not contain an image\")")
   "\n")
  "Swift helper source used to extract macOS clipboard images.")

(defun codex-ide--normalize-image-file (path)
  "Return expanded PATH after validating it is a readable file."
  (let ((expanded (expand-file-name path)))
    (unless (and (file-readable-p expanded)
                 (not (file-directory-p expanded)))
      (user-error "Image file is not readable: %s" path))
    expanded))

(defun codex-ide--read-image-file ()
  "Read an image file path for Codex local image input."
  (codex-ide--normalize-image-file
   (read-file-name "Image file: " nil nil t)))

(defun codex-ide--clipboard-image-swift-helper-path ()
  "Return the generated Swift clipboard image helper path."
  (let ((path (expand-file-name
               "codex-ide-clipboard-image-helper.swift"
               temporary-file-directory)))
    (unless (and (file-exists-p path)
                 (with-temp-buffer
                   (insert-file-contents path)
                   (equal (buffer-string)
                          codex-ide--clipboard-image-swift-helper-source)))
      (with-temp-file path
        (insert codex-ide--clipboard-image-swift-helper-source)))
    path))

(defun codex-ide--save-clipboard-image-with-swift (path)
  "Save the macOS clipboard image to PATH using Swift.
Return the path to attach.  This may be an existing image file path when the
pasteboard contains file URLs."
  (let ((buffer (generate-new-buffer " *codex-ide-clipboard-image-swift*")))
    (unwind-protect
        (let ((exit-code
               (call-process
                "swift"
                nil
                buffer
                nil
                (codex-ide--clipboard-image-swift-helper-path)
                path)))
          (if (and (integerp exit-code)
                   (zerop exit-code))
              (let ((attached-path
                     (string-trim
                      (with-current-buffer buffer
                        (buffer-string)))))
                (unless (and (stringp attached-path)
                             (not (string-empty-p attached-path))
                             (file-readable-p attached-path))
                  (user-error "Clipboard image helper did not return a readable image path"))
                (unless (equal (expand-file-name attached-path)
                               (expand-file-name path))
                  (ignore-errors
                    (delete-file path)))
                attached-path)
            (ignore-errors
              (delete-file path))
            (let ((details (string-trim
                            (with-current-buffer buffer
                              (buffer-string)))))
              (user-error "%s"
                          (if (string-empty-p details)
                              "Clipboard does not contain an image"
                            details)))))
      (kill-buffer buffer))))

(defconst codex-ide--clipboard-image-types
  '((image/png . ".png")
    (image/jpeg . ".jpg")
    (image/webp . ".webp")
    (image/gif . ".gif"))
  "Clipboard image types to ask for, in order, with their file extensions.")

(defconst codex-ide--clipboard-file-types
  '(text/uri-list x-special/gnome-copied-files)
  "Clipboard types naming copied files, as file managers offer them.")

(defun codex-ide--clipboard-from-emacs (types)
  "Return (TYPE . DATA) for the first of TYPES the clipboard has, or nil.
This uses Emacs's own clipboard access, as on X and pgtk."
  (let* ((targets (ignore-errors (gui-get-selection 'CLIPBOARD 'TARGETS)))
         ;; When the clipboard lists its types, ask only for those offered.
         (types (if (and (vectorp targets) (> (length targets) 0))
                    (seq-filter (lambda (type) (seq-contains-p targets type))
                                types)
                  types)))
    (seq-some
     (lambda (type)
       (let ((data (ignore-errors (gui-get-selection 'CLIPBOARD type))))
         (when (and (stringp data) (> (length data) 0))
           (cons type data))))
     types)))

(defun codex-ide--clipboard-programs ()
  "Return a function giving the command that reads a clipboard type, or nil.
`wl-paste' serves Wayland and `xclip' X, for Emacs without a graphic frame."
  (cond
   ((and (getenv "WAYLAND_DISPLAY") (executable-find "wl-paste"))
    (lambda (type) (list "wl-paste" "--no-newline" "--type" type)))
   ((and (getenv "DISPLAY") (executable-find "xclip"))
    (lambda (type) (list "xclip" "-selection" "clipboard" "-target" type "-out")))))

(defun codex-ide--clipboard-from-program (types)
  "Return (TYPE . DATA) for the first of TYPES a clipboard program reads."
  (when-let* ((command-for (codex-ide--clipboard-programs)))
    (seq-some
     (lambda (type)
       (with-temp-buffer
         (set-buffer-multibyte nil)
         (let* ((command (funcall command-for (symbol-name type)))
                (coding-system-for-read 'binary)
                (status (ignore-errors
                          (apply #'call-process (car command) nil
                                 (list t nil) nil (cdr command)))))
           (when (and (eql status 0) (> (buffer-size) 0))
             (cons type (buffer-string))))))
     types)))

(defun codex-ide--clipboard-get (types)
  "Return (TYPE . DATA) for the first of TYPES in the clipboard, or nil."
  (or (codex-ide--clipboard-from-emacs types)
      (codex-ide--clipboard-from-program types)))

(defun codex-ide--clipboard-image-file-p (file)
  "Return non-nil when FILE is a readable image Codex can take."
  (and (file-regular-p file)
       (file-readable-p file)
       (string-match-p "\\.\\(?:png\\|jpe?g\\|webp\\|gif\\)\\'"
                       (downcase file))))

(defun codex-ide--clipboard-copied-image-file ()
  "Return the first image file a file manager copied to the clipboard, or nil."
  (when-let* ((files (cdr (codex-ide--clipboard-get
                           codex-ide--clipboard-file-types))))
    (seq-some
     (lambda (line)
       ;; GNOME's list starts with a "copy" or "cut" line, not a file.
       (when-let* ((file (dnd-get-local-file-name (string-trim line) t)))
         (and (codex-ide--clipboard-image-file-p file) file)))
     (split-string (decode-coding-string files 'utf-8) "[\r\n]+" t))))

(defun codex-ide--save-clipboard-image (session)
  "Save the clipboard image for SESSION and return its path.
When the clipboard holds a copied image file rather than image data, return
that file instead."
  (if (eq system-type 'darwin)
      (progn
        (unless (executable-find "swift")
          (user-error
           "Clipboard image submission requires the macOS Swift command line tool"))
        (codex-ide--save-clipboard-image-with-swift
         (make-temp-file (codex-ide--local-image-temp-prefix session)
                         nil
                         ".png")))
    (let ((image (codex-ide--clipboard-get
                  (mapcar #'car codex-ide--clipboard-image-types))))
      (cond
       (image
        (let ((path (make-temp-file
                     (codex-ide--local-image-temp-prefix session)
                     nil
                     (alist-get (car image) codex-ide--clipboard-image-types)))
              (coding-system-for-write 'no-conversion))
          (write-region (cdr image) nil path nil 'silent)
          path))
       ((codex-ide--clipboard-copied-image-file))
       (t
        (user-error
         (if (or (display-graphic-p) (codex-ide--clipboard-programs))
             "Clipboard does not contain an image"
           (concat "Clipboard does not contain an image, or Emacs cannot "
                   "read it here; install wl-paste or xclip"))))))))

(defun codex-ide--attach-image (path)
  "Attach local image PATH to the current Codex prompt."
  (let ((session (codex-ide--ensure-session-for-current-project)))
    (with-current-buffer (codex-ide-session-buffer session)
      (codex-ide--ensure-input-prompt session)
      (codex-ide--add-pending-local-image session path))
    (message "Attached image: %s" (file-name-nondirectory path))))

;;;###autoload
(defun codex-ide-submit-image (path)
  "Attach local image file PATH to the current Codex prompt."
  (interactive (list (codex-ide--read-image-file)))
  (codex-ide--attach-image (codex-ide--normalize-image-file path)))

;;;###autoload
(defun codex-ide-submit-clipboard-image ()
  "Attach the clipboard image to the current Codex prompt."
  (interactive)
  (let ((session (codex-ide--ensure-session-for-current-project)))
    (codex-ide--attach-image (codex-ide--save-clipboard-image session))))

(provide 'codex-ide-images)

;;; codex-ide-images.el ends here
