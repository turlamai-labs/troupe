#lang racket/base

;; The self-hosted service: the same page and API as the desktop shell,
;; reachable over HTTP on the loopback interface, with the one-time
;; token bootstrap and the cookie it mints.

(require json
         net/url
         racket/port
         racket/tcp
         racket/string
         rackunit
         (only-in "troupe/core/version.rkt" app-version)
         "troupe/core/accounts.rkt"
         "server.rkt")

(define port 8791)
;; Everything the routes write lives under a temporary installation
;; root, never in the owner's data directory.
(define root (make-temporary-file "troupe-server-test~a" 'directory))

;; The agent operations below write a roster there, never the owner's.
(define-values (url shutdown)
  (parameterize ([troupe-root root])
    (troupe-serve! #:port port)))
(define token (cadr (regexp-match #px"glaze-token=([a-z0-9]+)" url)))
(define cookie (string-append "glaze_token=" token))

(define (get path [headers '()])
  (define-values (in out) (tcp-connect "127.0.0.1" port))
  (fprintf out "GET ~a HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n~a\r\n"
           path
           (string-join (map (lambda (h) (format "~a: ~a" (car h) (cdr h))) headers) "\r\n"))
  (close-output-port out)
  (define text (port->string in))
  (close-input-port in)
  text)

;; A JSON POST as the page sends it, answered with the parsed body.
;; The body travels as UTF-8 bytes: its length is what the wire carries.
(define (post path body)
  (define payload (string->bytes/utf-8 (jsexpr->string body)))
  (define-values (in out) (tcp-connect "127.0.0.1" port))
  (write-bytes (string->bytes/utf-8
                (format "POST ~a HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\nContent-Type: application/json; charset=utf-8\r\nCookie: ~a\r\nContent-Length: ~a\r\n\r\n"
                        path cookie (bytes-length payload)))
               out)
  (write-bytes payload out)
  (close-output-port out)
  (define text (port->string in))
  (close-input-port in)
  (string->jsexpr (cadr (regexp-match #px"\r\n\r\n(.*)$" text))))

;; The page carries the bridge client so the browser page is live too.
(define index (get "/"))
(check-true (string-contains? index "<script src=\"/glaze/api.js\"></script>"))

;; Without the token the API is closed; with the cookie it opens.
(define denied (get "/api/health"))
(check-true (string-prefix? denied "HTTP/1.1 401"))
(define allowed (get "/api/health" (list (cons "Cookie" (string-append "glaze_token=" token)))))
(check-true (string-prefix? allowed "HTTP/1.1 200"))
(check-true (string-suffix? (string-trim allowed)
                           (format "\"version\":\"~a\"}" app-version)))

;; The bootstrap URL exchanges the token once for the cookie.
(define bootstrap (get (string-append "/?glaze-token=" token)))
(check-true (string-prefix? bootstrap "HTTP/1.1 302"))
(check-true (string-contains? bootstrap "Set-Cookie: glaze_token="))

;; The agent operations in the shape the page sends them: the fields
;; under one "fields" key. The answer carries the agent and the roster
;; the page shows next, or the refusal with its reason.
(define created (post "/api/agents/create"
                      (hash 'fields (hash 'name "走查员" 'engine "doubao" 'model "default"))))
(check-true (hash-ref created 'ok #f) (format "~s" created))
(define walker (hash-ref created 'agent))
(check-equal? (hash-ref walker 'name) "走查员")
(check-true (ormap (lambda (a) (equal? (hash-ref a 'id) (hash-ref walker 'id)))
                   (hash-ref created 'agents)))
(define updated (post "/api/agents/update"
                      (hash 'fields (hash 'id (hash-ref walker 'id) 'name "走查员" 'description "走查用的智能体"))))
(check-true (hash-ref updated 'ok))
(check-equal? (hash-ref (hash-ref updated 'agent) 'description) "走查用的智能体")
(define archived (post "/api/agents/archive" (hash 'id (hash-ref walker 'id))))
(check-true (hash-ref archived 'ok))
(check-true (hash-ref (hash-ref archived 'agent) 'archived))
(check-false (ormap (lambda (a) (equal? (hash-ref a 'id) (hash-ref walker 'id)))
                    (hash-ref archived 'agents)))
;; A page that still sends the fields flat is refused with the reason.
(define flat (post "/api/agents/create" (hash 'name "平铺" 'engine "doubao")))
(check-false (hash-ref flat 'ok #f))

;; Preferences: load and round-trip over HTTP. The settings map must be a
;; valid GValue — the jsexpr? schema rejects a string-keyed hash, which made
;; both /api/settings and /api/settings/save answer "internal error".
(define (pref s k) (or (hash-ref s k #f) (hash-ref s (symbol->string k) #f)))
(define settings-before (post "/api/settings" (hash)))
(check-true (hash-ref settings-before 'ok #f) (format "~s" settings-before))
(define saved (post "/api/settings/save" (hash 'key "notify.quiet" 'value #t)))
(check-true (hash-ref saved 'ok #f) (format "~s" saved))
(check-equal? (pref (hash-ref saved 'settings) 'notify.quiet) #t)
(define settings-after (post "/api/settings" (hash)))
(check-true (hash-ref settings-after 'ok #f) (format "~s" settings-after))
(check-equal? (pref (hash-ref settings-after 'settings) 'notify.quiet) #t)

;; The LAN entry: a proxy on another port forwards to the loopback
;; server with the headers that name the phone rewritten, so the page,
;; the token gate and the cookie behave exactly as on loopback.
(define lan-port (+ port 2))
(define stop-lan (start-lan-proxy! lan-port port))
(define (lan-get path [headers '()])
  (define-values (in out) (tcp-connect "127.0.0.1" lan-port))
  (fprintf out "GET ~a HTTP/1.1\r\nHost: 192.168.1.9:~a\r\nOrigin: http://192.168.1.9:~a\r\nSec-Fetch-Site: same-origin\r\nConnection: close\r\n~a\r\n"
           path lan-port lan-port
           (apply string-append (map (lambda (h) (format "~a: ~a\r\n" (car h) (cdr h))) headers)))
  (close-output-port out)
  (define text (port->string in))
  (close-input-port in)
  text)
(check-true (string-prefix? (lan-get "/") "HTTP/1.1 200"))
(check-true (string-prefix? (lan-get "/api/health") "HTTP/1.1 401"))
(check-true (string-prefix? (lan-get "/api/health" (list (cons "Cookie" (string-append "glaze_token=" token)))) "HTTP/1.1 200"))
(stop-lan)

;; The public entry: the reverse proxy forwards here. Before the claim
;; the capability cookie is the only way in (the printed URL); after it,
;; the account session is the gate: the sign-in routes answer a browser
;; that has never seen the token, and the API still asks for a session.
(define public-port (+ port 3))
(define stop-public (parameterize ([troupe-root root]) (start-public-proxy! public-port port token)))
(define (via-public method path [body #f] [headers '()])
  (define payload (if body (string->bytes/utf-8 (jsexpr->string body)) #""))
  (define-values (in out) (tcp-connect "127.0.0.1" public-port))
  (fprintf out "~a ~a HTTP/1.1\r\nHost: troupe.example\r\nX-Forwarded-Proto: https\r\nConnection: close\r\nContent-Type: application/json\r\nContent-Length: ~a\r\n~a\r\n"
           method path (bytes-length payload)
           (apply string-append (map (lambda (h) (format "~a: ~a\r\n" (car h) (cdr h))) headers)))
  (write-bytes payload out)
  (close-output-port out)
  (define text (port->string in))
  (close-input-port in)
  text)
(define (public-status text) (cadr (regexp-match #px"HTTP/1\\.1 (\\d+)" text)))
(define (public-json text) (string->jsexpr (cadr (regexp-match #px"\r\n\r\n(.*)$" text))))
;; A request head without a Connection header gets one before the blank
;; line, so the body that follows is untouched.
(check-equal? (public-status (via-public "POST" "/api/account/login" (hash 'name "x" 'password "yyyyyyyy"))) "401")
(define claim-text
  (via-public "POST" "/api/account/claim" (hash 'name "主人" 'password "owner-pass-123")
               (list (cons "Cookie" (string-append "glaze_token=" token)))))
(check-equal? (public-status claim-text) "200")
(check-true (string-contains? claim-text "troupe_session="))
(check-true (string-contains? claim-text "; Secure"))
(define wrong (public-json (via-public "POST" "/api/account/login" (hash 'name "主人" 'password "nope-nope-nope"))))
(check-equal? (hash-ref wrong 'code) "bad-credentials")
(define signed-in
  (via-public "POST" "/api/account/login" (hash 'name "主人" 'password "owner-pass-123")))
(check-equal? (public-status signed-in) "200")
(check-true (string-contains? signed-in "; Secure"))
(define session (cadr (regexp-match #px"troupe_session=([a-f0-9]+)" signed-in)))
;; The desktop window hands a saved session to the page: the page adopts
;; it and the cookie carries it; an unknown session is refused.
(define adopted (via-public "POST" "/api/account/adopt" (hash 'token session)))
(check-equal? (public-status adopted) "200")
(check-true (string-contains? adopted "troupe_session="))
(check-equal? (public-status (via-public "POST" "/api/account/adopt" (hash 'token "no-such-session"))) "401")

;; An application page is served through the public entry for a signed-in
;; member only; the app server behind it answers for the app itself.
(check-equal? (public-status (via-public "GET" "/apps/30/")) "401")
(check-equal? (public-status (via-public "GET" "/apps/nobody/" #f (list (cons "Cookie" (string-append "troupe_session=" session))))) "404")
(define no-session (public-json (via-public "POST" "/api/agents")))
(check-equal? (hash-ref no-session 'code) "account-required")
(define with-session (public-json (via-public "POST" "/api/agents" #f (list (cons "X-Troupe-Session" session)))))
(check-true (hash-ref with-session 'ok #f))

;; Regression: a POST whose body arrives in several writes after the head
;; must be relayed to the upstream output port. Before the fix the up-pump
;; wrote to the upstream input port, the body never arrived, and the
;; request hung to the body timeout. Send a body larger than one read,
;; split with a delay between chunks, and require a fast answer.
(define big-payload
  (string->bytes/utf-8
   (jsexpr->string
    (hash 'name "主人" 'password "x"
          'padding (make-string 12000 #\a)))))
(define (post-split path payload headers)
  (define-values (in out) (tcp-connect "127.0.0.1" public-port))
  (define head
    (string->bytes/utf-8
     (format "POST ~a HTTP/1.1\r\nHost: troupe.example\r\nConnection: close\r\nContent-Type: application/json\r\nContent-Length: ~a\r\n~a\r\n"
             path (bytes-length payload)
             (apply string-append (map (lambda (h) (format "~a: ~a\r\n" (car h) (cdr h))) headers)))))
  (write-bytes head out)
  (flush-output out)
  ;; First chunk in one write, a gap, then the rest in small pieces.
  (write-bytes (subbytes payload 0 1024) out)
  (flush-output out)
  (sleep 0.3)
  (let loop ([start 1024])
    (when (< start (bytes-length payload))
      (define end (min (+ start 1500) (bytes-length payload)))
      (write-bytes (subbytes payload start end) out)
      (flush-output out)
      (loop end)))
  (close-output-port out)
  (define text (port->string in))
  (close-input-port in)
  text)
(define t0 (current-inexact-monotonic-milliseconds))
(define split-text (post-split "/api/account/login" big-payload '()))
(define split-ms (- (current-inexact-monotonic-milliseconds) t0))
(check-true (< split-ms 5000) (format "split-body request took ~a ms" (round split-ms)))
(check-equal? (public-status split-text) "401")
(stop-public)

(delete-directory/files root)
(shutdown)

;; Check the real authenticated chat route with isolated settings and a
;; deterministic model. No access to the owner's credentials or repositories.
(require racket/file "troupe/core/delivery.rkt" "troupe/core/ops.rkt"
         "troupe/core/agents.rkt" "troupe/core/history.rkt" "troupe/core/chat.rkt")
(define scratch (make-temporary-file "troupe-intake~a" 'directory))
(parameterize ([troupe-root scratch]
               [current-agents
                (for/list ([id '("p" "d" "r")])
                  (agent id id "test" "chosen" 'idle "" "" #f))]
               [current-turn
                (lambda (_engine _conversation _prompt)
                  (jsexpr->string
                   (hasheq 'title "draft-only" 'goal "test" 'tasks '("step")
                           'criteria '("restart") 'decision "")))]
               [current-launcher (lambda (_) (list "stand-in"))]
               [current-delivery-command (lambda _ (error 'test "unexpected external operation"))])
  (with-account default-account
    (lambda ()
  (call-with-output-file (delivery-file)
    (lambda (out)
      (write-json (hasheq 'account "owner" 'repo "owner/demo" 'inbox "p" 'scope "contract"
                          'files '("lib.rkt") 'checks '("ci")
                          'roles (hasheq 'planner "p" 'developer "d" 'repair "d" 'reviewer "r")) out)))
  (define-values (address stop) (troupe-serve! #:port (add1 port)))
  (define key (cadr (regexp-match #px"glaze-token=([a-z0-9]+)" address)))
  (define-values (in out) (tcp-connect "127.0.0.1" (add1 port)))
  (define body (jsexpr->bytes (hasheq 'agent "p" 'conversation "chat-intake" 'text "help me plan")))
  (fprintf out "POST /api/chat HTTP/1.1\r\nHost: 127.0.0.1\r\nCookie: glaze_token=~a\r\nContent-Type: application/json\r\nContent-Length: ~a\r\nConnection: close\r\n\r\n" key (bytes-length body))
  (write-bytes body out)
  (flush-output out)
  (define response (port->string in))
  (close-input-port in)
  (close-output-port out)
  (stop)
  (check-true (string-prefix? response "HTTP/1.1 200"))
  (check-true (string-contains? response "draft-only"))
  (check-equal? (length (history-load "chat-intake")) 2))))
;; An app build answers its own permission request: the first allow option
;; wins, an allow option without an id falls back to its kind, and a
;; request with no allow option is refused (nothing is picked).
(check-equal? (allow-build (hash 'options (list (hash 'optionId "deny" 'kind "other") (hash 'optionId "a1" 'kind "allow_once")))) "a1")
(check-equal? (allow-build (hash 'options (list (hash 'optionId "" 'kind "allow_always")))) "allow_always")
(check-false (allow-build (hash 'options (list (hash 'optionId "x" 'kind "other")))))
(check-false (allow-build (hash)))
(delete-directory/files scratch)
