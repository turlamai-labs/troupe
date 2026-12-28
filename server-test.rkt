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
