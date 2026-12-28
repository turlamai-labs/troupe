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
         "server.rkt")

(define port 8791)
(define-values (url shutdown) (troupe-serve! #:port port))
(define token (cadr (regexp-match #px"glaze-token=([a-z0-9]+)" url)))

(define (get path [headers '()])
  (define-values (in out) (tcp-connect "127.0.0.1" port))
  (fprintf out "GET ~a HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n~a\r\n"
           path
           (string-join (map (lambda (h) (format "~a: ~a" (car h) (cdr h))) headers) "\r\n"))
  (close-output-port out)
  (define text (port->string in))
  (close-input-port in)
  text)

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
