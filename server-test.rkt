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
         (only-in "troupe/core/agents.rkt" current-agents-file)
         "server.rkt")

(define port 8791)
;; The roster the agent operations below write lives in a temporary
;; file, never in the owner's.
(define agents-file (build-path (find-system-path 'temp-dir)
                               (format "troupe-server-test-agents-~a" (current-process-milliseconds))))
;; The agent operations below write a temporary file, never the
;; owner's; the roster they start from is read, not changed.
(define-values (url shutdown)
  (parameterize ([current-agents-file agents-file])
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

(delete-file agents-file)
(shutdown)

;; Check the real authenticated chat route with isolated settings and a
;; deterministic model. No access to the owner's credentials or repositories.
(require racket/file "troupe/core/delivery.rkt" "troupe/core/ops.rkt"
         "troupe/core/agents.rkt" "troupe/core/history.rkt" "troupe/core/chat.rkt")
(define scratch (make-temporary-file "troupe-intake~a" 'directory))
(parameterize ([delivery-file (build-path scratch "delivery.json")]
               [current-history-dir scratch]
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
  (check-equal? (length (history-load "chat-intake")) 2))
(delete-directory/files scratch)
