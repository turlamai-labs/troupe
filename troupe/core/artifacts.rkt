#lang racket/base

;; Files an engine left in a conversation's working directory: the
;; artifacts of the work. Listed across conversations, read one at a
;; time for the preview. Only the conversation's own directory is read
;; and only plain file names, never a path.

(require base64
         json
         racket/file
         racket/format
         racket/list
         racket/path
         racket/string
         (only-in "history.rkt" current-history-dir))

(provide artifacts
         artifact-read
         artifact-describe
         artifact-dir)

(define artifact-text-extensions
  '("html" "htm" "md" "txt" "csv" "json" "rkt" "js" "css" "py" "c" "h" "log" "yaml" "yml" "toml" "xml" "sh" "ps1"))

;; The files that belong to the record itself, not to the work.
(define (internal? name) (member name '("history.jsonl" "title.txt" "archived")))

(define (artifact-dir conversation)
  (unless (and (string? conversation)
               (not (string-contains? conversation "/"))
               (not (string-contains? conversation "\\"))
               (not (equal? conversation "..")))
    (raise-argument-error 'artifact-dir "plain conversation id" conversation))
  (build-path (current-history-dir) conversation))

;; Every artifact, newest change first: conversation, name, size and
;; time. Subdirectories are not walked; an engine's output for the owner
;; is expected beside the history.
(define (artifacts)
  (define root (current-history-dir))
  (if (directory-exists? root)
      (sort (for*/list ([d (in-list (directory-list root))]
                       [file (in-list (directory-list (build-path root d)))]
                       #:when (and (directory-exists? (build-path root d))
                                   (file-exists? (build-path root d file))
                                   (not (internal? (path->string file)))))
              (define p (build-path root d file))
              (hash 'conversation (path->string d)
                    'name (path->string file)
                    'size (file-size p)
                    'modified (file-or-directory-modify-seconds p)))
            (lambda (a b) (> (hash-ref a 'modified) (hash-ref b 'modified))))
      '()))

;; One artifact as the preview needs it: text files come as text, a
;; picture as base64 data, anything else as its size only. The name is
;; the one shown, which may differ from the file's own name (an app's
;; entry page is shown under the app's name).
(define (artifact-read conversation name)
  (unless (and (string? name)
               (equal? name (path->string (file-name-from-path name)))
               (not (string-contains? name "/"))
               (not (string-contains? name "\\"))
               (not (member name '("." ".."))))
    (raise-argument-error 'artifact-read "plain file name" name))
  (define p (build-path (artifact-dir conversation) name))
  (and (file-exists? p)
       (hash-set (artifact-describe p name) 'conversation conversation)))

;; Any file already resolved by a caller that checked its path.
(define (artifact-describe p name)
  (let* ([ext (if (filename-extension name)
                  (string-downcase (bytes->string/utf-8 (filename-extension name)))
                  "")]
         [text? (member ext artifact-text-extensions)]
         [image? (member ext '("png" "jpg" "jpeg" "gif" "webp" "svg"))])
    (hash 'name name
          'size (file-size p)
          'kind (cond [text? "text"] [image? "image"] [else "binary"])
          'text (and text? (file->string p))
          'data (and image? (bytes->string/utf-8 (base64-encode (file->bytes p) #"\n"))))))
