#lang racket/base
;; The desktop window is the owner of its computer and never signs in:
;; its requests carry the shell token, and no route may answer them
;; with 401 account-required — before or after accounts exist.
(require json
         racket/file
         net/url
         racket/port
         racket/tcp
         rackunit
         (only-in "account-id.rkt" shell-token)
         "accounts.rkt"
         "../../server.rkt")

(define port 8795)
(define glaze-token "local-shell-test-token")
(define shell "shell-token-of-the-desktop-window")
(define root (make-temporary-file "troupe-local-shell-test~a" 'directory))
(define-values (_ shutdown)
  (parameterize ([troupe-root root] [shell-token shell])
    (troupe-serve! #:port port #:token glaze-token)))

;; A JSON POST as the desktop window sends it: the glaze cookie and the
;; shell token header. Answered with the status line and the body.
(define (post path body)
  (define payload (string->bytes/utf-8 (jsexpr->string body)))
  (define-values (in out) (tcp-connect "127.0.0.1" port))
  (write-bytes (string->bytes/utf-8
                (format "POST ~a HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\nContent-Type: application/json; charset=utf-8\r\nCookie: glaze_token=~a\r\nX-Glaze-Token: ~a\r\nContent-Length: ~a\r\n\r\n"
                        path glaze-token shell (bytes-length payload)))
               out)
  (write-bytes payload out)
  (close-output-port out)
  (define text (port->string in))
  (close-input-port in)
  (values (string->number (cadr (regexp-match #px"HTTP/1\\.1 (\\d+)" text)))
          (string->jsexpr (cadr (regexp-match #px"\r\n\r\n(.*)$" text)))))

(define (status path body)
  (define-values (s j) (post path body))
  (values s j))

;; The page learns from meta that it runs in the desktop window.
(let-values ([(_ j) (status "api/app/meta" (hasheq))])
  (check-equal? (hash-ref j 'local #f) #t))

;; The Devices page of the window: its own row, never a sign-in request.
(let-values ([(_ j) (status "api/account/sessions" (hasheq))])
  (check-equal? (hash-ref j 'ok #f) #t)
  (define rows (hash-ref j 'sessions '()))
  (check = (length rows) 1)
  (check-equal? (hash-ref (car rows) 'id #f) "local")
  (check-equal? (hash-ref (car rows) 'current #f) #t))
(let-values ([(s j) (status "api/account/sessions/close" (hasheq 'id "local"))])
  (check-equal? (hash-ref j 'ok #f) #t))
(let-values ([(_ j) (status "api/account/me" (hasheq))])
  (check-equal? (hash-ref j 'ok #f) #t))

;; Once the installation has accounts (claimed from a browser), the
;; window is still the owner and still never signs in.
(let-values ([(_ j) (status "api/account/claim" (hasheq 'name "Owner" 'password "owner-pass-123"))])
  (check-equal? (hash-ref j 'ok #f) #t))
(let-values ([(_ j) (status "api/account/sessions" (hasheq))])
  (check-equal? (hash-ref j 'ok #f) #t)
  (check-equal? (hash-ref (car (hash-ref j 'sessions '())) 'id #f) "local"))
(let-values ([(_ j) (status "api/agents" (hasheq))])
  (check-equal? (hash-ref j 'ok #f) #t))

(shutdown)
