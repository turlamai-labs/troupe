#lang racket/base

;; What was said in a conversation, kept as one JSON object per line in
;; the conversation's own directory (history.jsonl under the workspace).
;; Appending is the only write: a crash leaves the last line short, which
;; loading skips, and nothing earlier is ever rewritten. Taking a
;; conversation back to an earlier point is a marker, not a cut: it
;; says how many of the events before it still count.

(provide current-history-dir
         history-append!
         history-load
         history-conversations
         history-entries
         history-summary
         conversation-id?
         history-rename!
         history-title
         history-archived?
         history-archive!
         history-delete!
         history-rewind!
         history-fork!)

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
  ;; Millisecond precision: two turns in one second still sort.
  (define stamped (hash-set (json-safe event) 'at (/ (current-inexact-milliseconds) 1000.0)))
  (define file (history-file conversation))
  (make-directory* (path-only file))
  (with-output-to-file file #:exists 'append
    (lambda () (display (jsexpr->string stamped)) (newline)))
  stamped)

;; The events of a conversation, oldest first. A line that is not a
;; complete JSON object (an interrupted write) is skipped. A rewind
;; marker cuts the events before it down to its count and is not
;; itself part of the conversation.
(define (history-load conversation)
  (define file (history-file conversation))
  (if (file-exists? file)
      (let loop ([lines (file->lines file)] [kept '()])
        (cond [(null? lines) (reverse kept)]
              [else
               (define line (car lines))
               (define e (and (not (string=? (string-trim line) ""))
                              (with-handlers ([exn:fail? (lambda (_) #f)])
                                (define v (string->jsexpr line))
                                (and (hash? v) v))))
               (cond [(not e) (loop (cdr lines) kept)]
                     [(equal? (hash-ref e 'type #f) "rewind")
                      ;; kept is newest first; the cut counts from the start
                      (loop (cdr lines)
                            (reverse (take (reverse kept) (min (hash-ref e 'keep 0) (length kept)))))]
                     [else (loop (cdr lines) (cons e kept))])]))
      '()))

;; Takes the conversation back to its first `keep` events: what follows
;; is marked as not counting any more. Answers the count kept.
(define (history-rewind! conversation keep)
  (define n (length (history-load conversation)))
  (define k (min (max 0 keep) n))
  (history-append! conversation (hash 'type "rewind" 'keep k))
  k)

;; A second line from the same conversation: a new conversation whose
;; record is a copy of the first `keep` events, title included. Answers
;; the new conversation's id.
(define (history-fork! conversation keep)
  (define events (take (history-load conversation)
                       (min (max 0 keep) (length (history-load conversation)))))
  (define id (format "fork~a" (number->string (inexact->exact (floor (current-inexact-milliseconds))) 16)))
  (define file (history-file id))
  (make-directory* (path-only file))
  (with-output-to-file file
    (lambda ()
      (for ([e (in-list events)])
        (display (jsexpr->string e)) (newline))))
  (define title (history-title conversation))
  (when title (history-rename! id title))
  id)

;; Every conversation that has a history, newest first. The time is the
;; last event's own stamp (ties fall back to the file, then to the name
;; so the order is stable).
(define (history-last-at conversation)
  (define events (history-load conversation))
  (or (and (pair? events) (hash-ref (last events) 'at #f)) +nan.0))

(define (history-entries)
  (define root (current-history-dir))
  (if (directory-exists? root)
      (sort (for/list ([d (in-list (directory-list root))]
                       #:when (and (directory-exists? (build-path root d))
                                   (file-exists? (history-file (path->string d)))))
              (cons (path->string d)
                    (let ([at (history-last-at (path->string d))])
                      (if (real? at) at
                          (file-or-directory-modify-seconds (history-file (path->string d)))))))
            (lambda (a b)
              (or (> (cdr a) (cdr b))
                  (and (= (cdr a) (cdr b)) (string>? (car a) (car b))))))
      '()))

(define (history-conversations) (map car (history-entries)))

;; A title the owner chose lives beside the history as title.txt; empty
;; removes it so the first message names the conversation again.
(define (history-title-file conversation)
  (build-path (current-history-dir) conversation "title.txt"))

(define (history-rename! conversation title)
  (check-conversation-id! 'history-rename! conversation)
  (define file (history-title-file conversation))
  (define t (string-trim title))
  (if (string=? t "")
      (when (file-exists? file) (delete-file file))
      (with-output-to-file file #:exists 'replace (lambda () (display t))))
  t)

(define (history-title conversation)
  (define file (history-title-file conversation))
  (and (file-exists? file) (string-trim (file->string file))))

;; A conversation id is one path segment made of letters, digits, "-" and
;; "_": every operation below joins it to the history directory, so
;; anything with a separator or ".." in it is refused before it reaches
;; the filesystem.
(define (conversation-id? v)
  (and (string? v) (positive? (string-length v)) (string-length v) <= 200
       (regexp-match? #rx"^[A-Za-z0-9_-]+$" v)))

(define (check-conversation-id! who v)
  (unless (conversation-id? v)
    (raise-argument-error who "conversation id" v)))

;; Archive keeps a conversation and takes it out of the lists until it
;; is restored: a marker file beside the history, nothing moved. The
;; record stays, so the owner finds it again under "Archived".
(define (history-archive-file conversation)
  (build-path (current-history-dir) conversation "archived"))

(define (history-archived? conversation)
  (file-exists? (history-archive-file conversation)))

(define (history-archive! conversation [archived #t])
  (check-conversation-id! 'history-archive! conversation)
  (define file (history-archive-file conversation))
  (if archived
      (unless (file-exists? file) (with-output-to-file file (lambda () (void))))
      (when (file-exists? file) (delete-file file)))
  archived)

;; Removes a conversation for good: the directory with its history, title
;; and the engine's working files. There is no undo; the page asks first.
;; Answers #f when there was nothing to remove.
(define (history-delete! conversation)
  (check-conversation-id! 'history-delete! conversation)
  (define from (build-path (current-history-dir) conversation))
  (and (directory-exists? from)
       (begin (delete-directory/files from) #t)))

;; What the sidebar shows for a conversation: its id, a title cut from
;; the first thing the owner wrote, the engine that answered, the agent
;; that was asked (#f for conversations kept before agents were
;; recorded), and when it last changed.
(define history-title-length 40)
(define (history-summary conversation)
  (define events (history-load conversation))
  (define first-user (for/or ([e (in-list events)] #:when (equal? (hash-ref e 'type #f) "user")) e))
  (define text (or (history-title conversation)
                   (if first-user (string-trim (hash-ref first-user 'text "")) "")))
  (define short (if (> (string-length text) history-title-length)
                    (string-append (substring text 0 history-title-length) "…")
                    text))
  (hash 'id conversation
        'title short
        'engine (if first-user (hash-ref first-user 'engine "") "")
        'agent (and first-user (hash-ref first-user 'agent #f))
        'archived (history-archived? conversation)
        'state (cond [(null? events) "idle"]
                     [(equal? (hash-ref (last events) 'type #f) "question") "needs"]
                     [(equal? (hash-ref (last events) 'type #f) "error") "failed"]
                     [else "idle"])))
