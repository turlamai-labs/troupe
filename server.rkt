#lang racket/base

;; Troupe self-hosted service: the same page and the same API as the
;; desktop shell, served over HTTP on the loopback interface. The first
;; slice runs wherever Racket and glaze are installed (the engine module
;; still requires glaze); packaging a headless server is a later step.
;;
;; `racket server.rkt --lan [port]` additionally listens on every
;; interface (port+1) for a phone on the same network: a small proxy
;; forwards each request to the loopback server with the headers that
;; say "local, same origin" rewritten, so the loopback server's checks
;; hold and the one-time token stays the only way in.

;; `racket server.rkt --public [port]` is the server deployment: a
;; second listener on 127.0.0.1 (port+1) that a reverse proxy on the same
;; machine forwards to. The proxy keeps X-Forwarded-Proto, so session
;; cookies get Secure when the outside spoke HTTPS.

(require glaze/server
         racket/udp
         racket/format
         racket/random
         racket/runtime-path
         racket/string
         racket/tcp
         racket/list
         (only-in "troupe/core/accounts.rkt" accounts-load session-account session-cookie-name)
         (only-in "troupe/core/app-server.rkt" app-server-port)
         "shared/engine/main.rkt")

(define-runtime-path public "public")

(provide troupe-serve! start-lan-proxy! start-public-proxy! lan-address rewrite-head)

;; The page directory: next to the program (portable and installer
;; layouts), or Contents/Resources/public when the program sits inside a
;; macOS bundle's Contents/MacOS.
(define (page-dir)
  (define in-bundle (build-path public 'up "Resources" "public"))
  (if (and (not (directory-exists? public)) (directory-exists? in-bundle))
      in-bundle
      public))

;; A fresh token on every start: whoever can read this process's output
;; (or the URL it printed) is the owner. The browser exchanges it once for
;; an HttpOnly cookie, so the token itself never reaches the page's script.
(define (random-token)
  (define digits "0123456789abcdefghijklmnopqrstuvwxyz")
  (list->string (for/list ([b (in-bytes (crypto-random-bytes 32))])
                 (string-ref digits (modulo b 36)))))

;; Starts the service. Returns (values url shutdown): the URL to open
;; (it carries the one-time bootstrap token) and a procedure that stops
;; the server.
(define (troupe-serve! #:port [port 8087] #:token [given-token #f])
  (define token (or given-token (random-token)))
  (define-values (p shutdown)
    (start-server #:public-dir (page-dir)
                  #:api api
                  #:port port
                  #:api-token token))
  (values (format "http://127.0.0.1:~a/?glaze-token=~a" p token) shutdown))

;; ---- LAN entry --------------------------------------------------------------
;; The machine's own address on the network, or #f when it has none
;; (no interface, or only IPv6).
(define (lan-address)
  (with-handlers ([exn:fail? (lambda (_) #f)])
    ;; No packet leaves: a connected UDP socket only asks the system
    ;; which interface it would use, and that is the LAN address.
    (define a #f)
    (define s (udp-open-socket))
    (dynamic-wind void
                  (lambda ()
                    (udp-connect! s "223.5.5.5" 53)
                    (set! a (car (call-with-values (lambda () (udp-addresses s)) list))))
                  (lambda () (udp-close s)))
    (and (string? a) (not (string-prefix? a "0.0.0.0")) a)))
(define head-end #"\r\n\r\n")

;; Reads one request head (up to the blank line); the bytes after it
;; are returned separately because a TCP port cannot be unread. The head
;; may arrive in several reads, so a partial head keeps accumulating
;; instead of failing on a missing blank line.
(define (read-head in)
  (define buf (make-bytes 8192))
  (let loop ([acc '()])
    (define n (read-bytes-avail! buf in))
    (if (eof-object? n)
        (values (apply bytes-append (reverse acc)) #"")
        (let* ([so-far (apply bytes-append (append (reverse acc) (list (subbytes buf 0 n))))]
               [m (regexp-match-positions head-end so-far)])
          (if m
              (values (subbytes so-far 0 (cdar m)) (subbytes so-far (cdar m)))
              (loop (cons (subbytes buf 0 n) acc)))))))

;; The loopback server is addressed as 127.0.0.1 and treats any other
;; origin as a cross-site page; the proxy speaks for the phone, which
;; has already shown the token, so it names the loopback instead.
;; `glaze-token`, when given, is added as the capability cookie to a
;; request that carries none: the public entry uses it once the
;; installation is claimed, so the account session is the only gate a
;; member has to pass (the install token stays the way to claim).
(define (rewrite-head head target-port [glaze-token #f])
  (define local (format "127.0.0.1:~a" target-port))
  (define with-host
    (regexp-replace* #rx#"(?im:^Host:[^\r\n]*)" head (string->bytes/utf-8 (format "Host: ~a" local))))
  (define with-origin
    (regexp-replace* #rx#"(?im:^Origin:[^\r\n]*)" with-host (string->bytes/utf-8 (format "Origin: http://~a" local))))
  (define with-site
    (regexp-replace* #rx#"(?im:^Sec-Fetch-Site:[^\r\n]*)" with-origin #"Sec-Fetch-Site: same-origin"))
  ;; The request head without its final blank line, so a header can be
  ;; added before it.
  (define bare
    (subbytes with-site 0 (- (bytes-length with-site) 2)))
  (define with-token
    (cond
      [(not glaze-token) bare]
      [(regexp-match? #rx#"(?im:^Cookie:[^\r\n]*glaze_token=)" bare) bare]
      [(regexp-match? #rx#"(?im:^Cookie:)" bare)
       (regexp-replace* #rx#"(?im:^Cookie: ([^\r\n]*))" bare
                        (string->bytes/utf-8 (format "Cookie: \\1; glaze_token=~a" glaze-token)))]
      [else (bytes-append bare (string->bytes/utf-8 (format "Cookie: glaze_token=~a\r\n" glaze-token)))]))
  ;; Every branch above ends with one CRLF, so the blank line is one more.
  (define with-connection
    (if (regexp-match? #rx#"(?im:^Connection:)" with-token)
        (regexp-replace* #rx#"(?im:^Connection:[^\r\n]*)" with-token #"Connection: close")
        (bytes-append with-token #"Connection: close\r\n")))
  (bytes-append with-connection #"\r\n"))

(define (pump in out)
  (define buf (make-bytes 65536))
  (let loop ()
    (define n (read-bytes-avail! buf in))
    (unless (eof-object? n)
      (when (positive? n)
        (write-bytes buf out 0 n)
        (flush-output out))
      (loop))))

;; `token-thunk` is asked per connection for the capability cookie to add
;; (or #f for none), so a value that changes while the service runs is
;; read fresh.
;; The application page route: /apps/<id>/... answers from the loopback
;; app server instead of the shell, so a phone opens an application on
;; the public domain. Only a signed-in member's browser (the session
;; cookie) is let through; the app server itself checks nothing.
(define (app-page-request? head)
  (and (regexp-match #rx#"^GET /apps/[A-Za-z0-9_-]+(/|[?])" head) (app-server-port) #t))

(define (signed-in? head)
  (define cookie-line
    (for/or ([line (in-list (string-split (bytes->string/latin-1 head) "\r\n"))])
      (and (string-prefix? line "Cookie:") line)))
  (define m (and cookie-line
                 (regexp-match (string-append (regexp-quote session-cookie-name) "=([A-Za-z0-9]+)") cookie-line)))
  (and m (session-account (second m)) #t))

(define (refuse out status text)
  (define body (string->bytes/utf-8 text))
  (write-bytes (bytes-append (string->bytes/utf-8 (format "HTTP/1.1 ~a ~a\r\nContent-Type: text/plain; charset=utf-8\r\nContent-Length: ~a\r\nConnection: close\r\n\r\n" status (if (string=? status "401") "Unauthorized" "Not Found") (bytes-length body))) body) out)
  (flush-output out))

(define (proxy-connection in out target-port [token-thunk (lambda () #f)])
  (with-handlers ([exn:fail? (lambda (_) (void))])
    (define-values (head rest) (read-head in))
    (cond [(not (positive? (bytes-length head))) (void)]
          [(and (app-page-request? head) (not (signed-in? head)))
           (refuse out "401" "sign in to open an application")]
          [(app-page-request? head)
           (define-values (tin tout) (tcp-connect "127.0.0.1" (app-server-port)))
           (write-bytes (rewrite-head head (app-server-port)) tout)
           (write-bytes rest tout)
           (flush-output tout)
           (with-handlers ([exn:fail? void]) (pump tin out))
           (close-input-port tin) (close-output-port tout)]
          [else
           (define-values (tin tout) (tcp-connect "127.0.0.1" target-port))
           (write-bytes (rewrite-head head target-port (token-thunk)) tout)
           (write-bytes rest tout)
           (flush-output tout)
           ;; The request body follows the head: the up thread copies the
           ;; client's remaining bytes to the upstream's output port. Writing
           ;; to the input port here would lose the body and leave the upstream
           ;; waiting for it until its timeout.
           (define up (thread (lambda () (with-handlers ([exn:fail? void]) (pump in tout)))))
           (with-handlers ([exn:fail? void]) (pump tin out))
           (kill-thread up)
           (close-input-port tin) (close-output-port tout)]))
  (with-handlers ([exn:fail? void]) (close-input-port in))
  (with-handlers ([exn:fail? void]) (close-output-port out)))

;; Listens on the given address; answers a procedure that stops it. The
;; LAN entry binds every interface; the public entry binds loopback only,
;; because a reverse proxy on the same machine (Caddy, nginx) is the one
;; that faces the Internet and terminates TLS.
(define (start-proxy! proxy-port target-port [bind "0.0.0.0"] [token-thunk (lambda () #f)])
  (define listener (tcp-listen proxy-port 16 #t bind))
  (thread
   (lambda ()
     (let loop ()
       (define-values (in out)
         (with-handlers ([exn:fail? (lambda (_) (values #f #f))]) (tcp-accept listener)))
       (when in
         (thread (lambda () (proxy-connection in out target-port token-thunk)))
         (loop)))))
  (lambda () (with-handlers ([exn:fail? void]) (tcp-close listener))))

(define (start-lan-proxy! lan-port target-port) (start-proxy! lan-port target-port "0.0.0.0"))

;; The public entry: once the installation is claimed, every request
;; reaches the loopback server with the capability cookie, and the
;; account session decides who it is. Before the claim nothing is added,
;; so only the person with the printed URL can claim.
(define (start-public-proxy! proxy-port target-port glaze-token)
  (start-proxy! proxy-port target-port "127.0.0.1"
                 (lambda () (and (not (null? (accounts-load))) glaze-token))))

(module+ main
  (define args (vector->list (current-command-line-arguments)))
  (define lan? (member "--lan" args))
  (define public? (member "--public" args))
  (define numbers (filter values (map (lambda (a) (string->number a)) args)))
  (define port
    (cond [(null? numbers) 8087]
          [(exact-positive-integer? (car numbers)) (car numbers)]
          [else (eprintf "usage: racket server.rkt [--lan | --public] [port]\n") (exit 2)]))
  (define-values (url shutdown) (troupe-serve! #:port port))
  (start-delivery-worker!)
  (displayln url)
  (cond
    [lan?
     (define stop (start-lan-proxy! (add1 port) port))
     (define token (car (regexp-match #rx"glaze-token=.*" url)))
     (displayln (format "lan: http://~a:~a/?~a" (or (lan-address) "<this machine>") (add1 port) token))
     (void stop)]
    [public?
     ;; The public entry: the reverse proxy forwards to this loopback
     ;; port and sets X-Forwarded-Proto; the first person to open the
     ;; printed URL with its token signs in from outside and claims the
     ;; installation, so only the operator who started the process can.
     (define token (cadr (regexp-match #px"glaze-token=([a-z0-9]+)" url)))
     (define stop (start-public-proxy! (add1 port) port token))
     (displayln (format "public: proxy to http://127.0.0.1:~a/ ; claim with https://<your domain>/?glaze-token=~a" (add1 port) token))
     (void stop)])
  (flush-output)
  (define never (make-semaphore 0))
  (with-handlers ([exn:break? (lambda (_) (shutdown))])
    (sync never)))
