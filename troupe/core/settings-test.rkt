#lang racket/base

;; Owner preferences round-trip through disk, keep unknown keys and give
;; the wire shape with string keys.

(require racket/file
         rackunit
         json
         "settings.rkt")

(define file (make-temporary-file "troupe-settings~a.json"))
(define wsdir (make-temporary-file "troupe-ws~a" 'directory))
(parameterize ([current-settings-file file])
  (check-false (setting-ref "notify.quiet" #f))
  (check-equal? (setting-set! "notify.quiet" #t) #t)
  (check-equal? (setting-set! "notify.device" #f) #f)
  (check-equal? (hash-ref (settings-value) "notify.quiet") #t)
  (check-equal? (setting-ref "notify.device" #t) #f)
  ;; What is on disk is what comes back in a fresh process.
  (define on-disk (string->jsexpr (file->string file)))
  (check-equal? (hash-ref on-disk 'notify.quiet) #t))

;; Workspace global instructions: round-trip through the file; an empty
;; text removes it.
(parameterize ([current-workspace-instructions-file (build-path wsdir "instructions.md")])
  (check-equal? (workspace-instructions) "")
  (set-workspace-instructions! "Global rules for every agent.")
  (check-equal? (workspace-instructions) "Global rules for every agent.")
  (set-workspace-instructions! "   ")
  (check-false (file-exists? (build-path wsdir "instructions.md")))
  (check-equal? (workspace-instructions) ""))

(delete-file file)
(delete-directory/files wsdir)
