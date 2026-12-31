#lang racket/base

;; Node workspace scoping, owner opt-in sharing, name prefix stripping and
;; duplicate-name suffixing, over the self-hosted server on a temporary root.

(require json
         rackunit
         racket/file
         racket/list
         racket/port
         racket/string
         racket/tcp
         "../troupe/core/accounts.rkt"
         "../troupe/core/node-server.rkt"
         "../server.rkt")

(define port 8862)
(define root (make-temporary-file "troupe-node-share~a" 'directory))

(define-values (url shutdown)
  (parameterize ([troupe-root root])
    (troupe-serve! #:port port)))
(define glaze-token (cadr (regexp-match #px"glaze-token=([a-z0-9]+)" url)))
(define glaze-cookie (string-append "glaze_token=" glaze-token))

(define (request method path body [headers '()] [ua "Mozilla/5.0 (iPhone) Safari/605"])
  (define payload (if body (string->bytes/utf-8 (jsexpr->string body)) #""))
  (define-values (in out) (tcp-connect "127.0.0.1" port))
  (fprintf out "~a ~a HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\nUser-Agent: ~a\r\nContent-Type: application/json; charset=utf-8\r\nContent-Length: ~a\r\n~a\r\n\r\n"
           method path ua (bytes-length payload)
           (string-join (map (lambda (h) (format "~a: ~a" (car h) (cdr h))) headers) "\r\n"))
  (write-bytes payload out)
  (close-output-port out)
  (define text (port->string in))
  (close-input-port in)
  text)

(define (status text) (cadr (regexp-match #px"HTTP/1\\.1 (\\d+)" text)))
(define (jtext text)
  (define m (regexp-match #px"\r\n\r\n(.*)$" text))
  (and m (with-handlers ([exn:fail? (lambda (_) #f)]) (string->jsexpr (cadr m)))))
(define (post path body [headers '()] [ua "Mozilla/5.0"])
  (jtext (request "POST" path body headers ua)))

(define (login name password [ua "Mozilla/5.0"])
  (define text (request "POST" "/api/account/login" (hash 'name name 'password password)
                        (list (cons "Cookie" glaze-cookie)) ua))
  (or (for/or ([m (in-list (regexp-match* #px"troupe_session=([0-9a-f]+)" text))])
        (cadr (regexp-match #px"=([0-9a-f]+)" m)))
      #f))

(define (session-headers token)
  (list (cons "Cookie" glaze-cookie) (cons "X-Troupe-Session" token)))

(define engines (list (hasheq 'id "claude-code" 'name "Claude Code" 'installed #t)))

;; Claim the admin, then invite Alice.
(define claim (post "/api/account/claim" (hash 'name "主人" 'password "owner-pass-123")
                    (list (cons "Cookie" glaze-cookie))))
(check-true (hash-ref claim 'ok #f) (format "~s" claim))
(define admin (login "主人" "owner-pass-123"))
(define admin-node (login "主人" "owner-pass-123" "troupe-node/windows"))
(define created (post "/api/accounts/create" (hash 'name "Alice" 'password "alice-pass-123")
                      (session-headers admin)))
(check-true (hash-ref created 'ok #f))
(define alice (login "Alice" "alice-pass-123"))
(define alice-node (login "Alice" "alice-pass-123" "troupe-node/windows"))
(define alice-node2 (login "Alice" "alice-pass-123" "troupe-node/linux"))

;; The admin registers a node in the default workspace.
(define reg-a (post "/api/node/register" (hash 'name "MacBook Pro" 'platform "macos" 'engines engines)
                    (session-headers admin-node)))
(check-true (hash-ref reg-a 'ok #f) (format "~s" reg-a))
(define node-a (hash-ref reg-a 'nodeId))

(define nodes-admin (post "/api/nodes" #f (session-headers admin)))
(define rec-a (for/or ([n (in-list (hash-ref nodes-admin 'nodes))]
                       #:when (equal? (hash-ref n 'nodeId) node-a)) n))
(check-equal? (hash-ref rec-a 'workspace) "default")
(check-false (hash-ref rec-a 'shared #f))

;; Before sharing, Alice cannot see the admin's node engine.
(define (engine-visible? token node-id)
  (for/or ([e (in-list (hash-ref (post "/api/engines" #f (session-headers token)) 'engines '()))])
    (and (equal? (hash-ref e 'nodeId "") node-id) #t)))
(check-false (engine-visible? alice node-a))

;; The admin shares the node; Alice then sees its engine.
(define share (post "/api/nodes/share" (hash 'nodeId node-a 'shared #t) (session-headers admin)))
(check-true (hash-ref share 'ok #f))
(check-equal? (hash-ref (hash-ref share 'node) 'shared) #t)
(check-true (engine-visible? alice node-a))

;; Alice registers her own node with the same name: it gets a suffix inside
;; the same workspace.
(define reg-b (post "/api/node/register" (hash 'name "MacBook Pro" 'platform "windows" 'engines engines)
                    (session-headers alice-node)))
(check-true (hash-ref reg-b 'ok #f))
(define node-b (hash-ref reg-b 'nodeId))
(define nodes-alice (post "/api/nodes" #f (session-headers alice)))
(define rec-b (for/or ([n (in-list (hash-ref nodes-alice 'nodes))]
                       #:when (equal? (hash-ref n 'nodeId) node-b)) n))
(check-equal? (hash-ref rec-b 'name) "MacBook Pro (2)")

;; A legacy "<Platform> · <hostname>" name is reduced to the plain hostname.
(define reg-c (post "/api/node/register" (hash 'name "Windows · DESKTOP-9" 'platform "windows" 'engines engines)
                    (session-headers alice-node2)))
(define node-c (hash-ref reg-c 'nodeId))
(define nodes-all (post "/api/nodes" #f (session-headers admin)))
(define rec-c (for/or ([n (in-list (hash-ref nodes-all 'nodes))]
                       #:when (equal? (hash-ref n 'nodeId) node-c)) n))
(check-equal? (hash-ref rec-c 'name) "DESKTOP-9")

;; Re-registering with the saved nodeId hint keeps the current name.
(define reg-hint (post "/api/node/register"
                       (hash 'name "MacBook Pro" 'platform "windows" 'engines engines 'nodeId node-b)
                       (session-headers alice-node)))
(check-equal? (hash-ref reg-hint 'nodeId) node-b)
(define nodes-hint (post "/api/nodes" #f (session-headers alice)))
(define rec-hint (for/or ([n (in-list (hash-ref nodes-hint 'nodes))]
                          #:when (equal? (hash-ref n 'nodeId) node-b)) n))
(check-equal? (hash-ref rec-hint 'name) "MacBook Pro (2)")

;; A node record loaded from disk carries no token (the token lives only in
;; memory): closing such an offline node must succeed, not raise.
(nodes-reload!)
(define close-offline (post "/api/nodes/close" (hash 'nodeId node-c) (session-headers alice)))
(check-true (hash-ref close-offline 'ok #f) (format "~s" close-offline))
(check-false (for/or ([n (in-list (hash-ref close-offline 'nodes))]
                      #:when (equal? (hash-ref n 'nodeId) node-c)) #t))
(define close-again (post "/api/nodes/close" (hash 'nodeId node-c) (session-headers alice)))
(check-equal? (hash-ref close-again 'error) "no-such-node")
(define close-missing (post "/api/nodes/close" (hash 'nodeId "n_missing") (session-headers alice)))
(check-equal? (hash-ref close-missing 'error) "no-such-node")
(define close-online (post "/api/nodes/close" (hash 'nodeId node-a) (session-headers admin)))
(check-true (hash-ref close-online 'ok #f) (format "~s" close-online))

(delete-directory/files root)
(shutdown)
