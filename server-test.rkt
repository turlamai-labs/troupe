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

(delete-file agents-file)
(shutdown)

;; Check the real authenticated chat route with isolated history and the
;; stand-in headless engine. No access to the owner's credentials or engines.
(require racket/file racket/runtime-path "troupe/core/agents.rkt" "troupe/core/history.rkt" "troupe/core/chat.rkt"
         (only-in "troupe/core/ops.rkt" current-agents))
(define-runtime-path fake-headless "troupe/engines/headless-fake-agent.rkt")
(define racket-exe (path->string (find-system-path 'exec-file)))
(define scratch (make-temporary-file "troupe-chat~a" 'directory))
(parameterize ([current-history-dir scratch]
               [current-workspace scratch]
               [current-agents (list (agent "p" "p" "zcode" "chosen" 'idle "" "" #f))]
               [current-launcher (lambda (id) (and (equal? id "zcode") (list racket-exe (path->string fake-headless))))]
               [current-troupe-mcp #f])
  (define-values (address stop) (troupe-serve! #:port (add1 port)))
  (define key (cadr (regexp-match #px"glaze-token=([a-z0-9]+)" address)))
  (define-values (in out) (tcp-connect "127.0.0.1" (add1 port)))
  (define body (jsexpr->bytes (hasheq 'agent "p" 'conversation "chat-route" 'text "hello")))
  (fprintf out "POST /api/chat HTTP/1.1\r\nHost: 127.0.0.1\r\nCookie: glaze_token=~a\r\nContent-Type: application/json\r\nContent-Length: ~a\r\nConnection: close\r\n\r\n" key (bytes-length body))
  (write-bytes body out)
  (flush-output out)
  (define response (port->string in))
  (close-input-port in)
  (close-output-port out)
  (stop)
  (check-true (string-prefix? response "HTTP/1.1 200"))
  (check-true (string-contains? response "fresh"))
  (check-equal? (length (history-load "chat-route")) 2))
(delete-directory/files scratch)
