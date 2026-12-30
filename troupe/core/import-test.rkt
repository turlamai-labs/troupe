#lang racket/base

;; Conversations imported from another installation over the API: the two
;; seeded conversations come in, a re-import only takes the new one, a
;; conversation the server already has keeps its own entries, agents are
;; remapped by name, and a batch over the entry limit is refused.

(require json
         racket/file
         racket/port
         racket/string
         racket/tcp
         rackunit
         "accounts.rkt"
         "history.rkt"
         "import-client.rkt"
         "../../server.rkt")

(define port 8796)
(define glaze-token "import-test-token")
(define root (make-temporary-file "troupe-import-test~a" 'directory))

(define-values (_ shutdown)
  (parameterize ([troupe-root root])
    (troupe-serve! #:port port #:token glaze-token)))

;; A JSON POST. `session` is the Troupe session token, sent both as the
;; cookie a browser carries and as the header a token client sends.
;; Answers (values status jsexpr set-cookie).
(define (request method path body [session #f])
  (define payload (if body (string->bytes/utf-8 (jsexpr->string body)) #""))
  (define-values (in out) (tcp-connect "127.0.0.1" port))
  (define cookie (string-append "glaze_token=" glaze-token
                                 (if session (string-append "; troupe_session=" session) "")))
  (define extra (if session (format "X-Troupe-Session: ~a\r\n" session) ""))
  (write-bytes
   (string->bytes/utf-8
    (format "~a ~a HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\nContent-Type: application/json; charset=utf-8\r\nCookie: ~a\r\n~aContent-Length: ~a\r\n\r\n"
            method path cookie extra (bytes-length payload)))
   out)
  (write-bytes payload out)
  (close-output-port out)
  (define text (port->string in))
  (close-input-port in)
  (define status (cadr (regexp-match #px"HTTP/1\\.1 (\\d+)" text)))
  (define j (with-handlers ([exn:fail? (lambda (_) #f)])
              (string->jsexpr (cadr (regexp-match #px"\r\n\r\n(.*)$" text)))))
  (define set-cookie (and (regexp-match #px"Set-Cookie: ([^\r]+)" text)
                          (cadr (regexp-match #px"Set-Cookie: ([^\r]+)" text))))
  (values status j set-cookie))

;; Runs `thunk` against the test installation's default account.
(define (local thunk)
  (parameterize ([troupe-root root])
    (with-account default-account thunk)))

;; Claim the installation, then use the session the claim mints.
(define-values (claim-status claim-body claim-cookie)
  (request "POST" "/api/account/claim" (hasheq 'name "Owner" 'password "owner-pass-123")))
(check-equal? claim-status "200")
(define session (cadr (regexp-match #px"troupe_session=([0-9a-f]+)" claim-cookie)))

;; Without a session the import route is refused, like every account route.
(define-values (anon-status anon-body _c0)
  (request "POST" "/api/import/conversations" (hasheq 'conversations '())))
(check-equal? anon-status "401")
(check-equal? (hash-ref anon-body 'code #f) "account-required")

;; A conversation the server already holds: its own entry must survive
;; an import that names the same id. The imported conversations come from
;; the wire payload below, not from a local seed.
(local (lambda ()
         (history-append! "shared" (hasheq 'type "user" 'text "server-only"))
         (void)))

(define (wire-conversation id title archived agentName entries)
  (hasheq 'id id 'title title 'archived archived 'agentName agentName 'history entries))

(define batch-first
  (list
   (wire-conversation "local-a" "Alpha" #f "助理"
                      (list (hasheq 'type "user" 'text "first A" 'agent "local-x")
                            (hasheq 'type "agent" 'text "reply A")))
   (wire-conversation "local-b" "Beta" #t "Nobody"
                      (list (hasheq 'type "user" 'text "first B" 'agent "local-y")))
   (wire-conversation "shared" #f #f "助理"
                      (list (hasheq 'type "user" 'text "overwrite")))))

;; First import: the two fresh conversations come in; the shared one is
;; skipped and keeps its own entry.
(define-values (s1 b1 _c1)
  (request "POST" "/api/import/conversations" (hasheq 'conversations batch-first) session))
(check-equal? s1 "200")
(check-equal? (hash-ref b1 'ok #f) #t)
(check-equal? (hash-ref b1 'imported 0) 2)
(check-equal? (sort (hash-ref b1 'skipped '()) string<?) (list "shared"))

(local (lambda ()
    (define a (history-load "local-a"))
    (check-equal? (length a) 2)
    (check-equal? (history-title "local-a") "Alpha")
    ;; The local id "local-x" is remapped to the server agent named 助理.
    (check-equal? (hash-ref (car a) 'agent #f) "assistant")
    (check-false (history-archived? "local-a"))
    (define b (history-load "local-b"))
    (check-equal? (length b) 1)
    (check-true (history-archived? "local-b"))
    ;; "Nobody" matches no server agent, so the agent field is dropped.
    (check-false (hash-ref (car b) 'agent #f))
    (define shared (history-load "shared"))
    (check-equal? (length shared) 1)
    (check-equal? (hash-ref (car shared) 'text #f) "server-only")))

;; A third conversation is added on the client side; re-importing
;; everything takes only it, the first two are skipped.
(define batch-second
  (list
   (wire-conversation "local-a" "Alpha" #f "助理"
                      (list (hasheq 'type "user" 'text "first A")))
   (wire-conversation "local-b" "Beta" #t "Nobody"
                      (list (hasheq 'type "user" 'text "first B")))
   (wire-conversation "local-c" #f #f "助理"
                      (list (hasheq 'type "user" 'text "first c")))))

(define-values (s2 b2 _c2)
  (request "POST" "/api/import/conversations" (hasheq 'conversations batch-second) session))
(check-equal? s2 "200")
(check-equal? (hash-ref b2 'imported 0) 1)
(check-equal? (sort (hash-ref b2 'skipped '()) string<?) (list "local-a" "local-b"))

(local (lambda ()
    (check-equal? (length (history-load "local-c")) 1)
    ;; The first conversation was not appended to a second time.
    (check-equal? (length (history-load "local-a")) 2)))

;; A batch over the entry limit is refused wholesale: nothing partial lands.
(define big-entries (for/list ([_ (in-range 2001)]) (hasheq 'type "user" 'text "x")))
(define-values (s3 b3 _c3)
  (request "POST" "/api/import/conversations"
           (hasheq 'conversations (list (wire-conversation "big" #f #f "助理" big-entries)))
           session))
(check-equal? s3 "400")
(check-equal? (hash-ref b3 'code #f) "too-large")

;; The desktop shell route answers 409 when there is no saved server
;; connection in the installation root.
(define-values (s4 b4 _c4)
  (request "POST" "/api/import/local" (hasheq) session))
(check-equal? s4 "409")
(check-equal? (hash-ref b4 'code #f) "not-connected")

;; ---------- the client's request reaches the wire -----------------------------------------

;; A stand-in server records the body the client sends: valid JSON whose
;; batch lists the local conversations.
(define received-body #f)
(define fake-port
  (let ([l (tcp-listen 0 4 #t "127.0.0.1")])
    (define-values (_host p _ip _zero) (tcp-addresses l #t))
    (thread
     (lambda ()
       (define-values (in out) (tcp-accept l))
       (define clen 0)
       (let loop ()
         (define line (read-line in 'any))
         (unless (equal? line "")
           (define m (regexp-match #px"Content-Length: (\\d+)" line))
           (when m (set! clen (string->number (cadr m))))
           (loop)))
       (set! received-body (bytes->jsexpr (read-bytes clen in)))
       (define resp "{\"ok\":true,\"imported\":1,\"skipped\":[]}")
       (fprintf out "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: ~a\r\nConnection: close\r\n\r\n~a"
               (bytes-length (string->bytes/utf-8 resp)) resp)
       (close-output-port out)
       (tcp-close l)))
    p))
;; The client reads its own installation's conversations, not the test
;; server's account: a separate history directory plays that installation.
(define client-work (build-path root "client-work"))
(make-directory* (build-path client-work "local-a"))
(with-output-to-file (build-path client-work "local-a" "history.jsonl")
  (lambda ()
    (display (jsexpr->string (hasheq 'type "user" 'text "first A" 'agent "助理" 'at 1)))
    (newline)))
(define fake-result
  (parameterize ([troupe-root root]
                  [current-history-dir client-work])
    (import-local! #:server (format "http://127.0.0.1:~a" fake-port) #:token "t" #:batch-size 500)))
(check-equal? (hash-ref fake-result 'imported) 1)
(define batch (hash-ref received-body 'conversations #f))
(check-true (and (list? batch) (= (length batch) 1))
            "the batch is a JSON list of the local conversations")

(shutdown)
(delete-directory/files root)
