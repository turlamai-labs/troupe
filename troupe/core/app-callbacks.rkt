#lang racket/base

;; What a running application may ask of Troupe, through the loopback
;; server's `/apps/<id>/agent/…` and `/apps/<id>/notify` (app-server
;; checks the app's token first). Close to Octopus's agent API, so a
;; backend written for either needs little change:
;;
;;   GET    agent/agents                 who the app may address
;;   GET    agent/conversations          this app's conversations
;;   GET    agent/conversations/<id>     one with its messages
;;   DELETE agent/conversations/<id>
;;   POST   agent/ask                    one question, one answer
;;   GET    notify                       may it tell the person now
;;   POST   notify                        tell the person (title, body?, quiet?)
;;
;; An app's conversations live in the same history as the owner's,
;; under ids of their own (`app-<id>-…`), so the sidebar shows them
;; and the app can only ever see its own. Nothing here knows which
;; engine answers or how a notification reaches a device: the shell
;; supplies both.

(require json
         racket/format
         racket/list
         racket/string
         "app-server.rkt"
         (only-in "history.rkt" history-load history-summary history-delete! history-title current-history-dir)
         (only-in "chat.rkt" chat-turn!))

(provide make-agent-api
         app-conversation-prefix
         app-conversation?
         notify-hourly-cap
         notify-status
         make-app-notify!)

;; How many times one app may tell the person in an hour; a watch with
;; a broken condition cannot ring a phone all night.
(define notify-hourly-cap 10)
(define title-max 120)
(define body-max 400)

;; ---------- conversations ----------------------------------------------------------------

(define (app-conversation-prefix id) (format "app-~a-" id))

;; Whether a conversation belongs to this app: ids are names, and a
;; conversation is this app's when its id carries the app's prefix.
(define (app-conversation? id conversation)
  (and (string? conversation)
       (string-prefix? conversation (app-conversation-prefix id))
       (not (string-contains? conversation "/"))
       (not (string-contains? conversation ".."))))

(define (conversation-messages conversation)
  (for/list ([e (in-list (history-load conversation))]
            #:when (member (hash-ref e 'type #f) '("user" "agent")))
    (hash 'role (if (equal? (hash-ref e 'type #f) "user") "user" "assistant")
          'text (hash-ref e 'text ""))))

;; The answer an agent gave: the last agent message of the turn.
(define (last-agent-text conversation)
  (define events (history-load conversation))
  (define last (for/or ([e (in-list (reverse events))] #:when (equal? (hash-ref e 'type #f) "agent")) e))
  (if last (hash-ref last 'text "") ""))

(define (app-error status message) (raise (exn:fail:app-callback message (current-continuation-marks) status)))

;; ---------- the agent API ------------------------------------------------------------------
;; run-turn!: (engine conversation prompt) -> result. roster: () -> list
;; of agents (id, name, description) the app may address.
(define (make-agent-api run-turn! roster)
  (lambda (id method path value)
    (define parts (filter (lambda (s) (positive? (string-length s))) (string-split path "/")))
    (define (own? c) (app-conversation? id c))
    (define route (string-join parts "/"))
    (cond [(and (string=? method "GET") (member route '("" "agents")))
           (map (lambda (a) (hash 'id (hash-ref a 'id) 'name (hash-ref a 'name) 'description (hash-ref a 'description)))
                (roster))]
          [(and (string=? method "GET") (string=? route "conversations"))
           (for/list ([c (in-list (all-conversations))] #:when (own? c))
             (define s (history-summary c))
             (hash 'id c 'title (hash-ref s 'title "") 'state (hash-ref s 'state "idle")))]
          [(and (string=? method "GET") (string-prefix? route "conversations/"))
           (define cid (substring route 14))
           (unless (own? cid) (app-error 404 "no such conversation"))
           (hash 'id cid 'title (or (history-title cid) "") 'messages (conversation-messages cid))]
          [(and (string=? method "DELETE") (string-prefix? route "conversations/"))
           (define cid (substring route 14))
           (unless (own? cid) (app-error 404 "no such conversation"))
           (hash 'deleted (and (history-delete! cid) #t))]
          [(and (string=? method "POST") (string=? route "ask"))
           (define prompt (hstr value 'prompt))
           (unless (and (string? prompt) (positive? (string-length (string-trim prompt))))
             (app-error 400 "prompt is required"))
           (define agents (roster))
           (unless (pair? agents) (app-error 400 "no agent to ask"))
           (define wanted (hstr value 'agent))
           (define agent (or (for/first ([a (in-list agents)] #:when (equal? (hash-ref a 'id) wanted)) a)
                             (car agents)))
           (define conversation (or (hstr value 'conversation) ""))
           (unless (or (string=? conversation "") (own? conversation))
             (app-error 400 "conversation is not this app's"))
           (define c (if (string=? conversation "") (new-conversation id) conversation))
           (run-turn! (hash-ref agent 'id) c prompt)
           (hash 'conversation c 'agent (hash-ref agent 'id) 'text (last-agent-text c))]
          [else (app-error 404 "no such route")])))

(define (all-conversations)
  (define root (current-history-dir))
  (if (directory-exists? root)
      (sort (for/list ([d (in-list (directory-list root))]
                       #:when (and (directory-exists? (build-path root d))
                                   (file-exists? (build-path root d "history.jsonl"))))
                     (path->string d))
            string>?)
      '()))

;; A conversation id no other conversation of this app has: the moment in
;; milliseconds, stepped forward while that id is already taken (two asks
;; inside one millisecond would otherwise share a conversation).
(define (new-conversation id)
  (define prefix (app-conversation-prefix id))
  (let loop ([ms (inexact->exact (floor (current-inexact-milliseconds)))])
    (define c (format "~a~a" prefix (number->string ms)))
    (if (member c (all-conversations))
        (loop (add1 ms))
        c)))

;; A field of decoded JSON, whose keys are symbols or strings.
(define (hget v key [default #f])
  (define k (if (string? key) (string->symbol key) key))
  (cond [(not (hash? v)) default]
        [(hash-has-key? v k) (hash-ref v k)]
        [(hash-has-key? v key) (hash-ref v key)]
        [else default]))

;; A string field of decoded JSON (symbol or string keys).
(define (hstr v key [default #f])
  (define x (hget v key default))
  (if (string? x) x default))

;; ---------- notifications -------------------------------------------------------------------

;; The hour's count for one app, kept for this run of Troupe only.
(define notify-counts (make-hash))

(define (recent id now)
  (filter (lambda (at) (> at (- now 3600))) (hash-ref notify-counts id '())))

;; Whether the app may tell the person now, and how many more this hour.
(define (notify-status id)
  (define n (length (recent id (current-seconds))))
  (hash 'allowed (< n notify-hourly-cap) 'remaining (max 0 (- notify-hourly-cap n)) 'hourlyCap notify-hourly-cap))

;; sink!: (title body) shows it somewhere. quiet: the app asks not to
;; disturb; the shell decides what that means. Answers what happened.
(define (make-app-notify! sink!)
  (lambda (id method value)
    (cond [(string=? method "GET") (notify-status id)]
          [else
           (define title (string-trim (hstr value 'title "")))
           (define body (string-trim (hstr value 'body "")))
           (when (or (<= (string-length title) 0) (> (string-length title) title-max) (> (string-length body) body-max))
             (app-error 400 (format "title up to ~a characters, body up to ~a" title-max body-max)))
           (define st (notify-status id))
           (if (not (hash-ref st 'allowed))
               (hash 'shown #f 'reason "hourly cap" 'remaining 0)
               (begin
                 (hash-set! notify-counts id (cons (current-seconds) (recent id (current-seconds))))
                 (sink! title body (eq? #t (hget value 'quiet)))
                 (hash 'shown #t 'remaining (hash-ref (notify-status id) 'remaining))))])))
