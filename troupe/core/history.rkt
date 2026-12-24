#lang racket/base

;; What was said in a conversation, kept as one JSON object per line in
;; the conversation's own directory (history.jsonl under the workspace).
;; Appending is the only write: a crash leaves the last line short, which
;; loading skips, and nothing earlier is ever rewritten.

(provide current-history-dir
         history-append!
         history-load
         history-conversations
         history-entries
         history-summary)

(require json
         racket/file
         racket/hash
         racket/list
         racket/path
         racket/string)

;; Where conversation directories live; chat.rkt uses the same directory
;; for the engine's working files.
(define current-history-dir
  (make-parameter (build-path (find-system-path 'pref-dir) "Troupe" "work")))

(define (history-file conversation)
  (build-path (current-history-dir) conversation "history.jsonl"))

;; Values that come straight from the engine (option kinds, stop reasons)
;; may be symbols; JSON only keeps strings, so they are written as their
;; names and read back as strings.
(define (json-safe v)
  (cond [(symbol? v) (symbol->string v)]
        [(hash? v) (for/hash ([(k x) (in-hash v)]) (values k (json-safe x)))]
        [(list? v) (map json-safe v)]
        [(pair? v) (map json-safe v)]
        [else v]))

;; Appends one event (a JSON-shaped hash with a 'type key) and stamps it
;; with the time. Returns the event as written.
(define (history-append! conversation event)
  (unless (and (hash? event) (hash-ref event 'type #f))
    (raise-argument-error 'history-append! "event with a type" event))
  (define stamped (hash-set (json-safe event) 'at (current-seconds)))
  (define file (history-file conversation))
  (make-directory* (path-only file))
  (with-output-to-file file #:exists 'append
    (lambda () (display (jsexpr->string stamped)) (newline)))
  stamped)

;; The events of a conversation, oldest first. A line that is not a
;; complete JSON object (an interrupted write) is skipped.
(define (history-load conversation)
  (define file (history-file conversation))
  (if (file-exists? file)
      (for/list ([line (in-list (file->lines file))]
                 #:unless (string=? (string-trim line) "")
                 #:when (with-handlers ([exn:fail? (lambda (_) #f)])
                          (hash? (string->jsexpr line))))
        (string->jsexpr line))
      '()))

;; Every conversation that has a history, newest first (ties broken by
;; name so the order is stable within one second).
(define (history-entries)
  (define root (current-history-dir))
  (if (directory-exists? root)
      (sort (for/list ([d (in-list (directory-list root))]
                       #:when (and (directory-exists? (build-path root d))
                                   (file-exists? (history-file (path->string d)))))
              (cons (path->string d)
                    (file-or-directory-modify-seconds (history-file (path->string d)))))
            (lambda (a b)
              (or (> (cdr a) (cdr b))
                  (and (= (cdr a) (cdr b)) (string>? (car a) (car b))))))
      '()))

(define (history-conversations) (map car (history-entries)))

;; What the sidebar shows for a conversation: its id, a title cut from
;; the first thing the owner wrote, the engine that answered, and when
;; it last changed.
(define history-title-length 40)
(define (history-summary conversation)
  (define events (history-load conversation))
  (define first-user (for/or ([e (in-list events)] #:when (equal? (hash-ref e 'type #f) "user")) e))
  (define text (if first-user (string-trim (hash-ref first-user 'text "")) ""))
  (define short (if (> (string-length text) history-title-length)
                    (string-append (substring text 0 history-title-length) "…")
                    text))
  (hash 'id conversation
        'title short
        'engine (if first-user (hash-ref first-user 'engine "") "")
        'state (cond [(null? events) "idle"]
                     [(equal? (hash-ref (last events) 'type #f) "question") "needs"]
                     [(equal? (hash-ref (last events) 'type #f) "error") "failed"]
                     [else "idle"])))
