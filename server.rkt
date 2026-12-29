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

(require glaze/server
         racket/udp
         racket/format
         racket/random
         racket/runtime-path
         racket/string
         racket/tcp
         "shared/engine/main.rkt")

(define-runtime-path public "public")

(provide troupe-serve! start-lan-proxy! lan-address)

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
;; are returned separately because a TCP port cannot be unread.
(define (read-head in)
  (define buf (make-bytes 8192))
  (let loop ([acc '()])
    (define n (read-bytes-avail! buf in))
    (if (eof-object? n)
        (values (apply bytes-append (reverse acc)) #"")
        (let* ([so-far (apply bytes-append (append (reverse acc) (list (subbytes buf 0 n))))]
               [end (car (regexp-match-positions head-end so-far))])
          (if end
              (values (subbytes so-far 0 (cdr end)) (subbytes so-far (cdr end)))
              (loop (cons (subbytes buf 0 n) acc)))))))

;; The loopback server is addressed as 127.0.0.1 and treats any other
;; origin as a cross-site page; the proxy speaks for the phone, which
;; has already shown the token, so it names the loopback instead. One
(define (rewrite-head head target-port)
  (define local (format "127.0.0.1:~a" target-port))
  (define with-host
    (regexp-replace* #rx#"(?im:^Host:[^\r\n]*)" head (string->bytes/utf-8 (format "Host: ~a" local))))
  (define with-origin
    (regexp-replace* #rx#"(?im:^Origin:[^\r\n]*)" with-host (string->bytes/utf-8 (format "Origin: http://~a" local))))
  (define with-site
    (regexp-replace* #rx#"(?im:^Sec-Fetch-Site:[^\r\n]*)" with-origin #"Sec-Fetch-Site: same-origin"))
  (if (regexp-match? #rx#"(?im:^Connection:)" with-site)
      (regexp-replace* #rx#"(?im:^Connection:[^\r\n]*)" with-site #"Connection: close")
      (bytes-append (subbytes with-site 0 (- (bytes-length with-site) 2)) #"Connection: close\r\n\r\n")))

(define (pump in out)
  (define buf (make-bytes 65536))
  (let loop ()
    (define n (read-bytes-avail! buf in))
    (unless (eof-object? n)
      (when (positive? n)
        (write-bytes buf out 0 n)
        (flush-output out))
      (loop))))

(define (proxy-connection in out target-port)
  (with-handlers ([exn:fail? (lambda (_) (void))])
    (define-values (tin tout) (tcp-connect "127.0.0.1" target-port))
    (define-values (head rest) (read-head in))
    (when (positive? (bytes-length head))
      (write-bytes (rewrite-head head target-port) tout)
      (write-bytes rest tout)
      (flush-output tout)
      (define up (thread (lambda () (with-handlers ([exn:fail? void]) (pump in tin)))))
      (with-handlers ([exn:fail? void]) (pump tin out))
      (kill-thread up))
    (close-input-port tin) (close-output-port tout))
  (with-handlers ([exn:fail? void]) (close-input-port in))
  (with-handlers ([exn:fail? void]) (close-output-port out)))

;; Listens on every interface; answers a procedure that stops it.
(define (start-lan-proxy! lan-port target-port)
  (define listener (tcp-listen lan-port 16 #t "0.0.0.0"))
  (thread
   (lambda ()
     (let loop ()
       (define-values (in out)
         (with-handlers ([exn:fail? (lambda (_) (values #f #f))]) (tcp-accept listener)))
       (when in
         (thread (lambda () (proxy-connection in out target-port)))
         (loop)))))
  (lambda () (with-handlers ([exn:fail? void]) (tcp-close listener))))

(module+ main
  (define args (vector->list (current-command-line-arguments)))
  (define lan? (member "--lan" args))
  (define numbers (filter values (map (lambda (a) (string->number a)) args)))
  (define port
    (cond [(null? numbers) 8087]
          [(exact-positive-integer? (car numbers)) (car numbers)]
          [else (eprintf "usage: racket server.rkt [--lan] [port]\n") (exit 2)]))
  (define-values (url shutdown) (troupe-serve! #:port port))
  (start-delivery-worker!)
  (displayln url)
  (when lan?
    (define stop (start-lan-proxy! (add1 port) port))
    (define token (car (regexp-match #rx"glaze-token=.*" url)))
    (displayln (format "lan: http://~a:~a/?~a" (or (lan-address) "<this machine>") (add1 port) token))
    (void stop))
  (flush-output)
  (define never (make-semaphore 0))
  (with-handlers ([exn:break? (lambda (_) (shutdown))])
    (sync never)))
