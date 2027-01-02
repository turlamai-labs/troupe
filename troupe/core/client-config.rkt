#lang racket/base

;; The desktop app as a client of a troupe-server: the saved
;; connection (server, account, device name, node session token) and
;; the node it starts. The token is a session of that account, so the
;; server's Devices page can sign this computer out.
(require json
         net/url
         racket/file
         racket/port
         racket/string
         (only-in "accounts.rkt" troupe-root)
         "node.rkt")

(provide token-status
         token-valid?
         client-config-file
         client-config
         client-connected?
         client-disconnect!
         client-device-name
         client-server-root
         client-page-url
         client-connect!
         save-client!
         client-start-node!
         client-node-status
         current-node
         current-client-navigate)

(define (client-config-file)
  (build-path (troupe-root) "client.json"))

;; The saved connection as a mutable hash, or #f when none is saved.
(define (client-config)
  (define f (client-config-file))
  (and (file-exists? f)
       (with-handlers ([exn:fail? (lambda (_) #f)])
         (define j (string->jsexpr (file->string f)))
         (and (hash? j) j))))

(define (save-client! cfg)
  (make-directory* (troupe-root))
  (display-to-file (jsexpr->string cfg) (client-config-file) #:exists 'replace))

(define (clear-client!)
  (with-handlers ([exn:fail? (lambda (_) (void))])
    (delete-file (client-config-file))))

(define (client-connected?)
  (define cfg (client-config))
  (and cfg (non-empty-string? (hash-ref cfg 'token "")) #t))

;; The label the Devices page shows for this computer: the plain hostname,
;; the domain stripped, else a plain word.
(define (env-first names)
  (for/or ([n (in-list names)])
    (define v (string-trim (or (getenv n) "")))
    (and (non-empty-string? v) v)))

(define (client-device-name)
  (define host (or (env-first '("COMPUTERNAME" "HOSTNAME")) ""))
  (define host-no-domain (if (string=? host "") "" (car (string-split host "."))))
  (if (non-empty-string? host-no-domain)
      host-no-domain
      "Troupe node"))

(define (client-server-root server)
  (string-trim server #rx"/*"))

;; The server's page for the desktop window, marked as the desktop client
;; and carrying the saved session so the page adopts it instead of showing
;; its sign-in form.
(define (client-page-url server)
  (define cfg (client-config))
  (define token (and cfg (hash-ref cfg 'token "")))
  (if (and token (non-empty-string? token))
      (format "~a/?session=~a&client=1" (client-server-root server) token)
      (string-append (client-server-root server) "/?client=1")))

;; Asks the server whether the saved token still opens the account:
;; 'valid, 'invalid (the server answered and refused it), or 'unreachable
;; (no answer: the server may be restarting, so the saved connection stays).
(define (token-status server token)
  (with-handlers ([exn:fail:network? (lambda (_) 'unreachable)]
                  [exn:fail? (lambda (_) 'invalid)])
    (define in (post-pure-port (string->url (string-append (client-server-root server) "/api/account/me"))
                               #""
                               (list (format "X-Troupe-Session: ~a" token)
                                     "Content-Type: application/json")))
    (define body (with-handlers ([exn:fail? (lambda (_) #f)]) (string->jsexpr (port->string in))))
    (close-input-port in)
    (if (and (hash? body) (equal? (hash-ref body 'ok #f) #t)) 'valid 'invalid)))

(define (token-valid? server token) (eq? (token-status server token) 'valid))

;; After a connect the window shows the server's page; the shell
;; installs this (main.rkt and client.rkt own the webview).
(define current-client-navigate (make-parameter #f))

(define current-node (make-parameter #f))

(define (client-node-status)
  (define h (current-node))
  (and h (node-status h)))

(define (stop-node!)
  (define h (current-node))
  (when h
    (with-handlers ([exn:fail? (lambda (_) (void))])
      (node-stop! h)))
  (current-node #f))

;; Starts the node for a saved connection whose token is still valid.
;; Answers #t when the node runs. A token the server later rejects stops
;; the node and clears the saved connection; the hook, when set, brings
;; the connect page back.
(define (client-start-node!)
  (define cfg (client-config))
  (define server (and cfg (hash-ref cfg 'server #f)))
  (define token (and cfg (hash-ref cfg 'token #f)))
  (define hint (and cfg (hash-ref cfg 'nodeId #f)))
  (and server (non-empty-string? (or token ""))
       (begin
         (stop-node!)
         (current-node
          (start-node! #:server server
                       #:token token
                       #:name (hash-ref cfg 'device (client-device-name))
                       #:node-id hint
                       #:on-register
                       (lambda (node-id)
                         (when (non-empty-string? (or node-id ""))
                           (define current (client-config))
                           (when current (save-client! (hash-set current 'nodeId node-id)))))
                       #:on-status
                       (lambda (state _detail)
                         (when (eq? state 'unauthorized)
                           (stop-node!)
                           (clear-client!)
                           (define nav (current-client-navigate))
                           (when nav (nav #f))))))
         #t)))

;; Signs in to the server, saves the connection and starts the node.
;; A failed sign-in raises; the caller answers the page.
(define (client-connect! server name password device)
  (define s (client-server-root server))
  (define token (node-login! s name password))
  (define dev (if (non-empty-string? (string-trim device)) (string-trim device) (client-device-name)))
  ;; Re-connecting to the same server as the same account keeps the node
  ;; id the desktop was given, so the node record (and its name) survives.
  (define before (client-config))
  (define node-id
    (and before
         (equal? (hash-ref before 'server #f) s)
         (equal? (hash-ref before 'name #f) name)
         (hash-ref before 'nodeId #f)))
  (save-client! (make-hasheq
                 (filter values
                  (list (cons 'server s) (cons 'name name) (cons 'device dev) (cons 'token token)
                        (and node-id (cons 'nodeId node-id))))))
  (client-start-node!)
  (define nav (current-client-navigate))
  (when nav (nav s))
  token)

;; Ends the node and forgets the server.
(define (client-disconnect!)
  (stop-node!)
  (clear-client!)
  (define nav (current-client-navigate))
  (when nav (nav #f)))
