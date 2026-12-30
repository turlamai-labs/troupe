#lang racket/base
;; Activation codes: the admin mints codes, a visitor redeems one to open
;; an account, a signed-in account renews with another, and an expired
;; account is turned away at login and on protected routes. The clock is
;; the license-now parameter, so expiry is tested without sleeping.

(require json
         racket/file
         racket/list
         racket/port
         racket/tcp
         rackunit
         "accounts.rkt"
         "license.rkt"
         "../../server.rkt")

(define port 8796)
(define glaze-token "license-test-token")
(define root (make-temporary-file "troupe-license-test~a" 'directory))
(define now (+ (current-seconds) 3600))
(define-values (_ shutdown)
  (parameterize ([troupe-root root] [license-now now])
    (troupe-serve! #:port port #:token glaze-token)))
;; The server threads inherited the parameters above; the test body's
;; direct registry calls need them on this thread too.
(troupe-root root)
(license-now now)

;; A JSON POST. `session` is the troupe_session cookie to send, if any.
;; Answers with the HTTP status, the parsed body and the session token
;; the response sets (if it sets one).
(define (post path body [session #f])
  (define payload (string->bytes/utf-8 (jsexpr->string body)))
  (define-values (in out) (tcp-connect "127.0.0.1" port))
  (define cookie (string-append "glaze_token=" glaze-token
                                (if session (string-append "; troupe_session=" session) "")))
  (write-bytes (string->bytes/utf-8
                (format "POST ~a HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\nContent-Type: application/json; charset=utf-8\r\nCookie: ~a\r\nContent-Length: ~a\r\n\r\n"
                        path cookie (bytes-length payload)))
               out)
  (write-bytes payload out)
  (close-output-port out)
  (define text (port->string in))
  (close-input-port in)
  (define status (string->number (cadr (regexp-match #px"HTTP/1\\.1 (\\d+)" text))))
  (define j (string->jsexpr (cadr (regexp-match #px"\r\n\r\n(.*)$" text))))
  (define m (regexp-match #px"troupe_session=([a-f0-9]+)" text))
  (values status j (and m (second m))))

;; An anonymous visitor cannot mint codes: the route is admin only.
(let-values ([(s j _) (post "/api/license/codes/create" (hasheq 'days 30 'count 1))])
  (check-equal? s 403)
  (check-equal? (hash-ref j 'code "") "forbidden"))
(let-values ([(s j _) (post "/api/license/codes" (hasheq))])
  (check-equal? s 403))

;; The first claim makes the admin; its session mints the codes.
(define-values (admin-status admin-body admin-session)
  (post "/api/account/claim" (hasheq 'name "Owner" 'password "owner-pass-123")))
(check-equal? admin-status 200)
(check-true (string? admin-session))

(define-values (create-s create-body ign1)
  (post "/api/license/codes/create" (hasheq 'days 30 'note "beta" 'count 2) admin-session))
(check-equal? create-s 200 (format "~s" create-body))
(define codes (hash-ref create-body 'codes))
(check = (length codes) 2)
(define code1 (hash-ref (first codes) 'code))
(define code2 (hash-ref (second codes) 'code))
(for ([c (in-list codes)])
  (check-pred string? (hash-ref c 'code))
  (check-equal? (hash-ref c 'days) 30)
  (check-equal? (hash-ref c 'created) now)
  (check-false (hash-ref c 'revoked))
  (check-false (hash-ref c 'redeemedBy #f)))

;; Out-of-range input is refused before any code is minted.
(let-values ([(s j _) (post "/api/license/codes/create" (hasheq 'days 0 'count 1) admin-session)])
  (check-equal? s 400))
(let-values ([(s j _) (post "/api/license/codes/create" (hasheq 'days 30 'count 21) admin-session)])
  (check-equal? s 400))

;; A visitor redeems the first code anonymously: an account and a session.
(define-values (redeem-s redeem-body redeem-session)
  (post "/api/license/redeem" (hasheq 'code code1 'name "Member" 'password "member-pass-1")))
(check-equal? redeem-s 200 (format "~s" redeem-body))
(check-true (string? redeem-session))
(define member-id (hash-ref (hash-ref redeem-body 'account) 'id))
(check-equal? (hash-ref (hash-ref redeem-body 'account) 'role) "member")
(check-equal? (hash-ref (hash-ref redeem-body 'account) 'expires) (+ now (* 30 86400)))

;; The account signs in afterwards.
(define-values (login-s login-body ign2)
  (post "/api/account/login" (hasheq 'name "Member" 'password "member-pass-1")))
(check-equal? login-s 200)

;; The same code cannot be redeemed twice.
(let-values ([(s j _) (post "/api/license/redeem" (hasheq 'code code1 'name "Other" 'password "other-pass-1"))])
  (check-equal? s 404)
  (check-equal? (hash-ref j 'code "") "no-such-code"))

;; A fresh code refuses a taken name and a weak password.
(define-values (more-s more-body ign3)
  (post "/api/license/codes/create" (hasheq 'days 30 'count 2) admin-session))
(define code3 (hash-ref (first (hash-ref more-body 'codes)) 'code))
(define code4 (hash-ref (second (hash-ref more-body 'codes)) 'code))
(let-values ([(s j _) (post "/api/license/redeem" (hasheq 'code code3 'name "Member" 'password "member-pass-2"))])
  (check-equal? s 409)
  (check-equal? (hash-ref j 'code "") "name-taken"))
(let-values ([(s j _) (post "/api/license/redeem" (hasheq 'code code3 'name "Weak" 'password "short"))])
  (check-equal? s 400)
  (check-equal? (hash-ref j 'code "") "weak-password"))

;; The member renews with the second code: expiry extends by its days.
(define before (account-expires member-id))
(define-values (renew-s renew-body ign4)
  (post "/api/license/renew" (hasheq 'code code2) redeem-session))
(check-equal? renew-s 200 (format "~s" renew-body))
(define after (account-expires member-id))
(check-true (number? after))
(check-equal? after (+ before (* 30 86400)))

;; An expired account is turned away at login (403 license-expired), and
;; its session is not signed in on a protected route; renewal still works.
(void (account-set-expiry! member-id (- (current-seconds) 60)))
(check-true (account-expired? member-id))
(define-values (exp-login-s exp-login-j ign5)
  (post "/api/account/login" (hasheq 'name "Member" 'password "member-pass-1")))
(check-equal? exp-login-s 403)
(check-equal? (hash-ref exp-login-j 'code "") "license-expired")
(define-values (protected-s protected-j ign6)
  (post "/api/agents" (hasheq) redeem-session))
(check-equal? protected-s 401)
(let-values ([(s j _) (post "/api/license/renew" (hasheq 'code code4) redeem-session)])
  (check-equal? s 200 (format "~s" j)))
(check-false (account-expired? member-id))
(define-values (back-s back-j ign7)
  (post "/api/account/login" (hasheq 'name "Member" 'password "member-pass-1")))
(check-equal? back-s 200)

;; A revoked code cannot be redeemed; an unknown code answers the same.
(define-values (rev-s rev-body ign8)
  (post "/api/license/codes/create" (hasheq 'days 30 'count 1) admin-session))
(define code5 (hash-ref (first (hash-ref rev-body 'codes)) 'code))
(let-values ([(s j _) (post "/api/license/codes/revoke" (hasheq 'code code5) admin-session)])
  (check-equal? s 200))
(let-values ([(s j _) (post "/api/license/redeem" (hasheq 'code code5 'name "Revoked" 'password "revoked-pass-1"))])
  (check-equal? s 404))
(let-values ([(s j _) (post "/api/license/redeem" (hasheq 'code "TRP-AAAAA-BBBBB" 'name "Ghost" 'password "ghost-pass-1"))])
  (check-equal? s 404))

;; The registry lists every code with its state.
(let-values ([(s j _) (post "/api/license/codes" (hasheq) admin-session)])
  (check-equal? s 200)
  (check = (length (hash-ref j 'codes)) 5))

(shutdown)
