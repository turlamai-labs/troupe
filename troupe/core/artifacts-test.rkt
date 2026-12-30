#lang racket/base

;; Artifacts: files beside a conversation's history are listed (the
;; history, title and archive marker are not), and a file is read as text or image data;
;; a path is refused.

(require racket/file
         rackunit
         (only-in "history.rkt" current-history-dir history-append! history-archive!)
         "artifacts.rkt")

(define root (make-temporary-file "troupe-artifacts~a" 'directory))
(parameterize ([current-history-dir root])
  (make-directory* (build-path root "c1"))
  (history-append! "c1" (hash 'type "user" 'text "hi"))
  (with-output-to-file (build-path root "c1" "report.html") (lambda () (display "<h1>ok</h1>")))
  (with-output-to-file (build-path root "c1" "notes.md") (lambda () (display "# notes")))
  ;; The archive marker is bookkeeping, not the owner's work.
  (history-archive! "c1" #t)

  (define listed (artifacts))
  (check-equal? (sort (map (lambda (a) (hash-ref a 'name)) listed) string<?) '("notes.md" "report.html"))

  (define html (artifact-read "c1" "report.html"))
  (check-equal? (hash-ref html 'kind) "text")
  (check-equal? (hash-ref html 'text) "<h1>ok</h1>")

  ;; Paths never leave the conversation directory.
  (check-exn exn:fail? (lambda () (artifact-read "c1" "../c1/report.html")))
  (check-exn exn:fail? (lambda () (artifact-read "../c1" "report.html")))
  (check-false (artifact-read "c1" "missing.txt")))

(delete-directory/files root)
