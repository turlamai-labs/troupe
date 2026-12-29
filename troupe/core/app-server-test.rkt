#lang racket/base

;; The loopback server and a tool call end to end: an app's page is
;; served on the loopback origin, its API is forwarded to its backend
;; with the app's token, a backend's callback is refused without the
;; token, and an agent calls a tool through the operation table.

(require json
         keel/error
         keel/operation
         rackunit
         racket/file
         racket/list
         racket/path
         racket/string
         racket/tcp
         (only-in "history.rkt" current-history-dir)
         (only-in "agents.rkt" current-agents-file)
         (only-in "apps.rkt" current-apps-file apps-reset! application-id)
         "net.rkt"
         "ops.rkt"
         "app-backends.rkt"
         "app-server.rkt")

(define root (make-temporary-file "troupe-appsrv-~a" 'directory))
;; The operations read the owner's roster by default; the test starts
;; from the fresh-install roster and any change goes to a file of its own.
(roster-reset!)
(current-agents-file (build-path root "agents.json"))
(define site (build-path root "c1" "site"))
(make-directory* (build-path site "sub"))

(define backend-src
  "#lang racket/base
(require racket/tcp json racket/string)
(define l (tcp-listen (string->number (getenv \"PORT\")) 4 #t \"127.0.0.1\"))
(let loop ()
  (define-values (in out) (tcp-accept l))
  (thread (lambda ()
    (define head
      (let loop ([acc \"\"])
        (define l (read-line in))
        (if (or (eof-object? l) (string=? (string-trim l) \"\")) acc (loop (string-append acc l \"\\n\")))))
    (define (field name)
      (define m (regexp-match (pregexp (format \"(?i:~a):[ ]*(\\\\S+)\" name)) head))
      (and m (cadr m)))
    (define n (string->number (or (field \"Content-Length\") \"0\")))
    (define body (string->jsexpr (if (positive? n) (bytes->string/utf-8 (read-bytes n in)) \"{}\")))
    (define token (field \"X-Troupe-App-Token\"))
    (define ok (and token (string=? token (getenv \"TROUPE_APP_TOKEN\"))))
    (define answer
      (if (not ok) (hash 'error \"bad token\")
          (hash 'text (format \"~a saw ~a with ~a\" (hash-ref body 'tool) (hash-ref (hash-ref body 'arguments (hash)) 'q \"\") (getenv \"APP_ID\"))
                'structuredContent (hash 'tool (hash-ref body 'tool)))))
    (define j (jsexpr->string answer))
    (fprintf out \"HTTP/1.1 ~a ~a\\r\\nContent-Type: application/json\\r\\nContent-Length: ~a\\r\\nConnection: close\\r\\n\\r\\n~a\"
             (if ok \"200\" \"403\") (if ok \"OK\" \"Forbidden\") (bytes-length (string->bytes/utf-8 j)) j)
    (close-input-port in) (close-output-port out)))
  (loop))
")

(with-output-to-file (build-path site "index.html") (lambda () (display "<p>hello</p>")))
(with-output-to-file (build-path site "sub" "page.html") (lambda () (display "<p>sub</p>")))
(with-output-to-file (build-path site "sub" "index.html") (lambda () (display "<p>sub index</p>")))
(with-output-to-file (build-path site "server.rkt") (lambda () (display backend-src)))
(with-output-to-file (build-path site "troupe.json")
  (lambda ()
    (display (json-encode (hash "links" (list (hash "target" "#/sub/page.html" "describe" "Sub"))
                                 "tools" (list (hash "name" "echo" "description" "Echo a query"
                                                    "input_schema" (hash "type" "object" "properties" (hash "q" (hash "type" "string")) "required" (list "q"))
                                                    "endpoint" "api/echo")))))))
(define windows (eq? (system-type 'os) 'windows))
(with-output-to-file (build-path site (if windows "start.cmd" "start.sh"))
  (lambda ()
    (display (if windows "@echo off\r\nracket \"%~dp0server.rkt\"\r\n"
                  "#!/bin/sh\nexec racket \"$(dirname \"$0\")/server.rkt\"\n"))))

(define (ok-value name [input (hash)])
  (define result (call-operation troupe-operations name input))
  (unless (call-result-ok? result) (eprintf "~a failed: ~s\n" name (call-result-value result)))
  (check-true (call-result-ok? result) name)
  (call-result-value result))

(define (request method path [headers '()] [body #f])
  (define answer (http-request method "127.0.0.1" (app-server-port) path (make-hash (cons (cons "Host" (format "127.0.0.1:~a" (app-server-port))) headers)) body))
  (list (first answer) (third answer)))

(define (request-as method path host [body #f])
  (define answer (http-request method "127.0.0.1" (app-server-port) path (make-hash (list (cons "Host" host))) body))
  (list (first answer) (third answer)))

(parameterize ([current-history-dir root]
               [current-backends-dir (build-path root "state")])
  (test-case "a path names a file inside the app, or nothing"
    (check-equal? (path->string (file-name-from-path (static-path site "index.html"))) "index.html")
    (check-equal? (path->string (file-name-from-path (static-path site "sub/page.html"))) "page.html")
    (check-equal? (path->string (file-name-from-path (static-path site "sub"))) "index.html")
    (check-false (static-path site "../server.rkt"))
    (check-false (static-path site "a/../index.html"))
    (check-false (static-path site "%2e%2e/index.html"))
    (check-false (static-path site "api/echo"))
    (check-false (static-path site "https://evil.example/x.html"))
    (check-equal? (mime-type "a.html") "text/html; charset=utf-8")
    (check-equal? (mime-type "noext") "application/octet-stream"))

  (test-case "only the loopback host is served"
    (check-true (host-allowed? "127.0.0.1:5000" 5000))
    (check-true (host-allowed? "localhost:5000" 5000))
    (check-false (host-allowed? "evil.example:5000" 5000))
    (check-false (host-allowed? #f 5000)))

  (define apps-file (make-temporary-file "troupe-appsrv-json~a"))
  (parameterize ([current-apps-file apps-file])
    (define origin (start-app-server!))
    (apps-reset!)
    (define app (ok-value "apps.create" (hash "name" "Srv" "agent" "assistant" "conversation" "c1" "from" "site")))
    (define id (hash-ref app "id"))

    (test-case "the page is served on the loopback origin, and nowhere else"
      (define page (request "GET" (format "/apps/~a/" id)))
      (check-equal? (first page) 200)
      (check-true (string-contains? (bytes->string/utf-8 (second page)) "hello"))
      (define sub (request "GET" (format "/apps/~a/sub/page.html" id)))
      (check-equal? (first sub) 200)
      (check-true (string-contains? (bytes->string/utf-8 (second sub)) "sub"))
      (check-equal? (first (request "GET" (format "/apps/~a/../server.rkt" id))) 404)
      (check-equal? (first (request-as "GET" (format "/apps/~a/" id) "evil.example")) 403)
      (check-equal? (first (request "GET" (format "/apps/~a/" id) (list (cons "Origin" "http://evil.example")))) 403)
      (check-equal? (first (request "GET" "/apps/nobody/")) 404))

    (test-case "a tool is listed with its schema and called through the backend"
      (define tools (ok-value "apps.tools" (hash "id" id)))
      (check-equal? (length tools) 1)
      (check-equal? (hash-ref (car tools) "name") "echo")
      (check-equal? (hash-ref (hash-ref (car tools) "inputSchema") "type") "object")
      (define shown (ok-value "apps.get" (hash "id" id)))
      (check-equal? (hash-ref (car (hash-ref shown "links")) "target") "#/sub/page.html")
      (check-equal? (hash-ref (hash-ref shown "backend") "state") "stopped")
      (define r0 (call-operation troupe-operations "apps.call" (hash "id" id "tool" "echo" "arguments" (hash "q" "hi"))))
      (unless (call-result-ok? r0) (printf "backend log:\n~a\n" (backend-log id)) (flush-output))
      (define r (ok-value "apps.call" (hash "id" id "tool" "echo" "arguments" (hash "q" "hi"))))
      (check-equal? (hash-ref r "text") "echo saw hi with srv")
      (check-equal? (hash-ref (hash-ref r "structuredContent") "tool") "echo")
      (check-equal? (hash-ref (ok-value "apps.backend" (hash "id" id)) "state") "running"))

    (test-case "what the schema refuses never reaches the backend; a backend failure is unavailable"
      (define bad (call-operation troupe-operations "apps.call" (hash "id" id "tool" "echo" "arguments" (hash "n" 1))))
      (check-false (call-result-ok? bad))
      (check-equal? (app-error-code (call-result-value bad)) "unavailable")
      (check-true (string-contains? (app-error-message (call-result-value bad)) "input schema"))
      (define missing (call-operation troupe-operations "apps.call" (hash "id" id "tool" "nope" "arguments" (hash))))
      (check-false (call-result-ok? missing))
      (define nobody (call-operation troupe-operations "apps.call" (hash "id" "nope" "tool" "echo" "arguments" (hash))))
      (check-equal? (app-error-code (call-result-value nobody)) "not-found"))

    (test-case "the page's own call is forwarded with the token; a callback needs it"
      (define proxied (request "POST" (format "/apps/~a/api/echo" id)
                               (list (cons "Content-Type" "application/json") (cons "Origin" origin))
                               (json-encode (hash "tool" "echo" "arguments" (hash "q" "page")))))
      (check-equal? (first proxied) 200)
      (check-true (string-contains? (bytes->string/utf-8 (second proxied)) "echo saw page"))
      (check-equal? (first (request "POST" (format "/apps/~a/notify" id) '() "{\"title\":\"x\"}")) 403)
      (define token (app-token! id))
      (check-equal? (first (request "POST" (format "/apps/~a/notify" id)
                                   (list (cons "Content-Type" "application/json") (cons "X-Troupe-App-Token" token))
                                   "{\"title\":\"x\"}"))
                    404)
      (check-equal? (first (request "POST" (format "/apps/~a/agent/agents" id)
                                   (list (cons "X-Troupe-App-Token" token)) "{}"))
                    404))

    (test-case "a backend stops, and is started again by the next call"
      (define stopped (ok-value "apps.backend.stop" (hash "id" id)))
      (check-equal? (hash-ref stopped "state") "stopped")
      (define again (ok-value "apps.call" (hash "id" id "tool" "echo" "arguments" (hash "q" "again"))))
      (check-equal? (hash-ref again "text") "echo saw again with srv")
      (backend-stop! id))
    (stop-app-server!)))
(backends-reset!)
