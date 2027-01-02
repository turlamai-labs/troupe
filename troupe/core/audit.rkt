#lang racket/base

;; The local audit log: one JSON object per line, appended under the
;; Troupe preference directory. Every privileged launch the delivery
;; worker makes is recorded here before the turn starts, so the owner
;; can see which member's engine ran with which unattended arguments,
;; for which conversation and worktree. The log is append-only; nothing
;; in Troupe rewrites or removes it.

(require json
         racket/date
         racket/file
         racket/path
         racket/string)

(provide audit-file
         audit-records
         audit-record!)

(define audit-file
  (make-parameter (build-path (find-system-path 'pref-dir) "Troupe" "audit.jsonl")))

(define (timestamp)
  (parameterize ([date-display-format 'iso-8601])
    (date->string (seconds->date (current-seconds)) #t)))

;; Appends one record: the event name and a hash of details, both
;; written as JSON. A detail value that is not JSON-ready is skipped
;; rather than failing the delivery turn.
(define (audit-record! event details)
  (define path (audit-file))
  (make-directory* (path-only path))
  (define record
    (hasheq 'time (timestamp)
            'event event
            'details
            (for/hash ([(k v) (in-hash details)] #:when (jsexpr? v))
              (values k v))))
  (call-with-file-lock/timeout path 'exclusive
    (lambda ()
      (call-with-output-file path
        (lambda (out) (write-json record out) (newline out))
        #:exists 'append))
    (lambda () (error 'audit "audit log is locked by another Troupe process")))
  record)

;; The records currently in the log, oldest first; a missing or damaged
;; line is skipped.
(define (audit-records)
  (define path (audit-file))
  (if (file-exists? path)
      (for/list ([line (in-list (file->lines path))]
                 #:when (non-empty-string? (string-trim line))
                 [r (in-value (with-handlers ([exn:fail? (lambda (_) #f)])
                                (string->jsexpr line)))]
                 #:when (hash? r))
        r)
      '()))
