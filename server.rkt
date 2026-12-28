#lang racket/base

;; Troupe self-hosted service: the same page and the same API as the
;; desktop shell, served over HTTP on the loopback interface. The first
;; slice runs wherever Racket and glaze are installed (the engine module
;; still requires glaze); packaging a headless server is a later step.

(require glaze/server
         racket/format
         racket/random
         racket/runtime-path
         "shared/engine/main.rkt")

(define-runtime-path public "public")

(provide troupe-serve!)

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
(define (troupe-serve! #:port [port 8087])
  (define token (random-token))
  (define-values (p shutdown)
    (start-server #:public-dir (page-dir)
                  #:api api
                  #:port port
                  #:api-token token))
  (values (format "http://127.0.0.1:~a/?glaze-token=~a" p token) shutdown))

(module+ main
  (define args (vector->list (current-command-line-arguments)))
  (define port
    (cond [(null? args) 8087]
          [(string->number (car args)) => values]
          [else (eprintf "usage: racket server.rkt [port]\n") (exit 2)]))
  (define-values (url shutdown) (troupe-serve! #:port port))
  (start-delivery-worker!)
  (displayln url)
  (flush-output)
  (define never (make-semaphore 0))
  (with-handlers ([exn:break? (lambda (_) (shutdown))])
    (sync never)))
